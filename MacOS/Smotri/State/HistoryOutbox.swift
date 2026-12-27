import Foundation
import Observation

extension HistoryDestination {
    var provider: PlaybackProviderID {
        switch self {
        case .liberty: .aniLiberty
        case .yummy: .yummy
        case .animeGo: .animeGo
        }
    }
}

struct PendingProgress: Codable, Equatable, Identifiable {
    let id: UUID
    let session: String
    let destination: HistoryDestination
    let releaseID: Int
    let episodeID: String
    let yummyAnimeID: Int?
    let yummyEpisode: Int?
    let seconds: Double
    let duration: Int
    let watched: Bool
    let date: Date

    func superseded(by record: WatchProgress) -> Bool {
        guard record.updatedAt >= date else { return false }
        switch destination {
        case .liberty(let uuid): return record.episodeID == uuid
        case .yummy: return yummyAnimeID.map { record.releaseID == Int.min + $0 } == true &&
            yummyEpisode.map { record.episodeID == "yummy:episode:\($0)" } == true
        case .animeGo: return false // No reliable server timestamp.
        }
    }
}

@MainActor
struct HistoryAccounts {
    let liberty: AniLibertyAccount
    let yummy: YummyAnime
    let anime: AnimeGoAccount

    func session(_ provider: PlaybackProviderID) -> String? {
        switch provider {
        case .aniLiberty: liberty.sessionID
        case .yummy: yummy.hasKey ? yummy.sessionID : nil
        case .animeGo: anime.sessionID
        case .other: nil
        }
    }

    func send(_ entry: PendingProgress) async throws {
        guard session(entry.destination.provider) == entry.session else { throw CancellationError() }
        switch entry.destination {
        case .liberty(let episode):
            try await liberty.uploadWatch(episodeID: episode, time: entry.seconds, watched: entry.watched)
        case .yummy(let video):
            try await yummy.uploadWatch(video: video, time: Int(entry.seconds), duration: entry.duration,
                                        date: Int(entry.date.timeIntervalSince1970))
        case let .animeGo(animeID, episode, translation):
            try await anime.uploadWatch(anime: animeID, episode: episode, translation: translation,
                                        time: Int(entry.seconds), duration: entry.duration)
        }
    }
}

/// One writer per provider. A seek replaces older work, even if its position
/// is smaller. A completed request may only remove its own revision.
@MainActor @Observable
final class HistoryOutbox {
    private static let key = "watchProgress.outbox.v1"
    private let defaults: UserDefaults?
    private let accounts: HistoryAccounts
    private(set) var pending: [PendingProgress]
    private(set) var errors: [PlaybackProviderID: String] = [:]
    @ObservationIgnored private var writers: [PlaybackProviderID: Task<Void, Never>] = [:]
    @ObservationIgnored private var retries: [PlaybackProviderID: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempts: [PlaybackProviderID: Int] = [:]

    init(accounts: HistoryAccounts, defaults: UserDefaults?) {
        self.accounts = accounts
        self.defaults = defaults
        pending = defaults?.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode([PendingProgress].self, from: $0)
        } ?? []
    }

    func enqueue(_ option: PlaybackOption, releaseID: Int, episodeID: String, seconds: Double,
                 duration: Double, watched: Bool, now: Date = Date()) {
        guard let destination = HistoryDestination(option), let session = accounts.session(option.providerID),
              seconds.isFinite, seconds >= 1, seconds < Double(Int.max) else { return }
        let length = duration.isFinite && duration >= 1 && duration < Double(Int.max) ? Int(duration) : 0
        guard length > 0 || option.providerID == .aniLiberty else { return }
        let entry = PendingProgress(id: UUID(), session: session, destination: destination, releaseID: releaseID,
                                    episodeID: episodeID, yummyAnimeID: option.yummyAnimeID, yummyEpisode: option.yummyEpisode,
                                    seconds: seconds, duration: length, watched: watched, date: now)
        if let old = pending.first(where: { $0.destination == destination && $0.session == session }),
           old.date > now || (Int(old.seconds) == Int(seconds) && old.duration == length && old.watched == watched) { return }
        pending.removeAll { $0.destination == destination }
        pending.append(entry)
        persist()
        if retries[option.providerID] == nil { start(option.providerID) }
    }

    func discard(releaseID: Int, episodeID: String? = nil) {
        pending.removeAll { $0.releaseID == releaseID && (episodeID == nil || $0.episodeID == episodeID) }
        persist()
    }

    func reconcile(_ provider: PlaybackProviderID, remote: [WatchProgress]) {
        let session = accounts.session(provider)
        pending.removeAll { item in
            item.destination.provider == provider &&
            (item.session != session || remote.contains(where: item.superseded))
        }
        persist()
        retry(provider)
    }

    func retry(_ provider: PlaybackProviderID) {
        retries.removeValue(forKey: provider)?.cancel()
        start(provider)
    }

    func waitForWrites(_ provider: PlaybackProviderID) async {
        await writers[provider]?.value
    }

    private func start(_ provider: PlaybackProviderID) {
        guard writers[provider] == nil else { return }
        writers[provider] = Task { [self] in
            defer { writers[provider] = nil }
            while let next = pending.first(where: { $0.destination.provider == provider }) {
                guard accounts.session(provider) == next.session else {
                    pending.removeAll { $0.id == next.id }
                    persist()
                    continue
                }
                do {
                    try await accounts.send(next)
                    attempts[provider] = nil
                } catch {
                    guard pending.contains(where: { $0.id == next.id }), accounts.session(provider) == next.session else { continue }
                    let unauthorized = (error as? URLError)?.code == .userAuthenticationRequired
                    errors[provider] = unauthorized ? "\(provider.rawValue) · войдите заново для синхронизации."
                        : "\(provider.rawValue) · прогресс сохранён на Mac. Повторите синхронизацию."
                    if !unauthorized {
                        let count = min(6, attempts[provider, default: 0] + 1)
                        attempts[provider] = count
                        retries[provider] = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(5 << count)) } catch { return }
                            self?.retries[provider] = nil
                            self?.start(provider)
                        }
                    }
                    return
                }
                pending.removeAll { $0.id == next.id }
                persist()
            }
            errors[provider] = nil
            attempts[provider] = nil
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(pending) { defaults?.set(data, forKey: Self.key) }
    }
}
