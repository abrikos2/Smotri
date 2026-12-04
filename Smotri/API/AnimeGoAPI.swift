import Foundation

struct AnimeGoVoice: Identifiable, Equatable {
    let name: String
    let embedURL: URL
    var source: String = "AnimeGo"
    var playerName: String = "AniBoom"
    var supportsNative: Bool {
        playerName.caseInsensitiveCompare("AniBoom") == .orderedSame &&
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

    static func episodes(animeID: String) async throws -> [Int] {
        var numbers: [Int] = []
        for page in 0..<20 {
            let html = try await playerHTML("/player/\(animeID)/episodes?page=\(page)")
            let found = captures(#"data-episode-number="(\d+)""#, in: html)
                .compactMap { $0.first.flatMap(Int.init) }
            guard !found.isEmpty else { break }
            numbers.append(contentsOf: found)
            if found.count < 100 { break }
        }
        return Array(Set(numbers)).sorted()
    }

    static func voices(animeID: String, episode: Int) async throws -> [AnimeGoVoice] {
        let path: String
        if episode == 1 {
            path = "/player/\(animeID)"
        } else {
            let page = max(0, (episode - 1) / 100)
            let html = try await playerHTML("/player/\(animeID)/episodes?page=\(page)")
            let pattern = #"data-episode-number="(\d+)"[\s\S]*?data-episode="(\d+)""#
            let entries = captures(pattern, in: html)
            guard let id = entries.first(where: { Int($0[0]) == episode })?[1] else { return [] }
            path = "/player/videos/\(id)"
        }
        let html = try await playerHTML(path)
        return parseVoices(html)
    }

    /// Keep every provider's advertised voice, but don't treat unsupported
    /// embeds as direct media URLs or route them through AniBoom's resolver.
    static func parseVoices(_ html: String) -> [AnimeGoVoice] {
        let buttons = captures(#"(?is)<button\b([^>]*)>"#, in: html)
        var seen = Set<String>()
        func attribute(_ name: String, _ tag: String) -> String? {
            first(#"(?i)(?:^|\s)"# + name + #"\s*=\s*["']([^"']+)["']"#, in: tag).map(decode)
        }
        return buttons.compactMap { parts in
            let tag = parts[0]
            guard let provider = attribute("data-provider-title", tag),
                  let name = attribute("data-translation-title", tag),
                  let raw = attribute("data-player", tag),
                  let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
                  url.scheme?.lowercased() == "https", url.host != nil,
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443,
                  !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let voice = AnimeGoVoice(name: name, embedURL: url, playerName: provider)
            return seen.insert(voice.id).inserted ? voice : nil
        }
    }

    static func stream(for voice: AnimeGoVoice) async throws -> URL {
        guard voice.supportsNative else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: voice.embedURL)
        request.setValue("https://animego.me/", forHTTPHeaderField: "Referer")
        let (data, response) = try await CatalogNetwork.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let page = String(data: data, encoding: .utf8),
              let raw = first(#"<video[^>]*data-parameters="([^"]+)""#, in: page),
              let json = decode(raw).data(using: .utf8) else { throw URLError(.cannotParseResponse) }
        let parameters = try JSONDecoder().decode(VideoParameters.self, from: json)
        guard let hls = parameters.hls?.data(using: .utf8) else { throw URLError(.resourceUnavailable) }
        let stream = try JSONDecoder().decode(HLS.self, from: hls)
        guard let url = URL(string: stream.src), url.scheme == "https" else { throw URLError(.badURL) }
        return url
    }

    private static func playerHTML(_ path: String) async throws -> String {
        guard let url = URL(string: "https://animego.me" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await CatalogNetwork.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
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
