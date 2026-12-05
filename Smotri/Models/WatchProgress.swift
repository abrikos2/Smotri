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
    var source: String? = nil
    var sourceID: String? = nil

    // Optional for compatibility with the existing watchProgress.v1 records.
    var episodePositions: [String: EpisodeWatchPosition]? = nil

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
