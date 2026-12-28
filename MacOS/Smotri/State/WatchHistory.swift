import Foundation



@MainActor
@Observable
final class WatchHistory {
    static let shared = WatchHistory(accounts: HistoryAccounts(liberty: .shared, yummy: .shared, anime: .shared))
    private let accounts: HistoryAccounts?
    let outbox: HistoryOutbox?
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
        let errors = [syncError].compactMap { $0 } + providerErrors.values.sorted() + (outbox?.errors.values.sorted() ?? [])
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
    private var batching = false
    private var animeObservations: [Int: (episode: String, second: Double, checked: Date)] = [:]
    private var animeRevision: Int?

    init(defaults: UserDefaults? = .standard, accounts: HistoryAccounts? = nil) {
        self.accounts = accounts
        outbox = accounts.map { HistoryOutbox(accounts: $0, defaults: defaults) }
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
        removePreviousAccountImports()
        repairRepeatedImports()
    }

    // AniLiberty can refresh updated_at for an old episode without changing
    // the watch position. Its positions are rounded to hundredths of a second.
    private func repeatsPosition(_ remote: WatchProgress, in saved: WatchProgress) -> Bool {
        guard remote.releaseID > 0, remote.id == saved.id,
              let position = saved.position(for: remote.episodeID) else { return false }
        return abs(position.position - remote.position) < 0.01 &&
            saved.isCompleted(remote.episodeID) == remote.isCompleted(remote.episodeID)
    }

    private func repairRepeatedImports() {
        var changed = false
        for index in entries.indices {
            let imported = entries[index]
            guard imported.releaseID > 0, imported.importSession != nil,
                  let data = imported.localBeforeImport,
                  let local = try? JSONDecoder().decode(WatchProgress.self, from: data),
                  imported.updatedAt > local.updatedAt, repeatsPosition(imported, in: local) else { continue }
            // Keep other imported episodes and account provenance intact.
            var repaired = imported
            repaired.updatedAt = local.updatedAt
            repaired.episodeID = local.episodeID
            repaired.episodeNumber = local.episodeNumber
            repaired.position = local.position
            repaired.duration = local.duration
            repaired.voice = local.voice
            var positions = local.episodePositions ?? [:]
            positions.merge(imported.episodePositions ?? [:]) { _, remote in remote }
            positions[local.episodeID] = local.position(for: local.episodeID)
            repaired.episodePositions = positions
            repaired.completedEpisodeIDs += local.completedEpisodeIDs.filter { !imported.isCompleted($0) }
            entries[index] = repaired
            changed = true
        }
        if changed {
            entries.sort(by: WatchProgress.moreRecent)
            persist()
        }
    }

    private func removePreviousAccountImports() {
        guard let accounts else { return }
        let sessions = Set([accounts.liberty.sessionID, accounts.yummy.sessionID, accounts.anime.sessionID].compactMap { $0 })
        guard entries.contains(where: { $0.importSession.map { !sessions.contains($0) } ?? false }) else { return }
        entries = entries.compactMap { entry in
            guard let session = entry.importSession, !sessions.contains(session) else { return entry }
            return entry.localBeforeImport.flatMap { try? JSONDecoder().decode(WatchProgress.self, from: $0) }
        }.sorted(by: WatchProgress.moreRecent)
        persist()
    }

