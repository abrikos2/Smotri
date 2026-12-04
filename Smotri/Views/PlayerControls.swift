import SwiftUI
import AVFoundation
import AVKit
import AppKit

@MainActor
enum DirectPlaybackPreparation {
    static func start(_ url: URL, player: AVPlayer, position: Double = 0, autoplay: Bool = true) async throws {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        for _ in 0..<120 {
            try Task.checkCancellation()
            guard player.currentItem === item else { throw CancellationError() }
            if item.status == .failed { throw URLError(.cannotDecodeContentData) }
            if item.status == .readyToPlay {
                if position.isFinite, position > 0 {
                    await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                }
                try Task.checkCancellation()
                guard player.currentItem === item else { throw CancellationError() }
                if autoplay { player.play() }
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
    var title: String = ""
    var posterURL: URL? = nil
    var onEpisode: ((CatalogEpisode) -> Void)? = nil
    let onBack: () -> Void
    @ViewBuilder let toolbar: Toolbar
    @State private var showsEpisodes = false
    @State private var showToolbar = true
    @State private var hoveringToolbar = false
    @State private var hideTask: Task<Void, Never>?
    @State private var fullScreen = false
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var editing = false
    @State private var playing = false
    @State private var volume = 1.0
    @State private var speed: Float = 1

    private var index: Int? { episodes.firstIndex { $0.id == selectedEpisodeID } }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if player.currentItem != nil {
                PlayerSurface(player: player)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).onEnded { toggleFullscreen() }
                        .exclusively(before: TapGesture().onEnded { togglePlayback() }))
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Не удалось открыть видео", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.currentItem == nil {
                ContentUnavailableView("Выберите серию", systemImage: "play.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showToolbar || showsEpisodes || player.currentItem == nil || loading {
                VStack(spacing: 8) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.system(size: 16, weight: .bold)).lineLimit(1)
                            if let index {
                                Text(episodes[index].name ?? "Серия \(episodes[index].number.formatted())")
                                    .font(.system(size: 32, weight: .bold)).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(clock(position)) / \(clock(duration))")
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                    }
                    Slider(value: $position, in: 0...max(duration, 1)) { active in
                        editing = active
                        if !active { seek(position) }
                    }
                    .tint(SmotriTheme.accent)
                    .disabled(duration <= 0)
                    .accessibilityLabel("Позиция воспроизведения")
                    HStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Button(action: onBack) {
                                AsyncImage(url: posterURL) { image in image.resizable().scaledToFill() } placeholder: { Image(systemName: "chevron.left") }
                                    .frame(width: 24, height: 24).clipShape(Circle())
                            }.help("К релизу")
                            Button { showsEpisodes.toggle(); revealToolbar() } label: {
                                Image(systemName: "list.bullet.rectangle").font(.system(size: 24))
                            }.help("Эпизоды")
                            if let skip = activeSkip {
                                Button { seek(skip.end) } label: { Text(skip.label).font(.system(size: 12, weight: .bold)) }
                                    .help("Пропустить фрагмент")
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 8) {
                            Button { step(-1) } label: { Image(systemName: "backward.end.fill").font(.system(size: 24)) }
                                .disabled(index.map { $0 == 0 } ?? true).help("Предыдущий эпизод")
                            Button { togglePlayback() } label: {
                                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 40))
                            }
                            .buttonStyle(LibrixIconButtonStyle(size: 90))
                            .disabled(loading || player.currentItem == nil)
                            .help(playing ? "Пауза" : "Воспроизвести")
                            Button { step(1) } label: { Image(systemName: "forward.end.fill").font(.system(size: 24)) }
                                .disabled(index.map { $0 + 1 >= episodes.count } ?? true).help("Следующий эпизод")
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            Button {
                                volume = volume == 0 ? 1 : 0; player.volume = Float(volume)
                            } label: { Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 20)) }
                            .help("Звук")
                            Slider(value: $volume, in: 0...1)
                                .frame(width: 65).onChange(of: volume) { _, value in player.volume = Float(value) }
                                .accessibilityLabel("Громкость")
                            toolbar
                            Menu {
                                ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                                    Button("\(rate.formatted())×") {
                                        speed = rate
                                        if player.rate != 0 { player.rate = rate }
                                    }
                                }
                            } label: { Text("\(speed.formatted())×").font(.system(size: 13, weight: .bold)) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            Button { toggleFullscreen() } label: {
                                Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.system(size: 24))
                            }.help("Полноэкранный режим")
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .buttonStyle(LibrixIconButtonStyle())
                }
                .padding(.horizontal, SmotriTheme.playerInset)
                .padding(.bottom, SmotriTheme.playerInset)
                .padding(.top, 30)
                .background(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.5), location: 0.5), .init(color: .black.opacity(0.5), location: 1)], startPoint: .top, endPoint: .bottom))
                .onHover { hoveringToolbar = $0; revealToolbar() }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if showsEpisodes {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Эпизоды").font(.title2.bold())
                            Spacer()
                            Button { showsEpisodes = false; revealToolbar() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        }
                        ScrollView {
                            UnifiedEpisodeList(episodes: episodes, selectedID: selectedEpisodeID, showHeading: false) { episode in
                                showsEpisodes = false; onEpisode?(episode); revealToolbar()
                            }
                        }
                    }
                    .padding(16).frame(width: 330).frame(maxHeight: .infinity)
                    .background(SmotriTheme.surface)
                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .leading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(PlayerMouseActivity { revealToolbar() })
        .focusable().focusEffectDisabled()
        .onKeyPress(.space) { togglePlayback(); return .handled }
        .onKeyPress(.leftArrow) { seek(position - 5); revealToolbar(); return .handled }
        .onKeyPress(.rightArrow) { seek(position + 5); revealToolbar(); return .handled }
        .onAppear { fullScreen = NSApplication.shared.keyWindow?.styleMask.contains(.fullScreen) ?? false; revealToolbar() }
        .onDisappear { hideTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in fullScreen = false }
        .task {
            volume = Double(player.volume)
            while !Task.isCancelled {
                let seconds = player.currentTime().seconds
                let total = player.currentItem?.duration.seconds ?? 0
                duration = total.isFinite ? max(total, 0) : 0
                if !editing { position = seconds.isFinite ? min(max(seconds, 0), max(duration, 1)) : 0 }
                playing = player.rate != 0
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private var activeSkip: (label: String, end: Double)? {
        for segment in [opening, ending] {
            if let start = segment?.start, let end = segment?.stop, start.isFinite, end.isFinite, end > start, position >= start, position < end {
                return ("+\(Int(min(end - position, 3600)))", end)
            }
        }
        return nil
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
        let value = Int(seconds)
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }

    private func seek(_ seconds: Double) {
        guard duration > 0 else { return }
        player.seek(to: CMTime(seconds: min(max(seconds, 0), duration), preferredTimescale: 600))
    }

    private func togglePlayback() {
        if player.rate == 0 { player.playImmediately(atRate: speed) } else { player.pause() }
        revealToolbar()
    }

    private func step(_ delta: Int) {
        guard let index, episodes.indices.contains(index + delta) else { return }
        onEpisode?(episodes[index + delta]); revealToolbar()
    }

    private func toggleFullscreen() { NSApplication.shared.keyWindow?.toggleFullScreen(nil); revealToolbar() }

    private func revealToolbar() {
        withAnimation(.easeOut(duration: 0.15)) { showToolbar = true }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, !hoveringToolbar, !showsEpisodes, player.rate != 0 else { return }
            withAnimation(.easeOut(duration: 0.2)) { showToolbar = false }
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
    @State private var speed: Float = 1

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
                    if player.rate == 0 { player.playImmediately(atRate: speed) } else { player.pause() }
                    isPlaying = player.rate != 0
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                }
                .help(isPlaying ? "Пауза" : "Воспроизвести")

                Text("\(timeLabel(position)) / \(timeLabel(duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))

                Spacer()
                Menu {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { value in
                        Button("\(value.formatted())×") {
                            speed = value
                            if player.rate != 0 { player.rate = value }
                        }
                    }
                } label: { Text("\(speed.formatted())×") }
                .help("Скорость воспроизведения")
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
                if !editingPosition { position = min(position, max(duration, 1)) }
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
