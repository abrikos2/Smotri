import Foundation

enum HistoryDestination: Equatable, Codable, Hashable {
    case liberty(String)
    case yummy(Int)
    case animeGo(anime: Int, episode: Int?, translation: Int?)

    init?(_ option: PlaybackOption) {
        let parts = option.id.split(separator: ":")
        guard parts.count >= 2 else { return nil }
        switch (option.providerID, parts[0]) {
        case (.aniLiberty, "aniliberty"):
            guard UUID(uuidString: String(parts[1])) != nil else { return nil }
            self = .liberty(String(parts[1]))
        case (.yummy, "yummy"):
            guard let video = Int(parts[1]), video > 0 else { return nil }
            self = .yummy(video)
        case (.animeGo, "animego"):
            guard let anime = Int(parts[1]), anime > 0 else { return nil }
            self = .animeGo(anime: anime, episode: option.remoteEpisode, translation: option.remoteTranslation)
        default: return nil
        }
    }
}

extension YummyAnime {
    struct Watch: Decodable {
        let anime_id: Int
        let title: String
        let anime_url: String?
        let poster: YummyTitle.Poster?
        let ep_title: String?
        let date: Double
        let end_time: Double
        let duration: Double

        var progress: WatchProgress? {
            guard anime_id > 0, let ep_title, let number = Int(ep_title), number > 0,
                  duration > 0, end_time >= 0, date > 0 else { return nil }
            let episode = "yummy:episode:\(number)"
            let image = poster?.medium ?? poster?.fullsize
            return WatchProgress(releaseID: Int.min + anime_id, title: title,
                poster: image.map { $0.hasPrefix("//") ? "https:" + $0 : $0 },
                episodeID: episode, episodeNumber: Double(number), position: min(end_time, duration),
                duration: duration, completedEpisodeIDs: end_time >= duration * 0.9 ? [episode] : [],
                updatedAt: Date(timeIntervalSince1970: date), source: "YummyAnime", sourceID: String(anime_id),
                remotePath: anime_url)
        }
    }

    func watchHistory() async throws -> [WatchProgress] {
        struct Page: Decodable { let response: [Watch]? }
        let version = revision
        var results = [WatchProgress]()
        struct RowKey: Hashable {
            let anime: Int
            let episode: String?
            let date: Double
            let position: Double
        }
        var seen = Set<RowKey>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page: Page = try await authenticatedRequest(path: "/video/watch-history?limit=100&offset=\(offset)")
            guard revision == version else { throw CancellationError() }
            guard let rows = page.response else { throw URLError(.badServerResponse) }
            let previousCount = seen.count
            for row in rows {
                let key = RowKey(anime: row.anime_id, episode: row.ep_title, date: row.date, position: row.end_time)
                if seen.insert(key).inserted, let progress = row.progress { results.append(progress) }
            }
            if rows.count < 100 || seen.count == previousCount { break }
            offset += rows.count
        }
        return results
    }

    func uploadWatch(video: Int, time: Int, duration: Int, date: Int) async throws {
        struct Result: Decodable { let response: Bool }
        let body = try JSONEncoder().encode(["time": time, "duration": duration, "date": date])
        let result: Result = try await authenticatedRequest(path: "/video/\(video)", method: "PUT", body: body)
        guard result.response else { throw URLError(.badServerResponse) }
    }
}

