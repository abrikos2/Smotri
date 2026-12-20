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
            for genre in release {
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

    static func preferences(_ titles: [WatchHistoryTitle]) async throws -> [String] {
        struct Batch: Decodable { let data: [Release] }
        var genres: [Int: [String]] = [:]
        let missing = titles.compactMap { title -> Int? in
            if let names = title.records.compactMap(\.genreNames).first, !names.isEmpty {
                genres[title.id] = names
                return nil
            }
            return title.records.first { $0.id > 0 }?.id
        }
        for start in stride(from: 0, to: missing.count, by: 20) {
            try Task.checkCancellation()
            let ids = missing.dropFirst(start).prefix(20).map(String.init).joined(separator: ",")
            let batch: Batch = try await AniAPI.fetch("/anime/releases/list", query: [
                .init(name: "ids", value: ids), .init(name: "limit", value: "20")
            ])
            for release in batch.data { genres[release.id] = release.genreNames }
        }
        return mostFrequentGenres(in: titles.compactMap { title in
            title.records.compactMap { genres[$0.id] }.first
        })
    }

    static func load(names: [String], excluding: Int?, page: Int) async throws -> FavoritesPage {
        let genres: [Release.Genre] = names.isEmpty ? [] : try await AniAPI.fetch("/anime/genres")
        var selected = Array(names.prefix(3))
        while true {
            try Task.checkCancellation()
            let ids = Set(genres.filter { selected.contains($0.name) }.compactMap(\.id))
            let filter = CatalogFilter(genres: ids, popular: true)
            let result: FavoritesPage = try await AniAPI.fetch("/anime/catalog/releases", query: filter.query(page: page))
            let releases = result.data.filter { $0.id != excluding && $0.availabilityError == nil }
            if !releases.isEmpty || page > 1 || selected.count <= 2 {
                return FavoritesPage(data: releases, meta: result.meta)
            }
            selected.removeLast()
        }
    }
}

struct RecommendationShelf: View {
    var release: Release?
    var history: [WatchHistoryTitle] = []
    var viewport: CGSize?
    var selection: Binding<FeedSelection?> = .constant(nil)
    var play: ((Release) -> Void)?
    let open: (Release) -> Void
    @State private var results: [Release] = []
    @State private var names: [String] = []
    @State private var page = 1
    @State private var more = false
    @State private var failed = false
    @State private var fetching = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: viewport == nil ? 12 : 6) {
            HStack {
                Text(release != nil ? "Похожие релизы" : names.isEmpty ? "По рейтингу" : "Для вас")
                    .font(.system(size: 20, weight: .medium))
                if !names.isEmpty {
                    Text(names.joined(separator: " · ")).foregroundStyle(SmotriTheme.muted).lineLimit(1)
                }
                if fetching { ProgressView().controlSize(.small) }
                if failed { Button("Повторить") { retry += 1 } }
            }
            if let viewport, let play, !results.isEmpty {
                FeaturedReleaseView(releases: results.map { FeedTitle(.liberty($0)) },
                                    viewport: viewport, row: .recommendations, selection: selection, openDetail: { item in
                    if case .liberty(let value) = item.source { open(value) }
                }, open: { item in
                    if case .liberty(let value) = item.source { play(value) }
                })
                if more {
                    Button("Ещё рекомендации") { page += 1 }.disabled(fetching).buttonStyle(LibrixButtonStyle())
                }
            } else if !results.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(results) { item in
                            Button { open(item) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    CachedPoster(poster: PosterReference(CatalogTitleMetadata(item))) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: { SmotriTheme.surface }
                                    .frame(width: 144, height: 216)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text(item.name.main).font(.headline).lineLimit(2, reservesSpace: true)
                                }.frame(width: 144, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(item.name.main)
                        }
                        if more {
                            Button("Ещё") { page += 1 }.disabled(fetching).buttonStyle(LibrixButtonStyle()).padding(.top, 85)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
        .task(id: [page, retry]) {
            fetching = true
            failed = false
            defer { fetching = false }
            do {
                if page == 1 {
                    if let release { names = Array(release.genreNames.prefix(3)) }
                    else { names = try await Recommendations.preferences(history) }
                }
                let response = try await Recommendations.load(names: names, excluding: release?.id, page: page)
                try Task.checkCancellation()
                let known = Set(results.map(\.id))
                results += response.data.filter { !known.contains($0.id) }
                more = page < response.meta.pagination.totalPages
            } catch {
                if !Task.isCancelled { failed = true; more = false }
            }
        }
        .opacity(results.isEmpty && !fetching && !failed ? 0 : 1)
    }
}
