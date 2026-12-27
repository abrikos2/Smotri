import Foundation

/// A carousel entry retains its original catalog identity even when opened from history.
struct FeedTitle: Identifiable {
    let source: SearchSuggestion?
    let history: WatchHistoryTitle?
    let episode: Double?
    private var libertyPoster: URL? = nil

    init(_ source: SearchSuggestion, episode: Double? = nil) {
        self.source = source
        history = nil
        if case .liberty(let release) = source { self.episode = episode ?? release.latestEpisodeNumber }
        else { self.episode = episode }
    }

    init(history: WatchHistoryTitle) {
        self.history = history
        source = nil
        episode = history.latest.episodeNumber
    }

    var id: String { source?.id ?? "history:\(history?.id ?? 0)" }
    var title: String { source?.metadata.title ?? history?.latest.title ?? "" }
    var poster: PosterReference {
        if let source { return PosterReference(source.metadata, preferredAniLibertyURL: libertyPoster) }
        let item = history?.latest
        let image = item?.poster.flatMap { URL(string: $0, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL }
        let preferred = history?.records.first { $0.releaseID > 0 && $0.poster != nil }?.poster
            .flatMap { URL(string: $0, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL }
        return PosterReference(url: image, aniLibertyURL: preferred, title: title, year: item?.titleYear, shikimoriID: item?.shikimoriID)
    }

    static func interleaved(_ groups: [[Self]]) -> [Self] {
        var result: [Self] = []
        var index = FeedIdentityIndex()
        for position in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where group.indices.contains(position) {
                let item = group[position]
                guard let source = item.source else { continue }
                if let existing = index.insert(source, at: result.count) {
                    let preferred = item.poster.aniLibertyURL ?? result[existing].poster.aniLibertyURL
                    if (item.episode ?? 0) > (result[existing].episode ?? 0) { result[existing] = item }
                    result[existing].libertyPoster = preferred
                } else {
                    result.append(item)
                }
            }
        }
        return result
    }
}

extension AnimeGoSearch {
    static func updates() async throws -> [FeedTitle] {
        let request = URLRequest(url: URL(string: "https://animego.me/")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await CatalogNetwork.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
        let items = parseUpdates(html)
        guard !items.isEmpty else { throw URLError(.cannotParseResponse) }
        return items
    }

    static func parseUpdates(_ html: String) -> [FeedTitle] {
        guard let start = html.range(of: "updates-body") else { return [] }
        let section = html[start.upperBound...].components(separatedBy: "</section>")[0]
        var items: [FeedTitle] = []
        for card in section.components(separatedBy: "</a>") {
            func capture(_ pattern: String) -> String? {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: card, range: NSRange(card.startIndex..., in: card)),
                      let range = Range(match.range(at: 1), in: card) else { return nil }
                return String(card[range])
            }
            guard let path = capture(#"href="(/anime/[a-zA-Z0-9_-]+-\d+)#player""#),
                  let title = capture(#"alt="([^"]+)""#),
                  let numbers = capture(#"Сери[яи]\s+([0-9 ,–—-]+)"#),
                  let number = numbers.split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }).max(), number > 0 else { continue }
            let image = capture(#"src="(https://img\.animego\.me/[^"]+)""#)?.replacingOccurrences(of: "/v/120x168/", with: "/")
            let value = AnimeGoTitle(path: path, title: title.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\""),
                                     english: nil, year: nil, posterURL: image.flatMap(URL.init(string:)))
            items.append(FeedTitle(.animeGo(value), episode: Double(number)))
        }
        return FeedTitle.interleaved([items])
    }
}

extension SearchSuggestion {
    var bookmark: BookmarkTitle {
        let value = metadata
        return BookmarkTitle(id: value.shikimoriID.map { "shiki:\($0)" } ?? id,
                             source: provider.rawValue, sourceID: value.providerID, title: value.title,
                             poster: value.posterURL?.absoluteString, category: .planned,
                             yummyID: provider == .yummy ? Int(value.providerID) : nil)
    }

