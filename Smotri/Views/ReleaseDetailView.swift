import SwiftUI
import AVKit

struct UnifiedEpisodeList: View {
    let episodes: [CatalogEpisode]
    let selectedID: String?
    var upcomingEpisodes: [Double: UpcomingEpisode] = [:]
    var requireOptions = false
    var showHeading = true
    var completedIDs: Set<String> = []
    var episodeProgress: [String: Double] = [:]
    var onResetHistory: (() -> Void)? = nil
    var canResetHistory = false
    let open: (CatalogEpisode) -> Void
    @State private var query = ""
    @State private var ascending = true

    private var visible: [CatalogEpisode] {
        let matches = episodes.filter { query.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ".", with: ",")) }
        return matches.sorted { ascending ? $0.number < $1.number : $0.number > $1.number }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showHeading {
                Text("Эпизоды").font(.system(size: 14, weight: .medium))
                    .padding(.vertical, 12)
                    .overlay(alignment: .bottom) { Rectangle().fill(.white).frame(height: 2) }
                Divider()
            }
            HStack {
                TextField("Поиск эпизода ...", text: $query).textFieldStyle(.plain)
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 4))
                if let onResetHistory {
                    Button(action: onResetHistory) {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(LibrixIconButtonStyle(size: 36))
                    .disabled(!canResetHistory)
                    .accessibilityLabel("Сбросить историю")
                    .help("Сбросить прогресс всех эпизодов этого тайтла")
                }
                Button { ascending.toggle() } label: { Image(systemName: ascending ? "arrow.down" : "arrow.up") }
                    .buttonStyle(LibrixIconButtonStyle(size: 36)).help("Сортировка эпизодов")
            }
            if visible.isEmpty {
                ContentUnavailableView("Серии недоступны", systemImage: "play.slash")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { episode in
                        let upcoming = upcomingEpisodes[episode.number]
                        Button { open(episode) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(episode.displayTitle).font(.system(size: 14, weight: .medium))
                                    if let upcoming {
                                        Text(upcoming.label).font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text(episodeSources(episode))
                                            .font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                if completedIDs.contains(episode.id) {
                                    Label("Просмотрено", systemImage: "checkmark.circle.fill")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if let progress = episodeProgress[episode.id], progress > 0 {
                                    Text("\(Int(progress * 100))%")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                if episode.id == selectedID { Image(systemName: "waveform").foregroundStyle(SmotriTheme.accent) }
                                Image(systemName: upcoming == nil ? "play.fill" : "clock").font(.system(size: 18))
                                    .frame(width: 40)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .frame(minHeight: 64)
                            .background(episode.id == selectedID ? .white.opacity(0.09) : .clear)
                            .overlay(alignment: .bottomLeading) {
                                if completedIDs.contains(episode.id) || episodeProgress[episode.id] != nil {
                                    GeometryReader { proxy in
                                        Rectangle()
                                            .fill(completedIDs.contains(episode.id) ? Color.secondary.opacity(0.65) : SmotriTheme.accent)
                                            .frame(width: proxy.size.width * (completedIDs.contains(episode.id) ? 1 : min(1, max(0, episodeProgress[episode.id] ?? 0))), height: 2)
                                    }
                                    .frame(height: 2)
                                    .allowsHitTesting(false)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(upcoming != nil || (requireOptions && episode.options.isEmpty))
                        Divider().overlay(.white.opacity(0.05))
                    }
                }
                .background(SmotriTheme.surface)
            }
        }
    }

    private func episodeSources(_ episode: CatalogEpisode) -> String {
        let sites = episode.playbackSites.map { site in
            let options = episode.options.filter { $0.providerID == site }
            let qualities = Set(options.compactMap(\.quality)).sorted(by: >)
            if !qualities.isEmpty {
                return site.rawValue + " " + qualities.map { "\($0)p" }.joined(separator: "/")
            }
            if options.contains(where: \.isNative) { return site.rawValue + " Авто" }
            if options.contains(where: { $0.webReference?.canOpen == true }) { return site.rawValue + " Веб" }
            return site.rawValue
        }
        return sites.isEmpty ? "Видео недоступно" : sites.joined(separator: " · ")
    }

}

/// All entry points share PlaybackSession; this wrapper only owns franchise navigation.
struct ReleaseDetailView: View {
    let release: Release
    let animeGo: AnimeGoTitle?
    let yummyTitle: YummyTitle?
    let onYummy: (YummyTitle) -> Void
    let onBack: () -> Void
    let autoStart: Bool
    let returnsToHistory: Bool
    let onLibraryPage: ((LibraryPage) -> Void)?
    @State private var current: Release
    @State private var seasonStack: [Release] = []

    init(release: Release, animeGo: AnimeGoTitle?, yummyTitle: YummyTitle?,
         autoStart: Bool = false, returnsToHistory: Bool = false, onLibraryPage: ((LibraryPage) -> Void)? = nil, onYummy: @escaping (YummyTitle) -> Void, onBack: @escaping () -> Void) {
        self.release = release
        self.animeGo = animeGo
        self.yummyTitle = yummyTitle
        self.autoStart = autoStart
        self.returnsToHistory = returnsToHistory
        self.onLibraryPage = onLibraryPage
        self.onYummy = onYummy
        self.onBack = onBack
        _current = State(initialValue: release)
    }

    var body: some View {
        UnifiedSourceDetailView(source: .aniLiberty(current),
                                autoStart: autoStart && seasonStack.isEmpty,
                                returnsToHistory: returnsToHistory && seasonStack.isEmpty,
                                onRelatedYummy: onYummy,
                                animeGo: current.id == release.id ? animeGo : nil,
                                yummy: current.id == release.id ? yummyTitle : nil,
                                onLibraryPage: onLibraryPage,
                                onRelatedRelease: { next in
                                    seasonStack.append(current)
                                    current = next
                                }) {
            if let previous = seasonStack.popLast() { current = previous }
            else { onBack() }
        }
        .id(current.id)
    }
}
