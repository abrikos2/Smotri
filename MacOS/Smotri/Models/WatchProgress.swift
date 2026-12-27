import Foundation

struct EpisodeWatchPosition: Codable, Equatable {
    let position: Double
    let duration: Double

    var fraction: Double {
        guard position.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }
}

struct WatchProgress: Codable, Identifiable {
    let releaseID: Int
    var title: String
    var poster: String?
    var episodeID: String
    var episodeNumber: Double
    var position: Double
    var duration: Double
    var voice: String?
    var completedEpisodeIDs: [String]
    var updatedAt: Date
    // AnimeGo exposes only relative order. Never present an observation as a viewing date.
    var observedAt: Date? = nil
    var remoteOrder: Int? = nil
    var orderingDate: Date { observedAt ?? updatedAt }

    static func moreRecent(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.orderingDate != rhs.orderingDate { return lhs.orderingDate > rhs.orderingDate }
        return (lhs.remoteOrder ?? Int.max) < (rhs.remoteOrder ?? Int.max)
    }
    var source: String? = nil
    var sourceID: String? = nil
    var titleYear: Int? = nil
    var shikimoriID: Int? = nil

    // Optional for compatibility with the existing watchProgress.v1 records.
    var episodePositions: [String: EpisodeWatchPosition]? = nil

    var remotePath: String? = nil
    var genreNames: [String]? = nil
    // Preserve the local version when merging a signed-in account. Never
    // chain backups: only a local record without an importSession is encoded.
    var importSession: String? = nil
    var localBeforeImport: Data? = nil

    var id: Int { releaseID }

    func position(for episodeID: String) -> EpisodeWatchPosition? {
        episodePositions?[episodeID] ?? (self.episodeID == episodeID
            ? EpisodeWatchPosition(position: position, duration: duration) : nil)
    }

    func isCompleted(_ episodeID: String) -> Bool {
        completedEpisodeIDs.contains(episodeID)
    }

    func resumePosition(for episodeID: String) -> Double {
        guard !isCompleted(episodeID), let saved = position(for: episodeID),
              saved.position.isFinite, saved.position > 0 else { return 0 }
        return saved.position
    }
}

struct WatchHistoryTitle: Identifiable {
    let records: [WatchProgress]
    var latest: WatchProgress { records[0] }
    var id: Int { latest.id }

    static func group(_ progress: [WatchProgress]) -> [Self] {
        let ranked = progress.sorted(by: WatchProgress.moreRecent)
        func provider(_ record: WatchProgress) -> String {
            record.source ?? (record.releaseID > 0 ? "AniLiberty" : "AnimeGo")
        }
        func matches(_ a: WatchProgress, _ b: WatchProgress) -> Bool {
            guard provider(a) != provider(b),
                  a.titleYear == nil || b.titleYear == nil || a.titleYear == b.titleYear else { return false }
            if let first = a.shikimoriID, let second = b.shikimoriID { return first == second }
            let title = matchKey(a.title)
            return title.count >= 5 && title == matchKey(b.title)
        }
        func uniqueMatch(_ a: WatchProgress, _ b: WatchProgress) -> Bool {
            matches(a, b)
                && ranked.filter { provider($0) == provider(b) && matches(a, $0) }.count == 1
                && ranked.filter { provider($0) == provider(a) && matches(b, $0) }.count == 1
        }
        var grouped: [Self] = []
        var used = Set<Int>()
        for latest in ranked where used.insert(latest.id).inserted {
            var records = [latest]
            for candidate in ranked where !used.contains(candidate.id) {
                if records.allSatisfy({ uniqueMatch($0, candidate) }) {
                    used.insert(candidate.id)
                    records.append(candidate)
                }
            }
            grouped.append(Self(records: records))
        }
        return grouped
    }
}
