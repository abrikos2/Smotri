import SwiftUI
import AVFoundation
import AVKit
import Combine
import AppKit

@MainActor
enum DirectPlaybackPreparation {
    static func start(_ url: URL, player: AVPlayer, position: Double = 0, autoplay: Bool = true,
                      beforePlay: () -> Void = {}) async throws {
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
                    beforePlay()
                    let before = player.currentTime().seconds
                    player.play()
                    // A manifest being ready is not proof that its media segments actually play.
                    for attempt in 0..<120 {
                        try Task.checkCancellation()
                        guard player.currentItem === item else { throw CancellationError() }
                        if item.status == .failed { throw item.error ?? URLError(.cannotDecodeContentData) }
                        let now = player.currentTime().seconds
                        if attempt == 20, player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                           now.isFinite, PlaybackHealth.bufferedSeconds(item, at: now) >= 2 {
                            player.playImmediately(atRate: player.defaultRate)
                        }
                        if player.timeControlStatus == .paused { return }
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

private struct PlayerWindowActivity: NSViewRepresentable {
    let hideCursor: Bool
    let action: () -> Void
    let onLeaveWindow: () -> Void
    let onReturn: () -> Void

    func makeNSView(context: Context) -> PlayerMouseMonitor { PlayerMouseMonitor() }

    func updateNSView(_ view: PlayerMouseMonitor, context: Context) {
        view.action = action
        view.onLeaveWindow = onLeaveWindow
        view.onReturn = onReturn
        view.hideCursor = hideCursor
    }

    static func dismantleNSView(_ view: PlayerMouseMonitor, coordinator: ()) {
        view.detach()
    }
}

private final class PlayerMouseMonitor: NSView {
    var action: (() -> Void)?
    var onLeaveWindow: (() -> Void)?
    var onReturn: (() -> Void)?
    var hideCursor = false {
        didSet { updateCursor() }
    }
    private var cursorIsHidden = false
    private var monitor: Any?
    private var tracking: NSTrackingArea?
    private var wasAway = false
    private var changingFullScreen = false
    private var windowActivityTask: Task<Void, Never>?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        wasAway = isAway(from: window)
        changingFullScreen = false
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: window)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowActivityChanged), name: name, object: window)
        }
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(willChangeFullScreen), name: name, object: window)
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(didChangeFullScreen), name: name, object: window)
        }
        // AVKit may prohibit entering PiP once the window is fully occluded.
        NotificationCenter.default.addObserver(self, selector: #selector(willLeaveWindow),
            name: NSWindow.willMiniaturizeNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(willLeaveWindow),
            name: NSApplication.willResignActiveNotification, object: NSApp)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowActivityChanged), name: name, object: NSApp)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(windowActivityChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            guard let self, event.window === self.window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            self.setCursorHidden(false)
            self.action?()
            return event
        }
        updateCursor()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseExited(with event: NSEvent) { setCursorHidden(false) }

    @objc private func willLeaveWindow() {
        guard !changingFullScreen, !wasAway else { return }
        windowActivityTask?.cancel()
        wasAway = true
        onLeaveWindow?()
    }

    @objc private func windowResignedKey() {
        setCursorHidden(false)
        windowActivityChanged()
    }

    @objc private func windowActivityChanged() {
        guard !changingFullScreen else { return }
        windowActivityTask?.cancel()
        windowActivityTask = Task { @MainActor [weak self] in
            // Window focus and Space notifications can arrive during the same transition.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, let window else { return }
            let away = isAway(from: window)
            guard away != wasAway else { return }
            wasAway = away
            if away { onLeaveWindow?() } else { onReturn?() }
        }
    }

    @objc private func willChangeFullScreen() {
        changingFullScreen = true
        windowActivityTask?.cancel()
    }

    @objc private func didChangeFullScreen() {
        changingFullScreen = false
        windowActivityChanged()
    }

    private func isAway(from window: NSWindow) -> Bool {
        if window.isMiniaturized || !window.isOnActiveSpace || !NSApp.isActive { return true }
        guard let keyWindow = NSApp.keyWindow else { return false }
        return keyWindow !== window && keyWindow.sheetParent !== window && keyWindow.parent !== window
    }

    private func updateCursor() {
        guard hideCursor, let window, window.isKeyWindow,
              bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else {
            setCursorHidden(false)
            return
        }
        setCursorHidden(true)
    }

    private func setCursorHidden(_ hidden: Bool) {
        guard hidden != cursorIsHidden else { return }
        cursorIsHidden = hidden
        if hidden { NSCursor.hide() }
        else { NSCursor.unhide() }
    }

    func detach() {
        windowActivityTask?.cancel()
        windowActivityTask = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        setCursorHidden(false)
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

private enum PictureInPictureSettings {
    static let automaticKey = "player.autoPictureInPicture"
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
    let onClearCache: () async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PlaybackSkipSettings.automaticKey) private var automatic = false
    @AppStorage(PlaybackSkipSettings.delayKey) private var delay = PlaybackSkipSettings.defaultDelay
    @AppStorage(PlaybackSkipSettings.autoNextKey) private var autoNext = true
    @AppStorage(PictureInPictureSettings.automaticKey) private var automaticPictureInPicture = true
    @State private var clearedCache = false
    @State private var clearingCache = false
    @State private var cacheError = false
    @State private var cacheSize = "Подсчёт…"
    @AppStorage(EpisodeAlerts.preferenceKey) private var episodeNotifications = false
    @State private var notificationStatus: String?
    @State private var notifying = false

    enum Section: String, CaseIterable {
        case playback = "Просмотр"
        case priorities = "Приоритеты"
        case notifications = "Уведомления"
        case cache = "Кэш"
    }
    @State var section: Section = .playback

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Настройки").font(.system(size: 23, weight: .semibold))
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 4) {
                ForEach(Section.allCases, id: \.self) { item in
                    Button { section = item } label: {
                        Text(item.rawValue).font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity).frame(height: 32)
                            .background(section == item ? SmotriTheme.accent : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(3).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 7))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch section {
                    case .playback: playback
                    case .priorities: PlaybackPriorityEditor()
                    case .notifications: notifications
                    case .cache: cache
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8).padding(.vertical, 4)
            }.id(section)
        }
        .buttonStyle(LibrixButtonStyle())
        .toggleStyle(.switch).controlSize(.small)
        .foregroundStyle(.white).padding(24).frame(width: 560, height: 484)
        .background(SmotriTheme.background)
    }

    @ViewBuilder private var playback: some View {
            Text("Воспроизведение").font(.headline)
            Toggle("Автоматически включать следующую серию", isOn: $autoNext)
            Toggle("Картинка в картинке при уходе из плеера", isOn: $automaticPictureInPicture)
                .disabled(!AVPictureInPictureController.isPictureInPictureSupported())
                .help("При переключении окна или рабочего стола во время просмотра")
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
    }

    @ViewBuilder private var cache: some View {
            Text("Кэш").font(.headline)
            HStack {
                Button {
                    clearingCache = true
                    clearedCache = false
                    cacheError = false
                    Task {
                        defer { clearingCache = false }
                        do {
                            try await onClearCache()
                            clearedCache = true
                        } catch { cacheError = true }
                    }
                } label: {
                    if clearingCache {
                        Text("Сброс кэша…")
                    } else {
                        Text("Сбросить кэш · \(cacheSize)").monospacedDigit()
                    }
                }
                .disabled(clearingCache)
                .help("Объём постеров и сетевого кэша на диске")
                .task(id: !clearingCache && scenePhase == .active) {
                    // The feed starts downloading visible posters again as soon as
                    // clearing completes. Keep the amount current only on this tab.
                    guard !clearingCache, scenePhase == .active else { return }
                    while !Task.isCancelled {
                        await measureCache()
                        try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200))
                    }
                }
                if clearedCache {
                    Label("Кэш сброшен", systemImage: "checkmark").foregroundStyle(.secondary)
                }
            }
            if cacheError {
                Text("Не удалось сбросить кэш. Попробуйте ещё раз.").font(.caption).foregroundStyle(.orange)
            }
            Text("Smotri заново загрузит постеры, каталог и данные плееров. История, избранное и аккаунты сохранятся.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Постеры удаляются автоматически, если приложение не открывало их 30 дней.")
                .font(.caption).foregroundStyle(.secondary)
    }

    private func measureCache() async {
        do {
            let posters = try await PosterCache.shared.diskBytes()
            guard !Task.isCancelled else { return }
            // The separate AnimeGO session is ephemeral and uses memory only.
            let bytes = posters + Int64(URLCache.shared.currentDiskUsage)
            cacheSize = bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "ru_RU")))
        } catch {
            if !Task.isCancelled { cacheSize = "Размер недоступен" }
        }
    }

    @ViewBuilder private var notifications: some View {
            Text("Уведомления").font(.headline)
            Toggle("Системные уведомления о новых сериях", isOn: Binding(
                get: { episodeNotifications },
                set: { enabled in
                    if enabled {
                        notificationAction {
                            episodeNotifications = try await EpisodeAlerts.shared.requestAuthorization()
                            if !episodeNotifications { notificationStatus = "Разрешите уведомления Smotri в настройках macOS." }
                        }
                    } else {
                        episodeNotifications = false
                    }
                }
            ))
            Button("Отправить тестовое уведомление") {
                notificationAction {
                    try await EpisodeAlerts.shared.sendTest()
                    notificationStatus = "Тестовое уведомление отправлено."
                }
            }
            .disabled(notifying)
            if let notificationStatus {
                Text(notificationStatus).font(.caption).foregroundStyle(.secondary)
            }
    }

    private func notificationAction(_ action: @escaping () async throws -> Void) {
        guard !notifying else { return }
        notifying = true
        notificationStatus = nil
        Task {
            defer { notifying = false }
            do { try await action() }
            catch { notificationStatus = "Не удалось показать уведомление. Проверьте разрешение Smotri в настройках macOS." }
        }
    }
}

