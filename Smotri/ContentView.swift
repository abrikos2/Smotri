import SwiftUI

struct ContentView: View {
    @State private var bookmarks = BookmarkStore.shared

    var body: some View {
        AniLibertyView()
            .frame(minWidth: 850, minHeight: 580)
            .tint(SmotriTheme.accent)
            .preferredColorScheme(.dark)
            .task {
                while !Task.isCancelled {
                    await PosterCache.shared.trimUnused()
                    try? await Task.sleep(for: .seconds(86_400))
                }
            }
            .task(id: bookmarks.items.map { "\($0.id):\($0.source):\($0.sourceID)" }.sorted()) {
                while !Task.isCancelled {
                    await EpisodeAlerts.shared.check(bookmarks.items)
                    try? await Task.sleep(for: .seconds(1200))
                }
            }
    }
}

#Preview {
    ContentView()
}
