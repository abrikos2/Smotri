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
        case .aniLiberty: false
        }
    }
}

@MainActor @Observable
final class AnnouncementIndex {
    static let shared = AnnouncementIndex()
    private(set) var entries: [SearchSuggestion] = []
    private var dates: [String: String] = [:]

    func record(_ item: SearchSuggestion, date: String? = nil) {
        if let date { dates[item.id] = date }
        if !entries.contains(where: { $0.id == item.id }) { entries.append(item) }
    }

    func released(_ item: SearchSuggestion) {
        guard contains(item) else { return }
        entries.removeAll { $0.id == item.id }
        dates[item.id] = nil
    }

    func contains(_ item: SearchSuggestion) -> Bool { entries.contains { $0.id == item.id } }

    func date(for item: SearchSuggestion) -> String? { dates[item.id] }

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
        record(.animeGo(title), date: Self.calendarDate(date) ?? visible)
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
