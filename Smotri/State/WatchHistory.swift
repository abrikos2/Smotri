import Foundation



@MainActor
@Observable
final class WatchHistory {
    static let shared = WatchHistory()
    private let key = "watchProgress.v1"
    private let resetKey = "watchProgress.localReset.v1"
    private var resetDates: [String: Double]
    private let episodeResetKey = "watchProgress.episodeReset.v1"
    private var episodeResetDates: [String: Double]
    private let defaults: UserDefaults?
    private(set) var entries: [WatchProgress]
    private(set) var syncError: String?
    private var uploadTask: Task<Void, Never>?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        resetDates = defaults?.dictionary(forKey: resetKey) as? [String: Double] ?? [:]
        episodeResetDates = defaults?.dictionary(forKey: episodeResetKey) as? [String: Double] ?? [:]
        if let data = defaults?.data(forKey: key),
           let saved = try? JSONDecoder().decode([WatchProgress].self, from: data) {
            entries = saved
        } else {
            entries = []
        }
    }

    func syncFromAniLiberty() async {
        guard let token = AniLibertyAccount.shared.token else { return }
        struct Page: Decodable {
            struct Entry: Decodable {
                struct Episode: Decodable {
                    struct Release: Decodable {
                        struct Name: Decodable { let main: String }
                        struct Poster: Decodable { let src: String? }
                        let id: Int
                        let name: Name
                        let poster: Poster?
                    }
                    let id: String
                    let ordinal: Double
                    let duration: Double?
                    let release: Release
                }
                let time: Double
                let isWatched: Bool
                let updatedAt: String
                let releaseEpisode: Episode
                enum CodingKeys: String, CodingKey {
                    case time
                    case isWatched = "is_watched"
                    case updatedAt = "updated_at"
                    case releaseEpisode = "release_episode"
                }
            }
            struct Meta: Decodable {
                struct Pagination: Decodable {
                    let totalPages: Int
                    enum CodingKeys: String, CodingKey { case totalPages = "total_pages" }
                }
                let pagination: Pagination
            }
            let data: [Entry]
            let meta: Meta
        }

        do {
            var pageNumber = 1
            var remote: [Page.Entry] = []
            repeat {
                guard let url = URL(string: "https://api.anilibria.app/api/v1/accounts/users/me/views/history?page=\(pageNumber)&limit=50") else { throw URLError(.badURL) }
                var request = URLRequest(url: url)
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                let page = try JSONDecoder().decode(Page.self, from: data)
                remote.append(contentsOf: page.data)
                if pageNumber >= page.meta.pagination.totalPages { break }
                pageNumber += 1
            } while pageNumber <= 100

            guard AniLibertyAccount.shared.token == token else { return }
            let formatter = ISO8601DateFormatter()
            for item in remote {
                let episode = item.releaseEpisode
                let release = episode.release
                let date = formatter.date(from: item.updatedAt) ?? .distantPast
                // A local reset must not be undone by an older account history entry.
                if let reset = resetDates[String(release.id)], date.timeIntervalSince1970 <= reset { continue }
                if let reset = episodeResetDates[episodeResetID(releaseID: release.id, episodeID: episode.id)],
                   date.timeIntervalSince1970 <= reset { continue }
                let local = progress(for: release.id)
                var completed = local?.completedEpisodeIDs ?? []
                if item.isWatched && !completed.contains(episode.id) { completed.append(episode.id) }
                if let local, local.updatedAt >= date {
                    var merged = local
                    merged.completedEpisodeIDs = completed
                    if merged.position(for: episode.id) == nil {
                        var positions = merged.episodePositions ?? [:]
                        positions[episode.id] = EpisodeWatchPosition(position: item.time, duration: episode.duration ?? 0)
                        merged.episodePositions = positions
                    }
                    save(merged)
                } else {
                    save(WatchProgress(releaseID: release.id, title: release.name.main,
                                       poster: release.poster?.src, episodeID: episode.id,
                                       episodeNumber: episode.ordinal, position: item.time,
                                       duration: episode.duration ?? 0, voice: local?.voice,
                                       completedEpisodeIDs: completed, updatedAt: date))
                }
            }
            entries.sort { $0.updatedAt > $1.updatedAt }
            persist()
            syncError = nil
        } catch {
            syncError = "Не удалось загрузить историю AniLiberty: \(error.localizedDescription)"
        }
    }

    func uploadToAniLiberty(episodeID: String, time: Double, watched: Bool) {
        guard let token = AniLibertyAccount.shared.token, time > 0 else { return }
        struct Timecode: Encodable {
            let releaseEpisodeID: String
            let time: Double
            let isWatched: Bool
            enum CodingKeys: String, CodingKey {
                case releaseEpisodeID = "release_episode_id"
                case time
                case isWatched = "is_watched"
            }
        }
        let previous = uploadTask
        uploadTask = Task {
            await previous?.value
            guard AniLibertyAccount.shared.token == token,
                  let url = URL(string: "https://api.anilibria.app/api/v1/accounts/users/me/views/timecodes") else { return }
            do {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode([Timecode(releaseEpisodeID: episodeID, time: time, isWatched: watched)])
                let (_, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                syncError = nil
            } catch {
                syncError = "Не удалось сохранить прогресс AniLiberty: \(error.localizedDescription)"
            }
        }
    }

    func progress(for releaseID: Int) -> WatchProgress? {
        entries.first { $0.releaseID == releaseID }
    }

    func save(_ progress: WatchProgress) {
        var merged = progress
        let previous = self.progress(for: progress.releaseID)
        merged.titleYear = progress.titleYear ?? previous?.titleYear
        merged.shikimoriID = progress.shikimoriID ?? previous?.shikimoriID
        var positions = previous?.episodePositions ?? [:]
        if let previous {
            positions[previous.episodeID] = previous.position(for: previous.episodeID)
        }
        for (id, position) in progress.episodePositions ?? [:] { positions[id] = position }
        positions[progress.episodeID] = EpisodeWatchPosition(position: progress.position, duration: progress.duration)
        merged.episodePositions = positions
        entries.removeAll { $0.releaseID == progress.releaseID }
        entries.insert(merged, at: 0)
        persist()
    }

    private func episodeResetID(releaseID: Int, episodeID: String) -> String {
        "\(releaseID):\(episodeID)"
    }

    /// Start a new viewing of a completed episode without touching other episodes.
    func restartCompletedEpisode(releaseID: Int, episodeID: String, episodeNumber: Double) {
        guard var progress = progress(for: releaseID), progress.isCompleted(episodeID) else { return }
        var positions = progress.episodePositions ?? [:]
        if let previous = progress.position(for: progress.episodeID) {
            positions[progress.episodeID] = previous
        }
        let duration = progress.position(for: episodeID)?.duration ?? 0
        positions[episodeID] = EpisodeWatchPosition(position: 0, duration: duration)
        progress.completedEpisodeIDs.removeAll { $0 == episodeID }
        progress.episodePositions = positions
        progress.episodeID = episodeID
        progress.episodeNumber = episodeNumber
        progress.position = 0
        progress.duration = duration
        progress.updatedAt = Date()
        episodeResetDates[episodeResetID(releaseID: releaseID, episodeID: episodeID)] = progress.updatedAt.timeIntervalSince1970
        defaults?.set(episodeResetDates, forKey: episodeResetKey)
        save(progress)
    }

    /// Reset only Smotri's local progress. Do not delete the user's server history.
    func reset(releaseID: Int) {
        entries.removeAll { $0.releaseID == releaseID }
        resetDates[String(releaseID)] = Date().timeIntervalSince1970
        let prefix = "\(releaseID):"
        episodeResetDates = episodeResetDates.filter { !$0.key.hasPrefix(prefix) }
        defaults?.set(episodeResetDates, forKey: episodeResetKey)
        defaults?.set(resetDates, forKey: resetKey)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults?.set(data, forKey: key)
        }
    }
}
