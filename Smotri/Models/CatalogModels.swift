import Foundation

enum PlaybackLocation: Equatable {
    case direct(URL)
    case embedded(URL)
    case deferred(PlaybackReference)
}

/// A provider-owned reference, resolved only when the viewer selects it.
struct PlaybackReference: Equatable {
    enum Resolver: Equatable {
        case animeGo
    }

    let resolver: Resolver
    let url: URL
}

struct PlaybackOption: Identifiable, Equatable {
    let id: String
    let source: String
    let label: String
    let location: PlaybackLocation
}

/// Compare studio names conservatively; player names and quality are not studios.
func dubbingDisplayName(_ label: String) -> String {
    label.components(separatedBy: " · ").first ?? label
}

func dubbingIdentity(_ label: String) -> String? {
    let name = dubbingDisplayName(label)
    var key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if key.hasPrefix("озвучка ") { key.removeFirst("озвучка ".count) }
    key = String(key.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    guard !key.isEmpty, key != "озвучка" else { return nil }
    if ["anilibria", "aniliberty", "анилибрия", "анилиберти"].contains(key) { return "aniliberty" }
    return key
}

func uniqueDubbingOptions(_ options: [PlaybackOption], excluding labels: [String] = []) -> [PlaybackOption] {
    var known = Set(labels.compactMap(dubbingIdentity))
    return options.filter { option in
        guard let key = dubbingIdentity(option.label) else { return true }
        return known.insert(key).inserted
    }
}

struct PlaybackSegment: Equatable {
    let start: Double?
    let stop: Double?
}

struct CatalogEpisode: Identifiable, Equatable {
    let id: String
    let number: Double
    let name: String?
    let options: [PlaybackOption]
    var opening: PlaybackSegment? = nil
    var ending: PlaybackSegment? = nil
}

/// Merge only episodes from titles already established to be the same release.
func mergeCatalogEpisodes(primary: [CatalogEpisode], additional: [CatalogEpisode]) -> [CatalogEpisode] {
    var result = primary
    for episode in additional {
        if let index = result.firstIndex(where: { $0.number == episode.number }) {
            let current = result[index]
            let knownIDs = Set(current.options.map(\.id))
            result[index] = CatalogEpisode(id: current.id, number: current.number, name: current.name,
                                           options: current.options + episode.options.filter { !knownIDs.contains($0.id) },
                                           opening: current.opening, ending: current.ending)
        } else {
            result.append(episode)
        }
    }
    return result.sorted { $0.number < $1.number }
}

struct TitlePresentation {
    let title: String
    let subtitle: String?
    let year: Int?
    let posterURL: URL?
    let description: String?

    init(_ release: Release) {
        title = release.name.main
        subtitle = release.name.english
        year = release.year
        posterURL = release.posterURL
        description = release.description
    }

    init(_ title: AnimeGoTitle) {
        self.title = title.title
        subtitle = title.english
        year = title.year
        posterURL = title.posterURL
        description = nil
    }

    init(_ title: YummyTitle) {
        self.title = title.title
        subtitle = nil
        year = title.year
        posterURL = title.posterURL
        description = title.description
    }
}

struct Release: Decodable, Identifiable {
    struct Name: Decodable {
        let main: String
        let english: String?
    }
    struct Poster: Decodable {
        let src: String?
    }

    struct ExternalID: Decodable { let id: Int? }

    let id: Int
    let shikimori: ExternalID?
    let name: Name
    let year: Int?
    let poster: Poster?
    let description: String?
    let episodes: [Episode]?

    var posterURL: URL? {
        guard let path = poster?.src else { return nil }
        return URL(string: path, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL
    }
}

struct Franchise: Decodable {
    struct Entry: Decodable {
        let release: Release
    }
    let franchiseReleases: [Entry]?

    enum CodingKeys: String, CodingKey {
        case franchiseReleases = "franchise_releases"
    }
}

struct Episode: Decodable, Identifiable {
    struct Segment: Decodable {
        let start: Double?
        let stop: Double?

        var playbackSegment: PlaybackSegment { PlaybackSegment(start: start, stop: stop) }
    }
    let id: String
    let name: String?
    let ordinal: Double
    let hls480: String?
    let hls720: String?
    let hls1080: String?
    var opening: Segment? = nil
    var ending: Segment? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, ordinal, opening, ending
        case hls480 = "hls_480"
        case hls720 = "hls_720"
        case hls1080 = "hls_1080"
    }

    var streams: [(String, URL)] {
        [("1080p", hls1080), ("720p", hls720), ("480p", hls480)]
            .compactMap { quality, address in
                guard let address, let url = URL(string: address) else { return nil }
                return (quality, url)
            }
    }

    var catalogEpisode: CatalogEpisode {
        CatalogEpisode(id: "aniliberty:\(id)", number: ordinal, name: name,
                       options: streams.map { quality, url in
            PlaybackOption(id: "aniliberty:\(id):\(quality)", source: "AniLiberty",
                           label: quality, location: .direct(url))
        }, opening: opening?.playbackSegment, ending: ending?.playbackSegment)
    }
}

struct AnimeGoTitle: Identifiable {
    let path: String
    let title: String
    let english: String?
    let year: Int?
    let posterURL: URL?
    var id: String { path }
    var pageURL: URL? { URL(string: path, relativeTo: URL(string: "https://animego.org"))?.absoluteURL }
}

struct FavoritesPage: Decodable {
    struct Meta: Decodable {
        struct Pagination: Decodable {
            let currentPage: Int
            let totalPages: Int
            enum CodingKeys: String, CodingKey {
                case currentPage = "current_page"
                case totalPages = "total_pages"
            }
        }
        let pagination: Pagination
    }
    let data: [Release]
    let meta: Meta
}
