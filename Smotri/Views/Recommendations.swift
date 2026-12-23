import SwiftUI

// AniLibriaRecommendations.swift, adapted for the current AniLiberty catalog.
enum Recommendations {
    static func mostFrequentGenres(
        in history: [[String]],
        limit: Int = 3
    ) -> [String] {
        guard limit > 0 else { return [] }

        var counts: [String: Int] = [:]
        var firstSeenOrder: [String] = []

        for release in history {
            var seen = Set<String>()
            for genre in release where !genre.isEmpty && seen.insert(genre).inserted {
                if counts[genre] == nil {
                    counts[genre] = 0
                    firstSeenOrder.append(genre)
                }
                counts[genre, default: 0] += 1
            }
        }

        let firstSeenIndex = Dictionary(
            uniqueKeysWithValues: firstSeenOrder.enumerated().map { ($0.element, $0.offset) }
        )

        return firstSeenOrder
            .sorted {
                let leftCount = counts[$0] ?? 0
                let rightCount = counts[$1] ?? 0
                if leftCount != rightCount {
                    return leftCount > rightCount
                }
                return (firstSeenIndex[$0] ?? 0) < (firstSeenIndex[$1] ?? 0)
            }
            .prefix(limit)
            .map { $0 }
    }

    private static var knownGenres = PlaybackMetadataCache<Int, [String]>(capacity: 2048)
    private static var libertyGenres: [Release.Genre]?
    private static var yummyGenres: [YummyAnime.Genre]?

    static func clearCache() {
        knownGenres.remove { _ in true }
        libertyGenres = nil
        yummyGenres = nil
        RecommendationCatalog.shared.clear()
    }

    static func preferences(_ titles: [WatchHistoryTitle]) async throws -> [String] {
        struct Batch: Decodable { let data: [Release] }
        var groups = [[String]](repeating: [], count: titles.count)
        var needed: [Int] = []
        for (index, title) in titles.enumerated() {
            for row in title.records {
                if let names = row.genreNames, !names.isEmpty { groups[index] = names; break }
                if let names = knownGenres.value(for: row.id), !names.isEmpty { groups[index] = names; break }
            }
            if groups[index].isEmpty, let id = title.records.first(where: { $0.id > 0 })?.id { needed.append(id) }
        }
        for start in stride(from: 0, to: needed.count, by: 20) {
            try Task.checkCancellation()
            let ids = needed.dropFirst(start).prefix(20).map(String.init).joined(separator: ",")
            let batch: Batch? = try? await AniAPI.fetch("/anime/releases/list", query: [
                .init(name: "ids", value: ids), .init(name: "limit", value: "20")
            ])
            for release in batch?.data ?? [] {
                knownGenres.insert(release.genreNames, for: release.id, ttl: 86400)
            }
        }
        for (index, title) in titles.enumerated() where groups[index].isEmpty {
            try Task.checkCancellation()
            for row in title.records {
                if let cached = knownGenres.value(for: row.id) {
                    if !cached.isEmpty { groups[index] = cached; break }
                    continue
                }
                guard row.id < 0 else { continue }
                let names: [String]
                do {
                    if row.source == "YummyAnime", let id = row.sourceID.flatMap(Int.init), YummyAnime.shared.hasKey {
                        let value = YummyTitle(id: id, alias: row.remotePath ?? "", title: row.title, originalTitle: nil,
                                               otherTitles: nil, japanese: nil, year: row.titleYear, description: nil,
                                               poster: nil, remoteIDs: nil)
                        names = try await YummyAnime.shared.detail(for: value).genres?.map(\.title) ?? []
                    } else if row.source != "YummyAnime", let path = row.remotePath {
                        let value = AnimeGoTitle(path: path, title: row.title, english: nil, year: row.titleYear, posterURL: nil)
                        names = try await AnimeGoSearch.genres(for: value)
                    } else if row.source != "YummyAnime", case .animeGo(let value) = try await row.resolvedSource() {
                        names = try await AnimeGoSearch.genres(for: value)
                    } else { continue }
                } catch {
                    try Task.checkCancellation()
                    knownGenres.insert([], for: row.id, ttl: 90)
                    continue
                }
                knownGenres.insert(names, for: row.id, ttl: 86400)
                if !names.isEmpty { groups[index] = names; break }
            }
        }
        return mostFrequentGenres(in: groups)
    }

    static func yummyIDs(_ names: [String], api: YummyAnime) async throws -> [Int] {
        guard !names.isEmpty else { return [] }
        if yummyGenres == nil { yummyGenres = try await api.catalogGenres() }
        return names.compactMap { name in yummyGenres?.first { matchKey($0.title) == matchKey(name) }?.value }
    }

