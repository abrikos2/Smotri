import Foundation
import Network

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
            let animeID = try animeGoID(title)
            return try await AnimeGoAPI.episodes(animeID: animeID).map { number in
                CatalogEpisode(id: "animego:\(animeID):episode:\(number)", number: Double(number),
                               options: [])
            }
        case .yummy(let title):
            return yummyCatalogEpisodes(try await YummyAnime.shared.videos(animeID: title.id), pageURL: title.pageURL)
        }
    }

    /// Always refresh from the documented detail endpoint, including retries.
    /// Never reuse a cached stream after a detail request has been denied.
    static func nativeEpisodes(for release: Release,
                               fetchDetail: ((Int) async throws -> Release)? = nil) async throws -> [CatalogEpisode] {
        if let error = release.availabilityError { throw error }
        let detail: Release
        let route: AniRequestRoute
        if let fetchDetail {
            detail = try await fetchDetail(release.id)
            route = .system
        } else {
            (detail, route) = try await HappMetadataFallback.load(enabled: HappProxySettings.enabled) { route in
                try await AniAPI.fetch("/anime/releases/\(release.id)", fresh: true, route: route)
            }
        }
        guard detail.id == release.id else {
            throw NSError(domain: "AniLiberty.ReleaseIdentityMismatch", code: 1)
        }
        if let error = detail.availabilityError { throw error }
        return (detail.episodes ?? []).map { episode in
            var value = episode.catalogEpisode
            value.metadataViaHapp = route == .happ
            return value
        }
    }

    /// AnimeGo loads translations per episode; other sources already contain their options.
    static func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        guard case .animeGo(let title) = source else { return episode.options }
        guard episode.number.isFinite, episode.number > 0,
              episode.number.rounded() == episode.number,
              episode.number < Double(Int.max) else { throw URLError(.badServerResponse) }
        let animeID = try animeGoID(title)
        let voices = try await AnimeGoAPI.voices(animeID: animeID, episode: Int(episode.number))
        return unifiedOptions(for: voices, animeID: animeID, episode: Int(episode.number), pageURL: title.pageURL)
    }

    static func unifiedOptions(for voices: [AnimeGoVoice], animeID: String, episode: Int, pageURL: URL?) -> [PlaybackOption] {
        voices.map { voice in
            let location: PlaybackLocation = voice.supportsNative
                ? .deferred(PlaybackReference(resolver: .animeGo, url: voice.embedURL))
                : .website(.init(provider: .animeGo, pageURL: pageURL, episode: Double(episode),
                                 studio: voice.name, player: voice.playerName, embedURL: voice.embedURL))
            return PlaybackOption(id: "animego:\(animeID):episode:\(episode):\(voice.id)",
                                  source: voice.source, label: voice.name, location: location,
                                  upstreamPlayer: voice.playerName, provider: .animeGo, studio: voice.name)
        }
    }

    static func nativeOptions(for voices: [AnimeGoVoice], animeID: String, episode: Int) -> [PlaybackOption] {
        unifiedOptions(for: voices, animeID: animeID, episode: episode, pageURL: nil).filter(\.isNative)
    }

    static func animeGoVoices(for episode: CatalogEpisode, title: AnimeGoTitle) async throws -> [AnimeGoVoice] {
        guard episode.number.isFinite, episode.number > 0,
              episode.number.rounded() == episode.number,
              episode.number < Double(Int.max) else { throw URLError(.badServerResponse) }
        return try await AnimeGoAPI.voices(animeID: animeGoID(title), episode: Int(episode.number))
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
                return .direct(try await AnimeGoAPI.stream(for: voice))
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
    @TaskLocal static var pinnedNode: Int?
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
    }

    private struct Video: Decodable {
        struct Sources: Decodable { let hlsUrl: String? }
        let status: String?
        let sources: Sources?
    }

    static func stream(for embedURL: URL) async throws -> URL {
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
        let playlist = try await loadPlaylist(anime: anime, episode: episode, embedURL: embedURL)
        if playlist.tags?.contains(5) == true {
            throw NSError(domain: "CVH.RegionUnavailable", code: 5)
        }
        guard let token = playlist.vt, !token.isEmpty else { throw NSError(domain: "CVH.Playlist.MissingToken", code: 1) }
        guard let videoID = videoID(in: playlist, studio: studio, episode: episode, label: label) else {
            throw NSError(domain: "CVH.Playlist.NoUniqueEpisodeStudio", code: 2)
        }
        var videoURL = URLComponents(string: "https://plapi.cdnvideohub.com/api/v1/player/sv/video/\(videoID)")
        videoURL?.queryItems = [.init(name: "vt", value: token)]
        guard let endpoint = videoURL?.url else { throw URLError(.badURL) }
        let video: Video = try await request(endpoint, referer: embedURL)
        guard video.status == "STATUS_OK" else { throw NSError(domain: "CVH.Video.Unavailable", code: 3) }
        guard let raw = video.sources?.hlsUrl, !raw.isEmpty else {
            throw NSError(domain: "CVH.Video.MissingHLS", code: 4)
        }
        guard let stream = URL(string: raw), stream.scheme?.lowercased() == "https",
              let host = stream.host?.lowercased(),
              host.hasSuffix(".vkuser.net") || host.hasSuffix(".okcdn.ru") else {
            throw NSError(domain: "CVH.Video.UnsupportedStreamHost", code: 5)
        }
        return stream
    }

    private static func loadPlaylist(anime: String, episode: Int, embedURL: URL) async throws -> Playlist {
        var components = URLComponents(string: "https://plapi.cdnvideohub.com/api/v1/player/sv/playlist")
        components?.queryItems = [.init(name: "pub", value: "745"), .init(name: "aggr", value: "mali"),
                                  .init(name: "id", value: anime), .init(name: "inct", value: "true"),
                                  .init(name: "ep", value: String(episode))]
        guard let playlistURL = components?.url else { throw URLError(.badURL) }
        let playlist: Playlist = try await request(playlistURL, referer: embedURL)
        return playlist
    }

    // Promote only studios confirmed by the same title's CVH playlist.
    static func additionalVoices(_ options: [PlaybackOption], episode: Double) async throws -> [PlaybackOption] {
        var seen = Set(options.filter(\.isNative).map(\.voiceKey))
        let missing = options.filter { !$0.isNative && $0.providerID == .yummy && !seen.contains($0.voiceKey) }
        guard !missing.isEmpty, let number = Int(exactly: episode), number > 0 else { return [] }
        for option in options {
            guard case .embedded(let url) = option.location, url.scheme == "https",
                  url.host == "ru.yummyani.me", url.path == "/iframeCVH.html",
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let items = parts.queryItems,
                  items.first(where: { $0.name == "episode" })?.value == String(number),
                  let anime = items.first(where: { $0.name == "anime_id" })?.value,
                  !anime.isEmpty, anime.allSatisfy(\.isNumber) else { continue }
            let playlist = try await loadPlaylist(anime: anime, episode: number, embedURL: url)
            var extra: [PlaybackOption] = []
            for voice in missing where !seen.contains(voice.voiceKey) {
                guard videoID(in: playlist, studio: "", episode: number, label: voice.studio) != nil else { continue }
                parts.queryItems = items.filter { !["dubbing", "dubbing_code"].contains($0.name) }
                    + [URLQueryItem(name: "dubbing", value: voice.studio)]
                guard let reference = parts.url else { continue }
                seen.insert(voice.voiceKey)
                extra.append(PlaybackOption(id: "cvh:" + voice.id, source: "YummyAnime", label: voice.studio,
                    location: .embedded(reference), upstreamPlayer: "CVH", provider: .yummy, studio: voice.studio))
            }
            return extra
        }
        return []
    }

    static func videoID(in playlist: Playlist, studio: String, episode: Int, label: String = "") -> String? {
        guard playlist.tags?.contains(5) != true else { return nil }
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

    private static func request<T: Decodable>(_ url: URL, referer: URL) async throws -> T {
        if let node = pinnedNode {
            let data = try await Task.detached {
                var status: Int32 = 0
                guard let body = SmotriCVHGet(url.absoluteString, referer.absoluteString, Int32(node), &status) else {
                    throw NSError(domain: status == 0 ? "CVH.XrayConnection" : "CVH.HTTP", code: Int(status))
                }
                defer { free(body) }
                return Data(bytes: body, count: strlen(body))
            }.value
            try Task.checkCancellation()
            return try JSONDecoder().decode(T.self, from: data)
        }
        var request = URLRequest(url: url)
        request.setValue("https://ru.yummyani.me", forHTTPHeaderField: "Origin")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await CatalogNetwork.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

enum AniRequestRoute: Equatable {
    case system
    case happ
}

enum HappProxySettings {
    static let cvhKey = "smotri.cvh.proxyOnly"
    static var cvhProxyOnly: Bool { enabled }
    static let enabledKey = "happSelectiveProxyEnabled"
    static let protocolKey = "happSelectiveProxyProtocol"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var usesSOCKS: Bool { UserDefaults.standard.string(forKey: protocolKey) == "socks5" }
    static var usesStandaloneXray: Bool { UserDefaults.standard.string(forKey: protocolKey) == "xray" }
    static func localPort(socks: Bool, standalone: Bool) -> UInt16 {
        standalone ? 17809 : (socks ? 10808 : 10809)
    }
    static var endpointLabel: String {
        if usesStandaloneXray { return "Xray HTTP 127.0.0.1:17809" }
        return usesSOCKS ? "SOCKS5 127.0.0.1:10808" : "HTTP 127.0.0.1:10809"
    }

    // Only on explicit user action in Settings. Tests a public metadata endpoint,
    // not the availability of a particular title or its media segments.
    static func checkConnection() async throws -> Int {
        let releases: [Release] = try await AniAPI.fetch("/app/search/releases",
            query: [.init(name: "query", value: "Ночь дурака")], fresh: true, route: .happ)
        return releases.count
    }

    /// The generic search probe does not establish access to a specific release.
    static func checkRelease(id: Int) async throws -> String {
        try await probeRelease(id: id, enabled: enabled) { route in
            try await AniAPI.fetch("/anime/releases/\(id)", fresh: true, route: route)
        }
    }

    static func probeRelease(id: Int, enabled: Bool,
                             fetch: (AniRequestRoute) async throws -> Release) async throws -> String {
        guard id > 0 else { throw URLError(.badURL) }
        let (detail, route) = try await HappMetadataFallback.load(enabled: enabled) { route in
            let detail = try await fetch(route)
            guard detail.id == id else {
                throw NSError(domain: "AniLiberty.ReleaseIdentityMismatch", code: 1)
            }
            if let error = detail.availabilityError { throw error }
            return detail
        }
        let episodes = detail.episodes ?? []
        let variants = episodes.flatMap { $0.catalogEpisode.options }.count
        let routeName = route == .system ? "системный" : "резервный прокси"
        return "Релиз #\(id): HTTP 2xx · маршрут: \(routeName) · серий: \(episodes.count) · вариантов видео: \(variants). Видео не проверялось."
    }

    static func releaseProbeFailure(_ error: Error) -> String {
        let failure = error as NSError
        let direct = failure.userInfo["HappDirectFailure"] as? String
        let proxy = failure.userInfo["HappProxyFailure"] as? String
        if let direct, let proxy {
            return "Системный: \(direct). Резервный: \(proxy). Данные релиза не получены."
        }
        return "Запрос релиза: \(failure.domain) (\(failure.code))."
    }

    // Only public AniLiberty metadata uses this isolated session. No cookies,
    // account credentials, global network preferences or automatic direct failover.
    static func configuration(socks: Bool, standalone: Bool = false) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        let port = NWEndpoint.Port(rawValue: localPort(socks: socks, standalone: standalone))!
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
        var proxy = socks && !standalone ? ProxyConfiguration(socksv5Proxy: endpoint)
                          : ProxyConfiguration(httpCONNECTProxy: endpoint)
        proxy.allowFailover = false
        config.proxyConfigurations = [proxy]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        return config
    }
}

enum HappMetadataFallback {
    static func canRetry(_ error: Error) -> Bool {
        let code = error as NSError
        if ["AniLiberty.HTTP", "CatalogNetwork.HTTP"].contains(code.domain) {
            return code.code == 404 || (500...599).contains(code.code)
        }
        guard code.domain == NSURLErrorDomain else { return false }
        return [URLError.timedOut, .cannotFindHost, .cannotConnectToHost,
                .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet].contains(URLError.Code(rawValue: code.code))
    }

    static func isExplicitDenial(_ error: Error) -> Bool {
        let code = error as NSError
        if ["AniLiberty.RegionUnavailable", "AniLiberty.CopyrightUnavailable", "CVH.RegionUnavailable"].contains(code.domain) { return true }
        return ["AniLiberty.HTTP", "CatalogNetwork.HTTP"].contains(code.domain) && [401, 403, 429, 451].contains(code.code)
    }

    static func load<T>(enabled: Bool, operation: (AniRequestRoute) async throws -> T) async throws -> (T, AniRequestRoute) {
        do { return (try await operation(.system), .system) }
        catch {
            try Task.checkCancellation()
            guard enabled, canRetry(error) else { throw error }
            let directFailure = error as NSError
            do { return (try await operation(.happ), .happ) }
            catch {
                try Task.checkCancellation()
                let failure = error as NSError
                // Keep actual server restrictions intact. Label the failed route
                // without logging URLs, credentials or response bodies.
                if isExplicitDenial(error) { throw error }
                throw NSError(domain: "Happ.MetadataUnavailable", code: failure.code,
                              userInfo: ["NSLocalizedDescription": "Резервный прокси не вернул данные релиза.",
                                         "AniLibertyResponseType": failure.userInfo["AniLibertyResponseType"] as? String ?? (error as? NativeXrayError)?.errorDescription ?? failure.domain,
                                         "HappProxyFailure": (error as? NativeXrayError)?.errorDescription ?? "\(failure.domain) (\(failure.code))",
                                         "AniLibertyPath": failure.userInfo["AniLibertyPath"] as? String ?? directFailure.userInfo["AniLibertyPath"] as? String ?? "release detail",
                                         "HappDirectFailure": "\(directFailure.domain) (\(directFailure.code))"])
            }
        }
    }
}

/// Shared direct-first transport for read-only provider metadata. Account
/// mutations and authentication deliberately retain their original route.
enum CatalogNetwork {
    static func allowsProxy(_ request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              request.httpMethod == nil || request.httpMethod == "GET",
              request.httpBody == nil, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              let host = url.host?.lowercased() else { return false }
        let path = url.path
        switch host {
        case "api.yani.tv":
            return path == "/anime" || path.range(of: #"^/anime/[0-9]+(/videos)?$"#, options: .regularExpression) != nil
        case "animego.org", "animego.me":
            return path == "/search/anime" || path.hasPrefix("/player/")
        case "aniboom.one", "aniboom.tv":
            return true
        case "plapi.cdnvideohub.com":
            return path == "/api/v1/player/sv/playlist" || path.range(of: #"^/api/v1/player/sv/video/[0-9]+$"#, options: .regularExpression) != nil
        default:
            return false
        }
    }

    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard allowsProxy(request), HappProxySettings.enabled else {
            return try await URLSession.shared.data(for: request)
        }
        func send(_ route: AniRequestRoute) async throws -> (Data, URLResponse) {
            let result: (Data, URLResponse)
            switch route {
            case .system:
                result = try await URLSession.shared.data(for: request, delegate: CatalogRedirectGuard())
            case .happ:
                if HappProxySettings.usesStandaloneXray { try await ManagedXray.shared.ensureReady() }
                var retry = request
                retry.timeoutInterval = 8
                retry.cachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: HappProxySettings.configuration(
                    socks: HappProxySettings.usesSOCKS, standalone: HappProxySettings.usesStandaloneXray),
                    delegate: CatalogRedirectGuard(), delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }
                result = try await session.data(for: retry)
            }
            guard let http = result.1 as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else {
                throw NSError(domain: "CatalogNetwork.HTTP", code: http.statusCode)
            }
            return result
        }
        if request.url?.host?.lowercased() == "plapi.cdnvideohub.com", HappProxySettings.cvhProxyOnly {
            return try await send(.happ)
        }
        let (response, _) = try await HappMetadataFallback.load(enabled: true, operation: send)
        return response
    }
}

/// Do not send provider headers or temporary URLs to a different origin on retry.
private final class CatalogRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let origin = response.url, let target = request.url,
              origin.host?.lowercased() == target.host?.lowercased(),
              CatalogNetwork.allowsProxy(request) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum AniAPI {
    /// Quick search is fuzzy and limited. If it misses an exact title, also
    /// ask the documented paginated catalog search, without assuming the first hit is correct.
    static func searchReleases(_ query: String, route: AniRequestRoute = .system) async throws -> [Release] {
        let variants = releaseSearchQueries(query)
        guard let original = variants.first else { return [] }
        var results: [Release] = []
        var ids = Set<Int>()
        var lastError: Error?
        var receivedResponse = false
        for variant in variants {
            do {
                let quick: [Release] = try await fetch("/app/search/releases",
                    query: [.init(name: "query", value: variant)], route: route)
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
                query: [.init(name: "f[search]", value: variants.last ?? original), .init(name: "limit", value: "30")], route: route)
            receivedResponse = true
            results += catalog.data.filter { ids.insert($0.id).inserted }
        } catch {
            try Task.checkCancellation()
            if HappMetadataFallback.isExplicitDenial(error) { throw error }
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

    static func fetch<T: Decodable>(_ path: String, query: [URLQueryItem] = [], fresh: Bool = false,
                                      route: AniRequestRoute = .system) async throws -> T {
        var request = try makeRequest(path, query: query, fresh: fresh)
        let data: Data
        let response: URLResponse
        switch route {
        case .system:
            (data, response) = try await URLSession.shared.data(for: request)
        case .happ:
            guard HappProxySettings.enabled,
                  request.url?.host == "api.anilibria.app",
                  path.hasPrefix("/anime/releases/") || path == "/app/search/releases" || path == "/anime/catalog/releases"
            else { throw URLError(.unsupportedURL) }
            if HappProxySettings.usesStandaloneXray { try await ManagedXray.shared.ensureReady() }
            request.timeoutInterval = 8
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: HappProxySettings.configuration(socks: HappProxySettings.usesSOCKS, standalone: HappProxySettings.usesStandaloneXray))
            defer { session.finishTasksAndInvalidate() }
            (data, response) = try await session.data(for: request)
        }
        try validateResponse(response, path: path)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

enum AnimeGoSearch {
    static func search(_ query: String) async throws -> [AnimeGoTitle] {
        var components = URLComponents(string: "https://animego.me/search/anime")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { throw URLError(.badURL) }
        let (data, response) = try await CatalogNetwork.data(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
        return parseResults(html)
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
            return AnimeGoTitle(path: path, title: decode(title),
                                english: english.map(decode), year: year,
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
