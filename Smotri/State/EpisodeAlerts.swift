import AppKit
import Foundation
import Observation
import UserNotifications

struct EpisodeAlert: Codable, Identifiable {
    let id: String
    let title: String
    let episode: Double
    let date: Date
}

@MainActor
@Observable
final class EpisodeAlerts {
    static let shared = EpisodeAlerts()
    static let preferenceKey = "notifications.newEpisodes"

    struct Snapshot: Codable, Equatable {
        var latest: Double
        var finished: Bool

        mutating func record(_ current: Self) -> Double? {
            finished = current.finished && current.latest >= latest
            guard current.latest > latest else { return nil }
            latest = current.latest
            return latest
        }
    }

    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private let storageKey = "notifications.episodeState.v1"
    private var snapshots: [String: Snapshot] = [:]
    private(set) var unread: [EpisodeAlert] = []
    private(set) var checking = false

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

    func check(_ bookmarks: [BookmarkTitle]) async {
        while checking {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        guard !Task.isCancelled else { return }
        checking = true
        defer { checking = false }
        let tracked = Set(bookmarks.map(\.id))
        snapshots = snapshots.filter { tracked.contains($0.key) }
        unread.removeAll { !tracked.contains($0.id) }
        persist()
        for bookmark in bookmarks where snapshots[bookmark.id]?.finished != true {
            guard !Task.isCancelled else { return }
            if let current = try? await latestEpisode(for: bookmark),
               !Task.isCancelled, BookmarkStore.shared.items.contains(where: { $0.id == bookmark.id }) {
                if var previous = snapshots[bookmark.id] {
                    if let episode = previous.record(current) {
                        unread.removeAll { $0.id == bookmark.id }
                        unread.insert(EpisodeAlert(id: bookmark.id, title: bookmark.title, episode: episode, date: Date()), at: 0)
                        if defaults.bool(forKey: Self.preferenceKey) {
                            try? await send(id: bookmark.id, title: bookmark.title,
                                            body: "Вышла новая серия · " + episodeDisplayTitle(episode))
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

    func markRead(_ id: String) {
        unread.removeAll { $0.id == id }
        center.removeDeliveredNotifications(withIdentifiers: [id])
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
        if bookmark.id.hasPrefix("shiki:"),
           let id = Int(bookmark.id.dropFirst("shiki:".count)) {
            let schedule = try await ShikimoriClient.schedule(id: id)
            guard let aired = schedule.episodesAired ?? (schedule.status == .anons ? 0 : nil) else { return nil }
            let finished = schedule.status == .released && aired > 0 && aired >= (schedule.episodes ?? aired)
            return Snapshot(latest: Double(aired), finished: finished)
        }
        switch bookmark.source {
        case "AniLiberty":
            guard let id = Int(bookmark.sourceID), id > 0 else { return nil }
            let release: Release = try await AniAPI.fetch("/anime/releases/\(id)", fresh: true)
            let latest = release.latestEpisodeNumber ?? 0
            return Snapshot(latest: latest, finished: false)
        case "YummyAnime":
            guard let id = bookmark.yummyID ?? Int(bookmark.sourceID), id > 0 else { return nil }
            let videos = try await YummyAnime.shared.videos(animeID: id)
            return Snapshot(latest: Double(videos.compactMap(\.episode).max() ?? 0), finished: false)
        case "AnimeGo":
            let title = AnimeGoTitle(path: bookmark.sourceID, title: bookmark.title, english: nil, year: nil, posterURL: nil)
            let episodes = try await CatalogPlaybackAPI.animeGoEpisodes(for: title)
            return Snapshot(latest: episodes.map(\.number).max() ?? 0, finished: false)
        default:
            return nil
        }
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