    func syncAll() async {
        while syncing {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        syncing = true
        defer { syncing = false }
        providerErrors.removeAll()
        removePreviousAccountImports()
        for provider in [PlaybackProviderID.aniLiberty, .yummy, .animeGo] where accounts?.session(provider) == nil {
            outbox?.reconcile(provider, remote: [])
        }
        syncError = nil
        async let liberty: Void = syncFromAniLiberty()
        async let yummy: Void = importHistory(.yummy)
        async let anime: Void = importHistory(.animeGo)
        _ = await (liberty, yummy, anime)
    }

    private func importHistory(_ provider: PlaybackProviderID) async {
        guard let accounts else { return }
        let currentSession = accounts.session(provider)
        do {
            let remote: [WatchProgress]
            switch provider {
            case .yummy where accounts.yummy.isSignedIn && accounts.yummy.hasKey:
                remote = try await accounts.yummy.watchHistory()
            case .animeGo where accounts.anime.hasSession:
                let account = accounts.anime
                let rows = try await account.watchHistory()
                if animeRevision != account.revision {
                    animeObservations.removeAll()
                    animeRevision = account.revision
                }
                remote = observedAnimeProgress(rows, now: Date())
            default: return
            }
            try Task.checkCancellation()
            guard currentSession == accounts.session(provider) else { return }
            outbox?.reconcile(provider, remote: remote)
            mergeRemote(remote, session: currentSession)
        } catch {
            if !Task.isCancelled, !(error is CancellationError), currentSession == accounts.session(provider) {
                providerErrors[provider.rawValue] = "\(provider.rawValue) · \(error.localizedDescription)"
            }
        }
    }

    // AnimeGo gives no date. A changed server position between two checks
    // can supersede an older local one, but never a seek since the last check.
    func observedAnimeProgress(_ rows: [WatchProgress], now: Date) -> [WatchProgress] {
        rows.map { value in
            var row = value
            let previous = animeObservations[row.id]
            animeObservations[row.id] = (row.episodeID, row.position, now)
            if let previous, previous.episode != row.episodeID || previous.second != row.position,
               (progress(for: row.id)?.orderingDate ?? .distantPast) <= previous.checked,
               previous.checked.timeIntervalSince1970 > (resetDates[String(row.id)] ?? 0),
               hiddenDates[String(row.id)] == nil, resetDates[String(row.id)] == nil,
               episodeResetDates[episodeResetID(releaseID: row.id, episodeID: row.episodeID)] == nil {
                row.observedAt = now
            }
            return row
        }
    }

    func mergeRemote(_ remote: [WatchProgress], session: String? = nil) {
        batching = true
        defer {
            batching = false
            entries.sort(by: WatchProgress.moreRecent)
            persist()
        }
        for var record in remote.sorted(by: WatchProgress.moreRecent) {
            let id = record.releaseID
            let timestamp = record.updatedAt.timeIntervalSince1970
            if let reset = resetDates[String(id)], timestamp <= reset { continue }
            if let reset = episodeResetDates[episodeResetID(releaseID: id, episodeID: record.episodeID)], timestamp <= reset { continue }
            let existing = progress(for: id)
            if var local = existing {
                if repeatsPosition(record, in: local) {
                    if local.poster == nil, let poster = record.poster {
                        local.poster = poster
                        save(local, restoreVisibility: false)
                    }
                    continue
                }
                // AnimeGo exposes only relative order. Never overwrite dated local progress.
                if local.orderingDate >= record.orderingDate && local.orderingDate.timeIntervalSince1970 > 0 {
                    if (local.remotePath == nil && record.remotePath != nil) || (local.poster == nil && record.poster != nil) {
                        local.remotePath = local.remotePath ?? record.remotePath
                        local.poster = local.poster ?? record.poster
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
            if let session {
                record.importSession = session
                if let existing, existing.importSession == nil {
                    record.localBeforeImport = try? JSONEncoder().encode(existing)
                } else {
                    record.localBeforeImport = existing?.localBeforeImport
                }
            }
            save(record, restoreVisibility: false)
        }
    }

    func restore(_ title: WatchHistoryTitle) {
        for record in title.records { hiddenDates.removeValue(forKey: String(record.releaseID)) }
        defaults?.set(hiddenDates, forKey: hiddenKey)
    }

    func syncFromAniLiberty() async {
        guard let account = accounts?.liberty, let token = account.token else { return }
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
            var seen = Set<String>()
            repeat {
                try Task.checkCancellation()
                guard account.token == token else { return }
                guard let url = URL(string: "https://api.anilibria.app/api/v1/accounts/users/me/views/history?page=\(pageNumber)&limit=50") else { throw URLError(.badURL) }
                var request = URLRequest(url: url)
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                let (data, response) = try await account.session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                let page = try JSONDecoder().decode(Page.self, from: data)
                let additions = page.data.filter { seen.insert($0.releaseEpisode.id).inserted }
                guard !additions.isEmpty else { break }
                remote.append(contentsOf: additions)
                if pageNumber >= page.meta.pagination.totalPages { break }
                pageNumber += 1
            } while true

            guard !Task.isCancelled, account.token == token else { return }
            let formatter = ISO8601DateFormatter()
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let rows = remote.compactMap { item -> WatchProgress? in
                let episode = item.releaseEpisode
                let release = episode.release
                guard let date = formatter.date(from: item.updatedAt) ?? precise.date(from: item.updatedAt),
                      item.time >= 0 else { return nil }
                return WatchProgress(releaseID: release.id, title: release.name.main, poster: release.poster?.src,
                                     episodeID: episode.id, episodeNumber: episode.ordinal, position: item.time,
                                     duration: episode.duration ?? 0, completedEpisodeIDs: item.isWatched ? [episode.id] : [],
                                     updatedAt: date)
            }
            outbox?.reconcile(.aniLiberty, remote: rows)
            mergeRemote(rows, session: account.sessionID)
            syncError = nil
        } catch {
            guard !Task.isCancelled, account.token == token else { return }
            syncError = "Не удалось загрузить историю AniLiberty: \(error.localizedDescription)"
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
        if restoreVisibility {
            merged.importSession = nil
            merged.localBeforeImport = nil
        }
        let previous = self.progress(for: progress.releaseID)
        merged.poster = progress.poster ?? previous?.poster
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
        progress.observedAt = nil
        outbox?.discard(releaseID: releaseID, episodeID: episodeID)
        episodeResetDates[episodeResetID(releaseID: releaseID, episodeID: episodeID)] = progress.updatedAt.timeIntervalSince1970
        defaults?.set(episodeResetDates, forKey: episodeResetKey)
        save(progress)
    }

    /// Reset only Smotri's local progress. Do not delete the user's server history.
    func reset(releaseID: Int) {
        outbox?.discard(releaseID: releaseID)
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
