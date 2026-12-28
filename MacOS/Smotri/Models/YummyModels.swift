import Foundation

private func yummyHTTPSURL(_ value: String?) -> URL? {
    guard let value else { return nil }
    let address = value.hasPrefix("//") ? "https:" + value : value
    guard let url = URL(string: address), url.scheme?.lowercased() == "https",
          let host = url.host, !host.isEmpty else { return nil }
    return url
}

struct YummyTitle: Decodable, Identifiable {
    struct Format: Decodable { let alias: String? }
    var type: Format? = nil
    struct Genre: Decodable { let title: String }
    struct Status: Decodable { let alias: String? }
    struct Airing: Decodable { let aired: Int?; let next_date: Double? }
    var genres: [Genre]? = nil
    var animeStatus: Status? = nil
    var airing: Airing? = nil
    struct Poster: Decodable { let medium: String?; let fullsize: String? }
    struct RemoteIDs: Decodable {
        let shikimoriID: Int?
        enum CodingKeys: String, CodingKey { case shikimoriID = "shikimori_id" }
    }
    let id: Int
    let alias: String
    let title: String
    let originalTitle: String?
    let otherTitles: [String]?
    let japanese: String?
    let year: Int?
    let description: String?
    let poster: Poster?
    let remoteIDs: RemoteIDs?

    enum CodingKeys: String, CodingKey {
        case type, id = "anime_id", alias = "anime_url", title, year, description, poster
        case remoteIDs = "remote_ids"
        case genres, animeStatus = "anime_status", airing = "episodes"
        case originalTitle = "original_title", otherTitles = "other_titles", japanese
    }
    var posterURL: URL? { yummyHTTPSURL(poster?.medium ?? poster?.fullsize) }
    var pageURL: URL? {
        guard !alias.isEmpty, alias.count <= 250,
              alias.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://old.yummyani.me/catalog/item/" + alias)
    }
}

/// Detail responses may omit anime_url or return a full URL rather than a slug.
/// Keep identity tied to the selected numeric catalogue ID, and use only
/// metadata fields from the detail response, not a guessed title or URL.
struct YummyTitleDetail: Decodable {
    var genres: [YummyTitle.Genre]? = nil
    var animeStatus: YummyTitle.Status? = nil
    var airing: YummyTitle.Airing? = nil
    let alias: String?
    let description: String?
    let poster: YummyTitle.Poster?
    let id: Int
    let title: String?
    let originalTitle: String?
    let otherTitles: [String]?
    let japanese: String?
    let year: Int?
    let remoteIDs: YummyTitle.RemoteIDs?

    enum CodingKeys: String, CodingKey {
        case id = "anime_id", alias = "anime_url", description, poster, title, year, japanese
        case genres, animeStatus = "anime_status", airing = "episodes"
        case originalTitle = "original_title", otherTitles = "other_titles", remoteIDs = "remote_ids"
    }
}

struct YummyDetailResponse: Decodable {
    let response: YummyTitleDetail
}

extension YummyTitle {
    func enriched(with detail: YummyTitleDetail) throws -> YummyTitle {
        guard id == detail.id,
              year == nil || detail.year == nil || year == detail.year,
              remoteIDs?.shikimoriID == nil || detail.remoteIDs?.shikimoriID == nil ||
                remoteIDs?.shikimoriID == detail.remoteIDs?.shikimoriID else {
            throw NSError(domain: "YummyAnime.DetailIdentityMismatch", code: 1)
        }
        let additional = [detail.title, detail.originalTitle, originalTitle].compactMap { $0 }
            + (detail.otherTitles ?? []) + (otherTitles ?? [])
        var seen = Set<String>()
        let aliases = additional.filter { !$0.isEmpty && seen.insert(matchKey($0)).inserted }
        return YummyTitle(type: type, genres: detail.genres ?? genres, animeStatus: detail.animeStatus ?? animeStatus, airing: detail.airing ?? airing,
                          id: id, alias: alias.isEmpty ? (detail.alias ?? alias) : alias, title: title,
                          originalTitle: detail.originalTitle ?? originalTitle,
                          otherTitles: aliases, japanese: detail.japanese ?? japanese,
                          year: detail.year ?? year, description: description ?? detail.description, poster: poster ?? detail.poster,
                          remoteIDs: detail.remoteIDs?.shikimoriID != nil ? detail.remoteIDs : remoteIDs)
    }
}

