import Foundation

struct ShikimoriRelated: Decodable {
    struct Anime: Decodable {
        let id: Int
        let name: String
        let russian: String?
        struct Poster: Decodable { let original: String? }
        var image: Poster? = nil
        var kind: String? = nil
        var status: String? = nil

        var title: String { russian?.isEmpty == false ? russian ?? name : name }
        var posterURL: URL? {
            guard let raw = image?.original,
                  let url = URL(string: raw, relativeTo: URL(string: "https://shikimori.io"))?.absoluteURL,
                  url.scheme == "https", url.host != nil else { return nil }
            return url
        }
    }
    let relation: String
    let anime: Anime?
}

enum ReleaseStatus: String, Decodable {
    case ongoing, released, anons, paused, discontinued

    var label: String {
        switch self {
        case .ongoing: "Выходит"
        case .released: "Завершён"
        case .anons: "Анонсирован"
        case .paused: "На паузе"
        case .discontinued: "Отменён"
        }
    }
}

struct ReleaseSchedule: Decodable {
    let id: Int
    let name: String
    let russian: String?
    private let statusValue: String?
    var status: ReleaseStatus? { statusValue.flatMap(ReleaseStatus.init(rawValue:)) }
    let episodes: Int?
    let episodesAired: Int?
    let airedOn: String?
    private let nextEpisodeAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, russian, episodes
        case statusValue = "status"
        case episodesAired = "episodes_aired"
        case airedOn = "aired_on"
        case nextEpisodeAt = "next_episode_at"
    }

    var nextAirDate: Date? {
        guard let nextEpisodeAt else { return nil }
        return (try? Self.dateWithFractionalSeconds.parse(nextEpisodeAt))
            ?? (try? Self.dateWithoutFractionalSeconds.parse(nextEpisodeAt))
    }

    private static let dateWithFractionalSeconds = Date.ISO8601FormatStyle(
        timeZoneSeparator: .colon, includingFractionalSeconds: true)
    private static let dateWithoutFractionalSeconds = Date.ISO8601FormatStyle(timeZoneSeparator: .colon)

    func matches(_ title: CatalogTitleMetadata) -> Bool {
        guard let year = title.year, let airedOn, Int(airedOn.prefix(4)) == year else { return false }
        return sharedCatalogName(title.names, [name, russian].compactMap { $0 })
    }

    func nextEpisodeNumber(at now: Date = Date()) -> Int? {
        guard status == .ongoing || status == .anons,
              let aired = episodesAired ?? (status == .anons ? 0 : nil),
              aired >= 0, aired < Int.max,
              status == .anons || aired > 0 || nextAirDate != nil else { return nil }
        guard nextAirDate.map({ $0 > now }) ?? true else { return nil }
        let next = aired + 1
        guard episodes.map({ $0 == 0 || next <= $0 }) ?? true else { return nil }
        return next
    }

    func upcoming(_ number: Double, at now: Date = Date()) -> UpcomingEpisode? {
        let next = nextEpisodeNumber(at: now)
        guard status == .anons || next.map({ number >= Double($0) }) == true else { return nil }
        return UpcomingEpisode(date: number == next.map(Double.init) ? nextAirDate : nil)
    }
}

struct UpcomingEpisode: Equatable {
    let date: Date?

    var label: String {
        guard let date else { return "Ещё не вышла · дата не объявлена" }
        return "Выход " + date.formatted(.dateTime.day().month(.wide).hour().minute().locale(Locale(identifier: "ru_RU")))
    }
}

enum ShikimoriClient {
    private static var relatedCache: [Int: (Date, [ShikimoriRelated])] = [:]
    private static var loadingRelations: [Int: Task<[ShikimoriRelated], Error>] = [:]

    static func relations(for id: Int) async throws -> [ShikimoriRelated] {
        if let (date, rows) = relatedCache[id], Date().timeIntervalSince(date) < 3600 { return rows }
        if let task = loadingRelations[id] { return try await task.value }
        let task = Task {
            let data = try await request("/api/animes/\(id)/related")
            return try JSONDecoder().decode([ShikimoriRelated].self, from: data)
        }
        loadingRelations[id] = task
        defer { loadingRelations[id] = nil }
        let rows = try await task.value
        if relatedCache.count >= 100 { relatedCache.removeAll() }
        relatedCache[id] = (Date(), rows)
        return rows
    }

    static func seasons(for id: Int) async throws -> [ShikimoriRelated.Anime] {
        try await relations(for: id)
            .filter { ["prequel", "sequel"].contains($0.relation.lowercased()) }
            .compactMap(\.anime)
    }

    static func schedule(for title: CatalogTitleMetadata, knownID: Int? = nil) async throws -> ReleaseSchedule? {
        let id: Int
        if let knownID = knownID ?? title.shikimoriID {
            id = knownID
        } else {
            guard title.year != nil else { return nil }
            let search = try await request("/api/animes", query: [.init(name: "search", value: title.title),
                                                                 .init(name: "limit", value: "12")])
            let candidates = try JSONDecoder().decode([ReleaseSchedule].self, from: search)
            guard let match = uniqueMatch(candidates, where: { $0.matches(title) }) else { return nil }
            id = match.id
        }
        return try await schedule(id: id)
    }

    static func schedule(id: Int) async throws -> ReleaseSchedule {
        let data = try await request("/api/animes/\(id)")
        let schedule = try JSONDecoder().decode(ReleaseSchedule.self, from: data)
        guard schedule.id == id else { throw URLError(.badServerResponse) }
        return schedule
    }

    private static func request(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        var components = URLComponents(string: "https://shikimori.io" + path)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Smotri macOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}


/// Prefer AniLiberty cards for releases already represented by their external ID.
func unrepresentedRelatedSeasons(_ items: [ShikimoriRelated.Anime], releases: [Release], currentID: Int?) -> [ShikimoriRelated.Anime] {
    var seen = Set(releases.compactMap { $0.shikimori?.id })
    if let currentID { seen.insert(currentID) }
    return items.filter { item in
        guard seen.insert(item.id).inserted else { return false }
        // Some franchise results lack an external ID. Only suppress a unique
        // exact name match in that case, never merge conflicting known IDs.
        let names = Set([item.name, item.title].map(matchKey).filter { $0.count >= 5 })
        let matches = releases.filter { release in
            release.shikimori?.id == nil &&
            [release.name.main, release.name.english].compactMap { $0 }.map(matchKey).contains { names.contains($0) }
        }
        return matches.count != 1
    }
}
