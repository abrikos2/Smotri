import SwiftUI
import AVKit
import Observation

@MainActor
protocol PlaybackProviding {
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode]
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption]
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation
}

struct CatalogPlaybackProvider: PlaybackProviding {
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        try await CatalogPlaybackAPI.episodes(for: source)
    }

    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        try await CatalogPlaybackAPI.options(for: episode, source: source)
    }

    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation {
        try await CatalogPlaybackAPI.resolve(option)
    }
}

/// Owns the lifecycle of a selected episode independently of its source.
@MainActor
@Observable
final class PlaybackSession {
    let source: CatalogPlaybackSource
    let player = AVPlayer()
    private let history: WatchHistory
    private let provider: any PlaybackProviding
    private var requestID = UUID()

    var episodes: [CatalogEpisode] = []
    var selectedEpisode: CatalogEpisode?
    var options: [PlaybackOption] = []
    var selectedOption: PlaybackOption?
    var embeddedURL: URL?
    var loading = false
    var error: String?
    var showingPlayer = false

    init(source: CatalogPlaybackSource, provider: (any PlaybackProviding)? = nil,
         history: WatchHistory? = nil) {
        self.source = source
        self.provider = provider ?? CatalogPlaybackProvider()
        self.history = history ?? WatchHistory.shared
    }

    var presentation: TitlePresentation {
        switch source {
        case .aniLiberty(let release): TitlePresentation(release)
        case .animeGo(let title): TitlePresentation(title)
        case .yummy(let title): TitlePresentation(title)
        }
    }

    var shikimoriID: Int? {
        switch source {
        case .aniLiberty(let release): release.shikimori?.id
        case .yummy(let title): title.remoteIDs?.shikimoriID
        case .animeGo: nil
        }
    }

    var yummyPageURL: URL? {
        guard case .yummy(let title) = source else { return nil }
        return title.pageURL
    }

    var bookmark: BookmarkTitle {
        switch source {
        case .aniLiberty(let release):
            BookmarkTitle(id: release.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(release.id)",
                          source: "AniLiberty", sourceID: String(release.id), title: release.name.main,
                          poster: release.posterURL?.absoluteString, category: .planned)
        case .animeGo(let title):
            BookmarkTitle(id: "animego:" + title.path, source: "AnimeGo", sourceID: title.path,
                          title: title.title, poster: title.posterURL?.absoluteString, category: .planned)
        case .yummy(let title):
            BookmarkTitle(id: title.remoteIDs?.shikimoriID.map { "shiki:\($0)" } ?? "yummy:\(title.id)",
                          source: "YummyAnime", sourceID: String(title.id), title: title.title,
                          poster: title.posterURL?.absoluteString, category: .planned, yummyID: title.id)
        }
    }

    private var historyID: Int? {
        switch source {
        case .aniLiberty(let release): release.id
        case .animeGo(let title): title.path.split(separator: "-").last.flatMap { Int($0) }.map { -$0 }
        case .yummy(let title): title.id > 0 ? Int.min + title.id : nil
        }
    }