struct YummyListItem: Decodable {
    struct User: Decodable {
        struct Lists: Decodable {
            struct List: Decodable { let id: Int }
            let list: List?
            let is_fav: Bool?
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
        user?.list?.is_fav == true ? .favorites : watchStatus
    }

    var watchStatus: BookmarkCategory? {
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
        let iframeURL: String?
        let hlsURL: String?
        let videoURL: String?
        let url: String?
        let playerURL: String?

        enum CodingKeys: String, CodingKey {
            case dubbing, translation, player, source, service, url
            case iframeURL = "iframe_url", hlsURL = "hls_url", videoURL = "video_url", playerURL = "player_url"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            dubbing = (try? fields.decode(String.self, forKey: .dubbing))
                ?? (try? fields.decode(String.self, forKey: .translation))
            player = (try? fields.decode(String.self, forKey: .player))
                ?? (try? fields.decode(String.self, forKey: .source))
                ?? (try? fields.decode(String.self, forKey: .service))
            iframeURL = try? fields.decode(String.self, forKey: .iframeURL)
            hlsURL = try? fields.decode(String.self, forKey: .hlsURL)
            videoURL = try? fields.decode(String.self, forKey: .videoURL)
            url = try? fields.decode(String.self, forKey: .url)
            playerURL = try? fields.decode(String.self, forKey: .playerURL)
        }
    }

    let id: Int
    let number: String?
    let iframeURL: String?
    let data: Information?
    let skips: PlaybackSkipMarkers?

    enum CodingKeys: String, CodingKey {
        case videoID = "video_id", id, number, episode, index, iframeURL = "iframe_url", data, skips
        case url, playerURL = "player_url", hlsURL = "hls_url", videoURL = "video_url"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String? {
            if let value = try? fields.decode(String.self, forKey: key), !value.isEmpty { return value }
            if let value = try? fields.decode(Int.self, forKey: key) { return String(value) }
            return nil
        }
        guard let rawID = string(.videoID) ?? string(.id), let identifier = Int(rawID) else {
            throw DecodingError.keyNotFound(CodingKeys.videoID, .init(codingPath: decoder.codingPath,
                                                                     debugDescription: "Missing video identifier"))
        }
        id = identifier
        number = string(.number) ?? string(.episode) ?? string(.index)
        let info: Information?
        if let object = try? fields.decode(Information.self, forKey: .data) {
            info = object
        } else if let raw = try? fields.decode(String.self, forKey: .data) {
            info = try? JSONDecoder().decode(Information.self, from: Data(raw.utf8))
        } else {
            info = nil
        }
        data = info
        skips = try? fields.decode(PlaybackSkipMarkers.self, forKey: .skips)
        // The provider exposes alternate URL keys for some players. Accept a
        // valid HTTPS reference for metadata; unsupported embeds remain web-only.
        let candidates = [string(.hlsURL), info?.hlsURL, string(.videoURL), info?.videoURL,
                          string(.iframeURL), info?.iframeURL, string(.url), info?.url,
                          string(.playerURL), info?.playerURL].compactMap { $0 }
        // A genuine media URL supplied by the catalogue takes priority over an
        // iframe in the same record; do not infer a media URL from an iframe.
        iframeURL = candidates.first { raw in
            guard let url = yummyHTTPSURL(raw) else { return false }
            return Self.isMedia(url)
        } ?? candidates.first { raw in
            guard let url = yummyHTTPSURL(raw) else { return false }
            return url.host == "ru.yummyani.me" && url.path == "/iframeCVH.html"
        } ?? candidates.first { yummyHTTPSURL($0) != nil }
    }

