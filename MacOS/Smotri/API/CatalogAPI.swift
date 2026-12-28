import Foundation
import Network
import Observation

/// Source-specific identifiers are kept here while the player consumes one episode model.
enum CatalogPlaybackSource {
    case aniLiberty(Release)
    case animeGo(AnimeGoTitle)
    case yummy(YummyTitle)

    var metadata: CatalogTitleMetadata {
        switch self {
        case .aniLiberty(let value): return CatalogTitleMetadata(value)
        case .animeGo(let value): return CatalogTitleMetadata(value)
        case .yummy(let value): return CatalogTitleMetadata(value)
        }
    }
}

enum CatalogPlaybackAPI {
    static func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        switch source {
        case .aniLiberty(let release):
            return try await nativeEpisodes(for: release)
        case .animeGo(let title):
            return try await animeGoEpisodes(for: title)
        case .yummy(let title):
            return yummyCatalogEpisodes(try await YummyAnime.shared.videos(animeID: title.id), pageURL: title.pageURL, animeID: title.id)
        }
    }

    /// Episode pagination and the initial episode player are independent public
    /// catalogue requests. If pagination fails transiently, only advertise the
    /// first episode if its own response actually contains advertised voices.
    static func animeGoEpisodes(for title: AnimeGoTitle,
                                fetchEpisodes: (() async throws -> [Int])? = nil,
                                fetchFirstVoices: (() async throws -> [AnimeGoVoice])? = nil) async throws -> [CatalogEpisode] {
        let id = try animeGoID(title)
        let load = fetchEpisodes ?? { try await AnimeGoAPI.episodes(animeID: id, catalogPage: title.pageURL) }
        let first = fetchFirstVoices ?? { try await AnimeGoAPI.voices(animeID: id, episode: 1, catalogPage: title.pageURL) }
        var originalError: Error?
        do {
            let numbers = try await load()
            try Task.checkCancellation()
            if numbers == [1] {
                let voices = try await first()
                let options = unifiedOptions(for: voices, animeID: id, episode: 1, pageURL: title.pageURL)
                return [CatalogEpisode(id: "animego:\(id):episode:1", number: 1, options: options, placeholder: options.isEmpty)]
            }
            if !numbers.isEmpty {
                return numbers.map { number in
                    CatalogEpisode(id: "animego:\(id):episode:\(number)", number: Double(number), options: [],
                                   listedProviders: [.animeGo])
                }
            }
        } catch {
            try Task.checkCancellation()
            if CatalogNetwork.isExplicitDenial(error) { throw error }
            let failure = error as NSError
            if !((failure.domain == "AnimeGo.HTTP" || failure.domain == "AnimeGo.CatalogPageHTTP") &&
                [500, 502, 503, 504].contains(failure.code)) &&
                !(failure.domain == NSURLErrorDomain &&
                  [URLError.timedOut.rawValue, URLError.networkConnectionLost.rawValue, URLError.cannotParseResponse.rawValue].contains(failure.code)) {
                throw error
            }
            originalError = error
        }
        do {
            let voices = try await first()
            try Task.checkCancellation()
            if !voices.isEmpty {
                return [CatalogEpisode(id: "animego:\(id):episode:1", number: 1,
                                       options: unifiedOptions(for: voices, animeID: id, episode: 1, pageURL: title.pageURL))]
            }
        } catch {
            try Task.checkCancellation()
            if CatalogNetwork.isExplicitDenial(error) { throw error }
            throw originalError ?? error
        }
        if let originalError { throw originalError }
        return []
    }

    /// Always refresh from the documented detail endpoint, including retries.
    /// Never reuse a cached stream after a detail request has been denied.
    static func nativeEpisodes(for release: Release,
                               fetchDetail: ((Int) async throws -> Release)? = nil) async throws -> [CatalogEpisode] {
        if let error = release.availabilityError { throw error }
        let detail: Release
        if let fetchDetail {
            detail = try await fetchDetail(release.id)
        } else {
            detail = try await AniAPI.fetch("/anime/releases/\(release.id)", fresh: true)
        }
        guard detail.id == release.id else {
            throw NSError(domain: "AniLiberty.ReleaseIdentityMismatch", code: 1)
        }
        if let error = detail.availabilityError { throw error }
        return (detail.episodes ?? []).map(\.catalogEpisode)
    }

    /// AnimeGo loads translations per episode; other sources already contain their options.
    static func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        guard case .animeGo(let title) = source else { return episode.options }
        guard episode.number.isFinite, episode.number > 0,
              episode.number.rounded() == episode.number,
              episode.number < Double(Int.max) else { throw URLError(.badServerResponse) }
        let animeID = try animeGoID(title)
        if episode.id == "animego:\(animeID):episode:\(Int(episode.number))",
           !episode.options.isEmpty, episode.options.allSatisfy({ $0.providerID == .animeGo }) {
            return episode.options
        }
        let voices = try await AnimeGoAPI.voices(animeID: animeID, episode: Int(episode.number), catalogPage: title.pageURL)
        return unifiedOptions(for: voices, animeID: animeID, episode: Int(episode.number), pageURL: title.pageURL)
    }

    static func unifiedOptions(for voices: [AnimeGoVoice], animeID: String, episode: Int, pageURL: URL?) -> [PlaybackOption] {
        voices.map { voice in
            let location: PlaybackLocation
            if YummyVideo.isMedia(voice.embedURL) {
                location = .direct(voice.embedURL)
            } else if voice.supportsNative {
                location = .deferred(PlaybackReference(resolver: .animeGo, url: voice.embedURL, catalogPage: pageURL))
            } else if normalizedPlayerName(voice.playerName) == "Kodik", KodikPlaybackAPI.supports(voice.embedURL, episode: episode),
                      let pageURL, isAnimeGoProviderPage(pageURL) {
                location = .deferred(PlaybackReference(resolver: .kodik, url: voice.embedURL, catalogPage: pageURL))
            } else {
                location = .website(.init(provider: .animeGo, pageURL: pageURL, episode: Double(episode),
                                          studio: voice.name, player: voice.playerName, embedURL: voice.embedURL))
            }
            var option = PlaybackOption(id: "animego:\(animeID):episode:\(episode):\(voice.id)",
                                  source: voice.source, label: voice.name, location: location,
                                  upstreamPlayer: voice.playerName, provider: .animeGo, studio: voice.name)
            option.remoteEpisode = voice.remoteEpisode
            option.remoteTranslation = voice.remoteTranslation
            return option
        }
    }

    static func nativeOptions(for voices: [AnimeGoVoice], animeID: String, episode: Int) -> [PlaybackOption] {
        unifiedOptions(for: voices, animeID: animeID, episode: episode, pageURL: nil).filter(\.isNative)
    }

    static func animeGoVoices(for episode: CatalogEpisode, title: AnimeGoTitle) async throws -> [AnimeGoVoice] {
        guard episode.number.isFinite, episode.number > 0,
              episode.number.rounded() == episode.number,
              episode.number < Double(Int.max) else { throw URLError(.badServerResponse) }
        return try await AnimeGoAPI.voices(animeID: animeGoID(title), episode: Int(episode.number), catalogPage: title.pageURL)
    }

    static func animeGoOptions(for voices: [AnimeGoVoice], episode: CatalogEpisode, title: AnimeGoTitle) throws -> [PlaybackOption] {
        guard episode.number.isFinite, episode.number > 0,
              episode.number.rounded() == episode.number,
              episode.number < Double(Int.max) else { throw URLError(.badServerResponse) }
        return unifiedOptions(for: voices, animeID: try animeGoID(title), episode: Int(episode.number), pageURL: title.pageURL)
    }

    static func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation {
        switch option.location {
        case .direct, .website:
            return option.location
        case .embedded(let reference):
            return .direct(try await CVHPlaybackAPI.stream(for: reference))
        case .deferred(let reference):
            switch reference.resolver {
            case .animeGo:
                let voice = AnimeGoVoice(name: option.label, embedURL: reference.url, source: option.source)
                return .direct(try await AnimeGoAPI.stream(for: voice, catalogPage: reference.catalogPage))
            case .kodik:
                return .direct(try await KodikPlaybackAPI.stream(for: reference))
            }
        }
    }

    private static func animeGoID(_ title: AnimeGoTitle) throws -> String {
        guard let id = title.path.split(separator: "-").last.flatMap({ Int($0) }), id > 0 else {
            throw URLError(.badURL)
        }
        return String(id)
    }
}