    func load() async {
        loading = true
        error = nil
        do {
            let result = try await provider.episodes(for: source)
            guard !Task.isCancelled else { return }
            episodes = result
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    func openPreferredEpisode() async {
        let savedNumber = historyID.flatMap { history.progress(for: $0)?.episodeNumber }
        if let episode = episodes.first(where: { $0.number == savedNumber }) ?? episodes.first {
            await open(episode)
        }
    }

    func open(_ episode: CatalogEpisode) async {
        if selectedEpisode?.id == episode.id, player.currentItem != nil {
            showingPlayer = true
            player.play()
            return
        }
        saveProgress()
        let current = UUID()
        requestID = current
        player.pause()
        player.replaceCurrentItem(with: nil)
        embeddedURL = nil
        selectedEpisode = episode
        selectedOption = nil
        options = []
        showingPlayer = true
        loading = true
        error = nil
        do {
            let result = try await provider.options(for: episode, source: source)
            guard requestID == current, !Task.isCancelled else { return }
            options = result
            let saved = historyID.flatMap { history.progress(for: $0) }
            let savedOption = saved.flatMap { progress in
                result.first { savedName($0) == progress.voice }
            }
            if let option = savedOption ?? result.first {
                let position = saved?.episodeNumber == episode.number ? saved?.position ?? 0 : 0
                await select(option, position: position, autoplay: true, request: current)
            } else {
                error = "Для этой серии нет доступных вариантов воспроизведения."
            }
        } catch {
            guard requestID == current, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        if requestID == current { loading = false }
    }

    func select(_ option: PlaybackOption) async {
        saveProgress()
        let currentPosition = player.currentTime().seconds
        let position = currentPosition.isFinite && currentPosition > 0 ? currentPosition : 0
        let autoplay = embeddedURL != nil || player.rate != 0
        let current = UUID()
        requestID = current
        loading = true
        error = nil
        await select(option, position: position, autoplay: autoplay, request: current)
        if requestID == current { loading = false }
    }

    private func select(_ option: PlaybackOption, position: Double, autoplay: Bool, request: UUID) async {
        do {
            let location = try await provider.resolve(option)
            guard requestID == request, !Task.isCancelled else { return }
            player.pause()
            player.replaceCurrentItem(with: nil)
            embeddedURL = nil
            selectedOption = option
            switch location {
            case .direct(let url):
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
                if position > 0 {
                    await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                }
                guard requestID == request, !Task.isCancelled else { return }
                if autoplay { player.play() }
            case .embedded(let url):
                if url.host?.lowercased() == "ru.yummyani.me", url.path == "/iframeCVH.html" {
                    do {
                        let stream = try await CVHPlaybackAPI.stream(for: url)
                        guard requestID == request, !Task.isCancelled else { return }
                        try await DirectPlaybackPreparation.start(stream, player: player, position: position, autoplay: autoplay)
                        guard requestID == request, !Task.isCancelled else { return }
                    } catch {
                        guard requestID == request, !Task.isCancelled else { return }
                        player.pause()
                        player.replaceCurrentItem(with: nil)
                        embeddedURL = url
                    }
                } else {
                    embeddedURL = url
                }
                if embeddedURL != nil { rememberEmbeddedSelection() }
            case .deferred:
                error = "Не удалось открыть выбранный источник."
            }
        } catch {
            guard requestID == request, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func closePlayer() {
        saveProgress()
        requestID = UUID()
        loading = false
        player.pause()
        embeddedURL = nil
        showingPlayer = false
    }

    func stop() {
        closePlayer()
    }

    func saveProgress() {
        guard let id = historyID, let episode = selectedEpisode, let option = selectedOption,
              player.currentItem != nil else { return }
        let seconds = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard seconds.isFinite, seconds >= 0 else { return }
        let episodeID: String
        switch source {
        case .aniLiberty:
            episodeID = String(episode.id.dropFirst("aniliberty:".count))
        case .animeGo:
            episodeID = String(Int(episode.number))
        case .yummy:
            episodeID = episode.id
        }
        var completed = history.progress(for: id)?.completedEpisodeIDs ?? []
        let watched = duration.isFinite && duration > 0 && seconds / duration >= 0.9
        if watched && !completed.contains(episodeID) { completed.append(episodeID) }
        let yummyID: String?
        if case .yummy(let title) = source { yummyID = String(title.id) } else { yummyID = nil }
        history.save(WatchProgress(releaseID: id, title: presentation.title,
                                   poster: presentation.posterURL?.absoluteString,
                                   episodeID: episodeID, episodeNumber: episode.number,
                                   position: seconds, duration: duration.isFinite ? duration : 0,
                                   voice: savedName(option), completedEpisodeIDs: completed, updatedAt: Date(),
                                   source: yummyID == nil ? nil : "YummyAnime", sourceID: yummyID))
        if case .aniLiberty = source {
            history.uploadToAniLiberty(episodeID: episodeID, time: seconds, watched: watched)
        }
    }

    private func rememberEmbeddedSelection() {
        guard case .yummy(let title) = source, let id = historyID,
              let episode = selectedEpisode, let option = selectedOption else { return }
        let previous = history.progress(for: id)
        let sameEpisode = previous?.episodeID == episode.id
        history.save(WatchProgress(releaseID: id, title: presentation.title,
                                   poster: presentation.posterURL?.absoluteString,
                                   episodeID: episode.id, episodeNumber: episode.number,
                                   position: sameEpisode ? previous?.position ?? 0 : 0,
                                   duration: sameEpisode ? previous?.duration ?? 0 : 0,
                                   voice: savedName(option), completedEpisodeIDs: previous?.completedEpisodeIDs ?? [],
                                   updatedAt: Date(), source: "YummyAnime", sourceID: String(title.id)))
    }

    private func savedName(_ option: PlaybackOption) -> String? {
        if option.source == "AniLiberty" { return nil }
        return option.source == "AnimeGo" ? option.label : option.source + " · " + option.label
    }
}

struct UnifiedSourceDetailView: View {
    @State private var session: PlaybackSession
    let onBack: () -> Void
    let onRelatedYummy: ((YummyTitle) -> Void)?
    let autoStart: Bool

    init(source: CatalogPlaybackSource, autoStart: Bool = false, onRelatedYummy: ((YummyTitle) -> Void)? = nil,
         onBack: @escaping () -> Void) {
        _session = State(initialValue: PlaybackSession(source: source))
        self.onRelatedYummy = onRelatedYummy
        self.autoStart = autoStart
        self.onBack = onBack
    }

    var body: some View {
        Group {
            if session.showingPlayer {
                UnifiedPlaybackView(session: session)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button(action: onBack) { Label("Назад", systemImage: "chevron.left") }
                            .buttonStyle(.plain)
                        Spacer()
                        BookmarkMenu(title: session.bookmark)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 26) {
                            UniversalTitleHeader(content: session.presentation)
                            if let id = session.shikimoriID, let onRelatedYummy {
                                RelatedYummyTitles(shikimoriID: id, onOpen: onRelatedYummy)
                            }
                            if session.loading && session.episodes.isEmpty {
                                ProgressView("Загрузка серий…")
                            } else if let error = session.error, session.episodes.isEmpty {
                                ContentUnavailableView("Не удалось загрузить серии",
                                                       systemImage: "exclamationmark.triangle",
                                                       description: Text(error))
                            } else {
                                UnifiedEpisodeList(episodes: session.episodes,
                                                   selectedID: session.selectedEpisode?.id) { episode in
                                    Task { await session.open(episode) }
                                }
                            }
                        }
                        .padding(28)
                        .frame(maxWidth: 1200, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .background(Color(red: 0.045, green: 0.045, blue: 0.065))
        .background(EscapeKeyHandler {
            if let window = NSApplication.shared.keyWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else if session.showingPlayer {
                session.closePlayer()
            } else {
                onBack()
            }
        })
        .task {
            await session.load()
            if autoStart && !Task.isCancelled { await session.openPreferredEpisode() }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                session.saveProgress()
            }
        }
        .onDisappear { session.stop() }
    }
}

private struct RelatedYummyTitles: View {
    let shikimoriID: Int
    let onOpen: (YummyTitle) -> Void
    @State private var items: [ShikimoriRelated.Anime] = []
    @State private var loadingID: Int?
    @State private var error: String?
    @State private var openTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !items.isEmpty {
                Text("Связанные сезоны").font(.headline)
                ForEach(items, id: \.id) { item in
                    Button {
                        openTask = Task { await open(item) }
                    } label: {
                        HStack {
                            Text(item.russian?.isEmpty == false ? item.russian ?? item.name : item.name)
                            if loadingID == item.id { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(loadingID != nil)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: shikimoriID) {
            do {
                let result = try await ShikimoriClient.seasons(for: shikimoriID)
                guard !Task.isCancelled else { return }
                items = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = "Не удалось загрузить связанные сезоны."
            }
        }
        .onDisappear { openTask?.cancel() }
    }

    private func open(_ item: ShikimoriRelated.Anime) async {
        loadingID = item.id
        defer { loadingID = nil }
        do {
            let titles = try await YummyAnime.shared.titles(shikimoriID: item.id)
            guard !Task.isCancelled else { return }
            guard let title = titles.first(where: { $0.remoteIDs?.shikimoriID == item.id }) else {
                error = "Этот сезон не найден в YummyAnime."
                return
            }
            error = nil
            onOpen(title)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Не удалось открыть сезон в YummyAnime."
        }
    }
}

private struct UnifiedPlaybackView: View {
    let session: PlaybackSession

    var body: some View {
        UnifiedPlayerScreen(player: session.player, embeddedURL: session.embeddedURL,
                            pageURL: session.yummyPageURL, loading: session.loading, error: session.error,
                            opening: session.selectedOption?.source == "AniLiberty" ? session.selectedEpisode?.opening : nil,
                            ending: session.selectedOption?.source == "AniLiberty" ? session.selectedEpisode?.ending : nil,
                            episodes: session.episodes, selectedEpisodeID: session.selectedEpisode?.id,
                            onEpisode: { episode in Task { await session.open(episode) } },
                            onBack: { session.closePlayer() }) {
                    Menu {
                        ForEach(session.options) { option in
                            Button(option.label) { Task { await session.select(option) } }
                        }
                    } label: {
                        Label(session.selectedOption?.label ?? "Озвучка", systemImage: "waveform")
                    }
                    .disabled(session.options.isEmpty)
        }
    }
}