/// One playback screen for native streams.
struct UnifiedPlayerScreen<Toolbar: View>: View {
    let player: AVPlayer
    var loading = false
    var keepsToolbarVisible = false
    var error: String? = nil
    var opening: PlaybackSegment? = nil
    var ending: PlaybackSegment? = nil
    var skipTimingsVerified = true
    var episodes: [CatalogEpisode] = []
    var selectedEpisodeID: String? = nil
    var upcomingEpisodes: [Double: UpcomingEpisode] = [:]
    var completedEpisodeIDs: Set<String> = []
    var episodeProgress: [String: Double] = [:]
    var title: String = ""
    var poster = PosterReference(url: nil)
    var notice: String? = nil
    var errorSummary: String? = nil
    var onRetry: (() -> Void)? = nil
    var onRetryStream: (() -> Void)? = nil
    var onAlternative: (() -> Void)? = nil
    @State private var stalled: [String] = []
    @State private var sleepRevision = 0
    @State private var sleeping = false
    @State private var failedItem: ObjectIdentifier?
    var playbackWebsite: URL? = nil
    var onLibraryPage: ((LibraryPage) -> Void)? = nil
    var onEpisode: ((CatalogEpisode) -> Void)? = nil
    var seasons: [SeasonContinuation] = []
    var canContinueSeason = false
    var onSeason: ((SeasonContinuation) -> Void)? = nil
    let onBack: () -> Void
    @ViewBuilder let toolbar: Toolbar
    @State private var showsEpisodes = false
    @State private var showToolbar = true
    private enum ControlsRegion { case timeline, navigation, transport, settings }
    @State private var hoveredRegions: Set<ControlsRegion> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hideTask: Task<Void, Never>?
    @State private var fullScreen = false
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var editing = false
    @State private var pendingSeek: (id: UUID, item: ObjectIdentifier, position: Double)?
    @State private var playing = false
    @State private var volume = 1.0
    @State private var lastAudibleVolume = 1.0
    @AppStorage("player.playbackSpeed") private var speed: Double = 1
    @State private var feedbackIcon: String?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var speedMenu = false
    @State private var showsDiagnostics = false
    @State private var displayedNotice: String?
    @State private var pipController: AVPictureInPictureController?
    @State private var systemPlayback = SystemPlayback()
    // Preserve the publisher across SwiftUI's 200 ms progress redraws.
    @State private var mediaTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    @State private var pipPossible = false
    @AppStorage(PictureInPictureSettings.automaticKey) private var automaticPictureInPicture = true
    @AppStorage(PlaybackSkipSettings.automaticKey) private var automaticSkip = false
    @AppStorage(PlaybackSkipSettings.delayKey) private var skipDelay = PlaybackSkipSettings.defaultDelay
    @State private var skipCountdown = PlaybackSkipCountdown()
    @State private var skipItemID: ObjectIdentifier?
    @State private var cancelledSkips: Set<String> = []
    @AppStorage(PlaybackSkipSettings.autoNextKey) private var autoNext = true
    @State private var endedItemID: ObjectIdentifier?

