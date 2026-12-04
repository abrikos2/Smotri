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
                                .foregroundStyle(SmotriTheme.accent)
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
                        .background(episode.id == selectedID ? SmotriTheme.accent.opacity(0.20) : .white.opacity(0.045), in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(requireOptions && episode.options.isEmpty)
                }
            }
        }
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
    @State private var current: Release
    @State private var seasonStack: [Release] = []

    init(release: Release, animeGo: AnimeGoTitle?, yummyTitle: YummyTitle?,
         autoStart: Bool = false, onYummy: @escaping (YummyTitle) -> Void, onBack: @escaping () -> Void) {
        self.release = release
        self.animeGo = animeGo
        self.yummyTitle = yummyTitle
        self.autoStart = autoStart
        self.onYummy = onYummy
        self.onBack = onBack
        _current = State(initialValue: release)
    }

    var body: some View {
        UnifiedSourceDetailView(source: .aniLiberty(current),
                                autoStart: autoStart && seasonStack.isEmpty,
                                onRelatedYummy: onYummy,
                                animeGo: current.id == release.id ? animeGo : nil,
                                yummy: current.id == release.id ? yummyTitle : nil,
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
