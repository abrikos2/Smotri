import AVFoundation
import Foundation

struct StallMonitor {
    private var last = -1.0
    private var since = 0.0
    private(set) var retries = 0
    private(set) var exhausted = false

    mutating func recover(position: Double, now: Double, active: Bool) -> Bool {
        guard active, position.isFinite, now.isFinite else { self = Self(); return false }
        if abs(position - last) > 0.1 || now < since {
            last = position
            since = now
            retries = 0
            exhausted = false
            return false
        }
        guard retries < 3 else {
            exhausted = now - since >= 6
            return false
        }
        guard now - since >= Double(6 << retries) else { return false }
        retries += 1
        since = now
        return true
    }
}

@MainActor
struct PlaybackHealth {
    private var monitor = StallMonitor()
    private weak var lastItem: AVPlayerItem?
    private(set) var samples: [String] = []
    private(set) var exhausted = false

    static func bufferedSeconds(_ item: AVPlayerItem, at position: Double) -> Double {
        item.loadedTimeRanges.reduce(0) { result, value in
            let range = value.timeRangeValue
            let end = range.end.seconds
            guard range.start.seconds <= position + 0.1, end.isFinite else { return result }
            return max(result, end - position)
        }
    }

    // Only allowlisted state, buffer length and numeric error codes. Never
    // retain a URL, media title, account, log event or an error description.
    static func diagnostic(_ player: AVPlayer) -> String {
        guard let item = player.currentItem else { return "Нет потока" }
        let state: String
        switch player.timeControlStatus {
        case .paused: state = "пауза"
        case .playing: state = "воспроизведение"
        default: state = "ожидание"
        }
        let reason: String
        switch player.reasonForWaitingToPlay {
        case .toMinimizeStalls: reason = "буферизация"
        case .evaluatingBufferingRate: reason = "оценка скорости"
        case .noItemToPlay: reason = "нет видео"
        default: reason = "—"
        }
        let buffer = bufferedSeconds(item, at: player.currentTime().seconds)
        let code = (item.error as NSError?)?.code ?? item.errorLog()?.events.last?.errorStatusCode ?? 0
        return "\(state) · \(reason) · буфер \(String(format: "%.1f", buffer)) с · пуст \(item.isPlaybackBufferEmpty ? 1 : 0) · готов \(item.isPlaybackLikelyToKeepUp ? 1 : 0) · код \(code)"
    }

    mutating func tick(player: AVPlayer, seeking: Bool, speed: Float, now: Double = ProcessInfo.processInfo.systemUptime) {
        guard let item = player.currentItem else { self = Self(); return }
        if item !== lastItem { self = Self(); lastItem = item }
        let seconds = player.currentTime().seconds
        let duration = item.duration.seconds
        let active = item.status == .readyToPlay && !seeking && player.timeControlStatus != .paused
            && (!duration.isFinite || duration > seconds + 1)
        let retry = monitor.recover(position: seconds, now: now, active: active)
        exhausted = monitor.exhausted
        guard retry || exhausted else { return }
        if samples.count == 4 { samples.removeFirst() }
        samples.append(Self.diagnostic(player))
        guard retry else { return }
        let rate = player.rate > 0 ? player.rate : speed
        let buffered = Self.bufferedSeconds(item, at: seconds)
        player.pause()
        if buffered > 0.25 || item.isPlaybackLikelyToKeepUp {
            player.playImmediately(atRate: rate)
        } else {
            // With no media in memory immediate play repeatedly underruns.
            // Let AVPlayer wait for the next playable segment.
            player.play()
        }
    }
}
