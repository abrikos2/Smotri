import SwiftUI
import AVFoundation
import AVKit
import AppKit

@MainActor
enum DirectPlaybackPreparation {
    static func start(_ url: URL, player: AVPlayer, position: Double = 0, autoplay: Bool = true) async throws {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        if autoplay { player.play() }
        for _ in 0..<120 {
            try Task.checkCancellation()
            guard player.currentItem === item else { throw CancellationError() }
            if item.status == .failed { throw URLError(.cannotDecodeContentData) }
            if item.status == .readyToPlay {
                if position.isFinite, position > 0 {
                    await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                }
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.timedOut)
    }
}

struct EscapeKeyHandler: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> EscapeMonitorView {
        let view = EscapeMonitorView()
        view.action = action
        return view
    }

    func updateNSView(_ view: EscapeMonitorView, context: Context) { view.action = action }
}

final class EscapeMonitorView: NSView {
    var action: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, event.keyCode == 53,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return event }
            self.action?()
            return nil
        }
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

private struct PlayerMouseActivity: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> PlayerMouseMonitor {
        let view = PlayerMouseMonitor()
        view.action = action
        return view
    }

    func updateNSView(_ view: PlayerMouseMonitor, context: Context) { view.action = action }
}

private final class PlayerMouseMonitor: NSView {
    var action: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            guard let self, event.window === self.window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            self.action?()
            return event
        }
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

/// A common frame for direct streams and embedded provider players.
/// The caller owns playback and supplies only the controls supported by its source.
struct PlayerFrame<Content: View, Toolbar: View, Controls: View>: View {
    let isExpanded: Bool
    private let content: Content
    private let toolbar: Toolbar
    private let controls: Controls

    init(isExpanded: Bool = false,
         @ViewBuilder content: () -> Content,
         @ViewBuilder toolbar: () -> Toolbar,
         @ViewBuilder controls: () -> Controls) {
        self.isExpanded = isExpanded
        self.content = content()
        self.toolbar = toolbar()
        self.controls = controls()
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ZStack(alignment: .bottom) {
                Color.black
                content
                controls
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: isExpanded ? 0 : 12))
    }
}

/// Keeps episode, voice, and source selectors aligned across player backends.
struct PlayerToolbar<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 14) {
            content
        }
        .buttonStyle(.borderless)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.75))
    }
}

/// One playback screen for native streams.
struct UnifiedPlayerScreen<Toolbar: View>: View {
    let player: AVPlayer
    var loading = false
    var error: String? = nil
    var opening: PlaybackSegment? = nil
    var ending: PlaybackSegment? = nil
    var episodes: [CatalogEpisode] = []
    var selectedEpisodeID: String? = nil
    var onEpisode: ((CatalogEpisode) -> Void)? = nil
    let onBack: () -> Void
    @ViewBuilder let toolbar: Toolbar
    @State private var showsEpisodes = false
    @State private var showToolbar = true
    @State private var hoveringToolbar = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .leading) {
        ZStack(alignment: .top) {
        PlayerFrame {
            if player.currentItem != nil {
                NativePlayerView(player: player)
            } else if loading {
                ProgressView("Загрузка…")
            } else if let error {
                ContentUnavailableView("Не удалось открыть видео", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                ContentUnavailableView("Выберите серию", systemImage: "play.rectangle")
            }
        } toolbar: {
            EmptyView()
        } controls: {
            if player.currentItem != nil {
                PlayerSkipControls(player: player, opening: opening, ending: ending)
            }
        }
        if showToolbar || showsEpisodes || player.currentItem == nil {
            PlayerToolbar {
                Button(action: onBack) { Label("К эпизодам", systemImage: "chevron.left") }
                Button { showsEpisodes.toggle() } label: {
                    Label("Эпизоды", systemImage: "list.bullet")
                }
                .disabled(episodes.isEmpty)
                toolbar
                Spacer()
            }
            .onHover { hoveringToolbar = $0; revealToolbar() }
        }
        }
        .background(PlayerMouseActivity { revealToolbar() })
        .onAppear { revealToolbar() }
        .onDisappear { hideTask?.cancel() }
        if showsEpisodes {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Эпизоды").font(.title2.bold())
                    Spacer()
                    Button { showsEpisodes = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .help("Закрыть список эпизодов")
                }
                Text("Список всех эпизодов релиза").foregroundStyle(.secondary)
                ScrollView {
                    UnifiedEpisodeList(episodes: episodes, selectedID: selectedEpisodeID, showHeading: false) { episode in
                        showsEpisodes = false
                        onEpisode?(episode)
                    }
                }
            }
            .padding(20)
            .frame(width: 400)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.08, green: 0.08, blue: 0.1))
        }
        }
    }

    private func revealToolbar() {
        showToolbar = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !hoveringToolbar, !showsEpisodes else { return }
            showToolbar = false
        }
    }
}

