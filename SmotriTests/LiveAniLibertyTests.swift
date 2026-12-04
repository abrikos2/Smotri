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
        let detail: Release
        do {
            detail = try await AniAPI.fetch("/anime/releases/\(release.id)", fresh: true)
        } catch {
            XCTFail("Detail failed: " + safeCode(error))
            return
        }
        guard let episode = detail.episodes?.first(where: { $0.ordinal == 1 }) else {
            XCTFail("First episode not decoded")
            return
        }
        let options = orderedPlaybackOptions(episode.catalogEpisode.options)
        guard !options.isEmpty else { XCTFail("No native HTTPS options"); return }
        print("SMOTRI_LIVE_METADATA: decoded \(detail.episodes?.count ?? 0) episodes; first episode has \(options.count) variants")
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        var failures: [String] = []
        for option in options {
            guard case .direct(let url) = option.location else { continue }
            do {
                try await DirectPlaybackPreparation.start(url, player: player)
                print("SMOTRI_LIVE_PLAYBACK: started \(option.qualityLabel)")
                return
            } catch {
                player.pause()
                player.replaceCurrentItem(with: nil)
                let detail = option.qualityLabel + ": " + safeCode(error)
                failures.append(detail)
                print("SMOTRI_LIVE_PLAYBACK: failed " + detail)
            }
        }
        XCTFail("Native startup unavailable: " + failures.joined(separator: "; "))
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
