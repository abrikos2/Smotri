import SwiftUI
import AVKit

struct UnifiedEpisodeList: View {
    let episodes: [CatalogEpisode]
    let selectedID: String?
    var requireOptions = false
    var showHeading = true
    let open: (CatalogEpisode) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if showHeading {
                Text("ЭПИЗОДЫ")
                    .font(.headline)
                    .padding(.bottom, 4)
            }
            if episodes.isEmpty {
                ContentUnavailableView("Серии недоступны", systemImage: "play.slash")
            } else {
                ForEach(episodes) { episode in
                    Button { open(episode) } label: {
                        HStack(spacing: 16) {
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.red)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Серия \(episode.number.formatted())")
                                    .font(.headline)
                                if let name = episode.name, !name.isEmpty {
                                    Text(name).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if episode.id == selectedID {
                                Text("Выбрано").font(.caption).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(requireOptions && episode.options.isEmpty)
                }
            }
        }
    }
}

struct ReleaseDetailView: View {
    let release: Release
    let animeGo: AnimeGoTitle?
    let yummyTitle: YummyTitle?
    let onYummy: (YummyTitle) -> Void
    let onBack: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var detail: Release?
    @State private var related: [Release] = []
    @State private var relatedYummy: [YummyTitle] = []
    @State private var shikiError: String?
    @State private var releaseID: Int
    @State private var selectedEpisode: Episode?
    @State private var selectedExternalEpisode: CatalogEpisode?
    @State private var yummyEpisodes: [CatalogEpisode] = []
    @State private var quality = ""
    @State private var player = AVPlayer()
    @State private var error: String?
    @State private var relatedError = false
    @State private var expandedPlayer = false
    @State private var showingPlayer = false
    @State private var matchedAnimeGo: AnimeGoTitle?
    @State private var matchedYummy: YummyTitle?
    @State private var voices: [AnimeGoVoice] = []
    @State private var selectedVoice: AnimeGoVoice?
    @State private var selectedYummyOption: PlaybackOption?
    @State private var embeddedURL: URL?
    @State private var voiceError: String?
    @State private var voiceLoading = false
    @State private var directLoading = false
    @State private var voiceRequest = UUID()
    @State private var history = WatchHistory.shared
    @State private var resumeVoice: String?
    @State private var restoredPosition: Double?
    @State private var autoStart: Bool
    @State private var pendingExternalEpisode: Double?

    private var episodes: [CatalogEpisode] {
        mergeCatalogEpisodes(primary: (detail?.episodes ?? []).map(\.catalogEpisode), additional: yummyEpisodes)
    }

    private var selectedNumber: Double? { selectedEpisode?.ordinal ?? selectedExternalEpisode?.number }
    private var selectedCatalogID: String? {
        selectedEpisode.map { "aniliberty:\($0.id)" } ?? selectedExternalEpisode?.id
    }
    private var yummyOptions: [PlaybackOption] {
        let options = yummyEpisodes.first(where: { $0.number == selectedNumber })?.options ?? []
        let liberty = selectedEpisode?.streams.isEmpty == false ? ["AniLiberty"] : []
        return uniqueDubbingOptions(options, excluding: liberty + voices.map(\.name))
    }

    private var availableVoices: [AnimeGoVoice] {
        var known = Set((selectedEpisode?.streams.isEmpty == false ? ["AniLiberty"] : []).compactMap(dubbingIdentity))
        return voices.filter { voice in
            guard let key = dubbingIdentity(voice.name) else { return true }
            return known.insert(key).inserted
        }
    }

