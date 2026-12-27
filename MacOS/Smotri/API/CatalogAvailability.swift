import Foundation
import Observation

extension CatalogPlaybackSource {
    var suggestion: SearchSuggestion {
        switch self {
        case .aniLiberty(let release): .liberty(release)
        case .animeGo(let title): .animeGo(title)
        case .yummy(let title): .yummy(title)
        }
    }

    var announced: Bool {
        switch self {
        case .animeGo(let title): title.announced
        case .yummy(let title): title.animeStatus?.alias == "announcement"
        case .aniLiberty(let release): release.isAnnouncement
        }
    }
}

@MainActor @Observable
final class AnnouncementIndex {
    static let shared = AnnouncementIndex()
    private(set) var entries: [SearchSuggestion] = []
    private var dates: [String: String] = [:]
    private var broadcasts: [String: String] = [:]

    func record(_ item: SearchSuggestion, date: String? = nil) {
        if let date { dates[item.id] = date }
        if !entries.contains(where: { $0.id == item.id }) { entries.append(item) }
    }

    func released(_ item: SearchSuggestion) {
        guard contains(item) else { return }
        entries.removeAll { $0.id == item.id }
        dates[item.id] = nil
        broadcasts[item.id] = nil
    }

    func contains(_ item: SearchSuggestion) -> Bool { entries.contains { $0.id == item.id } }

    func date(for item: SearchSuggestion) -> String? { broadcasts[item.id] ?? dates[item.id] }
    func broadcast(for item: SearchSuggestion) -> String? { broadcasts[item.id] }

    func transferPremiere(from go: AnimeGoTitle, to item: SearchSuggestion) {
        let other = SearchSuggestion.animeGo(go)
        guard item.metadata.confirmsIdentity(with: other.metadata),
              let date = date(for: other) else { return }
        record(item, date: date)
        broadcasts[item.id] = broadcasts[other.id]
    }

    static func calendarDate(_ raw: String?) -> String? {
        guard let raw, raw.count == 10 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let value = formatter.date(from: raw), formatter.string(from: value) == raw else { return nil }
        formatter.dateFormat = "d MMMM yyyy"
        return formatter.string(from: value)
    }

    func inspect(_ html: String, for title: AnimeGoTitle) {
        guard html.range(of: #">\s*Анонс\s*</div>"#, options: .regularExpression) != nil else { return }
        let date = html.firstMatch(of: /"datePublished"\s*:\s*"([0-9]{4}-[0-9]{2}-[0-9]{2})"/).map { String($0.1) }
        let visible = html.firstMatch(of: />Выпуск<\/div>\s*<div[^>]*>\s*<span>\s*([0-9]{1,2}\s+[а-яё]+\s+[0-9]{4})\s*<\/span>/)
            .map { String($0.1) }
        let item = SearchSuggestion.animeGo(title)
        record(item, date: Self.calendarDate(date) ?? visible)
        // The schedule is the first Japanese TV broadcast, which may be on
        // a different day from the release date in the page metadata.
        broadcasts[item.id] = Self.firstBroadcast(in: html)
    }

    static func firstBroadcast(in html: String) -> String? {
        guard let section = html.range(of: "schedule-episodes-table__tbody") else { return nil }
        let table = html[section.upperBound...]
        guard let first = table.range(of: #"data-number="1""#) else { return nil }
        let tail = table[first.upperBound...].prefix(16000)
        let end = [tail.range(of: "data-number="), tail.range(of: #"data-label="2.""#),
                   tail.range(of: "</section>")].compactMap { $0?.lowerBound }.min() ?? tail.endIndex
        guard let raw = tail[..<end].firstMatch(of: /<span[^>]*>\s*([0-9]{1,2}\s+[а-яё]+\s+[0-9]{4})\s*<\/span>/) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "ru_RU")
        format.dateFormat = "d MMMM yyyy"
        guard let day = format.date(from: String(raw.1)) else { return nil }
        return format.string(from: day)
    }
}

extension AnimeGoSearch {
    static func catalog(page: Int, genre: String? = nil, announcements: Bool = false) async throws -> [AnimeGoTitle] {
        let path: String
        if announcements { path = "/anime/status/anons" }
        else if let genre, genre.wholeMatch(of: /[a-z0-9-]+/) != nil { path = "/anime/genre/" + genre }
        else { path = "/anime" }
        guard page > 0 else { throw URLError(.badURL) }
        let suffix = page > 1 ? "/" + String(page) : ""
        var components = URLComponents(string: "https://animego.me" + path + suffix)!
        components.queryItems = [.init(name: "view", value: "list"),
                                 .init(name: "sort", value: announcements ? "startDate" : "rating"),
                                 .init(name: "direction", value: "desc")]
        let (data, response) = try await CatalogNetwork.data(for: URLRequest(url: components.url!, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
        let titles = parseResults(html.replacingOccurrences(of: "ani-list__item", with: "ani-grid__item"))
        if titles.isEmpty && page == 1 { throw URLError(.cannotParseResponse) }
        return titles.map { value in
            var title = value
            title.announced = title.announced || announcements
            return title
        }
    }

    static func genres(in html: String) -> [String] {
        var seen = Set<String>()
        return html.matches(of: /href="\/anime\/genre\/[a-z0-9-]+"[^>]*>\s*([^<>]+?)\s*<\/a>/).compactMap {
            let name = String($0.1)
            return seen.insert(name).inserted ? name : nil
        }
    }
}

extension YummyAnime {
    struct Genre: Decodable { let title: String; let value: Int }
    func catalogGenres() async throws -> [Genre] {
        struct Directory: Decodable { let genres: [Genre] }
        let directory: Directory = try await catalogRequest(path: "/anime/genres")
        return directory.genres
    }

    func catalog(page: Int, genreIDs: [Int] = [], announcements: Bool = false) async throws -> [YummyTitle] {
        try await catalogPage(page: page, genreIDs: genreIDs, announcements: announcements).rows
    }

    func catalogPage(page: Int, genreIDs: [Int] = [], announcements: Bool = false) async throws -> (rows: [YummyTitle], more: Bool) {
        var items: [URLQueryItem] = [.init(name: "limit", value: "30"), .init(name: "offset", value: String((page - 1) * 30)),
                                     .init(name: "sort", value: announcements ? "year" : "rating")]
        items.append(.init(name: "status", value: announcements ? "announcement" : "released,ongoing"))
        items.append(.init(name: "sort_forward", value: "false"))
        if !genreIDs.isEmpty { items.append(.init(name: "genres", value: genreIDs.map(String.init).joined(separator: ","))) }
        let rows: [YummyTitle] = try await catalogRequest(path: "/anime", items: items)
        return (rows.filter { ($0.animeStatus?.alias == "announcement") == announcements }, rows.count == 30)
    }
}

extension Array where Element == CatalogEpisode {
    var isNominalPremiere: Bool {
        count == 1 && first?.number == 1 && first?.placeholder == true && first?.playbackSites.isEmpty == true
    }
}

extension FeedTitle {
    var isAnnouncement: Bool {
        guard let source else { return false }
        return source.playbackSource.announced || AnnouncementIndex.shared.contains(source)
    }
}
