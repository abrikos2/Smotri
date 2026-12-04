import Foundation

struct AnimeGoVoice: Identifiable, Equatable {
    let name: String
    let embedURL: URL
    var source: String = "AnimeGo"
    var id: String { source + name + embedURL.absoluteString }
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
        let buttons = captures(#"<button\b([^>]*data-player="[^"]+"[^>]*)>"#, in: html)
        var seen = Set<String>()
        return buttons.compactMap { parts in
            let tag = parts[0]
            guard first(#"data-provider-title="([^"]+)""#, in: tag) == "AniBoom",
                  let name = first(#"data-translation-title="([^"]+)""#, in: tag).map(decode),
                  let raw = first(#"data-player="([^"]+)""#, in: tag).map(decode),
                  let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
                  url.scheme == "https",
                  ["aniboom.one", "aniboom.tv"].contains(url.host ?? ""),
                  seen.insert(name + "|" + url.absoluteString).inserted else { return nil }
            return AnimeGoVoice(name: name, embedURL: url)
        }
    }

    static func stream(for voice: AnimeGoVoice) async throws -> URL {
        var request = URLRequest(url: voice.embedURL)
        request.setValue("https://animego.org/", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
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
        guard let url = URL(string: "https://animego.org" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await URLSession.shared.data(for: request)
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