struct NativePlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

private struct PlayerSkipControls: View {
    let player: AVPlayer
    let opening: PlaybackSegment?
    let ending: PlaybackSegment?
    @State private var position = 0.0

    var body: some View {
        HStack {
            Spacer()
            if let segment = activeSegment {
                Button(segment.label) {
                    player.seek(to: CMTime(seconds: segment.end, preferredTimescale: 600))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .padding(.bottom, 64)
        .task {
            while !Task.isCancelled {
                let seconds = player.currentTime().seconds
                if seconds.isFinite { position = seconds }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private var activeSegment: (label: String, end: Double)? {
        for (label, segment) in [("Пропустить опенинг", opening), ("Пропустить эндинг", ending)] {
            if let start = segment?.start, let end = segment?.stop,
               start.isFinite, end.isFinite, end > start, position >= start, position < end {
                return (label, end)
            }
        }
        return nil
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        view.playerLayer.player = player
    }
}

final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}

struct PlayerControls: View {
    let player: AVPlayer
    var toggleFullScreen: (() -> Void)? = nil
    var isFullScreen = false
    var opening: PlaybackSegment? = nil
    var ending: PlaybackSegment? = nil
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var volume: Double = 1
    @State private var editingPosition = false
    @State private var isPlaying = false

    var body: some View {
        VStack(spacing: 4) {
            if let segment = activeSegment {
                HStack {
                    Spacer()
                    Button(segment.label) {
                        player.seek(to: CMTime(seconds: segment.end, preferredTimescale: 600))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            Slider(value: $position, in: 0...max(duration, 1)) { editing in
                editingPosition = editing
                if !editing {
                    player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                }
            }
            .disabled(duration <= 0)
            .accessibilityLabel("Позиция воспроизведения")

            HStack(spacing: 12) {
                Button {
                    if player.rate == 0 { player.play() } else { player.pause() }
                    isPlaying = player.rate != 0
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                }
                .help(isPlaying ? "Пауза" : "Воспроизвести")

                Text("\(timeLabel(position)) / \(timeLabel(duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))

                Spacer()

                Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                Slider(value: $volume, in: 0...1)
                    .frame(width: 100)
                    .accessibilityLabel("Громкость")
                    .onChange(of: volume) { _, value in player.volume = Float(value) }
                if let toggleFullScreen {
                    Button(action: toggleFullScreen) {
                        Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .help(isFullScreen ? "Выйти из полноэкранного режима" : "На весь экран")
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.black.opacity(0.78))
        .task {
            volume = Double(player.volume)
            while !Task.isCancelled {
                let current = player.currentTime().seconds
                let total = player.currentItem?.duration.seconds ?? 0
                if !editingPosition, current.isFinite { position = max(0, current) }
                duration = total.isFinite ? max(0, total) : 0
                isPlaying = player.rate != 0
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private var activeSegment: (label: String, end: Double)? {
        for (label, segment) in [("Пропустить опенинг", opening), ("Пропустить эндинг", ending)] {
            if let start = segment?.start, let end = segment?.stop,
               start.isFinite, end.isFinite, end > start, position >= start, position < end {
                return (label, end)
            }
        }
        return nil
    }

    private func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let value = Int(seconds)
        if value >= 3600 {
            return String(format: "%d:%02d:%02d", value / 3600, (value / 60) % 60, value % 60)
        }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
