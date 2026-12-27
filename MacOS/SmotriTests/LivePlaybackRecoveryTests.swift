import AVFoundation
import XCTest
@testable import Smotri

/// Opt in with SMOTRI_HLS_FIXTURE_PORT, serving slow-…/index.m3u8 and
/// loss-…/index.m3u8 on loopback. No catalog, credentials or user history.
final class LivePlaybackRecoveryTests: XCTestCase {
    @MainActor
    func testSlowSegmentsAndDisconnect() async throws {
        guard let value = ProcessInfo.processInfo.environment["SMOTRI_HLS_FIXTURE_PORT"],
              let port = UInt16(value) else { throw XCTSkip("No local HLS fixture") }
        let player = AVPlayer()
        player.isMuted = true
        let layer = AVPlayerLayer(player: player)
        defer { layer.player = nil }
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        var health = PlaybackHealth()
        for mode in ["slow", "loss"] {
            let url = URL(string: "http://127.0.0.1:\(port)/\(mode)-\(UUID().uuidString)/index.m3u8")!
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            player.play()
            let start = Date()
            var last = ""
            while Date().timeIntervalSince(start) < 38 && player.currentTime().seconds < 10 {
                try await Task.sleep(for: .milliseconds(500))
                health.tick(player: player, seeking: false, speed: 1)
                let sample = PlaybackHealth.diagnostic(player) + " · retries \(health.samples.count)"
                if sample != last { print("HLS_FIXTURE", mode, sample); last = sample }
                if item.status == .failed { break }
            }
            XCTAssertGreaterThanOrEqual(player.currentTime().seconds, 10)
            player.pause()
            for now in [1.0, 9.0, 22.0, 48.0] { health.tick(player: player, seeking: false, speed: 1, now: now) }
            XCTAssertEqual(player.rate, 0)
            XCTAssertFalse(health.exhausted)
        }
    }
}
