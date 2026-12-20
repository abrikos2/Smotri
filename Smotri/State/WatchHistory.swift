import Foundation



@MainActor
@Observable
final class WatchHistory {
    static let shared = WatchHistory()
    private let key = "watchProgress.v1"
    private let resetKey = "watchProgress.localReset.v1"
    private var resetDates: [String: Double]
    private let hiddenKey = "watchProgress.hidden.v1"
    private var hiddenDates: [String: Double]
    private let episodeResetKey = "watchProgress.episodeReset.v1"
    private var episodeResetDates: [String: Double]
    private let defaults: UserDefaults?
    private(set) var entries: [WatchProgress]
    private(set) var syncError: String?
    private(set) var syncing = false
    private var providerErrors: [String: String] = [:]
    var historyError: String? {
        let errors = [syncError].compactMap { $0 } + providerErrors.values.sorted()
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
    private var batching = false
    private var uploads: [PlaybackProviderID: Task<Void, Never>] = [:]
    private var animeObservations: [Int: (episode: String, second: Double, checked: Date)] = [:]
    private var animeRevision: Int?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        resetDates = defaults?.dictionary(forKey: resetKey) as? [String: Double] ?? [:]
        hiddenDates = defaults?.dictionary(forKey: hiddenKey) as? [String: Double] ?? [:]
        episodeResetDates = defaults?.dictionary(forKey: episodeResetKey) as? [String: Double] ?? [:]
        if let data = defaults?.data(forKey: key),
           let saved = try? JSONDecoder().decode([WatchProgress].self, from: data) {
            entries = saved
        } else {
            entries = []
        }
    }

    func syncAll() async {
        while syncing {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        syncing = true
        defer { syncing = false }
        providerErrors = providerErrors.filter { $0.key.hasSuffix(".upload") }
        syncError = nil
        async let liberty: Void = syncFromAniLiberty()
        async let yummy: Void = importHistory(.yummy)
        async let anime: Void = importHistory(.animeGo)
        _ = await (liberty, yummy, anime)
    }

    private func importHistory(_ provider: PlaybackProviderID) async {
        do {
            let remote: [WatchProgress]
            switch provider {
            case .yummy where YummyAnime.shared.isSignedIn && YummyAnime.shared.hasKey:
                remote = try await YummyAnime.shared.watchHistory()
            case .animeGo where AnimeGoAccount.shared.hasSession:
                let account = AnimeGoAccount.shared
                let rows = try await account.watchHistory()
                if animeRevision != account.revision {
                    animeObservations.removeAll()
                    animeRevision = account.revision
                }
                remote = observedAnimeProgress(rows, now: Date())
            default: return
            }
            try Task.checkCancellation()
            mergeRemote(remote)
        } catch {
            if !Task.isCancelled {
                providerErrors[provider.rawValue] = "\(provider.rawValue) · \(error.localizedDescription)"
            }
        }
    }

    // AnimeGo gives no date. A changed server position between two checks
    // can supersede an older local one, but never a seek since the last check.
    func observedAnimeProgress(_ rows: [WatchProgress], now: Date) -> [WatchProgress] {
        rows.enumerated().map { index, value in
            var row = value
            let previous = animeObservations[row.id]
            animeObservations[row.id] = (row.episodeID, row.position, now)
            if let previous, previous.episode != row.episodeID || previous.second != row.position,
               (progress(for: row.id)?.updatedAt ?? .distantPast) <= previous.checked,
               previous.checked.timeIntervalSince1970 > (resetDates[String(row.id)] ?? 0),
               previous.checked.timeIntervalSince1970 > (hiddenDates[String(row.id)] ?? 0) {
                row.updatedAt = now.addingTimeInterval(-Double(index) / 1000)
            }
            return row
        }
    }

    func mergeRemote(_ remote: [WatchProgress]) {
        batching = true
        defer {
            batching = false
            entries.sort { $0.updatedAt > $1.updatedAt }
            persist()
        }
        for var record in remote.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let id = record.releaseID
            let timestamp = record.updatedAt.timeIntervalSince1970
            if let reset = resetDates[String(id)], timestamp <= reset { continue }
            if let reset = episodeResetDates[episodeResetID(releaseID: id, episodeID: record.episodeID)], timestamp <= reset { continue }
            if var local = progress(for: id) {
                // AnimeGo exposes only relative order. Never overwrite dated local progress.
                if local.updatedAt >= record.updatedAt && local.updatedAt.timeIntervalSince1970 > 0 {
                    if local.remotePath == nil, let path = record.remotePath {
                        local.remotePath = path
                        save(local, restoreVisibility: false)
                    }
                    guard local.position(for: record.episodeID) == nil else { continue }
                    var positions = local.episodePositions ?? [:]
                    positions[record.episodeID] = record.position(for: record.episodeID)
                    local.episodePositions = positions
                    local.completedEpisodeIDs += record.completedEpisodeIDs.filter { !local.completedEpisodeIDs.contains($0) }
                    record = local
                } else {
                    record.voice = local.voice
                    record.completedEpisodeIDs += local.completedEpisodeIDs.filter { !record.completedEpisodeIDs.contains($0) && $0 != record.episodeID }
                }
            }
            save(record, restoreVisibility: false)
        }
    }

