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
                TextField("Поиск эпизода", text: $query).textFieldStyle(.plain)
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 8))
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
                VStack(spacing: 10) {
                    Image(systemName: "play.slash")
                        .font(.system(size: 36)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Серии недоступны").font(.headline)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 140, alignment: .center)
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

/// Keep the same back stack for related seasons and recommendations from every provider.
struct ReleaseDetailView: View {
    let initial: SearchSuggestion
    let animeGo: [AnimeGoTitle]
    let yummy: [YummyTitle]
    let liberty: [Release]
    let autoStart: Bool
    let returnsToHistory: Bool
    let onLibraryPage: (LibraryPage) -> Void
    let onBack: () -> Void
    @State private var stack: [SearchSuggestion] = []
    @State private var didOpenRelated = false

    private func push(_ item: SearchSuggestion) {
        didOpenRelated = true
        stack.append(item)
    }

    var body: some View {
        let current = stack.last ?? initial
        let go = uniqueMatch(animeGo) { current.matchesPlaybackHint(.animeGo($0)) }
        let other = uniqueMatch(yummy) { current.matchesPlaybackHint(.yummy($0)) }
        let native = uniqueMatch(liberty) { current.matchesPlaybackHint(.liberty($0)) }
        UnifiedSourceDetailView(source: current.playbackSource,
                                autoStart: autoStart && !didOpenRelated,
                                returnsToHistory: returnsToHistory && !didOpenRelated,
                                animeGo: go, yummy: other, liberty: native,
                                onLibraryPage: onLibraryPage,
                                onRecommendation: push) {
            if stack.isEmpty { onBack() } else { stack.removeLast() }
        }
        .id(current.id)
    }
}

private extension SearchSuggestion {
    func matchesPlaybackHint(_ other: SearchSuggestion) -> Bool {
        guard provider != other.provider else { return false }
        switch (self, other) {
        case (.liberty(let a), .yummy(let b)), (.yummy(let b), .liberty(let a)): return matchesYummy(a, b)
        default: return metadata.confirmsIdentity(with: other.metadata)
        }
    }
}