    static func load(names: [String], excluding: Int?, page: Int) async throws -> FavoritesPage {
        if !names.isEmpty && libertyGenres == nil { libertyGenres = try await AniAPI.fetch("/anime/genres") }
        let genres = libertyGenres ?? []
        var selected = Array(names.prefix(3))
        while true {
            try Task.checkCancellation()
            let wanted = Set(selected.map(matchKey))
            let ids = Set(genres.filter { wanted.contains(matchKey($0.name)) }.compactMap(\.id))
            let filter = CatalogFilter(genres: ids, popular: true)
            let result: FavoritesPage = try await AniAPI.fetch("/anime/catalog/releases", query: filter.query(page: page))
            let releases = result.data.filter { $0.id != excluding && $0.availabilityError == nil && !$0.isAnnouncement }
            if !releases.isEmpty || page > 1 || selected.count <= 2 {
                return FavoritesPage(data: releases, meta: result.meta)
            }
            selected.removeLast()
        }
    }
}

@MainActor
final class RecommendationCatalog {
    static let shared = RecommendationCatalog()

    struct Page {
        let titles: [SearchSuggestion]
        let more: Bool
    }

    struct Key: Hashable {
        let provider: PlaybackProviderID
        let names: [String]
        let page: Int
        let revision: Int
    }

    private var pages = PlaybackMetadataCache<Key, Page>(capacity: 96)
    private var pending: [Key: Task<Page, Error>] = [:]
    private var generation = UUID()

    func clear() {
        generation = UUID()
        for task in pending.values { task.cancel() }
        pending = [:]
        pages.remove { _ in true }
    }

    func page(_ key: Key, fetch: @escaping @MainActor () async throws -> Page) async throws -> Page {
        if let result = pages.value(for: key) { return result }
        if let task = pending[key] { return try await task.value }
        let current = generation
        let task = Task { try await fetch() }
        pending[key] = task
        defer { if current == generation { pending[key] = nil } }
        let value = try await task.value
        guard current == generation else { throw CancellationError() }
        pages.insert(value, for: key, ttl: 600)
        return value
    }

    static func fetch(_ key: Key) async throws -> Page {
        try await fetch(key, yummy: .shared)
    }

    static func fetch(_ key: Key, yummy: YummyAnime) async throws -> Page {
        switch key.provider {
        case .aniLiberty:
            let result = try await Recommendations.load(names: key.names, excluding: nil, page: key.page)
            return Page(titles: result.data.map(SearchSuggestion.liberty), more: key.page < result.meta.pagination.totalPages)
        case .animeGo:
            let slugs = ["Комедия": "comedy", "Фэнтези": "fantasy", "Экшен": "action", "Приключения": "adventure",
                         "Романтика": "romance", "Драма": "drama", "Спорт": "sports", "Фантастика": "sci-fi",
                         "Повседневность": "slice-of-life", "Сверхъестественное": "supernatural", "Тайна": "mystery",
                         "Ужасы": "horror", "Триллер": "suspense"]
            let genre = key.names.compactMap { slugs[$0] }.first
            let titles = try await AnimeGoSearch.catalog(page: key.page, genre: genre)
            return Page(titles: titles.filter { !$0.announced }.map(SearchSuggestion.animeGo), more: !titles.isEmpty)
        case .yummy:
            let ids = try await Recommendations.yummyIDs(key.names, api: yummy)
            let titles = try await yummy.catalogPage(page: key.page, genreIDs: ids)
            return Page(titles: titles.rows.map(SearchSuggestion.yummy), more: titles.more)
        case .other: return Page(titles: [], more: false)
        }
    }

    struct Batch {
        var titles: [SearchSuggestion]
        var remaining: [PlaybackProviderID]
        var failed: [PlaybackProviderID]
    }

    func load(names: [String], page: Int, providers: [PlaybackProviderID],
              fetch: @escaping @MainActor (Key) async throws -> Page = RecommendationCatalog.fetch) async -> Batch {
        var received: [PlaybackProviderID: Page] = [:]
        await withTaskGroup(of: (PlaybackProviderID, Page?).self) { group in
            for provider in providers {
                let key = Key(provider: provider, names: names, page: page, revision: provider == .yummy ? YummyAnime.shared.revision : 0)
                group.addTask { @MainActor in
                    let result = try? await self.page(key) { try await fetch(key) }
                    return (provider, result)
                }
            }
            for await (provider, response) in group { received[provider] = response }
        }
        let groups = providers.compactMap { received[$0]?.titles.map { FeedTitle($0) } }
        return Batch(titles: FeedTitle.interleaved(groups).compactMap(\.source),
                     remaining: providers.filter { received[$0]?.more == true },
                     failed: providers.filter { received[$0] == nil })
    }

    static func distinct(_ candidates: [SearchSuggestion], after previous: [SearchSuggestion], excluding source: SearchSuggestion?) -> [SearchSuggestion] {
        var index = FeedIdentityIndex()
        if let source { _ = index.insert(source, at: -1) }
        for (offset, item) in previous.enumerated() { _ = index.insert(item, at: offset) }
        var result: [SearchSuggestion] = []
        for title in candidates where index.insert(title, at: previous.count + result.count) == nil {
            result.append(title)
        }
        return result
    }
}