    private struct AutomaticSkipContext: Equatable {
        let opening: PlaybackSegment?
        let ending: PlaybackSegment?
        let enabled: Bool
        let timingsVerified: Bool
        let delay: Double
        let playbackUnavailable: Bool
    }

    private var automaticSkipContext: AutomaticSkipContext {
        AutomaticSkipContext(opening: opening, ending: ending, enabled: automaticSkip, timingsVerified: skipTimingsVerified,
                             delay: skipDelay, playbackUnavailable: loading || error != nil)
    }

    private var index: Int? { episodes.firstIndex { $0.id == selectedEpisodeID } }
    private var selectedEpisodeNumber: Double? { index.map { episodes[$0].number } }
    private var controlsPinned: Bool {
        !stalled.isEmpty || keepsToolbarVisible || showsEpisodes || speedMenu || showsDiagnostics || loading || error != nil || player.currentItem == nil
    }
    private var controlsVisible: Bool { showToolbar || controlsPinned }
    private var controlsAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.21) }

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
                        .exclusively(before: TapGesture().onEnded { togglePlayback(hideOnPause: true) }))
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
                        if let playbackWebsite { Link("Открыть на сайте источника", destination: playbackWebsite) }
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
            if !stalled.isEmpty, !loading, error == nil {
                VStack(spacing: 14) {
                    Text("Воспроизведение остановилось").font(.headline)
                    Text("Серия и позиция сохранены").foregroundStyle(SmotriTheme.muted)
                    HStack {
                        Button("Повторить") { stalled = []; onRetryStream?() }
                        if let onAlternative {
                            Button("Другой поток") { stalled = []; onAlternative() }
                        }
                    }.buttonStyle(LibrixButtonStyle())
                    Button("Диагностика") { showsDiagnostics = true }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showsDiagnostics) {
                            Text(stalled.joined(separator: "\n\n")).textSelection(.enabled)
                                .font(.system(.caption, design: .monospaced))
                                .padding(18).frame(width: 380).background(SmotriTheme.surface)
                        }
                }
                .padding(22).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            }
            if let feedbackIcon {
                Image(systemName: feedbackIcon)
                    .font(.system(size: 32, weight: .medium))
                    .frame(width: 70, height: 70)
                    .background(.black.opacity(0.30), in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: reduceMotion ? 1 : 0.94).combined(with: .opacity))
            }
            VStack(spacing: 8) {
                if let notice = displayedNotice {
                    Text(notice).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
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
                .allowsHitTesting(false)
                LibrixTrack(value: $position, maximum: duration, color: SmotriTheme.accent, timeLabel: true) { active in
                    editing = active
                    if !active { seek(position); revealToolbar() }
                }
                .accessibilityLabel("Позиция воспроизведения")
                .onHover { updateHover(.timeline, inside: $0) }
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if let onLibraryPage {
                            Button { onLibraryPage(.releases) } label: {
                                LibrixIcon(name: "view-column")
                            }.help("К списку релизов")
                        }
                        Button(action: onBack) {
                            CachedPoster(poster: poster) { image in image.resizable().scaledToFill() } placeholder: { Image(systemName: "chevron.left") }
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
                    }
                    .onHover { updateHover(.navigation, inside: $0) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: SmotriTheme.playerControlSpacing) {
                        Button { step(-1) } label: { LibrixIcon(name: "skip-previous") }
                            .disabled(adjacentEpisode(-1) == nil).help("Предыдущий эпизод")
                        Button { togglePlayback() } label: {
                            LibrixIcon(name: playing ? "pause" : "play", size: 40)
                                .contentTransition(.opacity)
                                .animation(controlsAnimation, value: playing)
                        }
                        .buttonStyle(LibrixIconButtonStyle(size: SmotriTheme.playerPlaySize))
                        .disabled(loading || player.currentItem == nil)
                        .help(playing ? "Пауза" : "Воспроизвести")
                        Button { step(1) } label: { LibrixIcon(name: "skip-next") }
                            .disabled(!canStepForward).help(nextSeason == nil ? "Следующий эпизод" : "Следующий сезон")
                            .accessibilityLabel(nextSeason == nil ? "Следующая серия" : "Следующий сезон")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .onHover { updateHover(.transport, inside: $0) }
                    HStack(spacing: SmotriTheme.playerControlSpacing) {
                        Button {
                            volume = volume == 0 ? lastAudibleVolume : 0
                        } label: { Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 20)) }
                        .help("Звук")
                        LibrixTrack(value: $volume, maximum: 1, color: .white, step: 0.2) { _ in }
                        .frame(width: 70)
                        .onChange(of: volume) { _, value in
                            player.volume = Float(value)
                            if value > 0 { lastAudibleVolume = value }
                        }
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
                                        speed = Double(rate)
                                        player.defaultRate = rate
                                        if player.rate != 0 { player.rate = rate }
                                        speedMenu = false
                                        revealToolbar()
                                    } label: {
                                        HStack {
                                            Text("\(rate.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))))x")
                                            Spacer()
                                            if Double(rate) == speed { Image(systemName: "checkmark") }
                                        }
                                        .font(.system(size: 13))
                                        .padding(.horizontal, 16).frame(height: 40)
                                        .background(Double(rate) == speed ? Color.white.opacity(0.12) : .clear)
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
                    .onHover { updateHover(.settings, inside: $0) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .buttonStyle(LibrixIconButtonStyle(size: SmotriTheme.playerControlSize))
            }
            .padding(.horizontal, SmotriTheme.playerInset)
            .padding(.bottom, SmotriTheme.playerInset)
            .padding(.top, 0)
            .background {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.60), location: 0.38),
                    .init(color: .black.opacity(0.73), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                    .padding(.top, -120)
                    .allowsHitTesting(false)
            }
            .opacity(controlsVisible ? 1 : 0)
            .offset(y: controlsVisible || reduceMotion ? 0 : 6)
            .allowsHitTesting(controlsVisible)
            .accessibilityHidden(!controlsVisible)
            .animation(controlsAnimation, value: controlsVisible)
            .onChange(of: controlsVisible) { _, visible in
                if !visible { hoveredRegions.removeAll() }
            }
            if let skip = activeSkip, !loading, player.currentItem != nil, error == nil, !showsEpisodes {
                skipControls(skip)
                    .padding(.trailing, SmotriTheme.playerInset)
                    .padding(.bottom, controlsVisible ? 180 : 32)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .animation(controlsAnimation, value: controlsVisible)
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
                        Text(title).lineLimit(2).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                        ScrollView {
                            UnifiedEpisodeList(episodes: episodes, selectedID: selectedEpisodeID,
                                               upcomingEpisodes: upcomingEpisodes, showHeading: false,
                                               completedIDs: completedEpisodeIDs, episodeProgress: episodeProgress) { episode in
                                showsEpisodes = false; onEpisode?(episode); revealToolbar()
                            }
                            if seasons.count > 1 {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Сезоны и части").font(.headline).padding(.top, 14)
                                    ForEach(seasons) { season in
                                        if season.isCurrent || !season.available {
                                            seasonRow(season).accessibilityAddTraits(season.isCurrent ? .isSelected : [])
                                        } else {
                                            Button {
                                                showsEpisodes = false
                                                onSeason?(season)
                                            } label: { seasonRow(season) }
                                            .buttonStyle(.plain)
                                            .disabled(loading)
                                        }
                                    }
                                }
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
        .background(PlayerWindowActivity(hideCursor: !controlsVisible, action: revealToolbar,
                                         onLeaveWindow: startAutomaticPictureInPicture, onReturn: {
            pipController?.stopPictureInPicture()
        }))
        .focusable().focusEffectDisabled()
        .onKeyPress(.space) { togglePlayback(); return .handled }
        .onKeyPress(.leftArrow) { seekBy(-5) }
        .onKeyPress(.rightArrow) { seekBy(5) }
        .onKeyPress("f") { toggleFullscreen(); return .handled }
        .onKeyPress("j") { seekBy(-10) }
        .onKeyPress("k") { togglePlayback(); return .handled }
        .onKeyPress("l") { seekBy(10) }
        .onChange(of: controlsPinned) { _, _ in revealToolbar() }
        .onChange(of: selectedEpisodeNumber) { _, _ in
            cancelledSkips.removeAll()
            skipCountdown.reset()
        }
        .onReceive(player.publisher(for: \.rate).receive(on: RunLoop.main)) { _ in updatePlaying() }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { _ in updatePlaying() }
        .onAppear {
            if !SmotriTheme.playerSpeeds.contains(Float(speed)) { speed = 1 }
            player.defaultRate = Float(speed)
            systemPlayback.start(poster: poster)
            fullScreen = NSApplication.shared.keyWindow?.styleMask.contains(.fullScreen) ?? false
            volume = Double(player.volume)
            if volume > 0 { lastAudibleVolume = volume }
            updatePlaying()
            revealToolbar()
        }
        .onDisappear {
            hideTask?.cancel()
            feedbackTask?.cancel()
            systemPlayback.stop()
            if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
            guard autoNext, !loading, error == nil,
                  let item = notification.object as? AVPlayerItem, item === player.currentItem,
                  endedItemID != ObjectIdentifier(item),
                  canStepForward else { return }
            endedItemID = ObjectIdentifier(item)
            step(1)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in fullScreen = false }
        .task(id: notice) {
            displayedNotice = notice
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(controlsAnimation) { displayedNotice = nil }
        }
        .onReceive(mediaTimer) { _ in
            guard !loading, error == nil, player.currentItem?.status == .readyToPlay else {
                systemPlayback.suspend()
                return
            }
            systemPlayback.update(title: title, episode: selectedEpisodeNumber, duration: duration, position: position,
                                  rate: player.timeControlStatus == .playing ? player.rate : 0, next: canStepForward, previous: adjacentEpisode(-1) != nil) { action in
                switch action {
                case .play: if player.timeControlStatus == .paused { togglePlayback() }
                case .pause: player.pause()
                case .toggle: togglePlayback()
                case .next: step(1)
                case .previous: step(-1)
                case .seek(let value): if value.isFinite { seek(value) }
                case .skip(let value): _ = seekBy(value)
                }
            }
        }
        .task(id: automaticSkipContext) {
            // The player can appear before the stream and its timecodes are ready.
            // Restart polling when those inputs change so it reads the current values.
            skipCountdown.reset()
            while !Task.isCancelled {
                let seconds = player.currentTime().seconds
                let total = player.currentItem?.duration.seconds ?? 0
                duration = total.isFinite ? max(total, 0) : 0
                if pendingSeek?.item != player.currentItem.map(ObjectIdentifier.init) {
                    pendingSeek = nil
                }
                if !editing, pendingSeek == nil {
                    position = seconds.isFinite ? min(max(seconds, 0), max(duration, 1)) : 0
                }
                updateAutomaticSkip()
                pipPossible = pipController?.isPictureInPicturePossible == true || pipController?.isPictureInPictureActive == true
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            sleeping = true
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            sleeping = false
            sleepRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            if let item = event.object as? AVPlayerItem, item === player.currentItem { failedItem = ObjectIdentifier(item) }
        }
        .task(id: "\(loading)-\(error != nil)-\(sleeping)-\(sleepRevision)") {
            stalled = []
            guard !loading, error == nil, !sleeping else { return }
            var health = PlaybackHealth()
            var otherAudio: ForegroundAudioMonitor?
            while !Task.isCancelled {
                let seeking = editing || pendingSeek != nil
                if let item = player.currentItem, !seeking, stalled.isEmpty {
                    if item.status == .failed || failedItem == ObjectIdentifier(item) {
                        failedItem = nil
                        if player.timeControlStatus != .paused, let onAlternative { onAlternative(); return }
                        stalled = [PlaybackHealth.diagnostic(player)]
                    } else {
                        health.tick(player: player, seeking: false, speed: Float(speed))
                        if health.exhausted {
                            stalled = health.samples
                            player.pause()
                        }
                    }
                } else if seeking {
                    stalled = []
                    health = PlaybackHealth()
                }
                if player.timeControlStatus == .paused {
                    otherAudio = nil
                } else if let monitor = otherAudio {
                    if monitor.startedPlaying() { player.pause() }
                } else {
                    otherAudio = ForegroundAudioMonitor()
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private var activeSkip: ActivePlaybackSkip? {
        activePlaybackSkip(opening: opening, ending: ending, position: position, duration: duration)
    }

    private func startAutomaticPictureInPicture() {
        guard automaticPictureInPicture, !loading, error == nil,
              player.currentItem?.status == .readyToPlay, player.timeControlStatus != .paused,
              let pipController, pipController.isPictureInPicturePossible, !pipController.isPictureInPictureActive else { return }
        pipController.startPictureInPicture()
    }

    private func automaticSkipEnabled(for skip: ActivePlaybackSkip) -> Bool {
        automaticSkip && skipTimingsVerified && !cancelledSkips.contains(skip.label)
    }

    private func skipControls(_ skip: ActivePlaybackSkip) -> some View {
        HStack(spacing: 6) {
            skipButton(skip)
            if automaticSkipEnabled(for: skip) {
                Button {
                    cancelledSkips.insert(skip.label)
                    skipCountdown.reset()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Отменить этот автопропуск")
                .help("Отменить этот автопропуск")
            }
        }
    }

    private func skipButton(_ skip: ActivePlaybackSkip) -> some View {
        let auto = automaticSkipEnabled(for: skip)
        let delay = max(0, skipDelay)
        let remaining = auto ? max(0, delay - skipCountdown.elapsed) : skip.remaining(at: position)
        let fraction = auto ? (delay > 0 ? remaining / delay : 0) : skip.fraction(at: position)
        return Button {
            seek(skip.end, exact: true)
        } label: {
            Text(skip.label)
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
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
        guard let skip = activeSkip, automaticSkipEnabled(for: skip), !loading, !editing, pendingSeek == nil, error == nil,
              player.currentItem?.status == .readyToPlay else {
            skipCountdown.reset()
            return
        }
        let advancing = player.timeControlStatus == .playing
        if skipCountdown.update(segment: skip, position: position, advancing: advancing, delay: skipDelay) {
            seek(skip.end, exact: true)
        }
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
        let value = Int(seconds)
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }

    private func seekBy(_ offset: Double) -> KeyPress.Result {
        guard !loading, let item = player.currentItem, duration > 0 else { return .ignored }
        let current = player.currentTime().seconds
        let target = pendingSeek.flatMap { $0.item == ObjectIdentifier(item) ? $0.position : nil }
            ?? (current.isFinite ? current : position)
        seek(target + offset)
        return .handled
    }

    private func seek(_ seconds: Double, exact: Bool = false) {
        guard duration > 0, let item = player.currentItem else { return }
        let destination = min(max(seconds, 0), duration)
        let id = UUID()
        pendingSeek = (id, ObjectIdentifier(item), destination)
        position = destination
        let tolerance: CMTime = exact ? .zero : CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: destination, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
            Task { @MainActor in
                if pendingSeek?.id == id { pendingSeek = nil }
            }
        }
    }

    private func updatePlaying() {
        playing = player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }

    private func togglePlayback(hideOnPause: Bool = false) {
        guard !loading, player.currentItem != nil else { return }
        if !stalled.isEmpty { stalled = []; onRetryStream?(); return }
        if player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            player.pause()
            playing = false
            showFeedback("pause.fill")
            if hideOnPause, !controlsPinned {
                hideTask?.cancel()
                withAnimation(controlsAnimation) { showToolbar = false }
                return
            }
        } else {
            player.playImmediately(atRate: Float(speed))
            playing = true
            showFeedback("play.fill")
        }
        revealToolbar()
    }

    private func showFeedback(_ icon: String) {
        feedbackTask?.cancel()
        withAnimation(controlsAnimation) { feedbackIcon = icon }
        feedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            withAnimation(controlsAnimation) { feedbackIcon = nil }
        }
    }

    private func adjacentEpisode(_ delta: Int) -> CatalogEpisode? {
        guard let index, episodes.indices.contains(index + delta) else { return nil }
        let episode = episodes[index + delta]
        return upcomingEpisodes[episode.number] == nil ? episode : nil
    }

    private func seasonRow(_ item: SeasonContinuation) -> some View {
        let active = item.isCurrent
        let upcoming = item.source.announced || AnnouncementIndex.shared.contains(item.source.suggestion)
        return HStack(spacing: 10) {
            Image(systemName: active ? "waveform" : upcoming ? "calendar" : item.available ? "play.fill" : "play.slash")
                .font(.system(size: 14))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    .multilineTextAlignment(.leading)
                let hint = active ? "Выбрано" : upcoming ? "Анонс" : item.available ? nil : "Недоступно"
                let labels = [item.subtitle(in: seasons), hint].compactMap { $0 }
                if !labels.isEmpty {
                    Text(labels.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(SmotriTheme.muted)
                }
            }
            Spacer(minLength: 0)
            if active { Image(systemName: "checkmark") }
            else if item.available { Image(systemName: "chevron.right").foregroundStyle(SmotriTheme.muted) }
        }
        .foregroundStyle(active || item.available ? Color.white : SmotriTheme.muted)
        .padding(12)
        .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            if active { RoundedRectangle(cornerRadius: 6).strokeBorder(SmotriTheme.accent, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
    }

    private var nextSeason: SeasonContinuation? {
        guard canContinueSeason, let index, index == episodes.count - 1 else { return nil }
        return seasons.first { $0.automatic && !$0.isCurrent && $0.available }
    }

    private var canStepForward: Bool { !loading && (adjacentEpisode(1) != nil || nextSeason != nil) }

    private func step(_ delta: Int) {
        guard !loading else { return }
        if let episode = adjacentEpisode(delta) { onEpisode?(episode) }
        else if delta == 1, let nextSeason { onSeason?(nextSeason) }
        else { return }
        revealToolbar()
    }

    private func toggleFullscreen() { NSApplication.shared.keyWindow?.toggleFullScreen(nil); revealToolbar() }

    private func updateHover(_ region: ControlsRegion, inside: Bool) {
        if inside {
            hoveredRegions.insert(region)
        } else {
            hoveredRegions.remove(region)
        }
        if showToolbar { revealToolbar() }
    }

    private func revealToolbar() {
        if !showToolbar {
            withAnimation(controlsAnimation) { showToolbar = true }
        }
        hideTask?.cancel()
        guard !controlsPinned, hoveredRegions.isEmpty, !editing else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, !controlsPinned, hoveredRegions.isEmpty, !editing else { return }
            withAnimation(controlsAnimation) { showToolbar = false }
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
        if view.playerLayer.player !== player { view.playerLayer.player = player }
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