    var genres: [String] {
        switch self {
        case .liberty(let release): release.genreNames
        case .animeGo(let title): title.genres
        case .yummy(let title): title.genres?.map(\.title) ?? []
        }
    }
}

extension WatchProgress {
    func resolvedSource() async throws -> SearchSuggestion {
        if source == "YummyAnime", let sourceID {
            if let alias = remotePath, let id = Int(sourceID) {
                return .yummy(YummyTitle(id: id, alias: alias, title: title, originalTitle: nil, otherTitles: nil,
                                          japanese: nil, year: titleYear, description: nil,
                                          poster: .init(medium: poster, fullsize: nil), remoteIDs: nil))
            }
            guard let match = try await YummyAnime.shared.search(title).first(where: { String($0.id) == sourceID }) else {
                throw URLError(.resourceUnavailable)
            }
            return .yummy(match)
        }
        if releaseID < 0, releaseID != Int.min {
            if let path = remotePath, path.hasPrefix("/anime/"), path.hasSuffix("-" + String(-releaseID)) {
                let saved = AnimeGoTitle(path: path, title: title, english: nil, year: nil,
                                         posterURL: poster.flatMap(URL.init(string:)))
                return await SearchSuggestion.animeGo(saved).enrichedSource()
            }
            let titles = try await AnimeGoSearch.search(title)
            guard let match = titles.first(where: {
                $0.path.split(separator: "-").last.flatMap { Int($0) }.map { -$0 } == releaseID
            }) else { throw URLError(.resourceUnavailable) }
            return .animeGo(match)
        }
        let release: Release = try await AniAPI.fetch("/anime/releases/\(releaseID)", fresh: true)
        if let error = release.availabilityError { throw error }
        return .liberty(release)
    }
}

extension SearchSuggestion {
    var playbackSource: CatalogPlaybackSource {
        switch self {
        case .liberty(let value): .aniLiberty(value)
        case .animeGo(let value): .animeGo(value)
        case .yummy(let value): .yummy(value)
        }
    }

    /// The updates widget omits the year. Resolve it by the provider's canonical path
    /// before asking the playback catalog to match seasons across websites.
    func enrichedSource() async -> SearchSuggestion {
        if case .animeGo(let title) = self, title.year == nil,
           let matches = try? await AnimeGoSearch.search(title.title),
           let exact = title.canonicalMatch(in: matches) {
            return .animeGo(exact)
        }
        return self
    }
}

extension BookmarkTitle {
    func resolvedSource() async throws -> SearchSuggestion {
        switch source {
        case "AniLiberty":
            guard let id = Int(sourceID), id > 0 else { throw URLError(.badURL) }
            let release: Release = try await AniAPI.fetch("/anime/releases/\(id)", fresh: true)
            guard release.id == id else { throw URLError(.cannotParseResponse) }
            return .liberty(release)
        case "AnimeGo":
            let title = AnimeGoTitle(path: sourceID, title: title, english: nil, year: nil, posterURL: poster.flatMap(URL.init(string:)))
            guard let url = title.pageURL, isAnimeGoProviderPage(url) else { throw URLError(.badURL) }
            return await SearchSuggestion.animeGo(title).enrichedSource()
        case "YummyAnime":
            guard let id = yummyID ?? Int(sourceID), id > 0 else { throw URLError(.badURL) }
            let value = YummyTitle(id: id, alias: "", title: title, originalTitle: nil, otherTitles: nil,
                                   japanese: nil, year: nil, description: nil,
                                   poster: .init(medium: poster, fullsize: nil), remoteIDs: nil)
            return .yummy(try await YummyAnime.shared.detail(for: value))
        default: throw URLError(.resourceUnavailable)
        }
    }
}

extension AnimeGoTitle {
    func canonicalMatch(in candidates: [AnimeGoTitle]) -> AnimeGoTitle? {
        guard let url = pageURL, isAnimeGoProviderPage(url),
              let id = url.path.split(separator: "-").last.flatMap({ Int($0) }), id > 0 else { return nil }
        return uniqueMatch(candidates) { candidate in
            guard let page = candidate.pageURL, isAnimeGoProviderPage(page) else { return false }
            return page.path.split(separator: "-").last.flatMap { Int($0) } == id
        }
    }
}

/// Restrict costly cross-catalog comparisons to matching aliases or external IDs.
/// A corrected AnimeGo slug still identifies the same provider record.
struct FeedIdentityIndex {
    private var ids: [String: Int] = [:]
    private var matches: [String: Set<Int>] = [:]
    private var originals: [Int: SearchSuggestion] = [:]

    mutating func insert(_ item: SearchSuggestion, at index: Int) -> Int? {
        var id = item.id
        if case .animeGo(let value) = item, let number = value.path.split(separator: "-").last.flatMap({ Int($0) }) {
            id = "animego:" + String(number)
        }
        if let position = ids[id] { return position }
        let metadata = item.metadata
        var keys = Set(metadata.lookupNames.map(matchKey).filter { $0.count >= 5 })
        if let shiki = metadata.shikimoriID { keys.insert("shiki:\(shiki)") }
        var possible = Set<Int>()
        for key in keys {
            if let values = matches[key] { possible.formUnion(values) }
        }
        let compatible = possible.filter { position in
            guard let first = originals[position] else { return false }
            if let a = first.year, let b = metadata.year, a != b { return false }
            return first.representsSameSearchTitle(as: item)
        }
        if compatible.count == 1, let position = compatible.first {
            ids[id] = position
            return position
        }
        ids[id] = index
        originals[index] = item
        for key in keys { matches[key, default: []].insert(index) }
        return nil
    }
}
