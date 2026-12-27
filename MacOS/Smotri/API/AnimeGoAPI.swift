import Foundation

struct AnimeGoVoice: Identifiable, Equatable {
    let name: String
    let embedURL: URL
    var source: String = "AnimeGo"
    var playerName: String = "AniBoom"
    var remoteEpisode: Int?
    var remoteTranslation: Int?
    var supportsNative: Bool {
        normalizedPlayerName(playerName) == "AniBoom" &&
        ["aniboom.one", "aniboom.tv"].contains(embedURL.host?.lowercased() ?? "")
    }
    var id: String { source + "|" + name + "|" + playerName + "|" + embedURL.absoluteString }
    var savedName: String { source == "AnimeGo" ? name : source + " · " + name }
}

enum AnimeGoAPI {
    private struct Response: Decodable {
        struct DataValue: Decodable { let content: String }
        let status: String
        let data: DataValue?
    }

    private struct VideoParameters: Decodable {
        let hls: String?
    }

    private struct HLS: Decodable {
        let src: String
    }

    static func episodes(animeID: String, catalogPage: URL? = nil) async throws -> [Int] {
        var numbers: [Int] = []
        for page in 0..<20 {
            let html = try await playerHTML("/player/\(animeID)/episodes?page=\(page)", catalogPage: catalogPage)
            let found = parseEpisodeIDs(html).keys.sorted()
            guard !found.isEmpty else { break }
            numbers.append(contentsOf: found)
            if found.count < 100 { break }
        }
        return Array(Set(numbers)).sorted()
    }

    static func voices(animeID: String, episode: Int, catalogPage: URL? = nil) async throws -> [AnimeGoVoice] {
        var episodeID: Int?
        let path: String
        if episode == 1 {
            path = "/player/\(animeID)"
        } else {
            let page = max(0, (episode - 1) / 100)
            let html = try await playerHTML("/player/\(animeID)/episodes?page=\(page)", catalogPage: catalogPage)
            guard let id = parseEpisodeIDs(html)[episode] else { return [] }
            episodeID = Int(id)
            path = "/player/videos/\(id)"
        }
        let html = try await playerHTML(path, catalogPage: catalogPage)
        let selected = episodeID ?? parseEpisodeIDs(html)[episode].flatMap(Int.init)
        return parseVoices(html).map { voice in
            var value = voice
            value.remoteEpisode = selected
            return value
        }
    }