@MainActor @Observable
final class RecommendationResults {
    struct Request: Equatable {
        let sourceID: String?
        let history: [Int]
        let revision: Int
    }

    private(set) var results: [SearchSuggestion] = []
    private(set) var names: [String] = []
    private(set) var fetching = false
    private(set) var failed = false
    private(set) var unavailable: [PlaybackProviderID] = []
    private(set) var trigger = 0
    private var request: Request?
    private var providers: [PlaybackProviderID] = []
    private var page = 1
    private var generation = UUID()
    private var consumed = -1

    func advance() {
        guard !fetching, !failed, !providers.isEmpty, consumed == trigger else { return }
        trigger += 1
    }

    func retry() { if !fetching { trigger += 1 } }

    func load(_ input: Request, source: SearchSuggestion?, history: [WatchHistoryTitle]) async {
        if input != request {
            request = input
            results = []
            names = []
            page = 1
            consumed = -1
        }
        guard consumed != trigger else { return }
        let token = UUID()
        let attempt = trigger
        generation = token
        fetching = true
        failed = false
        defer { if token == generation { fetching = false } }
        do {
            if page == 1 {
                let chosen: [String]
                if let source {
                    var genres = source.genres
                    if genres.isEmpty {
                        switch source {
                        case .animeGo(let title): genres = (try? await AnimeGoSearch.genres(for: title)) ?? []
                        case .yummy(let title): genres = (try? await YummyAnime.shared.detail(for: title).genres?.map(\.title)) ?? []
                        case .liberty: break
                        }
                    }
                    chosen = Array(genres.prefix(3))
                } else { chosen = try await Recommendations.preferences(history) }
                try Task.checkCancellation()
                guard generation == token else { return }
                names = chosen
                providers = [.aniLiberty, .animeGo] + (YummyAnime.shared.hasKey ? [.yummy] : [])
            }
            let batch = await RecommendationCatalog.shared.load(names: names, page: page, providers: providers)
            try Task.checkCancellation()
            guard generation == token else { return }
            consumed = attempt
            unavailable = batch.failed
            failed = !unavailable.isEmpty && batch.titles.isEmpty
            guard !failed else { return }
            let new = RecommendationCatalog.distinct(batch.titles, after: results, excluding: source)
            results.append(contentsOf: new)
            page += 1
            providers = new.isEmpty ? [] : batch.remaining
        } catch {
            if !Task.isCancelled, generation == token { failed = true }
        }
    }
}

struct RecommendationShelf: View {
    let model: RecommendationResults
    var source: SearchSuggestion?
    var history: [WatchHistoryTitle] = []
    var viewport: CGSize?
    var selection: Binding<FeedSelection?> = .constant(nil)
    let open: (SearchSuggestion, Bool) -> Void

    private struct LoadID: Equatable {
        let request: RecommendationResults.Request
        let trigger: Int
    }

    var body: some View {
        let request = RecommendationResults.Request(sourceID: source?.id, history: history.map(\.id), revision: YummyAnime.shared.revision)
        let results = model.results
        let names = model.names
        VStack(alignment: .leading, spacing: viewport == nil ? 12 : 6) {
            HStack {
                Text(source != nil ? "Похожие релизы" : "Для вас")
                    .font(.system(size: 20, weight: .medium))
                Text(names.isEmpty ? "По рейтингу" : names.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(SmotriTheme.muted).lineLimit(1)
                if model.fetching { ProgressView().controlSize(.small) }
                if model.failed { Button("Повторить") { model.retry() }.buttonStyle(LibrixButtonStyle()) }
            }
            if let viewport, !results.isEmpty {
                FeaturedReleaseView(releases: results.map { FeedTitle($0) },
                                    viewport: viewport, row: .recommendations, selection: selection, openDetail: { item in
                    if let title = item.source { open(title, false) }
                }, open: { item in
                    if let title = item.source { open(title, true) }
                }, reachedEnd: model.advance)
            } else if !results.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(results) { item in
                            Button { open(item, false) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    CachedPoster(poster: PosterReference(item.metadata)) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: { SmotriTheme.surface }
                                    .frame(width: 144, height: 216)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text(item.metadata.title).font(.headline).lineLimit(2, reservesSpace: true)
                                }.frame(width: 144, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(item.metadata.title)
                            .onScrollVisibilityChange(threshold: 0.6) { visible in
                                if visible && item.id == results.last?.id { model.advance() }
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            } else if !model.fetching {
                Text(model.failed ? "Не удалось получить рекомендации" : "Рекомендаций пока нет").foregroundStyle(SmotriTheme.muted)
            }
        }
        .task(id: LoadID(request: request, trigger: model.trigger)) {
            await model.load(request, source: source, history: history)
        }
    }
}
