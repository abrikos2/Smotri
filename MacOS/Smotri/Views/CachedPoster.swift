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
            guard loaded?.request != request else { return }
            for delay in [0, 800, 3000] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled else { return }
                if let data = await PosterCache.shared.data(for: request.poster),
                   !Task.isCancelled, let image = NSImage(data: data) {
                    loaded = (request, image)
                    return
                }
                if request.poster.animeGoPath == nil && request.poster.alternatives.isEmpty { return }
            }
        }
    }
}