    /// Episode number and ID must be advertised on the same element.
    /// Attribute order and quoting are not part of the episode identity.
    static func parseEpisodeIDs(_ html: String) -> [Int: String] {
        var ids: [Int: Set<String>] = [:]
        for tag in openingTags("[a-z][a-z0-9:-]*", in: html) {
            let attrs = attributes(tag)
            guard let raw = attrs["data-episode-number"], let number = Int(raw), number > 0,
                  let id = attrs["data-episode"], !id.isEmpty,
                  id.allSatisfy({ $0.isASCII && $0.isNumber }), Int(id).map({ $0 > 0 }) == true else { continue }
            ids[number, default: []].insert(id)
        }
        return ids.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    private static func openingTags(_ name: String, in html: String) -> [String] {
        let cleaned = html.replacingOccurrences(
            of: #"(?is)<!--.*?-->|<(?:script|style)\b(?:"[^"]*"|'[^']*'|[^"'<>])*?>.*?</(?:script|style)\s*>"#,
            with: "", options: .regularExpression)
        let pattern = "(?is)<" + name + #"\s+((?:"[^"]*"|'[^']*'|[^"'<>])*)>"#
        return captures(pattern, in: cleaned).compactMap(\.first)
    }

    private static func attributes(_ tag: String) -> [String: String] {
        let pairs = captures(#"(?is)(?:^|\s)([a-z_:][a-z0-9_.:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"#, in: tag)
        var result: [String: String] = [:]
        var conflicts = Set<String>()
        for pair in pairs {
            let key = pair[0].lowercased()
            let value = decode(pair.dropFirst().first(where: { !$0.isEmpty }) ?? "")
            if let previous = result[key], previous != value { conflicts.insert(key) }
            result[key] = value
        }
        for key in conflicts { result[key] = nil }
        return result
    }

    /// Keep every provider's advertised voice, but don't treat unsupported
    /// embeds as direct media URLs or route them through AniBoom's resolver.
    static func parseVoices(_ html: String) -> [AnimeGoVoice] {
        let buttons = openingTags("button", in: html)
        var seen = Set<String>()
        return buttons.compactMap { tag in
            let attrs = attributes(tag)
            guard let provider = attrs["data-provider-title"],
                  let name = attrs["data-translation-title"],
                  let raw = attrs["data-player"],
                  let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
                  url.scheme?.lowercased() == "https", url.host != nil,
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443,
                  !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let voice = AnimeGoVoice(name: name, embedURL: url, playerName: provider, remoteTranslation: attrs["data-translation-id"].flatMap(Int.init))
            return seen.insert(voice.id).inserted ? voice : nil
        }
    }

    static func aniBoomRequest(for voice: AnimeGoVoice, catalogPage: URL? = nil) throws -> URLRequest {
        guard voice.supportsNative, voice.embedURL.scheme == "https",
              voice.embedURL.user == nil, voice.embedURL.password == nil,
              voice.embedURL.port == nil || voice.embedURL.port == 443 else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: voice.embedURL, timeoutInterval: 12)
        if let page = catalogPage {
            guard isAnimeGoProviderPage(page) || isYummyProviderPage(page) else { throw URLError(.badURL) }
            var origin = URLComponents()
            origin.scheme = page.scheme
            origin.host = page.host
            origin.path = "/"
            request.setValue(origin.url?.absoluteString, forHTTPHeaderField: "Referer")
        } else if voice.source == "AnimeGo" {
            request.setValue("https://animego.me/", forHTTPHeaderField: "Referer")
        }
        return request
    }

    static func stream(for voice: AnimeGoVoice, catalogPage: URL? = nil) async throws -> URL {
        let request = try aniBoomRequest(for: voice, catalogPage: catalogPage)
        let (data, response) = try await CatalogNetwork.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "AniBoom.HTTP", code: http.statusCode)
        }
        guard let final = http.url, final.scheme == "https", final.host == voice.embedURL.host,
              let page = String(data: data, encoding: .utf8),
              let raw = first(#"<video[^>]*data-parameters="([^"]+)""#, in: page),
              let json = decode(raw).data(using: .utf8) else { throw URLError(.cannotParseResponse) }
        let parameters = try JSONDecoder().decode(VideoParameters.self, from: json)
        guard let hls = parameters.hls?.data(using: .utf8) else { throw URLError(.resourceUnavailable) }
        let stream = try JSONDecoder().decode(HLS.self, from: hls)
        guard let url = URL(string: stream.src), url.scheme == "https" else { throw URLError(.badURL) }
        return url
    }

    /// Normal catalogue requests carry their actual page context. On a
    /// transient server failure, refresh that public page and retry once.
    /// Access-denied responses are never retried or rewritten.
    static func playerHTML(_ path: String, catalogPage: URL? = nil,
                           fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> String {
        guard let url = URL(string: "https://animego.me" + path),
              isAnimeGoWebsiteOrigin(url), url.path.hasPrefix("/player/") else { throw URLError(.badURL) }
        let load = fetch ?? { request in try await CatalogNetwork.data(for: request) }
        let page = catalogPage.flatMap { isAnimeGoProviderPage($0) ? $0 : nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        if let page { request.setValue(page.absoluteString, forHTTPHeaderField: "Referer") }
        var (data, response) = try await load(request)
        if let http = response as? HTTPURLResponse, [500, 502, 503, 504].contains(http.statusCode), let page {
            try Task.checkCancellation()
            var refresh = URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            refresh.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
            let (_, pageResponse) = try await load(refresh)
            guard let pageHTTP = pageResponse as? HTTPURLResponse,
                  let final = pageHTTP.url, isAnimeGoWebsiteOrigin(final),
                  (200..<300).contains(pageHTTP.statusCode) else {
                if let failure = pageResponse as? HTTPURLResponse {
                    throw NSError(domain: "AnimeGo.CatalogPageHTTP", code: failure.statusCode)
                }
                throw URLError(.badServerResponse)
            }
            try Task.checkCancellation()
            (data, response) = try await load(request)
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw NSError(domain: "AnimeGo.HTTP", code: http.statusCode) }
        guard let final = http.url, isAnimeGoWebsiteOrigin(final), final.path == url.path else {
            throw URLError(.redirectToNonExistentLocation)
        }
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard result.status == "success", let content = result.data?.content else {
            throw URLError(.cannotParseResponse)
        }
        return content
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        captures(pattern, in: text).first?.first
    }

    private static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { index in
                guard let range = Range(match.range(at: index), in: text) else { return "" }
                return String(text[range])
            }
        }
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: String(UnicodeScalar(34)))
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}


