import SwiftUI

struct AnimeGoDetailView: View {
    let title: AnimeGoTitle
    let onBack: () -> Void

    var body: some View {
        UnifiedSourceDetailView(source: .animeGo(title), onBack: onBack)
    }
}
