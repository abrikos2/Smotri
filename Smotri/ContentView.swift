import SwiftUI

struct ContentView: View {
    var body: some View {
        AniLibertyView()
            .frame(minWidth: 850, minHeight: 580)
            .preferredColorScheme(.dark)
    }
}

#Preview {
    ContentView()
}