    func upload(option: PlaybackOption, seconds: Double, duration: Double, watched: Bool) {
        guard self === WatchHistory.shared, let destination = HistoryDestination(option),
              seconds.isFinite, seconds >= 1, seconds < Double(Int.max) else { return }
        if case .liberty(let id) = destination {
            uploadToAniLiberty(episodeID: id, time: seconds, watched: watched)
            return
        }
        guard duration.isFinite, duration > 0, duration < Double(Int.max) else { return }
        let yummy = YummyAnime.shared
        let anime = AnimeGoAccount.shared
        let yVersion = yummy.revision
        let aVersion = anime.revision
        let date = Int(Date().timeIntervalSince1970)
        let previous = uploads[option.providerID]
        uploads[option.providerID] = Task {
            await previous?.value
            let key = option.providerID.rawValue
            do {
                switch destination {
                case .yummy(let video) where yummy.isSignedIn && yummy.hasKey && yVersion == yummy.revision:
                    try await yummy.uploadWatch(video: video, time: Int(seconds), duration: Int(duration), date: date)
                case let .animeGo(id, episode, translation) where anime.hasSession && aVersion == anime.revision:
                    try await anime.uploadWatch(anime: id, episode: episode, translation: translation, time: Int(seconds), duration: Int(duration))
                default: return
                }
                providerErrors[key + ".upload"] = nil
            } catch {
                providerErrors[key + ".upload"] = "Не удалось сохранить прогресс \(key) · \(error.localizedDescription)"
            }
        }
    }

    func restore(_ title: WatchHistoryTitle) {
        for record in title.records { hiddenDates.removeValue(forKey: String(record.releaseID)) }
        defaults?.set(hiddenDates, forKey: hiddenKey)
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

            guard !Task.isCancelled, AniLibertyAccount.shared.token == token else { return }
            let formatter = ISO8601DateFormatter()
            batching = true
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
                    save(merged, restoreVisibility: false)
                } else {
                    save(WatchProgress(releaseID: release.id, title: release.name.main,
                                       poster: release.poster?.src, episodeID: episode.id,
                                       episodeNumber: episode.ordinal, position: item.time,
                                       duration: episode.duration ?? 0, voice: local?.voice,
                                       completedEpisodeIDs: completed, updatedAt: date), restoreVisibility: false)
                }
            }
            batching = false
            entries.sort { $0.updatedAt > $1.updatedAt }
            persist()
            syncError = nil
        } catch {
            guard !Task.isCancelled else { return }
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
        let previous = uploads[.aniLiberty]
        uploads[.aniLiberty] = Task {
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
                providerErrors["AniLiberty.upload"] = nil
            } catch {
                providerErrors["AniLiberty.upload"] = "Не удалось сохранить прогресс AniLiberty: \(error.localizedDescription)"
            }
        }
    }

    func progress(for releaseID: Int) -> WatchProgress? {
        entries.first { $0.releaseID == releaseID }
    }

    var visibleTitles: [WatchHistoryTitle] {
        WatchHistoryTitle.group(entries).filter { title in
            title.records.contains { hiddenDates[String($0.releaseID)] == nil }
        }
    }

    func hide(_ title: WatchHistoryTitle) {
        let now = Date().timeIntervalSince1970
        for record in title.records {
            hiddenDates[String(record.releaseID)] = max(now, record.updatedAt.timeIntervalSince1970)
        }
        defaults?.set(hiddenDates, forKey: hiddenKey)
    }

    func save(_ progress: WatchProgress, restoreVisibility: Bool = true) {
        var merged = progress
        let previous = self.progress(for: progress.releaseID)
        merged.genreNames = progress.genreNames ?? previous?.genreNames
        merged.remotePath = progress.remotePath ?? previous?.remotePath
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
        let id = String(progress.releaseID)
        if let hidden = hiddenDates[id], restoreVisibility || progress.updatedAt.timeIntervalSince1970 > hidden {
            hiddenDates.removeValue(forKey: id)
            defaults?.set(hiddenDates, forKey: hiddenKey)
        }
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
        if hiddenDates.removeValue(forKey: String(releaseID)) != nil {
            defaults?.set(hiddenDates, forKey: hiddenKey)
        }
        resetDates[String(releaseID)] = Date().timeIntervalSince1970
        let prefix = "\(releaseID):"
        episodeResetDates = episodeResetDates.filter { !$0.key.hasPrefix(prefix) }
        defaults?.set(episodeResetDates, forKey: episodeResetKey)
        defaults?.set(resetDates, forKey: resetKey)
        persist()
    }

    private func persist() {
        guard !batching else { return }
        if let data = try? JSONEncoder().encode(entries) {
            defaults?.set(data, forKey: key)
        }
    }
}
