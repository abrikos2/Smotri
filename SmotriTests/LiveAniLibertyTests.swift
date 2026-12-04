import Foundation
import AVFoundation
import XCTest
@testable import Smotri

/// Opt-in network integration test, separate from deterministic regression tests.
/// Uses only the public provider API and normal AVPlayer playback, without access workarounds.
final class LiveAniLibertyTests: XCTestCase {
    @MainActor
    func testRegressionTitleNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Live provider check is enabled only in the dedicated CI step.")
        }
        let query = "восхождение в тени"
        let results: [Release]
        do {
            results = try await AniAPI.searchReleases(query)
        } catch {
            XCTFail("Search failed: " + safeCode(error))
            return
        }
        let matches = results.filter { $0.year == 2022 && titleSearchScore(query: query, names: $0.searchNames) == 10000 }
        guard let release = matches.first, matches.count == 1, release.id == 9265 else {
            XCTFail("Expected one exact 2022 release; found \(matches.count)")
            return
        }
        print("SMOTRI_LIVE_METADATA: lowercase search exact title decoded; ID \(release.id)")
        // Reproduce entry from an external title with an incomplete provider
        // response, rather than exercising AVPlayer outside the app session.
        let external = try JSONDecoder().decode(YummyTitle.self, from: Data(
            #"{"anime_id":42,"anime_url":"kage-no-jitsuryokusha-ni-naritakute","title":"Восхождение в тени!","year":2022}"#.utf8))
        let provider = CatalogPlaybackProvider(
            loadEpisodes: { source in
                if case .yummy = source { throw URLError(.resourceUnavailable) }
                return try await CatalogPlaybackAPI.episodes(for: source)
            },
            searchAnimeGo: { _ in [] })
        let session = PlaybackSession(source: .yummy(external), provider: provider,
                                      history: WatchHistory(defaults: nil))
        session.player.isMuted = true
        defer { session.closePlayer() }
        await session.load()
        guard let episode = session.episodes.first(where: { $0.number == 1 }) else {
            XCTFail("Session did not discover first episode: " + provider.discoveryDiagnostics.joined(separator: "; "))
            return
        }
        guard episode.options.contains(where: { $0.providerID == .aniLiberty }) else {
            XCTFail("Session has no native variants: " + provider.discoveryDiagnostics.joined(separator: "; "))
            return
        }
        print("SMOTRI_LIVE_METADATA: external session discovered \(session.episodes.count) episodes")
        await session.open(episode)
        guard session.selectedOption?.providerID == .aniLiberty, session.error == nil,
              session.player.currentItem?.status == .readyToPlay else {
            XCTFail("Session native startup unavailable: " + (session.error ?? "unknown"))
            return
        }
        print("SMOTRI_LIVE_PLAYBACK: started \(session.selectedOption?.qualityLabel ?? "unknown") via PlaybackSession")
    }

    @MainActor
    func testSecondSeasonNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Live provider check is enabled only in the dedicated CI step.")
        }
        let query = "Восхождение в тени! 2"
        let results = try await AniAPI.searchReleases(query)
        let candidates = results.filter { $0.year == 2023 && titleSearchScore(query: query, names: $0.searchNames) == 10000 }
        guard let release = candidates.first, candidates.count == 1 else {
            XCTFail("Second season: expected one exact 2023 release; found \(candidates.count)")
            return
        }
        print("SMOTRI_LIVE_METADATA: season 2 ID \(release.id); geo=\(String(describing: release.isBlockedByGeo)); copyright=\(String(describing: release.isBlockedByCopyrights))")
        let episodes: [CatalogEpisode]
        do {
            episodes = try await CatalogPlaybackAPI.nativeEpisodes(for: release)
        } catch {
            XCTFail("Second season detail failed: " + safeCode(error))
            return
        }
        guard let episode = episodes.first(where: { $0.number == 1 }) else {
            XCTFail("Second season first episode not decoded")
            return
        }
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        for option in orderedPlaybackOptions(episode.options) {
            guard case .direct(let url) = option.location else { continue }
            do {
                try await DirectPlaybackPreparation.start(url, player: player)
                print("SMOTRI_LIVE_PLAYBACK: started season 2 \(option.qualityLabel)")
                return
            } catch {
                print("Season 2 \(option.qualityLabel): " + safeCode(error))
            }
        }
        XCTFail("Second season native startup unavailable")
    }

    private func safeCode(_ error: Error) -> String {
        switch error {
        case DecodingError.typeMismatch(_, let context),
             DecodingError.valueNotFound(_, let context),
             DecodingError.keyNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            return "DecodingError at " + context.codingPath.map(\.stringValue).joined(separator: ".")
        default:
            let value = error as NSError
            return "\(value.domain) (\(value.code))"
        }
    }
}
