import Foundation

private func yummyHTTPSURL(_ value: String?) -> URL? {
    guard let value else { return nil }
    let address = value.hasPrefix("//") ? "https:" + value : value
    guard let url = URL(string: address), url.scheme?.lowercased() == "https",
          let host = url.host, !host.isEmpty else { return nil }
    return url
}

struct YummyTitle: Decodable, Identifiable {
    struct Poster: Decodable { let medium: String?; let fullsize: String? }
    struct RemoteIDs: Decodable {
        let shikimoriID: Int?
        enum CodingKeys: String, CodingKey { case shikimoriID = "shikimori_id" }
    }
    let id: Int
    let alias: String
    let title: String
    let year: Int?
    let description: String?
    let poster: Poster?
    let remoteIDs: RemoteIDs?

    enum CodingKeys: String, CodingKey {
        case id = "anime_id", alias = "anime_url", title, year, description, poster
        case remoteIDs = "remote_ids"
    }
    var posterURL: URL? { yummyHTTPSURL(poster?.medium ?? poster?.fullsize) }
    var pageURL: URL? {
        guard !alias.isEmpty, alias.count <= 250,
              alias.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://old.yummyani.me/catalog/item/" + alias)
    }
}

struct YummyListItem: Decodable {
    struct User: Decodable {
        struct Lists: Decodable {
            struct List: Decodable { let id: Int }
            let list: List?
        }
        let list: Lists?
    }
    let id: Int
    let title: String
    let poster: YummyTitle.Poster?
    let remoteIDs: YummyTitle.RemoteIDs?
    let user: User?

    enum CodingKeys: String, CodingKey {
        case id = "anime_id", title, poster, user
        case remoteIDs = "remote_ids"
    }

    var category: BookmarkCategory? {
        switch user?.list?.list?.id {
        case 0: .watching
        case 1: .planned
        case 2: .watched
        case 3: .dropped
        case 5: .paused
        default: nil
        }
    }
}

struct YummyVideo: Decodable, Identifiable {
    struct Information: Decodable {
        let dubbing: String?
        let player: String?
    }
    let id: Int
    let number: String?
    let iframeURL: String?
    let data: Information?

    enum CodingKeys: String, CodingKey {
        case id = "video_id", number, iframeURL = "iframe_url", data
    }

    var episode: Int? { number.flatMap(Int.init) }
    var name: String {
        [data?.dubbing, data?.player].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var url: URL? { yummyHTTPSURL(iframeURL) }

    var webPlayerLabel: String? {
        guard url != nil, playbackOption == nil else { return nil }
        return name.isEmpty ? "Веб-плеер YummyAnime" : name
    }

    var playbackOption: PlaybackOption? {
        guard let url, url.host?.lowercased() == "ru.yummyani.me", url.path == "/iframeCVH.html" else { return nil }
        return PlaybackOption(id: "yummy:\(id)", source: "YummyAnime",
                              label: name.isEmpty ? "Озвучка" : name, location: .embedded(url))
    }
}

func yummyCatalogEpisodes(_ videos: [YummyVideo]) -> [CatalogEpisode] {
    let numbered = videos.compactMap { video in video.episode.map { ($0, video) } }
    let grouped = Dictionary(grouping: numbered, by: \.0)
    return grouped.keys.sorted().map { number in
        let entries = grouped[number, default: []].map(\.1)
        return CatalogEpisode(id: "yummy:episode:\(number)", number: Double(number),
                       options: orderedPlaybackOptions(entries.compactMap(\.playbackOption)),
                       webPlayerLabels: Array(Set(entries.compactMap(\.webPlayerLabel))).sorted())
    }.filter { !$0.options.isEmpty || !$0.webPlayerLabels.isEmpty }
}