/// CVH issues temporary media URLs. Resolve them on selection; never persist or log them.
enum CVHPlaybackAPI {
    struct Playlist: Decodable {
        struct Item: Decodable {
            let vkId: String?
            let voiceStudio: String?
            let voiceType: String?
            let episode: Int?

            enum CodingKeys: String, CodingKey { case vkId, voiceStudio, voiceType, episode }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                vkId = (try? fields.decode(String.self, forKey: .vkId))
                    ?? (try? fields.decode(Int.self, forKey: .vkId)).map(String.init)
                voiceStudio = try? fields.decode(String.self, forKey: .voiceStudio)
                voiceType = try? fields.decode(String.self, forKey: .voiceType)
                episode = (try? fields.decode(Int.self, forKey: .episode))
                    ?? (try? fields.decode(String.self, forKey: .episode)).flatMap(Int.init)
            }
        }
        let items: [Item]
        let vt: String?
        let tags: [Int]?
        let isSerial: Bool?

        // The provider's own YummyAnime Lampa integration treats tag 5 as
        // a region denial only when the playlist contains no video items.
        var isRegionDenied: Bool { items.isEmpty && tags?.contains(5) == true }
    }

    struct Video: Decodable {
        struct Sources: Decodable {
            let hlsUrl: String?
            let mpegLowestUrl: String?
            let mpegLowUrl: String?
            let mpegMediumUrl: String?
            let mpegHighUrl: String?
            let mpegFullHdUrl: String?
        }
        let status: String?
        let sources: Sources?
    }

    /// Use only media links explicitly returned by the provider.
    static func mediaURL(in video: Video) throws -> URL {
        try nativeMedia(in: video).url
    }

    static func nativeMedia(in video: Video) throws -> ResolvedNativeMedia {
        guard video.status == "STATUS_OK" else { throw NSError(domain: "CVH.Video.Unavailable", code: 3) }
        guard let sources = video.sources else { throw NSError(domain: "CVH.Video.MissingMedia", code: 4) }
        let candidates = [sources.hlsUrl, sources.mpegFullHdUrl, sources.mpegHighUrl,
                          sources.mpegMediumUrl, sources.mpegLowUrl, sources.mpegLowestUrl]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !candidates.isEmpty else { throw NSError(domain: "CVH.Video.MissingMedia", code: 4) }
        let streams = candidates.compactMap { raw -> URL? in
            guard let stream = URL(string: raw), stream.scheme?.lowercased() == "https",
                  stream.user == nil, stream.password == nil, stream.port == nil || stream.port == 443,
                  let host = stream.host?.lowercased(),
                  ["vkuser.net", "okcdn.ru"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
            return stream
        }
        guard let best = streams.first else { throw NSError(domain: "CVH.Video.UnsupportedStreamHost", code: 5) }
        return ResolvedNativeMedia(url: best, markers: nil,
                                   alternateVideoURLs: streams.filter { $0.absoluteString != sources.hlsUrl },
                                   inspectAdaptiveQualities: best.absoluteString == sources.hlsUrl)
    }

    static func stream(for embedURL: URL) async throws -> URL {
        try await media(for: embedURL).url
    }

    static func media(for embedURL: URL) async throws -> ResolvedNativeMedia {
        // Do not reuse sockets or cached responses from a previous network path.
        // Keep the system's network and proxy configuration untouched.
        let session = freshSession()
        defer { session.finishTasksAndInvalidate() }
        guard embedURL.scheme?.lowercased() == "https", embedURL.host?.lowercased() == "ru.yummyani.me",
              embedURL.path == "/iframeCVH.html",
              let query = URLComponents(url: embedURL, resolvingAgainstBaseURL: false)?.queryItems,
              let anime = query.first(where: { $0.name == "anime_id" })?.value,
              !anime.isEmpty, anime.allSatisfy(\.isNumber),
              let rawEpisode = query.first(where: { $0.name == "episode" })?.value,
              let episode = Int(rawEpisode), episode > 0 else {
            throw URLError(.unsupportedURL)
        }
        let studio = query.first(where: { $0.name == "dubbing_code" })?.value ?? ""
        let label = query.first(where: { $0.name == "dubbing" })?.value ?? ""
        guard !studio.isEmpty || !label.isEmpty else { throw URLError(.unsupportedURL) }
        let playlist = try await loadPlaylist(anime: anime, episode: episode, embedURL: embedURL, session: session)
        if playlist.isRegionDenied {
            throw NSError(domain: "CVH.RegionUnavailable", code: 5)
        }
        guard let token = playlist.vt, !token.isEmpty else { throw NSError(domain: "CVH.Playlist.MissingToken", code: 1) }
        guard let videoID = videoID(in: playlist, studio: studio, episode: episode, label: label) else {
            throw NSError(domain: "CVH.Playlist.NoUniqueEpisodeStudio", code: 2)
        }
        var videoURL = URLComponents(string: "https://plapi.cdnvideohub.com/api/v1/player/sv/video/\(videoID)")
        videoURL?.queryItems = [.init(name: "vt", value: token)]
        guard let endpoint = videoURL?.url else { throw URLError(.badURL) }
        let video: Video = try await request(endpoint, referer: embedURL, session: session)
        return try nativeMedia(in: video)
    }

    private static func loadPlaylist(anime: String, episode: Int, embedURL: URL, session: URLSession, discoveryOnly: Bool = false) async throws -> Playlist {
        var components = URLComponents(string: "https://plapi.cdnvideohub.com/api/v1/player/sv/playlist")
        components?.queryItems = [.init(name: "pub", value: "745"), .init(name: "aggr", value: "mali"),
                                  .init(name: "id", value: anime), .init(name: "inct", value: "true"),
                                  .init(name: "ep", value: String(episode))]
        guard let playlistURL = components?.url else { throw URLError(.badURL) }
        let playlist: Playlist = try await request(playlistURL, referer: embedURL, session: session, discoveryOnly: discoveryOnly)
        return playlist
    }

    // Promote only studios confirmed by the same title's CVH playlist.
    static func additionalVoices(_ options: [PlaybackOption], episode: Double, siblings: [CatalogEpisode]) async throws -> [PlaybackOption] {
        guard let number = Int(exactly: episode), number > 0 else { return [] }
        // Optional discovery must not delay opening an otherwise playable episode.
        let session = freshSession(discoveryOnly: true)
        defer { session.finishTasksAndInvalidate() }
        for option in options {
            guard case .embedded(let url) = option.location, url.scheme == "https",
                  url.host == "ru.yummyani.me", url.path == "/iframeCVH.html",
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let items = parts.queryItems,
                  items.first(where: { $0.name == "episode" })?.value == String(number),
                  let anime = items.first(where: { $0.name == "anime_id" })?.value,
                  !anime.isEmpty, anime.allSatisfy(\.isNumber) else { continue }
            let playlist = try await loadPlaylist(anime: anime, episode: number, embedURL: url, session: session, discoveryOnly: true)
            return voices(in: playlist, reference: url, episode: number, existing: options)
        }
        // A catalog may omit CVH on a single episode. Use only an unambiguous
        // provider title ID, and require the requested episode in the response.
        var ids = Set<String>()
        for sibling in siblings {
            for option in sibling.options {
                guard case .embedded(let url) = option.location, url.scheme == "https",
                      url.host == "ru.yummyani.me", url.path == "/iframeCVH.html",
                      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                      let raw = items.first(where: { $0.name == "episode" })?.value,
                      Double(raw) == sibling.number,
                      let id = items.first(where: { $0.name == "anime_id" })?.value,
                      !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { continue }
                ids.insert(id)
            }
        }
        guard ids.count == 1, let id = ids.first,
              let ref = URL(string: "https://ru.yummyani.me/iframeCVH.html?anime_id=\(id)&episode=\(number)") else { return [] }
        let playlist = try await loadPlaylist(anime: id, episode: number, embedURL: ref, session: session, discoveryOnly: true)
        if playlist.isRegionDenied { throw NSError(domain: "CVH.RegionUnavailable", code: 5) }
        return voices(in: playlist, reference: ref, episode: number, existing: options)
    }

    static func voices(in playlist: Playlist, reference: URL, episode: Int, existing: [PlaybackOption]) -> [PlaybackOption] {
        guard var parts = URLComponents(url: reference, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, !playlist.isRegionDenied else { return [] }
        let base = items.filter { !["dubbing", "dubbing_code"].contains($0.name) }
        var seen = Set<String>()
        for option in existing {
            guard case .embedded(let url) = option.location,
                  let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { continue }
            let code = query.first { $0.name == "dubbing_code" }?.value ?? ""
            let label = query.first { $0.name == "dubbing" }?.value ?? ""
            if let id = videoID(in: playlist, studio: code, episode: episode, label: label) { seen.insert(id) }
        }
        var extra: [PlaybackOption] = []
        for row in playlist.items {
            guard row.episode == episode || (playlist.isSerial == false && episode == 1 && row.episode == nil),
                  let studio = row.voiceStudio, !studio.isEmpty,
                  let id = videoID(in: playlist, studio: studio, episode: episode),
                  seen.insert(id).inserted else { continue }
            parts.queryItems = base + [URLQueryItem(name: "dubbing_code", value: studio)]
            guard let url = parts.url else { continue }
            extra.append(PlaybackOption(id: "cvh:\(episode):\(id)", source: "YummyAnime", label: studio,
                location: .embedded(url), upstreamPlayer: "CVH", provider: .yummy, studio: studio))
        }
        return extra
    }

    static func videoID(in playlist: Playlist, studio: String, episode: Int, label: String = "") -> String? {
        guard !playlist.isRegionDenied else { return nil }
        // Never treat an unspecified serial episode as the requested episode.
        let items = playlist.items.filter {
            $0.episode == episode || (playlist.isSerial == false && episode == 1 && $0.episode == nil)
        }
        func equal(_ a: String?, _ b: String) -> Bool {
            let lhs = a?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rhs = b.trimmingCharacters(in: .whitespacesAndNewlines)
            return !rhs.isEmpty && lhs.caseInsensitiveCompare(rhs) == .orderedSame
        }
        let cleanLabel = label.replacingOccurrences(of: #"^\s*Озвучка\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        let codeMatches = items.filter { equal($0.voiceStudio, studio) }
        let labelMatches = items.filter {
            equal([$0.voiceType, $0.voiceStudio].compactMap { $0 }.joined(separator: " "), cleanLabel)
                || equal($0.voiceStudio, cleanLabel)
        }
        let keys = Set([studio, cleanLabel].compactMap(dubbingIdentity).filter { !$0.isEmpty })
        let aliasMatches = items.filter { item in
            guard let key = item.voiceStudio.flatMap(dubbingIdentity) else { return false }
            return keys.contains(key)
        }
        let candidates = !codeMatches.isEmpty ? codeMatches : !labelMatches.isEmpty ? labelMatches : aliasMatches
        // Repeated rows for the identical media ID are harmless; distinct IDs
        // are ambiguous and must never be selected arbitrarily.
        let ids = Set(candidates.compactMap(\.vkId))
        guard !candidates.isEmpty, candidates.allSatisfy({ $0.vkId != nil }),
              ids.count == 1, let id = ids.first, !id.isEmpty,
              id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    static func freshSession(discoveryOnly: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = discoveryOnly ? 6 : 10
        config.timeoutIntervalForResource = discoveryOnly ? 8 : 18
        return URLSession(configuration: config)
    }

    /// Retry an interrupted read once; never retry a provider refusal,
    /// rate limit, or an application-level restriction.
    static func getResponse(_ request: URLRequest, retryTransient: Bool = true,
                            fetch: (URLRequest) async throws -> (Data, URLResponse)) async throws -> Data {
        for attempt in 0...(retryTransient ? 1 : 0) {
            try Task.checkCancellation()
            do {
                let (data, response) = try await fetch(request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                guard (200..<300).contains(http.statusCode) else {
                    throw NSError(domain: "CVH.HTTP", code: http.statusCode)
                }
                return data
            } catch {
                try Task.checkCancellation()
                let failure = error as NSError
                if retryTransient, attempt == 0, failure.domain == NSURLErrorDomain,
                   [URLError.timedOut.rawValue, URLError.networkConnectionLost.rawValue].contains(failure.code) {
                    continue
                }
                if failure.domain == NSURLErrorDomain, failure.code == URLError.timedOut.rawValue {
                    let stage = request.url?.path.hasSuffix("/playlist") == true ? "CVH.Playlist.Timeout" : "CVH.Video.Timeout"
                    throw NSError(domain: stage, code: failure.code)
                }
                throw error
            }
        }
        throw URLError(.timedOut)
    }

    private static func request<T: Decodable>(_ url: URL, referer: URL, session: URLSession, discoveryOnly: Bool = false) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: discoveryOnly ? 6 : 10)
        request.setValue("https://ru.yummyani.me", forHTTPHeaderField: "Origin")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await getResponse(request, retryTransient: !discoveryOnly) { request in
            try await session.data(for: request)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// Validate the actual server-provided form before sending credentials.
struct AnimeGoLoginForm {
    let csrf: String
    let remember: Bool

    static func parse(_ html: String) throws -> Self {
        func matches(_ pattern: String, _ input: String) -> [[String]] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            return regex.matches(in: input, range: NSRange(input.startIndex..., in: input)).map { match in
                (1..<match.numberOfRanges).map { index in
                    Range(match.range(at: index), in: input).map { String(input[$0]) } ?? ""
                }
            }
        }
        func attributes(_ input: String) -> [String: String] {
            var result: [String: String] = [:]
            for pair in matches(#"(?is)(?:^|\s)([a-z_:][a-z0-9_.:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"#, input) {
                result[pair[0].lowercased()] = pair.dropFirst().first(where: { !$0.isEmpty }) ?? ""
            }
            return result
        }
        let cleaned = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(?:script|style)\b[^>]*>.*?</(?:script|style)\s*>"#, with: "", options: .regularExpression)
        var forms: [Self] = []
        for form in matches(#"(?is)<form\b((?:"[^"]*"|'[^']*'|[^"'<>])*)>(.*?)</form\s*>"#, cleaned) {
            let attrs = attributes(form[0])
            guard attrs["method"]?.lowercased() == "post",
                  let action = attrs["action"] ?? Optional("/login"),
                  let url = URL(string: action, relativeTo: URL(string: "https://animego.me/login"))?.absoluteURL,
                  isAnimeGoWebsiteOrigin(url), url.path == "/login", url.query == nil, url.fragment == nil else { continue }
            let inputs = matches(#"(?is)<input\b((?:"[^"]*"|'[^']*'|[^"'<>])*)>"#, form[1]).map { attributes($0[0]) }
            guard inputs.contains(where: { $0["name"] == "_username" }),
                  inputs.contains(where: { $0["name"] == "_password" && $0["type"]?.lowercased() == "password" }),
                  let token = inputs.first(where: { $0["name"] == "_csrf_token" && $0["type"]?.lowercased() == "hidden" })?["value"],
                  !token.isEmpty, token.count <= 4096 else { continue }
            forms.append(Self(csrf: token, remember: inputs.contains(where: { $0["name"] == "_remember_me" })))
        }
        guard forms.count == 1, let form = forms.first else {
            throw NSError(domain: "AnimeGo.LoginFormUnavailable", code: 1)
        }
        return form
    }

    func request(username: String, password: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://animego.me/login")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("https://animego.me", forHTTPHeaderField: "Origin")
        request.setValue("https://animego.me/login", forHTTPHeaderField: "Referer")
        var fields = [("_csrf_token", csrf), ("_username", username), ("_password", password)]
        if remember { fields.append(("_remember_me", "on")) }
        let allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")).union(CharacterSet(charactersIn: "-._~"))
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        request.httpBody = Data(fields.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&").utf8)
        return request
    }
}

/// No redirect carrying a password or session may leave the canonical origin.
private final class AnimeGoSessionRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.host == "animego.me",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

struct AnimeGoSessionStore {
    private struct StoredCookie: Codable {
        let value: String
        let expires: Date

        var cookie: HTTPCookie? {
            guard expires > Date(), !value.isEmpty, value != "deleted" else { return nil }
            return HTTPCookie(properties: [.name: "REMEMBERME", .value: value, .domain: "animego.me",
                                          .path: "/", .expires: expires, .secure: "TRUE"])
        }
    }

    private static let key = "account.animego.session.v2"
    let secrets: AccountSecrets
    var sessionID: String? { secrets.identifier(Self.key) }

    static func accepts(_ cookie: HTTPCookie) -> Bool {
        cookie.name == "REMEMBERME" && ["animego.me", ".animego.me"].contains(cookie.domain.lowercased())
            && cookie.path == "/" && !cookie.value.isEmpty && cookie.value != "deleted"
            && cookie.expiresDate.map { $0 > Date() } == true
    }

    func save(_ cookie: HTTPCookie) -> Bool {
        guard Self.accepts(cookie), let expires = cookie.expiresDate,
              let data = try? JSONEncoder().encode(StoredCookie(value: cookie.value, expires: expires)) else { return false }
        guard (try? secrets.save(data, Self.key)) != nil else { return false }
        return true
    }

    func restore() -> HTTPCookie? {
        guard let data = secrets.data(Self.key) else { return nil }
        guard let cookie = decode(data) else {
            clear()
            return nil
        }
        return cookie
    }

    func clear() { secrets.remove(Self.key) }

    private func decode(_ data: Data) -> HTTPCookie? {
        (try? JSONDecoder().decode(StoredCookie.self, from: data))?.cookie
    }
}

@MainActor @Observable
final class AnimeGoAccount {
    static let shared = AnimeGoAccount(secrets: .shared, session: makeSession())
    private let sessionStore: AnimeGoSessionStore
    private(set) var sessionID: String?
    private var session: URLSession
    private(set) var hasSession = false
    private(set) var revision = 0
    private(set) var busy = false
    private(set) var status = ""
    init(secrets: AccountSecrets, session: URLSession) {
        sessionStore = AnimeGoSessionStore(secrets: secrets)
        self.session = session
        if let cookie = sessionStore.restore() {
            sessionID = sessionStore.sessionID
            session.configuration.httpCookieStorage?.setCookie(cookie)
            hasSession = true
            status = "Сессия восстановлена; доступ проверяется при запросах."
        }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: AnimeGoSessionRedirects(), delegateQueue: nil)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, isAnimeGoWebsiteOrigin(url) else { throw URLError(.badURL) }
        return try await session.data(for: request)
    }

    func clearResponseCache() {
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    /// Check the public login form without sending an account identifier or password.
    static func fetchLoginForm(session: URLSession) async throws -> AnimeGoLoginForm {
        let url = URL(string: "https://animego.me/login")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (body, response) = try await session.data(for: request)
        let http = try Self.checked(response, data: body, stage: "AnimeGo.LoginFormHTTP")
        guard http.url?.path == "/login", let html = String(data: body, encoding: .utf8) else {
            throw NSError(domain: "AnimeGo.LoginFormUnavailable", code: 2)
        }
        return try AnimeGoLoginForm.parse(html)
    }

    static func probeLoginForm() async throws {
        let probe = Self.makeSession()
        defer { probe.invalidateAndCancel() }
        _ = try await Self.fetchLoginForm(session: probe)
    }

    func login(username: String, password: String) async {
        guard !busy, !username.isEmpty, !password.isEmpty else { return }
        busy = true
        status = "Получение формы входа…"
        defer { busy = false }
        let fresh = Self.makeSession()
        var adopted = false
        defer { if !adopted { fresh.invalidateAndCancel() } }
        do {
            let url = URL(string: "https://animego.me/login")!
            let form = try await Self.fetchLoginForm(session: fresh)
            status = "Отправка формы входа…"
            let (result, loginResponse) = try await fresh.data(for: form.request(username: username, password: password))
            _ = try Self.checked(loginResponse, data: result, stage: "AnimeGo.LoginSubmitHTTP")
            try Task.checkCancellation()
            guard let cookie = fresh.configuration.httpCookieStorage?.cookies(for: url)?.first(where: AnimeGoSessionStore.accepts) else {
                throw NSError(domain: "AnimeGo.LoginNotConfirmed", code: 1)
            }
            let previous = session
            session = fresh
            adopted = true
            previous.invalidateAndCancel()
            hasSession = true
            revision += 1
            let saved = sessionStore.save(cookie)
            sessionID = saved ? sessionStore.sessionID : UUID().uuidString
            if !saved { sessionStore.clear() }
            status = saved ? "Сессия сохранена. Проверьте доступ к тайтлу."
                : "Не удалось сохранить сессию. Вход действует до закрытия приложения."
        } catch {
            let formStage = status == "Получение формы входа…"
            status = (formStage ? "Не удалось открыть форму входа. Пароль не отправлялся." : "Не удалось войти в AnimeGO.") + "\n" + (CatalogNetwork.animeGoNetworkHint(error) ?? CatalogNetwork.diagnosticCode(error))
        }
    }

    func logout() {
        guard !busy else { return }
        session.invalidateAndCancel()
        session = Self.makeSession()
        sessionStore.clear()
        hasSession = false
        sessionID = nil
        revision += 1
        status = "Локальная сессия удалена."
    }

    private static func checked(_ response: URLResponse, data: Data, stage: String) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, let url = http.url, isAnimeGoWebsiteOrigin(url) else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogNetwork.animeGoHTTPError(stage, response: http, data: data)
        }
        return http
    }
}

enum CatalogNetwork {
    /// Keep a small allowlisted diagnostic, never cookies, tokens, response
    /// bodies, arbitrary header values or the request's query string.
    static func animeGoHTTPError(_ domain: String, response: HTTPURLResponse, data: Data) -> NSError {
        let server = response.value(forHTTPHeaderField: "Server")?.lowercased() ?? ""
        let edge = server.contains("ddos-guard") ? "DDoS-Guard"
            : server.contains("cloudflare") ? "Cloudflare" : "не определён"
        let mime = response.mimeType?.lowercased() ?? ""
        let type = ["text/html", "application/json", "text/plain", "application/xhtml+xml"].contains(mime)
            ? mime : "не определён"
        let details = "HTTP \(response.statusCode); сервер: \(edge); тип: \(type); тело: \(data.count) байт"
        return NSError(domain: domain, code: response.statusCode, userInfo: ["AnimeGoHTTPDiagnostic": details])
    }

    static let animeGoVPNHint = "AnimeGO может быть недоступен при включённом VPN. Если это безопасно и разрешено вашей сетью, отключите VPN и повторите попытку."

    /// A server error is a possible connectivity issue, not proof of VPN use.
    static func animeGoNetworkHint(_ error: Error) -> String? {
        let failure = error as NSError
        if failure.domain.hasPrefix("AnimeGo."), failure.domain.hasSuffix("HTTP"),
           [500, 502, 503, 504].contains(failure.code) {
            return animeGoVPNHint
        }
        if failure.domain == NSURLErrorDomain,
           [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost].contains(failure.code) {
            return animeGoVPNHint
        }
        return nil
    }

    static func diagnosticCode(_ error: Error) -> String {
        let failure = error as NSError
        let code = "\(failure.domain) (\(failure.code))"
        if let details = failure.userInfo["AnimeGoHTTPDiagnostic"] as? String {
            return code + " · " + details
        }
        return code
    }

    static func isExplicitDenial(_ error: Error) -> Bool {
        let code = error as NSError
        if ["AniLiberty.RegionUnavailable", "AniLiberty.CopyrightUnavailable", "CVH.RegionUnavailable"].contains(code.domain) { return true }
        return ["AniLiberty.HTTP", "CatalogNetwork.HTTP", "AnimeGo.HTTP", "AnimeGo.CatalogPageHTTP", "Kodik.HTTP", "CVH.HTTP", "AniBoom.HTTP", "AnimeGo.SearchHTTP", "AnimeGo.SearchAccessChallenge"].contains(code.domain) && [401, 403, 429, 451].contains(code.code)
    }

    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if let url = request.url, isAnimeGoWebsiteOrigin(url) {
            return try await AnimeGoAccount.shared.data(for: request)
        }
        return try await URLSession.shared.data(for: request)
    }
}

enum AniAPI {
    /// Quick search is fuzzy and limited. If it misses an exact title, also
    /// ask the documented paginated catalog search, without assuming the first hit is correct.
    static func searchReleases(_ query: String) async throws -> [Release] {
        let variants = releaseSearchQueries(query)
        guard let original = variants.first else { return [] }
        var results: [Release] = []
        var ids = Set<Int>()
        var lastError: Error?
        var receivedResponse = false
        for variant in variants {
            do {
                let quick: [Release] = try await fetch("/app/search/releases",
                    query: [.init(name: "query", value: variant)])
                receivedResponse = true
                results += quick.filter { ids.insert($0.id).inserted }
                if results.contains(where: { titleSearchScore(query: original, names: $0.searchNames) == 10000 }) {
                    return results
                }
            } catch {
                try Task.checkCancellation()
                let failure = error as NSError
                if failure.domain == "AniLiberty.HTTP", [401, 403, 429, 451].contains(failure.code) { throw error }
                lastError = error
            }
        }
        do {
            let catalog: FavoritesPage = try await fetch("/anime/catalog/releases",
                query: [.init(name: "f[search]", value: variants.last ?? original), .init(name: "limit", value: "30")])
            receivedResponse = true
            results += catalog.data.filter { ids.insert($0.id).inserted }
        } catch {
            try Task.checkCancellation()
            if CatalogNetwork.isExplicitDenial(error) { throw error }
            lastError = error
        }
        if !receivedResponse, let lastError { throw lastError }
        return results
    }

    /// Documented release-by-alias lookup. Restrict the path to one safe slug.
    static func releaseByAlias(_ alias: String) async throws -> Release {
        guard alias.count >= 8, alias.count <= 200,
              alias.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              alias.contains(where: { $0.isLetter }) else { throw URLError(.badURL) }
        return try await fetch("/anime/releases/" + alias, fresh: true)
    }

    static func makeRequest(_ path: String, query: [URLQueryItem] = [], fresh: Bool = false) throws -> URLRequest {
        var components = URLComponents(string: "https://api.anilibria.app/api/v1" + path)
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.timeoutInterval = 20
        return request
    }

    static func validateResponse(_ response: URLResponse, path: String) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let mime = http.mimeType?.lowercased() ?? "unknown"
        let details = ["AniLibertyPath": path,
                       "AniLibertyResponseType": mime,
                       "AniLibertyResponseHost": http.url?.host ?? "unknown"]
        guard (200..<300).contains(http.statusCode) else {
            // HTML is not proof of a geographic or copyright restriction.
            // Do not retry an access denial or log private response contents.
            throw NSError(domain: "AniLiberty.HTTP", code: http.statusCode, userInfo: details)
        }
        if mime == "text/html" || mime == "application/xhtml+xml" {
            throw NSError(domain: "AniLiberty.UnexpectedHTML", code: http.statusCode, userInfo: details)
        }
    }

    static func fetch<T: Decodable>(_ path: String, query: [URLQueryItem] = [], fresh: Bool = false) async throws -> T {
        let request = try makeRequest(path, query: query, fresh: fresh)
        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, path: path)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

enum AnimeGoSearch {
    /// One public detail request supplies the synopsis, genres, schedule and
    /// linked seasons. Do not retain the HTML, account-specific data or headers.
    struct Page {
        let summary: String?
        let genres: [String]
        let seasons: [SeasonRelation]
        var posterURL: URL? = nil
    }

    private static var pages = PlaybackMetadataCache<String, Page>(capacity: 128)
    private static var currentPages: [String: Task<Page, Error>] = [:]
    private static var descriptionCacheRevision = 0

    static func clearDescriptionCache() {
        descriptionCacheRevision += 1
        for task in currentPages.values { task.cancel() }
        currentPages.removeAll()
        pages.remove { _ in true }
    }

    static func genres(for title: AnimeGoTitle) async throws -> [String] {
        if !title.genres.isEmpty { return title.genres }
        return try await page(for: title).genres
    }

    static func description(for title: AnimeGoTitle,
                            fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> String? {
        try await page(for: title, fetch: fetch).summary
    }

    static func page(for title: AnimeGoTitle,
                     fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> Page {
        guard let url = title.pageURL, isAnimeGoProviderPage(url) else { throw URLError(.badURL) }
        let accountRevision = AnimeGoAccount.shared.revision
        let key = "\(accountRevision):" + url.path
        let revision = descriptionCacheRevision
        if fetch == nil {
            if let result = pages.value(for: key) { return result }
            if let task = currentPages[key] { return try await task.value }
        }
        let task = Task { @MainActor in
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
            let (data, response): (Data, URLResponse)
            if let fetch { (data, response) = try await fetch(request) }
            else { (data, response) = try await CatalogNetwork.data(for: request) }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else {
                throw CatalogNetwork.animeGoHTTPError("AnimeGo.DescriptionHTTP", response: http, data: data)
            }
            guard let final = http.url, isAnimeGoProviderPage(final), final.path == url.path,
                  let html = String(data: data, encoding: .utf8) else { throw URLError(.cannotParseResponse) }
            let poster = html.firstMatch(of: #/<meta\s+property="og:image"\s+content="(https://img\.animego\.me/[^"]+)"/#)
            let result = Page(summary: parseDescription(html), genres: genres(in: html), seasons: parseSeasons(html),
                              posterURL: poster.flatMap { URL(string: String($0.1)) })
            if fetch == nil, revision == descriptionCacheRevision, accountRevision == AnimeGoAccount.shared.revision {
                AnnouncementIndex.shared.inspect(html, for: title)
                pages.insert(result, for: key, ttl: 3600)
            }
            return result
        }
        if fetch == nil { currentPages[key] = task }
        defer { if fetch == nil, revision == descriptionCacheRevision { currentPages[key] = nil } }
        return try await task.value
    }

    struct SeasonRelation {
        let title: AnimeGoTitle
        let previous: Bool
        var isONA = false
    }

    static func parseSeasons(_ html: String) -> [SeasonRelation] {
        var seen = Set<String>()
        return html.components(separatedBy: #"class="seasons-item"#).dropFirst().compactMap { raw in
            let card = String(raw.prefix(6000))
            guard let link = card.firstMatch(of: /<a\b[^>]*class="seasons__link[^"]*"[^>]*href="(\/anime\/[A-Za-z0-9_-]+-\d+)"[^>]*>\s*([^<>]+?)\s*<\/a>/),
                  let info = card.range(of: "seasons__info") else { return nil }
            let details = card[info.upperBound...].prefix(1000)
            let isONA = details.contains(">ONA</span>")
            guard isONA || details.contains(">Сериал</span>"),
                  let relation = details.firstMatch(of: /<div>\s*(Предыстория|Продолжение)\s*<\/div>/),
                  let yearString = details.firstMatch(of: /<span>\s*([0-9]{4})\s*<\/span>/),
                  let year = Int(yearString.1), seen.insert(String(link.1)).inserted else { return nil }
            let image = card.firstMatch(of: /<img[^>]*src="(https:\/\/img\.animego\.me\/[^"]+)"/)
            let poster = image.flatMap { URL(string: String($0.1).replacingOccurrences(of: "/v/120x168/", with: "/")) }
            let title = AnimeGoTitle(announced: year > Calendar.current.component(.year, from: Date()),
                                     path: String(link.1), title: decode(String(link.2)),
                                     english: nil, year: year, posterURL: poster)
            return SeasonRelation(title: title, previous: relation.1 == "Предыстория", isONA: isONA)
        }
    }

    /// Prefer the full synopsis over social metadata. Limit extraction to the
    /// designated description element and preserve nested paragraphs.
    static func parseDescription(_ html: String) -> String? {
        let cleaned = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(?:script|style)\b(?:"[^"]*"|'[^']*'|[^"'<>])*>.*?</(?:script|style)\s*>"#,
                                                with: "", options: .regularExpression)
        // Current AnimeGO details use div.entity > ... > div.description.
        // Match the exact class token and scope the generic description class
        // to the title container, not recommendations, comments or footer.
        let entity = #"(?is)<(div|section|article)\b(?:"[^"]*"|'[^']*'|[^"'<>])*\bclass\s*=\s*["'][^"']*(?<![\w-])entity(?![\w-])[^"']*["'](?:"[^"]*"|'[^']*'|[^"'<>])*>"#
        let description = #"(?is)<(div|section|article|p)\b(?:"[^"]*"|'[^']*'|[^"'<>])*\bclass\s*=\s*["'][^"']*(?<![\w-])description(?![\w-])[^"']*["'](?:"[^"]*"|'[^']*'|[^"'<>])*>"#
        for body in elementContents(entity, in: cleaned) {
            for synopsis in elementContents(description, in: body) {
                if let value = synopsisText(synopsis) { return value }
            }
        }
        let element = #"(?is)<(div|section|article|p)\b(?:"[^"]*"|'[^']*'|[^"'<>])*(?:\bitemprop\s*=\s*["']description["']|\bclass\s*=\s*["'][^"']*(?<![\w-])(?:anime-description|anime__description|anime-info-description|anime-info__description|anime__description-text|anime-description__text|description-text|description__text|description-content)(?![\w-])[^"']*["'])(?:"[^"]*"|'[^']*'|[^"'<>])*>"#
        for synopsis in elementContents(element, in: cleaned) {
            if let value = synopsisText(synopsis) { return value }
        }
        // Attribute order and quoting vary across releases.
        if let metas = try? NSRegularExpression(pattern: #"(?is)<meta\b(?:"[^"]*"|'[^']*'|[^"'<>])*>"#) {
            var fallback: String?
            for match in metas.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) {
                guard let range = Range(match.range, in: cleaned) else { continue }
                let tag = String(cleaned[range])
                let content = capture(#"(?is)\bcontent\s*=\s*"([^"]*)""#, in: tag)
                    ?? capture(#"(?is)\bcontent\s*=\s*'([^']*)'"#, in: tag)
                guard let content, let value = synopsisText(content) else { continue }
                if tag.range(of: #"(?i)\b(?:property|itemprop)\s*=\s*["'](?:og:description|description)["']"#,
                             options: .regularExpression) != nil { return value }
                if tag.range(of: #"(?i)\bname\s*=\s*["']description["']"#, options: .regularExpression) != nil { fallback = value }
            }
            return fallback
        }
        return nil
    }

    private static func elementContents(_ pattern: String, in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var result: [String] = []
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let opening = Range(match.range, in: html),
                  let tagRange = Range(match.range(at: 1), in: html) else { continue }
            let tag = String(html[tagRange])
            let tail = String(html[opening.upperBound...])
            guard let tags = try? NSRegularExpression(pattern: "(?is)</?" + tag + #"\b(?:"[^"]*"|'[^']*'|[^"'<>])*>"#) else { continue }
            var depth = 1
            for part in tags.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)) {
                guard let range = Range(part.range, in: tail) else { continue }
                if tail[range].hasPrefix("</") { depth -= 1 }
                else if !tail[range].hasSuffix("/>") { depth += 1 }
                if depth == 0 {
                    result.append(String(tail[..<range.lowerBound]))
                    break
                }
            }
        }
        return result
    }

    private static func synopsisText(_ raw: String) -> String? {
        var value = raw
            .replacingOccurrences(of: #"(?i)<br\s*/?>|</(?:p|div|li)>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<(?:"[^"]*"|'[^']*'|[^"'<>])*>"#, with: "", options: .regularExpression)
        // Decode entities without interpreting embedded HTML as executable markup.
        if let entities = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#) {
            for match in entities.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                guard let range = Range(match.range, in: value), let number = Range(match.range(at: 1), in: value) else { continue }
                let code = String(value[number])
                let scalar = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
                if let scalar, let character = UnicodeScalar(scalar) { value.replaceSubrange(range, with: String(character)) }
            }
        }
        value = decode(value).replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&laquo;", with: "«")
            .replacingOccurrences(of: "&raquo;", with: "»")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        let paragraphs = value.components(separatedBy: .newlines).map {
            $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        let result = paragraphs.joined(separator: "\n\n")
        return result.isEmpty ? nil : result
    }

    /// Open an explicitly supplied catalogue page independently of search.
    /// No mirror, guessed identifier, or alternative access route is used.
    static func directTitleURL(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              isAnimeGoProviderPage(url), url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    static func title(at url: URL,
                      fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> AnimeGoTitle {
        guard let page = directTitleURL(url.absoluteString) else { throw URLError(.badURL) }
        var request = URLRequest(url: page, timeoutInterval: 12)
        request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        if let fetch { (data, response) = try await fetch(request) }
        else { (data, response) = try await CatalogNetwork.data(for: request) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogNetwork.animeGoHTTPError("AnimeGo.CatalogPageHTTP", response: http, data: data)
        }
        guard let final = http.url, directTitleURL(final.absoluteString) != nil,
              final.path == page.path, let html = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotParseResponse)
        }
        if html.range(of: #"(?i)<title[^>]*>\s*(?:Just a moment|Access denied|Attention required)"#, options: .regularExpression) != nil
            || html.contains("/cdn-cgi/challenge-platform/") {
            throw NSError(domain: "AnimeGo.SearchAccessChallenge", code: 403)
        }
        guard let raw = capture(#"(?is)<h1\b(?:"[^"]*"|'[^']*'|[^"'<>])*?>(.*?)</h1\s*>"#, in: html),
              let name = synopsisText(raw), !name.isEmpty else {
            throw NSError(domain: "AnimeGo.TitleMissing", code: 1)
        }
        return AnimeGoTitle(path: final.path, title: name, english: nil, year: nil, posterURL: nil)
    }

    static func search(_ query: String,
                       fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> [AnimeGoTitle] {
        var components = URLComponents(string: "https://animego.me/search/anime")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        if let fetch { (data, response) = try await fetch(request) }
        else { (data, response) = try await CatalogNetwork.data(for: request) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogNetwork.animeGoHTTPError("AnimeGo.SearchHTTP", response: http, data: data)
        }
        guard let final = http.url, isAnimeGoWebsiteOrigin(final), final.path == url.path else {
            throw NSError(domain: "AnimeGo.SearchRedirect", code: 1)
        }
        guard let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            throw NSError(domain: "AnimeGo.SearchResponseInvalid", code: 2)
        }
        // An interstitial is not an empty search result. Do not retry or solve it.
        if html.range(of: #"(?i)<title[^>]*>\s*(?:Just a moment|Access denied|Attention required)"#, options: .regularExpression) != nil
            || html.contains("/cdn-cgi/challenge-platform/") {
            throw NSError(domain: "AnimeGo.SearchAccessChallenge", code: 403)
        }
        return parseResults(html.replacingOccurrences(of: "ani-list__item", with: "ani-grid__item"))
    }

    /// HTML card markup can change attribute order or use nested year links.
    /// Only read fields inside each card; never infer a release year from its slug.
    static func parseResults(_ html: String) -> [AnimeGoTitle] {
        let marker = #"(?is)<(?:div|article)\b[^>]*\bclass\s*=\s*["'][^"']*\bani-grid__item\b(?![-\w])[^"']*["'][^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: marker) else { return [] }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        var seen = Set<String>()
        return matches.enumerated().compactMap { index, match in
            guard let start = Range(match.range, in: html)?.upperBound else { return nil }
            let end = index + 1 < matches.count
                ? Range(matches[index + 1].range, in: html)?.lowerBound ?? html.endIndex
                : html.endIndex
            let block = String(html[start..<end])
            guard let anchor = capture(#"(?is)(<a\b[^>]*\bhref\s*=\s*["']/anime/[^"'?#\s]+["'][^>]*>)"#, in: block),
                  let path = capture(#"(?i)\bhref\s*=\s*["'](/anime/[^"'?#\s]+)["']"#, in: anchor) else { return nil }
            // Poster anchors may precede the title. Choose a titled anchor for
            // this exact path; never attach text from a different result.
            let escaped = NSRegularExpression.escapedPattern(for: path)
            let titleAnchor = capture(#"(?is)(<a\b(?=[^>]*\bhref\s*=\s*["']"# + escaped + #"["'])(?=[^>]*\btitle\s*=)[^>]*>)"#, in: block)
            // Prefer visible text in the title container over tooltip attributes.
            let visible = capture(#"(?is)\bclass\s*=\s*["'][^"']*\bani-grid__item-title\b[^"']*["'][^>]*>\s*<a\b[^>]*>(.*?)</a>"#, in: block)
                .map { $0.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }
            let fallback = titleAnchor.flatMap { capture(#"(?i)\btitle\s*=\s*["']([^"']+)["']"#, in: $0) }
            guard let title = visible.flatMap({ $0.isEmpty ? nil : $0 }) ?? fallback,
                  !title.isEmpty, seen.insert(path).inserted else { return nil }
            let image = capture(#"(?is)<img\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#, in: block)
            let english = capture(#"(?is)\bclass\s*=\s*["'][^"']*\bfw-lighter\b[^"']*["'][^>]*>\s*([^<]+)"#, in: block) ?? capture(#"(?is)style\s*=\s*["'][^"']*--lines-to-show\s*:\s*1\s*;?[^"']*["'][^>]*>\s*([^<]+)"#, in: block)
            let year = capture(#"(?is)\bclass\s*=\s*["'][^"']*\bani-grid__item-genres__link\b[^"']*["'][^>]*>\s*(?:<[^>]+>\s*)*(\d{4})\s*<"#, in: block).flatMap(Int.init)
            return AnimeGoTitle(genres: genres(in: block), announced: block.contains(">Анонс<"), path: path, title: decode(title),
                                english: english.map { decode($0) }, year: year,
                                posterURL: image.flatMap(URL.init(string:)))
        }
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: String(UnicodeScalar(34)))
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