extension AnimeGoAccount {
    static func parseContinueWatching(_ html: String) -> [WatchProgress] {
        func clock(_ value: String) -> Int? {
            let parts = value.split(separator: ":")
            guard (2...3).contains(parts.count), parts.allSatisfy({ (1...3).contains($0.count) && Int($0) != nil }) else { return nil }
            guard parts.dropFirst().allSatisfy({ (Int($0) ?? 60) < 60 && $0.count == 2 }) else { return nil }
            return parts.reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        }
        return html.components(separatedBy: "data-continue-watching-target=\"slide\"").dropFirst().enumerated().compactMap { index, fragment in
            let card = String(fragment.prefix(12000))
            func capture(_ pattern: String) -> String? {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: card, range: NSRange(card.startIndex..., in: card)),
                      let range = Range(match.range(at: 1), in: card) else { return nil }
                return String(card[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let path = capture(#"href="(/anime/[a-zA-Z0-9_-]+-\d+)#player""#),
                  let id = path.split(separator: "-").last.flatMap({ Int($0) }), id > 0,
                  let name = capture(#"cw__title">\s*([^<]+)"#),
                  let episode = capture(#"cw__episode[^>]*>[^<\d]*(\d+)"#).flatMap(Int.init), episode > 0,
                  let raw = capture(#"cw__time[^>]*>([^<]+)"#) else { return nil }
            let times = raw.components(separatedBy: "/").compactMap { clock($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard times.count == 2, times[1] > 0 else { return nil }
            let key = String(episode)
            return WatchProgress(releaseID: -id, title: name.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\""),
                poster: capture(#"<img[^>]*\b(?:data-)?src\s*=\s*["'](https://img\.animego\.me/(?:v/\d+x\d+/)?anime/[^"'\s]+)["']"#)?.replacingOccurrences(of: "&amp;", with: "&"), episodeID: key, episodeNumber: Double(episode),
                position: Double(min(times[0], times[1])), duration: Double(times[1]),
                completedEpisodeIDs: Double(times[0]) >= 0.9 * Double(times[1]) ? [key] : [],
                updatedAt: .distantPast, remoteOrder: index, source: "AnimeGo", sourceID: String(id), remotePath: path)
        }
    }

    func watchHistory() async throws -> [WatchProgress] {
        let version = revision
        let (data, response) = try await data(for: URLRequest(url: URL(string: "https://animego.me/")!))
        guard version == revision else { throw CancellationError() }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8), html.contains("href=\"/profile/\"") else {
            throw URLError(.userAuthenticationRequired)
        }
        return Self.parseContinueWatching(html)
    }

    func uploadWatch(anime: Int, episode: Int?, translation: Int?, time: Int, duration: Int) async throws {
        var request = URLRequest(url: URL(string: "https://animego.me/video/progress")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://animego.me", forHTTPHeaderField: "Origin")
        let fields: [String: Int?] = ["animeId": anime, "episodeId": episode, "translationId": translation,
                                      "currentTime": time, "duration": duration]
        request.httpBody = try JSONEncoder().encode(fields)
        let version = revision
        let (data, response) = try await data(for: request)
        guard version == revision else { throw CancellationError() }
        if let status = (response as? HTTPURLResponse)?.statusCode, [401, 403].contains(status) {
            throw URLError(.userAuthenticationRequired)
        }
        guard let http = response as? HTTPURLResponse, http.url == request.url, (200..<300).contains(http.statusCode),
              http.mimeType != "text/html" || data.isEmpty else { throw URLError(.badServerResponse) }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["success"] as? Bool == false {
            throw URLError(.badServerResponse)
        }
    }
}

extension PlaybackOption {
    // CVH playlist IDs are private to the upstream player. Only use a catalog
    // video with an unambiguous matching dub for this exact episode.
    func historyOption(in options: [PlaybackOption]) -> PlaybackOption {
        let parts = id.split(separator: ":")
        guard providerID == .yummy, parts.count == 3, parts[0] == "cvh", let number = Int(parts[1]), number > 0,
              let identity = dubbingIdentity(studio) else { return self }
        return uniqueMatch(options, where: {
            $0.providerID == .yummy && $0.id.hasPrefix("yummy:") && $0.yummyEpisode == number && dubbingIdentity($0.studio) == identity
        }) ?? self
    }
}

extension AniLibertyAccount {
    func uploadWatch(episodeID: String, time: Double, watched: Bool) async throws {
        struct Timecode: Encodable {
            let release_episode_id: String
            let time: Double
            let is_watched: Bool
        }
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let url = URL(string: "https://api.anilibria.app/api/v1/accounts/users/me/views/timecodes")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([Timecode(release_episode_id: episodeID, time: time, is_watched: watched)])
        let (_, response) = try await session.data(for: request)
        guard token == self.token else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403].contains(http.statusCode) { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(http.statusCode), http.mimeType != "text/html" else { throw URLError(.badServerResponse) }
    }
}