    init(release: Release, animeGo: AnimeGoTitle?, yummyTitle: YummyTitle?,
         autoStart: Bool = false, onYummy: @escaping (YummyTitle) -> Void, onBack: @escaping () -> Void) {
        self.release = release
        self.animeGo = animeGo
        self.yummyTitle = yummyTitle
        self.onYummy = onYummy
        self.onBack = onBack
        _releaseID = State(initialValue: release.id)
        _autoStart = State(initialValue: autoStart)
        _matchedAnimeGo = State(initialValue: animeGo)
        _matchedYummy = State(initialValue: yummyTitle)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showingPlayer {
                playerView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Button(action: onBack) { Label("Каталог", systemImage: "chevron.left") }
                        .buttonStyle(.plain)
                    Spacer()
                    Text("СМОТРИ").font(.caption.bold()).tracking(1.2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 16)

                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        ReleaseHeader(release: detail ?? release)
                        let current = detail ?? release
                        BookmarkMenu(title: BookmarkTitle(
                            id: current.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(current.id)",
                            source: "AniLiberty", sourceID: String(current.id), title: current.name.main,
                            poster: current.posterURL?.absoluteString, category: .planned,
                            yummyID: matchedYummy?.id))
                        if detail != nil {
                            UnifiedEpisodeList(episodes: episodes, selectedID: selectedCatalogID,
                                               requireOptions: true) { item in openEpisode(item) }
                            if related.count > 1 {
                                Text("Связанные релизы").font(.title2.bold())
                                Text("Сезоны, фильмы и другие части франшизы")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                ScrollView(.horizontal) {
                                    HStack(alignment: .top, spacing: 12) {
                                        ForEach(related) { item in
                                            Button {
                                                releaseID = item.id
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    AsyncImage(url: item.posterURL) { image in
                                                        image.resizable().scaledToFill()
                                                    } placeholder: {
                                                        Rectangle().fill(.white.opacity(0.08))
                                                    }
                                                    .frame(width: 110, height: 155)
                                                    .clipped()
                                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                                    Text(item.name.main).font(.caption.bold()).lineLimit(2)
                                                        .frame(width: 110, alignment: .leading)
                                                    if item.id == releaseID {
                                                        Text("Выбрано").font(.caption2).foregroundStyle(.indigo)
                                                    }
                                                }
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }
                            } else if relatedError {
                                Text("Не удалось загрузить связанные релизы.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if !relatedYummy.isEmpty {
                                Text("Другие сезоны на YummyAnime").font(.title2.bold())
                                ForEach(relatedYummy) { item in
                                    Button(item.title) { onYummy(item) }
                                }
                            } else if let shikiError {
                                Text(shikiError).font(.caption).foregroundStyle(.secondary)
                            }
                            if let url = animeGo?.pageURL, releaseID == release.id {
                                Button("Открыть на AnimeGo") { openURL(url) }
                            }
                        } else if let error {
                            ContentUnavailableView {
                                Label("Не удалось загрузить релиз", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text(error)
                            } actions: {
                                Button("Повторить") { Task { await loadRelease() } }
                            }
                        } else {
                            ProgressView("Загрузка релиза…")
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, 40)
                    .frame(maxWidth: 1200, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Color(red: 0.045, green: 0.045, blue: 0.065))
        .background(EscapeKeyHandler {
            if let window = NSApplication.shared.keyWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else if showingPlayer {
                saveProgress()
                voiceRequest = UUID()
                directLoading = false
                player.pause()
                embeddedURL = nil
                showingPlayer = false
            } else {
                onBack()
            }
        })
        .task(id: releaseID) { await loadRelease() }
        .task { await loadRelated() }
        .task { await loadShikimoriSeasons() }
        .task(id: detail?.id) { await findAnimeGo() }
        .task(id: detail?.id) { await findYummy() }
        .task(id: matchedYummy?.id) { await loadYummyEpisodes() }
        .task(id: "\(releaseID):\(selectedCatalogID ?? ""):\(matchedAnimeGo?.id ?? "")") { await loadVoices() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            expandedPlayer = false
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                saveProgress()
            }
        }
        .onDisappear {
            saveProgress()
            voiceRequest = UUID()
            player.pause()
            if expandedPlayer, let window = NSApplication.shared.keyWindow,
               window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        }
    }

    private var playerView: some View {
        UnifiedPlayerScreen(player: player, loading: directLoading || detail == nil, error: voiceError ?? error,
                            opening: selectedVoice == nil && embeddedURL == nil ? selectedEpisode?.opening?.playbackSegment : nil,
                            ending: selectedVoice == nil && embeddedURL == nil ? selectedEpisode?.ending?.playbackSegment : nil,
                            episodes: episodes, selectedEpisodeID: selectedCatalogID,
                            onEpisode: { item in openEpisode(item) },
                            onBack: {
                                saveProgress()
                                voiceRequest = UUID()
                                directLoading = false
                                player.pause()
                                embeddedURL = nil
                                showingPlayer = false
                            }) {
                Menu {
                    ForEach(related.isEmpty ? [release] : related) { item in
                        Button {
                            releaseID = item.id
                        } label: {
                            if item.id == releaseID {
                                Label(item.name.main, systemImage: "checkmark")
                            } else {
                                Text(item.name.main)
                            }
                        }
                    }
                } label: {
                    Label("Сезон", systemImage: "square.stack")
                }
                .help("Выбрать связанную часть")

                Menu {
                    Button("AniLiberty") { selectLibertyVoice() }
                        .disabled(selectedEpisode?.streams.isEmpty != false)
                    ForEach(availableVoices) { voice in
                        Button(voice.name + " · " + voice.source) {
                            Task { await selectVoice(voice) }
                        }
                    }
                    ForEach(yummyOptions) { option in
                        Button(dubbingDisplayName(option.label) + " · YummyAnime") { selectYummy(option) }
                    }
                    if voiceLoading { Text("Загрузка озвучек…") }
                    if let voiceError { Text(voiceError) }
                } label: {
                    Label(selectedYummyOption.map { dubbingDisplayName($0.label) } ?? selectedVoice?.name ?? "AniLiberty", systemImage: "waveform")
                        .lineLimit(1)
                }
                .disabled(selectedNumber == nil)
                Menu {
                    ForEach(selectedEpisode?.streams ?? [], id: \.0) { item in
                        Button(item.0) { selectQuality(item.0, url: item.1) }
                    }
                } label: {
                    Label(quality.isEmpty ? "Качество" : quality, systemImage: "gearshape")
                }
                .disabled(selectedEpisode == nil || selectedVoice != nil || selectedYummyOption != nil)
        }
    }

    private func togglePlayerFullScreen() {
        guard let window = NSApplication.shared.keyWindow else { return }
        if window.styleMask.contains(.fullScreen) {
            if expandedPlayer { window.toggleFullScreen(nil) } else { expandedPlayer = true }
        } else {
            expandedPlayer = true
            window.toggleFullScreen(nil)
        }
    }

    private func loadRelease() async {
        let id = releaseID
        saveProgress()
        player.pause()
        player.replaceCurrentItem(with: nil)
        selectedEpisode = nil
        selectedExternalEpisode = nil
        pendingExternalEpisode = nil
        yummyEpisodes = []
        matchedAnimeGo = id == release.id ? animeGo : nil
        matchedYummy = id == release.id ? yummyTitle : nil
        voiceRequest = UUID()
        directLoading = false
        voiceLoading = false
        selectedVoice = nil
        selectedYummyOption = nil
        embeddedURL = nil
        voices = []
        voiceError = nil
        quality = ""
        detail = nil
        error = nil
        do {
            let loaded: Release = try await AniAPI.fetch("/anime/releases/\(id)")
            guard !Task.isCancelled, id == releaseID else { return }
            detail = loaded
            if let saved = history.progress(for: id),
               saved.episodeID.hasPrefix("yummy:episode:") || saved.voice?.hasPrefix("YummyAnime · ") == true {
                pendingExternalEpisode = saved.episodeNumber
                resumeExternalIfReady()
            }
            if let saved = history.progress(for: id),
               pendingExternalEpisode == nil,
               let episode = loaded.episodes?.first(where: { $0.id == saved.episodeID }),
               !episode.streams.isEmpty {
                selectEpisode(episode)
                resumeVoice = saved.voice
                restoredPosition = saved.position
                player.pause()
                await player.seek(to: CMTime(seconds: saved.position, preferredTimescale: 600))
            }
            if autoStart, id == release.id, pendingExternalEpisode == nil {
                autoStart = false
                if selectedEpisode == nil, let first = loaded.episodes?.first(where: { !$0.streams.isEmpty }) {
                    selectEpisode(first)
                }
                if selectedEpisode != nil {
                    showingPlayer = true
                    player.play()
                }
            }
        } catch {
            guard !Task.isCancelled, id == releaseID else { return }
            self.error = error.localizedDescription
        }
    }

    private func loadRelated() async {
        do {
            let franchises: [Franchise] = try await AniAPI.fetch("/anime/franchises/release/\(release.id)")
            var seen: Set<Int> = []
            let found = franchises.flatMap { $0.franchiseReleases ?? [] }
                .map(\.release)
                .filter { seen.insert($0.id).inserted }
            related = found.isEmpty ? [release] : found
        } catch {
            relatedError = true
        }
    }

    private func loadShikimoriSeasons() async {
        guard let id = release.shikimori?.id, YummyAnime.shared.hasKey else { return }
        do {
            let links = try await ShikimoriClient.seasons(for: id)
            var found: [YummyTitle] = []
            for item in links.prefix(12) {
                try Task.checkCancellation()
                let titles = try await YummyAnime.shared.titles(shikimoriID: item.id)
                found.append(contentsOf: titles)
            }
            guard !Task.isCancelled else { return }
            relatedYummy = found.filter { item in
                !related.contains { $0.shikimori?.id == item.remoteIDs?.shikimoriID }
            }
        } catch is CancellationError {
            return
        } catch {
            shikiError = "Не удалось загрузить связанные сезоны через Shikimori."
        }
    }

    private func selectEpisode(_ episode: Episode) {
        guard let stream = episode.streams.first else { return }
        if selectedEpisode?.id != episode.id { saveProgress() }
        resumeVoice = nil
        restoredPosition = nil
        selectedEpisode = episode
        selectedExternalEpisode = nil
        voiceRequest = UUID()
        directLoading = false
        voiceLoading = false
        selectedVoice = nil
        selectedYummyOption = nil
        embeddedURL = nil
        quality = stream.0
        player.replaceCurrentItem(with: AVPlayerItem(url: stream.1))
        player.play()
    }

    private func openEpisode(_ item: CatalogEpisode, preferredYummyLabel: String? = nil, resumePosition: Double? = nil) {
        let preferredYummy = preferredYummyLabel ?? selectedYummyOption?.label
        if let episode = detail?.episodes?.first(where: { $0.catalogEpisode.id == item.id }),
           !episode.streams.isEmpty {
            if selectedEpisode?.id == episode.id, player.currentItem != nil, embeddedURL == nil {
                player.play()
            } else {
                selectEpisode(episode)
            }
            if let preferredYummy,
               let next = yummyEpisodes.first(where: { $0.number == item.number })?.options.first(where: { $0.label == preferredYummy }) {
                selectYummy(next, resumePosition: resumePosition, saveCurrentProgress: resumePosition == nil)
            }
        } else if let episode = yummyEpisodes.first(where: { $0.number == item.number }),
                  let option = episode.options.first(where: { $0.label == preferredYummy }) ?? episode.options.first {
            saveProgress()
            voiceRequest = UUID()
            player.pause()
            player.replaceCurrentItem(with: nil)
            selectedEpisode = nil
            selectedExternalEpisode = episode
            selectedVoice = nil
            resumeVoice = nil
            restoredPosition = nil
            selectYummy(option, resumePosition: resumePosition)
        } else {
            return
        }
        showingPlayer = true
    }

    private func loadYummyEpisodes() async {
        yummyEpisodes = []
        guard let title = matchedYummy else { return }
        do {
            let videos = try await YummyAnime.shared.videos(animeID: title.id)
            guard !Task.isCancelled, matchedYummy?.id == title.id else { return }
            yummyEpisodes = yummyCatalogEpisodes(videos)
            resumeExternalIfReady()
        } catch {
            guard !Task.isCancelled else { return }
            voiceError = "YummyAnime недоступен"
        }
    }

    private func resumeExternalIfReady() {
        guard let number = pendingExternalEpisode,
              let episode = yummyEpisodes.first(where: { $0.number == number }) else { return }
        pendingExternalEpisode = nil
        if autoStart {
            autoStart = false
            let saved = history.progress(for: releaseID)
            let prefix = "YummyAnime · "
            let label = saved?.voice.flatMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }
            let combinedEpisode = episodes.first(where: { $0.number == number }) ?? episode
            openEpisode(combinedEpisode, preferredYummyLabel: label, resumePosition: saved?.position)
        } else {
            selectedExternalEpisode = episode
        }
    }

    private func findAnimeGo() async {
        guard let detail, matchedAnimeGo == nil,
              let english = detail.name.english, !english.isEmpty else { return }
        guard let candidates = try? await AnimeGoSearch.search(english),
              !Task.isCancelled, detail.id == releaseID else { return }
        matchedAnimeGo = candidates.first { matches(detail, $0) }
    }

    private func findYummy() async {
        guard let detail, matchedYummy == nil, let id = detail.shikimori?.id,
              YummyAnime.shared.hasKey else { return }
        guard let titles = try? await YummyAnime.shared.titles(shikimoriID: id),
              !Task.isCancelled, detail.id == releaseID else { return }
        matchedYummy = titles.first { $0.remoteIDs?.shikimoriID == id }
    }

    private func loadVoices() async {
        voices = []
        voiceError = nil
        guard let number = selectedNumber, number.isFinite, number > 0,
              number.rounded() == number, number < Double(Int.max) else { return }
        let episodeID = selectedCatalogID
        let episodeNumber = Int(number)
        let animeID = matchedAnimeGo?.path.split(separator: "-").last.flatMap { Int($0) }
        guard animeID != nil else { return }
        voiceLoading = true
        var results: [AnimeGoVoice] = []
        var failures: [String] = []
        if let animeID {
            do {
                results += try await AnimeGoAPI.voices(animeID: String(animeID), episode: episodeNumber)
            } catch { failures.append("AnimeGo") }
        }
        guard !Task.isCancelled, selectedCatalogID == episodeID else { return }
        voices = results
        if !failures.isEmpty { voiceError = failures.joined(separator: ", ") + " недоступен" }
        if let name = resumeVoice {
            if let voice = results.first(where: { $0.savedName == name }) {
                resumeVoice = nil
                await selectVoice(voice)
            } else {
                voiceError = "Сохранённая озвучка недоступна"
                resumeVoice = nil
                restoredPosition = nil
            }
        }
        voiceLoading = false
    }

    private func selectVoice(_ voice: AnimeGoVoice) async {
        guard let episodeID = selectedCatalogID else { return }
        let requestID = UUID()
        voiceRequest = requestID
        voiceLoading = true
        voiceError = nil
        do {
            let url = try await AnimeGoAPI.stream(for: voice)
            guard selectedCatalogID == episodeID, voiceRequest == requestID else { return }
            let position = restoredPosition.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? player.currentTime()
            restoredPosition = nil
            let wasPlaying = embeddedURL != nil || player.rate != 0
            selectedVoice = voice
            selectedYummyOption = nil
            embeddedURL = nil
            quality = "Авто"
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            player.seek(to: position) { _ in
                if wasPlaying { player.play() }
            }
        } catch {
            guard voiceRequest == requestID else { return }
            voiceError = "Не удалось загрузить озвучку"
        }
        if voiceRequest == requestID { voiceLoading = false }
    }

    private func selectLibertyVoice() {
        guard let stream = selectedEpisode?.streams.first else { return }
        voiceRequest = UUID()
        voiceLoading = false
        let position = player.currentTime()
        let wasPlaying = embeddedURL != nil || player.rate != 0
        selectedVoice = nil
        selectedYummyOption = nil
        embeddedURL = nil
        quality = stream.0
        player.replaceCurrentItem(with: AVPlayerItem(url: stream.1))
        player.seek(to: position) { _ in
            if wasPlaying { player.play() }
        }
    }

    private func saveProgress() {
        guard embeddedURL == nil, player.currentItem != nil, let detail,
              let number = selectedNumber, let episodeID = selectedEpisode?.id ?? selectedExternalEpisode?.id else { return }
        let seconds = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard seconds.isFinite, seconds >= 0 else { return }
        var completed = history.progress(for: detail.id)?.completedEpisodeIDs ?? []
        if duration.isFinite, duration > 0, seconds / duration >= 0.9,
           !completed.contains(episodeID) {
            completed.append(episodeID)
        }
        let previousVoice = resumeVoice
        history.save(WatchProgress(releaseID: detail.id, title: detail.name.main,
                                   poster: detail.poster?.src, episodeID: episodeID,
                                   episodeNumber: number, position: seconds,
                                   duration: duration.isFinite ? duration : 0,
                                   voice: selectedYummyOption.map { "YummyAnime · " + $0.label } ?? selectedVoice?.savedName ?? previousVoice,
                                   completedEpisodeIDs: completed, updatedAt: Date()))
        if selectedEpisode != nil {
            history.uploadToAniLiberty(episodeID: episodeID, time: seconds,
                                       watched: completed.contains(episodeID))
        }
    }

    private func selectYummy(_ option: PlaybackOption, resumePosition: Double? = nil,
                             saveCurrentProgress: Bool = true) {
        guard case .embedded(let url) = option.location else { return }
        if saveCurrentProgress { saveProgress() }
        let currentTime = player.currentTime().seconds
        let position = resumePosition ?? (currentTime.isFinite && currentTime > 0 ? currentTime : 0)
        let requestID = UUID()
        voiceRequest = requestID
        directLoading = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        selectedVoice = nil
        selectedYummyOption = option
        voiceError = nil
        if url.host?.lowercased() == "ru.yummyani.me", url.path == "/iframeCVH.html" {
            embeddedURL = nil
            directLoading = true
            Task {
                do {
                    let stream = try await CVHPlaybackAPI.stream(for: url)
                    guard voiceRequest == requestID else { return }
                    try await DirectPlaybackPreparation.start(stream, player: player, position: position)
                    guard voiceRequest == requestID else { return }
                    directLoading = false
                } catch {
                    guard voiceRequest == requestID else { return }
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                    directLoading = false
                    voiceError = "Не удалось получить поток для нативного плеера. Попробуйте другую озвучку."
                }
            }
        } else {
            voiceError = "Этот источник недоступен в нативном плеере."
        }
        if let detail, let episode = selectedExternalEpisode {
            let previous = history.progress(for: detail.id)
            let completed = previous?.completedEpisodeIDs ?? []
            history.save(WatchProgress(releaseID: detail.id, title: detail.name.main,
                                       poster: detail.poster?.src, episodeID: episode.id,
                                       episodeNumber: episode.number,
                                       position: resumePosition ?? 0,
                                       duration: resumePosition == nil ? 0 : (previous?.duration ?? 0),
                                       voice: "YummyAnime · " + option.label,
                                       completedEpisodeIDs: completed, updatedAt: Date()))
        }
    }

    private func selectQuality(_ value: String, url: URL) {
        let position = player.currentTime()
        let wasPlaying = player.rate > 0
        quality = value
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.seek(to: position) { _ in
            if wasPlaying { player.play() }
        }
    }
}

struct ReleaseHeader: View {
    let release: Release

    var body: some View {
        UniversalTitleHeader(content: TitlePresentation(release))
    }
}