/// Native adapter for provider-issued Kodik playback data. No domain rewriting,
/// proxy, cached signatures, or retry after an access denial.
enum KodikPlaybackAPI {
    private static let playerHosts: Set<String> = ["kodikplayer.com", "kodik.info", "kodik.biz", "kodik.cc"]

    static func supports(_ url: URL, episode: Int? = nil) -> Bool {
        guard isPlayerOrigin(url) else { return false }
        if url.path.range(of: #"^/(seria|serial|video|episode)/[0-9]+/[A-Za-z0-9_-]+/[0-9]+p/?$"#,
                          options: .regularExpression) != nil { return true }
        guard url.path.range(of: #"^/season/[0-9]+/[A-Za-z0-9_-]+/[0-9]+p/?$"#,
                             options: .regularExpression) != nil,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        func uniqueValue(_ name: String) -> String? {
            let values = query.filter { $0.name == name }
            return values.count == 1 ? values[0].value : nil
        }
        guard uniqueValue("only_episode") == "true", uniqueValue("only_season") == "true",
              let raw = uniqueValue("episode"), let selected = Int(raw), selected > 0 else { return false }
        return episode.map { $0 == selected } ?? true
    }

    /// The season player advertises a direct episode embed in its copy-link field.
    /// Use that same-origin reference to verify the identity returned in vInfo.
    static func videoIdentityURL(in html: String, embed: URL) throws -> URL {
        guard embed.path.hasPrefix("/season/") else { return embed }
        let pattern = #"(?is)<input\b[^>]*\bvalue\s*=\s*['"](https://[^'"<>\s]+)['"][^>]*>"#
        let regex = try NSRegularExpression(pattern: pattern)
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        let urls = Set(matches.compactMap { match -> URL? in
            guard let range = Range(match.range(at: 1), in: html),
                  let url = URL(string: String(html[range])), url.host == embed.host,
                  url.path.hasPrefix("/seria/"), url.query == nil, url.fragment == nil,
                  supports(url) else { return nil }
            return url
        })
        guard urls.count == 1, let canonical = urls.first else {
            throw NSError(domain: "Kodik.VideoIdentityMismatch", code: 6)
        }
        return canonical
    }

    private static func isPlayerOrigin(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil &&
        (url.port == nil || url.port == 443) && playerHosts.contains(url.host?.lowercased() ?? "")
    }

    private struct Links: Decodable {
        struct Item: Decodable { let src: String? }
        let links: [String: [Item]]?
    }

    private static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    static func stream(for reference: PlaybackReference) async throws -> URL {
        try await streamWithMarkers(for: reference).url
    }

