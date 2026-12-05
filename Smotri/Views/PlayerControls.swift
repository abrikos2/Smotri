import SwiftUI
import AVFoundation
import AVKit
import AppKit

@MainActor
enum DirectPlaybackPreparation {
    static func start(_ url: URL, player: AVPlayer, position: Double = 0, autoplay: Bool = true) async throws {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        for _ in 0..<60 {
            try Task.checkCancellation()
            guard player.currentItem === item else { throw CancellationError() }
            if item.status == .failed { throw item.error ?? URLError(.cannotDecodeContentData) }
            if item.status == .readyToPlay {
                if position.isFinite, position > 0 {
                    await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                }
                try Task.checkCancellation()
                guard player.currentItem === item else { throw CancellationError() }
                if autoplay {
                    let before = player.currentTime().seconds
                    player.play()
                    // A manifest being ready is not proof that its media segments actually play.
                    for _ in 0..<40 {
                        try Task.checkCancellation()
                        guard player.currentItem === item else { throw CancellationError() }
                        if item.status == .failed { throw item.error ?? URLError(.cannotDecodeContentData) }
                        let now = player.currentTime().seconds
                        if player.timeControlStatus == .playing, now.isFinite,
                           !before.isFinite || now > before + 0.04 { return }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    throw URLError(.timedOut)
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

/// Shared persisted settings for the unified native player.
enum PlaybackSkipSettings {
    static let automaticKey = "player.autoSkipSegments"
    static let delayKey = "player.autoSkipDelay"
    static let autoNextKey = "player.autoNextEpisode"
    static let defaultDelay = 5.0
}

struct ActivePlaybackSkip: Equatable {
    let label: String
    let start: Double
    let end: Double
    func remaining(at position: Double) -> Double { max(0, end - position) }
    func fraction(at position: Double) -> Double { min(1, max(0, remaining(at: position) / (end - start))) }
}

func activePlaybackSkip(opening: PlaybackSegment?, ending: PlaybackSegment?, position: Double, duration: Double) -> ActivePlaybackSkip? {
    guard position.isFinite, duration.isFinite, duration > 0 else { return nil }
    for (label, segment) in [("Пропустить опенинг", opening), ("Пропустить эндинг", ending)] {
        guard let start = segment?.start, let stop = segment?.stop,
              start.isFinite, stop.isFinite, start >= 0, stop > start,
              stop <= duration + 1 else { continue }
        let end = min(stop, duration)
        if position >= start, position < end {
            return ActivePlaybackSkip(label: label, start: start, end: end)
        }
    }
    return nil
}

/// Accumulate only while playback advances, not on pause or buffering.
struct PlaybackSkipCountdown {
    private(set) var segment: ActivePlaybackSkip?
    private(set) var elapsed: Double = 0
    private var lastPosition: Double?
    private var issued = false

    mutating func reset() { self = Self() }

    mutating func update(segment next: ActivePlaybackSkip?, position: Double,
                         advancing: Bool, delay: Double) -> Bool {
        guard let next else { reset(); return false }
        if segment != next {
            reset()
            segment = next
        }
        let delta = lastPosition.map { position - $0 } ?? 0
        lastPosition = position
        if delta < -0.5 || delta > 3 { elapsed = 0; issued = false }
        else if advancing, delta > 0 { elapsed += delta }
        guard advancing, !issued, elapsed >= max(0, delay) else { return false }
        issued = true
        return true
    }
}

struct PlaybackSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PlaybackSkipSettings.automaticKey) private var automatic = false
    @AppStorage(PlaybackSkipSettings.delayKey) private var delay = PlaybackSkipSettings.defaultDelay
    @AppStorage(PlaybackSkipSettings.autoNextKey) private var autoNext = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Настройки").font(.title2.bold())
            Text("Воспроизведение").font(.headline)
            Toggle("Автоматически включать следующую серию", isOn: $autoNext)
            Toggle("Автоматически пропускать опенинг и эндинг", isOn: $automatic)
            HStack {
                Text("Задержка автопропуска")
                Spacer()
                Stepper("\(Int(delay)) сек.", value: $delay, in: 0...30, step: 1)
                    .fixedSize()
            }.disabled(!automatic)
            Text("Автопропуск срабатывает после указанного времени воспроизведения внутри фрагмента. При отключении индикатор на кнопке показывает оставшуюся часть опенинга или эндинга.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Автоматический пропуск доступен только при наличии таймкодов текущего источника. Для таймкодов другого источника доступен ручной пропуск.")
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24)
        .frame(width: 440)
    }
}

/// One playback screen for native streams.
struct UnifiedPlayerScreen<Toolbar: View>: View {
    let player: AVPlayer
    var loading = false
    var error: String? = nil
    var opening: PlaybackSegment? = nil
    var ending: PlaybackSegment? = nil
    var skipTimingsVerified = true
    var episodes: [CatalogEpisode] = []
    var selectedEpisodeID: String? = nil
    var completedEpisodeIDs: Set<String> = []
    var episodeProgress: [String: Double] = [:]
    var title: String = ""
    var posterURL: URL? = nil
    var notice: String? = nil
    var errorSummary: String? = nil
    var onRetry: (() -> Void)? = nil
    var onLibraryPage: ((LibraryPage) -> Void)? = nil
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
    @State private var feedbackIcon: String?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var speedMenu = false
    @State private var showsDiagnostics = false
    @State private var pipController: AVPictureInPictureController?
    @State private var pipPossible = false
    @AppStorage(PlaybackSkipSettings.automaticKey) private var automaticSkip = false
    @AppStorage(PlaybackSkipSettings.delayKey) private var skipDelay = PlaybackSkipSettings.defaultDelay
    @State private var skipCountdown = PlaybackSkipCountdown()
    @State private var skipItemID: ObjectIdentifier?
    @AppStorage(PlaybackSkipSettings.autoNextKey) private var autoNext = true
    @State private var endedItemID: ObjectIdentifier?

    private var index: Int? { episodes.firstIndex { $0.id == selectedEpisodeID } }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if player.currentItem != nil {
                PlayerSurface(player: player, onLayer: { layer in
                    if AVPictureInPictureController.isPictureInPictureSupported() {
                        pipController = AVPictureInPictureController(playerLayer: layer)
                    }
                })
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).onEnded { toggleFullscreen() }
                        .exclusively(before: TapGesture().onEnded { togglePlayback() }))
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView {
                    Label("Не удалось открыть видео", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorSummary ?? "Сейчас ни один нативный поток не доступен.")
                        .frame(maxWidth: 480)
                } actions: {
                    VStack(spacing: 10) {
                        if let onRetry { Button("Повторить проверку", action: onRetry) }
                        Button("Диагностика") { showsDiagnostics = true }
                            .popover(isPresented: $showsDiagnostics) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Диагностика воспроизведения").font(.headline)
                                    ScrollView { Text(error).font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                                    HStack {
                                        Button("Копировать") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(error, forType: .string)
                                        }
                                        Spacer()
                                        Button("Закрыть") { showsDiagnostics = false }
                                    }
                                }.padding(16).frame(width: 440, height: 300)
                            }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: error) { _, _ in showsDiagnostics = false }
            } else if player.currentItem == nil {
                ContentUnavailableView("Выберите серию", systemImage: "play.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let feedbackIcon {
                Image(systemName: feedbackIcon)
                    .font(.system(size: 32, weight: .medium))
                    .frame(width: 70, height: 70)
                    .background(.black.opacity(0.30), in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if showToolbar || showsEpisodes || player.currentItem == nil || loading {
                VStack(spacing: 8) {
                    if let notice {
                        Text(notice).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.system(size: 16, weight: .bold)).lineLimit(1)
                            if let index {
                                Text(episodes[index].displayTitle)
                                    .font(.system(size: 32, weight: .bold)).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(clock(position)) / \(clock(duration))")
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                    }
                    LibrixTrack(value: $position, maximum: duration, color: SmotriTheme.accent, timeLabel: true) { active in
                        editing = active
                        if !active { seek(position) }
                    }
                    .accessibilityLabel("Позиция воспроизведения")
                    HStack(spacing: 0) {
                        HStack(spacing: 0) {
                            if let onLibraryPage {
                                Button { onLibraryPage(.releases) } label: {
                                    LibrixIcon(name: "view-column")
                                }.help("К списку релизов")
                            }
                            Button(action: onBack) {
                                AsyncImage(url: posterURL) { image in image.resizable().scaledToFill() } placeholder: { Image(systemName: "chevron.left") }
                                    .frame(width: 24, height: 24).clipShape(Circle())
                            }.help("К релизу")
                            if let onLibraryPage {
                                Button { onLibraryPage(.favorites) } label: {
                                    LibrixIcon(name: "star")
                                }.help("Избранное")
                            }
                            Button { showsEpisodes.toggle(); revealToolbar() } label: {
                                LibrixIcon(name: "playlist-play")
                            }.help("Эпизоды")
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 8) {
                            Button { step(-1) } label: { LibrixIcon(name: "skip-previous") }
                                .disabled(index.map { $0 == 0 } ?? true).help("Предыдущий эпизод")
                            Button { togglePlayback() } label: {
                                LibrixIcon(name: playing ? "pause" : "play", size: 40)
                            }
                            .buttonStyle(LibrixIconButtonStyle(size: SmotriTheme.playerPlaySize))
                            .disabled(loading || player.currentItem == nil)
                            .help(playing ? "Пауза" : "Воспроизвести")
                            Button { step(1) } label: { LibrixIcon(name: "skip-next") }
                                .disabled(index.map { $0 + 1 >= episodes.count } ?? true).help("Следующий эпизод")
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            Button {
                                volume = volume == 0 ? 1 : 0; player.volume = Float(volume)
                            } label: { Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 20)) }
                            .help("Звук")
                            LibrixTrack(value: $volume, maximum: 1, color: .white, step: 0.1) { _ in
                                player.volume = Float(volume)
                            }
                            .frame(width: 70)
                            .onChange(of: volume) { _, value in player.volume = Float(value) }
                            .accessibilityLabel("Громкость")
                            toolbar
                            Button {
                                speedMenu.toggle(); revealToolbar()
                            } label: {
                                Text("\(speed.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))))x")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .popover(isPresented: $speedMenu, arrowEdge: .bottom) {
                                VStack(spacing: 0) {
                                    ForEach(SmotriTheme.playerSpeeds, id: \.self) { rate in
                                        Button {
                                            speed = rate
                                            if player.rate != 0 { player.rate = rate }
                                            speedMenu = false
                                            revealToolbar()
                                        } label: {
                                            HStack {
                                                Text("\(rate.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))))x")
                                                Spacer()
                                                if rate == speed { Image(systemName: "checkmark") }
                                            }
                                            .font(.system(size: 13))
                                            .padding(.horizontal, 16).frame(height: 40)
                                            .background(rate == speed ? Color.white.opacity(0.12) : .clear)
                                            .contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }
                                }
                                .frame(width: 126)
                                .background(SmotriTheme.surface)
                            }
                            if AVPictureInPictureController.isPictureInPictureSupported() {
                                Button {
                                    guard let pipController else { return }
                                    if pipController.isPictureInPictureActive { pipController.stopPictureInPicture() }
                                    else if pipController.isPictureInPicturePossible { pipController.startPictureInPicture() }
                                } label: {
                                    Image(systemName: "pip.enter").font(.system(size: 22))
                                }
                                .disabled(!pipPossible)
                                .help("Картинка в картинке")
                            }
                            Button { toggleFullscreen() } label: {
                                if fullScreen {
                                    Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 24))
                                } else {
                                    LibrixIcon(name: "fullscreen", size: 28)
                                }
                            }.help("Полноэкранный режим")
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .buttonStyle(LibrixIconButtonStyle(size: SmotriTheme.playerControlSize))
                }
                .padding(.horizontal, SmotriTheme.playerInset)
                .padding(.bottom, SmotriTheme.playerInset)
                .padding(.top, 0)
                .background(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.5), location: 0.5), .init(color: .black.opacity(0.5), location: 1)], startPoint: .top, endPoint: .bottom))
                .onHover { hoveringToolbar = $0; revealToolbar() }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let skip = activeSkip, !loading, player.currentItem != nil, error == nil, !showsEpisodes {
                skipButton(skip)
                    .padding(.trailing, SmotriTheme.playerInset)
                    .padding(.bottom, showToolbar ? 180 : 32)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .animation(.easeInOut(duration: 0.18), value: showToolbar)
            }
            if showsEpisodes {
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.46)
                        .onTapGesture { showsEpisodes = false; revealToolbar() }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Эпизоды").font(.system(size: 20, weight: .medium))
                            Spacer()
                            Button { showsEpisodes = false; revealToolbar() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        }
                        Text("Список всех эпизодов релиза").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                        ScrollView {
                            UnifiedEpisodeList(episodes: episodes, selectedID: selectedEpisodeID, showHeading: false,
                                               completedIDs: completedEpisodeIDs, episodeProgress: episodeProgress) { episode in
                                showsEpisodes = false; onEpisode?(episode); revealToolbar()
                            }
                        }
                    }
                    .padding(16).frame(width: SmotriTheme.playerDrawerWidth).frame(maxHeight: .infinity)
                    .background(SmotriTheme.surface)
                }
                .transition(.move(edge: .leading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(PlayerMouseActivity { revealToolbar() })
        .focusable().focusEffectDisabled()
        .onKeyPress(.space) { togglePlayback(); return .handled }
        .onKeyPress(.leftArrow) { seek(position - 10); showFeedback("backward.fill"); revealToolbar(); return .handled }
        .onKeyPress(.rightArrow) { seek(position + 10); showFeedback("forward.fill"); revealToolbar(); return .handled }
        .onKeyPress("f") { toggleFullscreen(); return .handled }
        .onAppear { fullScreen = NSApplication.shared.keyWindow?.styleMask.contains(.fullScreen) ?? false; revealToolbar() }
        .onDisappear {
            hideTask?.cancel()
            feedbackTask?.cancel()
            if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard autoNext, !loading, error == nil,
                  let item = notification.object as? AVPlayerItem, item === player.currentItem,
                  endedItemID != ObjectIdentifier(item),
                  let index, episodes.indices.contains(index + 1) else { return }
            endedItemID = ObjectIdentifier(item)
            step(1)
        }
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
                updateAutomaticSkip()
                pipPossible = pipController?.isPictureInPicturePossible == true || pipController?.isPictureInPictureActive == true
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private var activeSkip: ActivePlaybackSkip? {
        activePlaybackSkip(opening: opening, ending: ending, position: position, duration: duration)
    }

    private func skipButton(_ skip: ActivePlaybackSkip) -> some View {
        let auto = automaticSkip && skipTimingsVerified
        let delay = max(0, skipDelay)
        let remaining = auto ? max(0, delay - skipCountdown.elapsed) : skip.remaining(at: position)
        let fraction = auto ? (delay > 0 ? remaining / delay : 0) : skip.fraction(at: position)
        return Button {
            seek(skip.end)
        } label: {
            Text(skip.label)
                .font(.system(size: 18, weight: .medium))
                .padding(.horizontal, 22).padding(.vertical, 14)
            .background {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Color.black.opacity(0.16)
                        Color.gray.opacity(0.24)
                            .frame(width: proxy.size.width * min(1, max(0, fraction)))
                            .animation(.linear(duration: 0.2), value: fraction)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.38), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .help(skipTimingsVerified ? skip.label : "Таймкод из объединённой серии; может отличаться для этой озвучки")
    }

    private func updateAutomaticSkip() {
        let item = player.currentItem.map(ObjectIdentifier.init)
        if item != skipItemID {
            skipItemID = item
            skipCountdown.reset()
        }
        guard automaticSkip, skipTimingsVerified, !loading, !editing, error == nil,
              player.currentItem?.status == .readyToPlay else {
            skipCountdown.reset()
            return
        }
        let advancing = player.timeControlStatus == .playing
        if skipCountdown.update(segment: activeSkip, position: position, advancing: advancing, delay: skipDelay),
           let skip = activeSkip {
            seek(skip.end)
        }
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
        if player.rate == 0 {
            player.playImmediately(atRate: speed)
            showFeedback("play.fill")
        } else {
            player.pause()
            showFeedback("pause.fill")
        }
        revealToolbar()
    }

    private func showFeedback(_ icon: String) {
        feedbackTask?.cancel()
        feedbackIcon = icon
        feedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.12)) { feedbackIcon = nil }
        }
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
            guard !Task.isCancelled, !hoveringToolbar, !showsEpisodes, !speedMenu, player.rate != 0 else { return }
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
    var onLayer: ((AVPlayerLayer) -> Void)? = nil

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        let callback = onLayer
        let layer = view.playerLayer
        Task { @MainActor in callback?(layer) }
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


/// Vuetify-like thin track, circular thumb and time label; no native Aqua slider chrome.
struct LibrixTrack: View {
    @Binding var value: Double
    let maximum: Double
    let color: Color
    var timeLabel = false
    var step: Double? = nil
    let editingChanged: (Bool) -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 12)
            let x = width * SmotriTheme.playbackFraction(value, maximum: maximum) + 6
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.30))
                    .frame(width: width, height: 2)
                    .offset(x: 6)
                Capsule().fill(color)
                    .frame(width: max(0, x - 6), height: 2)
                    .offset(x: 6)
                Circle().fill(color)
                    .frame(width: hovering || dragging ? 16 : 12, height: hovering || dragging ? 16 : 12)
                    .position(x: x, y: geometry.size.height / 2)
                if timeLabel && (hovering || dragging) {
                    Text(timeString(value))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .frame(width: 56, height: 25)
                        .background(SmotriTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                        .position(x: min(max(x, 28), max(28, geometry.size.width - 28)), y: -8)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                guard maximum > 0 else { return }
                if !dragging { dragging = true; editingChanged(true) }
                setValue(fraction: (gesture.location.x - 6) / width)
            }.onEnded { gesture in
                guard dragging else { return }
                setValue(fraction: (gesture.location.x - 6) / width)
                dragging = false
                editingChanged(false)
            })
        }
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(timeLabel ? timeString(value) : "\(Int(value * 100))%")
        .accessibilityAdjustableAction { direction in
            guard maximum > 0 else { return }
            editingChanged(true)
            let delta = step ?? 10
            switch direction {
            case .increment: value = min(maximum, value + delta)
            case .decrement: value = max(0, value - delta)
            @unknown default: break
            }
            editingChanged(false)
        }
    }

    private func setValue(fraction: Double) {
        let raw = SmotriTheme.playbackValue(fraction, maximum: maximum)
        value = step.map { min(maximum, (raw / $0).rounded() * $0) } ?? raw
    }

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}
