import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var posterCacheRevision = 0
}

struct CachedPoster<Content: View, Placeholder: View>: View {
    let poster: PosterReference
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    @Environment(\.posterCacheRevision) private var revision
    @State private var loaded: (request: Request, image: NSImage)?

    private struct Request: Equatable {
        let poster: PosterReference
        let revision: Int
    }

    var body: some View {
        let request = Request(poster: poster, revision: revision)
        Group {
            if let loaded, loaded.request == request { content(Image(nsImage: loaded.image)) }
            else { placeholder() }
        }
        .task(id: request) {
            let data = await PosterCache.shared.data(for: poster)
            guard !Task.isCancelled else { return }
            loaded = data.flatMap(NSImage.init(data:)).map { (request, $0) }
        }
    }
}