    static func streamWithMarkers(for reference: PlaybackReference) async throws -> ResolvedNativeMedia {
        let embed = reference.url
        guard supports(embed), let page = reference.catalogPage,
              isAnimeGoProviderPage(page) || isYummyProviderPage(page) else {
            throw URLError(.unsupportedURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: embed)
        // Use the real catalogue origin, as in the normal cross-origin
        // strict-origin-when-cross-origin referrer policy.
        var origin = URLComponents()
        origin.scheme = page.scheme
        origin.host = page.host
        origin.port = page.port
        origin.path = "/"
        guard let referer = origin.url else { throw URLError(.badURL) }
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        let pageData = try await requestData(request, session: session, origin: embed)
        let playerData = try parsePlayerPage(pageData, embed: embed)
        let scriptURL = playerData.scriptURL
        let fields = try signedFields(playerData.parameters, page: playerData.html, embed: embed)
        var scriptRequest = URLRequest(url: scriptURL)
        scriptRequest.setValue(embed.absoluteString, forHTTPHeaderField: "Referer")
        let scriptData = try await requestData(scriptRequest, session: session, origin: embed)
        guard let script = String(data: scriptData, encoding: .utf8),
              let token = capture(#"\burl\s*:\s*atob\(\s*['"]([A-Za-z0-9+/=]+)['"]\s*\)"#, script),
              let decoded = Data(base64Encoded: token),
              let path = String(data: decoded, encoding: .utf8),
              path.range(of: #"^/[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              let endpoint = URL(string: path, relativeTo: embed)?.absoluteURL else {
            throw NSError(domain: "Kodik.PlayerEndpointUnavailable", code: 2)
        }

        var post = URLRequest(url: endpoint)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.setValue("application/json", forHTTPHeaderField: "Accept")
        post.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        post.setValue(embed.absoluteString, forHTTPHeaderField: "Referer")
        post.setValue("https://" + (embed.host ?? ""), forHTTPHeaderField: "Origin")
        post.httpBody = form(fields).data(using: .utf8)
        let data = try await requestData(post, session: session, origin: embed)
        let streams = try mediaURLs(from: data)
        guard let best = streams.keys.max(), let url = streams[best] else {
            throw NSError(domain: "Kodik.NoNativeHLS", code: 7)
        }
        return ResolvedNativeMedia(url: url, markers: parseSkipMarkers(playerData.html), streamsByQuality: streams)
    }

    /// Parse only timing metadata already present in the successful player page.
    /// Two ordered intervals identify opening and ending. A lone unlabeled
    /// interval is ambiguous and must not trigger an automatic seek.
    static func parseSkipMarkers(_ html: String) -> PlaybackSkipMarkers? {
        guard let raw = capture(#"playerSettings\s*\.\s*skipButton\s*=\s*parseSkipButton\s*\(\s*['"]([0-9:,\s-]+)['"]"#, html) else { return nil }
        func seconds(_ value: Substring) -> Double? {
            let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(parts.count) else { return nil }
            let numbers: [Int] = parts.compactMap { part in Int(String(part)) }
            guard numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }),
                  numbers.dropFirst().allSatisfy({ $0 < 60 }), numbers[0] <= 180 else { return nil }
            return Double(numbers.reduce(0) { $0 * 60 + $1 })
        }
        let segments = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard segments.count == 2 else { return nil }
        let values = segments.compactMap { segment -> PlaybackSegment? in
            let bounds = segment.split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let start = seconds(bounds[0]), let end = seconds(bounds[1]), end > start else { return nil }
            return PlaybackSegment(start: start, stop: end)
        }
        guard values.count == 2, let firstEnd = values[0].stop, let secondStart = values[1].start,
              firstEnd <= secondStart else { return nil }
        return PlaybackSkipMarkers(opening: values[0], ending: values[1])
    }

    /// Separate an actual provider error page from a changed response format.
    /// Never attempt to resolve media from a page that explicitly refuses access.
    static func parsePlayerPage(_ data: Data, embed: URL) throws
        -> (html: String, parameters: [String: String], scriptURL: URL) {
        guard let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            throw NSError(domain: "Kodik.EmptyPlayerResponse", code: 10)
        }
        let visible = html
            .replacingOccurrences(of: #"(?is)<(?:script|style)\b[^>]*>.*?</(?:script|style)\s*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?is)<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)&nbsp;|&#160;"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .lowercased()
        if visible.contains("данной страницы не существует") || visible.contains("page not found") {
            throw NSError(domain: "Kodik.PlayerPageNotFound", code: 404)
        }
        if visible.contains("доступ запрещен") || visible.contains("доступ запрещён") ||
            visible.contains("недоступно в вашем регионе") || visible.contains("access denied") {
            throw NSError(domain: "Kodik.PlayerAccessDenied", code: 403)
        }
        guard let raw = capture(#"(?s)\burlParams\s*=\s*['"](\{.*?\})['"]"#, html),
              let json = raw.data(using: .utf8) else {
            throw NSError(domain: "Kodik.PlayerParametersMissing", code: 11)
        }
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw NSError(domain: "Kodik.PlayerParametersInvalid", code: 12)
        }
        // Additional metadata can contain numbers or booleans. Only actual
        // string fields are used; signature checks still run separately.
        let parameters = object.compactMapValues { $0 as? String }
        guard let scriptPath = capture(#"['"]((?:https://[^/'"]+)?/assets/js/app\.player[^'"]*\.js(?:\?[^'"]*)?)['"]"#, html),
              let scriptURL = URL(string: scriptPath, relativeTo: embed)?.absoluteURL,
              isPlayerOrigin(scriptURL), scriptURL.host == embed.host else {
            throw NSError(domain: "Kodik.PlayerScriptMissing", code: 13)
        }
        return (html, parameters, scriptURL)
    }

    private static func requestData(_ request: URLRequest, session: URLSession, origin: URL) async throws -> Data {
        guard let url = request.url, isPlayerOrigin(url), url.host == origin.host else { throw URLError(.badURL) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw NSError(domain: "Kodik.HTTP", code: http.statusCode) }
        guard let final = http.url, isPlayerOrigin(final), final.host == origin.host else { throw URLError(.redirectToNonExistentLocation) }
        return data
    }

    private static func signedFields(_ values: [String: String], page: String, embed: URL) throws -> [String: String] {
        let keys = ["d", "d_sign", "pd", "pd_sign", "ref", "ref_sign"]
        var result: [String: String] = [:]
        for key in keys {
            guard let value = values[key], !value.isEmpty else { throw NSError(domain: "Kodik.MissingPlayerSignature", code: 3) }
            result[key] = value
        }
        guard let ref = result["ref"]?.removingPercentEncoding, !ref.isEmpty,
              let refURL = URL(string: ref), refURL.scheme == "https",
              result["pd"] == embed.host, refURL.host == result["d"] else {
            throw NSError(domain: "Kodik.InvalidPlayerSignatureContext", code: 4)
        }
        result["ref"] = ref
        for key in ["type", "id", "hash"] {
            guard let value = capture(#"\bvInfo\."# + key + #"\s*=\s*['"]([^'"]+)['"]"#, page) else {
                throw NSError(domain: "Kodik.MissingVideoIdentity", code: 5)
            }
            result[key] = value
        }
        let identityURL = try videoIdentityURL(in: page, embed: embed)
        let parts = identityURL.path.split(separator: "/")
        guard parts.count == 4, result["type"] == String(parts[0]), result["id"] == String(parts[1]),
              result["hash"] == String(parts[2]) else {
            throw NSError(domain: "Kodik.VideoIdentityMismatch", code: 6)
        }
        return result
    }

    private static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return fields.keys.sorted().map { encode($0) + "=" + encode(fields[$0] ?? "") }.joined(separator: "&")
    }

    static func mediaURL(from data: Data) throws -> URL {
        let streams = try mediaURLs(from: data)
        guard let best = streams.keys.max(), let url = streams[best] else {
            throw NSError(domain: "Kodik.NoNativeHLS", code: 7)
        }
        return url
    }

    static func mediaURLs(from data: Data) throws -> [Int: URL] {
        let response = try JSONDecoder().decode(Links.self, from: data)
        var streams: [Int: URL] = [:]
        for (key, items) in (response.links ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let quality = Int(key), quality > 0 else { continue }
            if let url = items.lazy.compactMap(\.src).compactMap({ decodedMedia($0) }).first {
                streams[quality] = url
            }
        }
        return streams
    }

    private static func decodedMedia(_ src: String) -> URL? {
        if let url = validMedia(src) { return url }
        // The provider encodes its response transport; decode only to a
        // recognized HTTPS media URL and never guess a missing link.
        for shift in 0..<26 {
            let bytes = src.utf8.map { value -> UInt8 in
                if (65...90).contains(value) { return UInt8((Int(value) - 65 + shift) % 26 + 65) }
                if (97...122).contains(value) { return UInt8((Int(value) - 97 + shift) % 26 + 97) }
                return value
            }
            var encoded = String(decoding: bytes, as: UTF8.self)
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            guard let decoded = Data(base64Encoded: encoded),
                  let candidate = String(data: decoded, encoding: .utf8),
                  let url = validMedia(candidate) else { continue }
            return url
        }
        return nil
    }

    private static func validMedia(_ raw: String) -> URL? {
        guard let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.path.lowercased().hasSuffix(".m3u8"),
              let host = url.host?.lowercased(),
              ["solodcdn.com", "kodik-storage.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        return url
    }
}