    var episode: Int? { number.flatMap(Int.init) }
    var name: String {
        [data?.dubbing, data?.player].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var url: URL? { yummyHTTPSURL(iframeURL) }

    static func isMedia(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              ["m3u8", "mp4"].contains(url.pathExtension.lowercased()) else { return false }
        return ["yani.tv", "yummyani.me", "vkuser.net", "okcdn.ru", "sibnet.ru", "aniboom.tv", "aniboom.one"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }

    var playbackOption: PlaybackOption? {
        if let url, Self.isMedia(url) {
            return PlaybackOption(id: "yummy:\(id)", source: "YummyAnime", label: name,
                location: .direct(url), upstreamPlayer: data?.player, provider: .yummy, studio: data?.dubbing)
        }
        guard let url, url.host?.lowercased() == "ru.yummyani.me", url.path == "/iframeCVH.html" else { return nil }
        return PlaybackOption(id: "yummy:\(id)", source: "YummyAnime",
                              label: name.isEmpty ? "Озвучка" : name, location: .embedded(url),
                              upstreamPlayer: data?.player ?? "CVH", provider: .yummy,
                              studio: data?.dubbing ?? "Неизвестная озвучка")
    }

    func unifiedOption(pageURL: URL?, episode: Int) -> PlaybackOption? {
        if var playbackOption {
            playbackOption.skipMarkers = skips
            return playbackOption
        }
        guard let url else { return nil }
        let studio = data?.dubbing ?? "Неизвестная озвучка"
        let player = data?.player ?? "Веб-плеер"
        if let pageURL, isYummyProviderPage(pageURL) {
            let resolver: PlaybackReference.Resolver?
            switch normalizedPlayerName(player) {
            case "AniBoom" where ["aniboom.one", "aniboom.tv"].contains(url.host?.lowercased() ?? "")
                && url.user == nil && url.password == nil && (url.port == nil || url.port == 443):
                resolver = .animeGo
            case "Kodik" where KodikPlaybackAPI.supports(url, episode: episode):
                resolver = .kodik
            default:
                resolver = nil
            }
            if let resolver {
                var option = PlaybackOption(id: "yummy:\(id)", source: "YummyAnime", label: name,
                    location: .deferred(PlaybackReference(resolver: resolver, url: url, catalogPage: pageURL)),
                    upstreamPlayer: player, provider: .yummy, studio: studio)
                option.skipMarkers = skips
                return option
            }
        }
        return PlaybackOption(id: "yummy:\(id)", source: "YummyAnime",
                              label: name.isEmpty ? "Веб-плеер YummyAnime" : name,
                              location: .website(.init(provider: .yummy, pageURL: pageURL,
                                                       episode: Double(episode), studio: studio, player: player, embedURL: url)),
                              upstreamPlayer: player, provider: .yummy, studio: studio)
    }
}

func yummyCatalogEpisodes(_ videos: [YummyVideo], pageURL: URL? = nil, animeID: Int? = nil) -> [CatalogEpisode] {
    let numbered = videos.compactMap { video in video.episode.map { ($0, video) } }
    let grouped = Dictionary(grouping: numbered, by: \.0)
    return grouped.keys.sorted().map { number in
        let entries = grouped[number, default: []].map(\.1)
        return CatalogEpisode(id: "yummy:episode:\(number)", number: Double(number),
                       options: orderedPlaybackOptions(entries.compactMap { video in
                           guard var option = video.unifiedOption(pageURL: pageURL, episode: number) else { return nil }
                           option.yummyAnimeID = animeID
                           option.yummyEpisode = number
                           return option
                       }))
    }.filter { !$0.options.isEmpty }
}
