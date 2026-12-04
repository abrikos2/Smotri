import SwiftUI

struct ContentView: View {
    var body: some View {
        AniLibertyView()
            .frame(minWidth: 850, minHeight: 580)
            .tint(SmotriTheme.accent)
            .preferredColorScheme(.dark)
    }
}

#Preview {
    ContentView()
}
