import SwiftUI
import AVKit

struct AnimeGoDetailView: View {
    let title: AnimeGoTitle
    let onBack: () -> Void
    @State private var history = WatchHistory.shared
    @State private var player = AVPlayer()
    @State private var episodes: [CatalogEpisode] = []
    @State private var selectedEpisode: Int?
    @State private var voices: [PlaybackOption] = []
    @State private var selectedVoice: PlaybackOption?
    @State private var error: String?
    @State private var loading = false
    @State private var resume: WatchProgress?
    @State private var request = UUID()
    @State private var showingPlayer = false

    private var animeID: Int? { title.path.split(separator: "-").last.flatMap { Int($0) } }

    var body: some View {
        Group {
        if showingPlayer {
            ZStack(alignment: .topLeading) {
                playerView
                Button {
                    saveProgress()
                    request = UUID()
                    player.pause()
                    showingPlayer = false
                } label: { Label("К эпизодам", systemImage: "chevron.left") }
                .buttonStyle(.bordered)
                .padding(12)
                .padding(.top, 48)
            }
        } else {
        ScrollView {
        VStack(alignment: .leading, spacing: 26) {
            Button(action: onBack) { Label("Каталог", systemImage: "chevron.left") }
            UniversalTitleHeader(content: TitlePresentation(title))
            BookmarkMenu(title: BookmarkTitle(id: "animego:" + title.path, source: "AnimeGo",
                                              sourceID: title.path, title: title.title,
                                              poster: title.posterURL?.absoluteString, category: .planned))
            if loading && episodes.isEmpty {
                ProgressView("Загрузка серий…")
            } else {
                UnifiedEpisodeList(episodes: episodes,
                                   selectedID: episodes.first(where: { $0.number == Double(selectedEpisode ?? -1) })?.id) { episode in
                    chooseEpisode(Int(episode.number))
                    showingPlayer = true
                    if selectedVoice != nil { player.play() }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: 1200, alignment: .leading)
        .frame(maxWidth: .infinity)
        }
        }
        }
        .background(Color(red: 0.045, green: 0.045, blue: 0.065))
        .task {
            guard let animeID else { error = "Не удалось определить тайтл."; return }
            loading = true
            do {
                episodes = try await CatalogPlaybackAPI.episodes(for: .animeGo(title))
                if let saved = history.progress(for: -animeID), episodes.contains(where: { $0.number == saved.episodeNumber }) {
                    resume = saved
                    selectedEpisode = Int(saved.episodeNumber)
                } else {
                    selectedEpisode = episodes.first.map { Int($0.number) }
                }
            } catch {
                self.error = "Не удалось загрузить серии AnimeGo: \(error.localizedDescription)"
            }
            loading = false
        }
        .task(id: selectedEpisode) { await loadVoices() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                saveProgress()
            }
        }
        .onDisappear { saveProgress(); player.pause() }
    }

    private var playerView: some View {
            PlayerFrame {
                ZStack {
                PlayerSurface(player: player).background(.black)
                if selectedVoice != nil {
                    Button {
                        if player.rate == 0 { player.play() } else { player.pause() }
                    } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                } else {
                    VStack {
                        Spacer()
                        Text(loading ? "Загрузка…" : "Выберите серию и озвучку")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                }
            } toolbar: {
                PlayerToolbar {
                    Menu {
                        ForEach(episodes) { episode in
                            Button("Серия \(episode.number.formatted())") { chooseEpisode(Int(episode.number)) }
                        }
                    } label: { Label(selectedEpisode.map { "Серия \($0)" } ?? "Серия", systemImage: "list.bullet") }
                    .disabled(episodes.isEmpty)
                    Menu {
                        ForEach(voices) { voice in
                            Button(voice.label) { Task { await play(voice, position: 0, autoplay: true) } }
                        }
                    } label: { Label(selectedVoice?.label ?? "Озвучка", systemImage: "waveform") }
                    .disabled(voices.isEmpty)
                }
            } controls: {
                if selectedVoice != nil {
                    PlayerControls(player: player, toggleFullScreen: {
                        NSApplication.shared.keyWindow?.toggleFullScreen(nil)
                    })
                }
            }
            .overlay(alignment: .bottom) {
                if let error { Text(error).font(.caption).foregroundStyle(.white).padding() }
            }
    }

    private func chooseEpisode(_ episode: Int) {
        guard selectedEpisode != episode else { return }
        saveProgress()
        request = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        selectedVoice = nil
        resume = nil
        selectedEpisode = episode
    }

    private func loadVoices() async {
        voices = []
        guard animeID != nil, let selectedEpisode,
              let episode = episodes.first(where: { $0.number == Double(selectedEpisode) }) else { return }
        loading = true
        error = nil
        do {
            let result = try await CatalogPlaybackAPI.options(for: episode, source: .animeGo(title))
            guard !Task.isCancelled else { return }
            voices = result
            if let saved = resume {
                resume = nil
                if let voice = result.first(where: { savedName(for: $0) == saved.voice }) {
                    await play(voice, position: saved.position, autoplay: false)
                } else {
                    error = "Сохранённая озвучка недоступна. Выберите другую."
                }
            } else if result.isEmpty {
                error = "Для этой серии не найдены поддерживаемые озвучки AniBoom."
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Не удалось загрузить озвучки: \(error.localizedDescription)"
        }
        loading = false
    }

    private func play(_ voice: PlaybackOption, position: Double, autoplay: Bool) async {
        let requestID = UUID()
        request = requestID
        loading = true
        do {
            guard case .direct(let url) = try await CatalogPlaybackAPI.resolve(voice) else {
                throw URLError(.unsupportedURL)
            }
            guard request == requestID else { return }
            selectedVoice = voice
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            if position > 0 { await player.seek(to: CMTime(seconds: position, preferredTimescale: 600)) }
            if autoplay { player.play() }
            error = nil
        } catch {
            guard request == requestID else { return }
            self.error = "Не удалось открыть озвучку: \(error.localizedDescription)"
        }
        if request == requestID { loading = false }
    }

    private func saveProgress() {
        guard let animeID, let selectedEpisode, let selectedVoice, player.currentItem != nil else { return }
        let seconds = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard seconds.isFinite, seconds >= 0 else { return }
        let episodeID = String(selectedEpisode)
        var completed = history.progress(for: -animeID)?.completedEpisodeIDs ?? []
        if duration.isFinite, duration > 0, seconds / duration >= 0.9, !completed.contains(episodeID) {
            completed.append(episodeID)
        }
        history.save(WatchProgress(releaseID: -animeID, title: title.title, poster: title.posterURL?.absoluteString,
                                   episodeID: episodeID, episodeNumber: Double(selectedEpisode), position: seconds,
                                   duration: duration.isFinite ? duration : 0, voice: savedName(for: selectedVoice),
                                   completedEpisodeIDs: completed, updatedAt: Date()))
    }

    private func savedName(for option: PlaybackOption) -> String {
        option.source == "AnimeGo" ? option.label : option.source + " · " + option.label
    }
}

