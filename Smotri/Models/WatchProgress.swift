import Foundation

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

    var id: Int { releaseID }
}
