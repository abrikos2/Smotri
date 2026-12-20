import AppKit
import MediaPlayer

struct StallMonitor {
    private var last = -1.0
    private var since = 0.0
    private var retries = 0

    mutating func recover(position: Double, now: Double, active: Bool) -> Bool {
        guard active, position.isFinite else { self = Self(); return false }
        if abs(position - last) > 0.1 {
            last = position
            since = now
            retries = 0
            return false
        }
        guard retries < 3, now - since >= Double(6 << retries) else { return false }
        retries += 1
        since = now
        return true
    }
}

@MainActor
final class SystemPlayback {
    enum Action: Sendable { case play, pause, toggle, next, previous, seek(Double), skip(Double) }
    private var targets: [(MPRemoteCommand, Any)] = []
    private let commands = MPRemoteCommandCenter.shared()
    private let info = MPNowPlayingInfoCenter.default()
    private static weak var current: SystemPlayback?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    private var handler: ((Action) -> Void)?

    func start(poster: PosterReference) {
        Self.current?.stop()
        Self.current = self
        func bind(_ command: MPRemoteCommand, _ action: Action) {
            command.isEnabled = true
            let token = command.addTarget { [weak self] event in
                let value: Action
                if let seek = event as? MPChangePlaybackPositionCommandEvent {
                    value = .seek(seek.positionTime)
                } else { value = action }
                Task { @MainActor in self?.handler?(value) }
                return .success
            }
            targets.append((command, token))
        }
        bind(commands.playCommand, .play)
        bind(commands.pauseCommand, .pause)
        bind(commands.togglePlayPauseCommand, .toggle)
        bind(commands.nextTrackCommand, .next)
        bind(commands.previousTrackCommand, .previous)
        commands.skipForwardCommand.preferredIntervals = [15]
        commands.skipBackwardCommand.preferredIntervals = [15]
        bind(commands.skipForwardCommand, .skip(15))
        bind(commands.skipBackwardCommand, .skip(-15))
        bind(commands.changePlaybackPositionCommand, .seek(0))
        artworkTask = Task { [weak self] in
            guard let data = await PosterCache.shared.data(for: poster), !Task.isCancelled,
                  let image = NSImage(data: data) else { return }
            self?.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
    }

    func update(title: String, episode: Double?, duration: Double, position: Double,
                rate: Float, next: Bool, previous: Bool, handler: @escaping (Action) -> Void) {
        guard Self.current === self else { return }
        self.handler = handler
        commands.nextTrackCommand.isEnabled = next
        commands.previousTrackCommand.isEnabled = previous
        commands.changePlaybackPositionCommand.isEnabled = duration > 0
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: episode.map { "Серия " + $0.formatted() } ?? "Smotri",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: rate
        ]
        if duration > 0 { values[MPMediaItemPropertyPlaybackDuration] = duration }
        values[MPMediaItemPropertyArtwork] = artwork
        info.nowPlayingInfo = values
        info.playbackState = rate > 0 ? .playing : .paused
    }

    func suspend() {
        guard Self.current === self, handler != nil else { return }
        handler = nil
        info.playbackState = .stopped
        info.nowPlayingInfo = nil
    }

    func stop() {
        artworkTask?.cancel()
        artwork = nil
        handler = nil
        for (command, token) in targets { command.removeTarget(token) }
        targets.removeAll()
        guard Self.current === self else { return }
        Self.current = nil
        info.playbackState = .stopped
        info.nowPlayingInfo = nil
    }
}
