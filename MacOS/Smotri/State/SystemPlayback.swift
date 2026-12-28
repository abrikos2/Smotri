import CoreAudio
import AppKit
import MediaPlayer

@MainActor
final class SystemPlayback {
    enum Action: Sendable { case play, pause, toggle, next, previous, seek(Double), skip(Double) }
    private(set) var targets: [(MPRemoteCommand, Any)] = []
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
        for (command, token) in targets {
            command.removeTarget(token)
            if Self.current === self { command.isEnabled = false }
        }
        targets.removeAll()
        guard Self.current === self else { return }
        Self.current = nil
        info.playbackState = .stopped
        info.nowPlayingInfo = nil
    }
}


/// Core Audio suppresses output at the mixer. No audio buffers are read or stored.
@MainActor
final class PlaybackSilence {
    private var tap = AudioObjectID(kAudioObjectUnknown)

    static func description(excluding process: AudioObjectID) -> CATapDescription? {
        guard process != kAudioObjectUnknown else { return nil }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [process])
        description.name = "Smotri"
        description.isPrivate = true
        description.muteBehavior = .muted
        return description
    }

    private var requestedPause = false

    // Best effort on macOS. A pause command cannot start an idle player,
    // unlike a synthetic play/pause key. Keep Core Audio independent of it.
    func pausePreviousPlayer() {
        guard !requestedPause,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        requestedPause = true
        guard let library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) else { return }
        defer { dlclose(library) }
        guard let symbol = dlsym(library, "MRMediaRemoteSendCommand") else { return }
        typealias Send = @convention(c) (Int32, CFDictionary?) -> Bool
        let send = unsafeBitCast(symbol, to: Send.self)
        _ = send(1, nil) // kMRPause
    }

    func begin() -> Bool {
        guard tap == kAudioObjectUnknown else { return true }
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: process))
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout.size(ofValue: pid)), &pid, &size, &process) == noErr,
              let description = Self.description(excluding: process) else { return false }
        var created = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &created) == noErr,
              created != kAudioObjectUnknown else { return false }
        tap = created
        return true
    }

    func end() {
        requestedPause = false
        guard tap != kAudioObjectUnknown else { return }
        if AudioHardwareDestroyProcessTap(tap) == noErr { tap = AudioObjectID(kAudioObjectUnknown) }
    }

    isolated deinit { end() }
}
