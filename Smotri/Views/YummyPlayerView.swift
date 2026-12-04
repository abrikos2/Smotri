import SwiftUI

struct YummyPlayerView: View {
    let title: YummyTitle
    let onBack: () -> Void

    var body: some View {
        UnifiedSourceDetailView(source: .yummy(title), onBack: onBack)
    }
}
