import AppKit
import Foundation
import Observation
import UserNotifications

struct EpisodeAlert: Codable, Identifiable {
    let id: String
    let title: String
    let episode: Double
    let date: Date
    var service: String? = nil
}

@MainActor
@Observable
final class EpisodeAlerts {
    static let shared = EpisodeAlerts()
    static let preferenceKey = "notifications.newEpisodes"

    struct Snapshot: Codable, Equatable {
        var latest: Double
        var finished: Bool
        var service: String? = nil

        mutating func record(_ current: Self) -> Double? {
            finished = current.finished && current.latest >= latest
            guard current.latest > latest else { return nil }
            latest = current.latest
            service = current.service
            return latest
        }
    }

    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private let storageKey = "notifications.episodeState.v1"
    private var snapshots: [String: Snapshot] = [:]
    private(set) var unread: [EpisodeAlert] = []
    private(set) var checking = false
    private(set) var failedChecks = 0
    private(set) var lastChecked: Date?
    private var activeIDs: Set<String> = []
    private var lastIDs: Set<String> = []

    private struct Storage: Codable {
        let snapshots: [String: Snapshot]
        let unread: [EpisodeAlert]
    }

    private init() {
        if let data = defaults.data(forKey: storageKey),
           let state = try? JSONDecoder().decode(Storage.self, from: data) {
            snapshots = state.snapshots
            unread = state.unread
        }
    }

    func check(_ bookmarks: [BookmarkTitle], force: Bool = false) async {
        let ids = Set(bookmarks.map { $0.id + "|" + $0.source + "|" + $0.sourceID })
        if checking && ids == activeIDs { return }
        if !force, ids == lastIDs, let lastChecked, Date().timeIntervalSince(lastChecked) < 60 { return }
        while checking {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        guard !Task.isCancelled else { return }
        checking = true
        activeIDs = ids
        failedChecks = 0
        defer {
            checking = false
            if !Task.isCancelled {
                lastChecked = Date()
                lastIDs = ids
            }
        }
        let tracked = Set(bookmarks.map(\.id))
        snapshots = snapshots.filter { tracked.contains($0.key) }
        unread.removeAll { !tracked.contains($0.id) }
        persist()
        var visited = Set<String>()
        for bookmark in bookmarks where snapshots[bookmark.id]?.finished != true && visited.insert(bookmark.id).inserted {
            guard !Task.isCancelled else { return }
            let result: Snapshot?
            do { result = try await latestEpisode(for: bookmark) }
            catch {
                if !Task.isCancelled { failedChecks += 1 }
                continue
            }
            if let current = result, !Task.isCancelled, BookmarkStore.shared.items.contains(where: { $0.id == bookmark.id }) {
                if var previous = snapshots[bookmark.id] {
                    if let episode = previous.record(current) {
                        unread.removeAll { $0.id == bookmark.id }
                        unread.insert(EpisodeAlert(id: bookmark.id, title: bookmark.title, episode: episode, date: Date(), service: current.service), at: 0)
                        if defaults.bool(forKey: Self.preferenceKey) {
                            try? await send(id: bookmark.id, title: bookmark.title,
                                            body: [episodeDisplayTitle(episode), current.service].compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                    snapshots[bookmark.id] = previous
                } else {
                    snapshots[bookmark.id] = current
                }
                persist()
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    func markAllRead() {
        center.removeDeliveredNotifications(withIdentifiers: unread.map(\.id))
        unread.removeAll()
        persist()
    }

    func markRead(_ id: String) {
        center.removeDeliveredNotifications(withIdentifiers: [id])
        unread.removeAll { $0.id == id }
        persist()
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func sendTest() async throws {
        guard try await requestAuthorization() else { throw URLError(.userAuthenticationRequired) }
        try await send(id: "smotri:test", title: "Тестовое уведомление Smotri",
                       body: "Так выглядит уведомление о выходе новой серии.")
    }

    private func send(id: String, title: String, body: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private func latestEpisode(for bookmark: BookmarkTitle) async throws -> Snapshot? {
        let source = try await bookmark.resolvedSource()
        try Task.checkCancellation()
        // Reuse the player's season and ID matching. Only count episodes actually
        // offered by a provider. Shikimori supplies completion status separately.
        guard !source.playbackSource.announced else { return Snapshot(latest: 0, finished: false) }
        let catalog = CatalogPlaybackProvider()
        let episodes = try await catalog.episodes(for: source.playbackSource)
        try Task.checkCancellation()
        if episodes.isNominalPremiere { return Snapshot(latest: 0, finished: false) }
        guard let latest = Self.latestAvailable(in: episodes) else { return nil }
        var result = latest
        if let id = source.shikimoriID, let schedule = try? await ShikimoriClient.schedule(id: id),
           schedule.status == .released, let total = schedule.episodes, total > 0 {
            result.finished = result.latest >= Double(total)
        }
        return result
    }

    static func latestAvailable(in episodes: [CatalogEpisode]) -> Snapshot? {
        guard let episode = episodes.filter({ !$0.playbackSites.isEmpty && $0.number > 0 && $0.number.isFinite })
            .max(by: { $0.number < $1.number }) else { return nil }
        return Snapshot(latest: episode.number, finished: false,
                        service: episode.playbackSites.map(\.rawValue).joined(separator: ", "))
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(Storage(snapshots: snapshots, unread: unread)) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

final class EpisodeNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
