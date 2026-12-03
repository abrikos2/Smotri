import SwiftUI
import WebKit

struct YummyPlayerView: View {
    let title: YummyTitle
    let onBack: () -> Void
    @State private var episodes: [CatalogEpisode] = []
    @State private var selectedEpisodeID: String?
    @State private var selectedOptionID: String?
    @State private var loading = true
    @State private var error: String?
    @State private var showingPlayer = false

    private var selectedEpisode: CatalogEpisode? {
        episodes.first { $0.id == selectedEpisodeID }
    }

    private var selectedOption: PlaybackOption? {
        selectedEpisode?.options.first { $0.id == selectedOptionID }
    }

    var body: some View {
        Group {
        if showingPlayer {
            ZStack(alignment: .topLeading) {
                playerView
                Button { showingPlayer = false } label: { Label("К эпизодам", systemImage: "chevron.left") }
                    .buttonStyle(.bordered)
                    .padding(12)
                    .padding(.top, 48)
            }
        } else {
        VStack(spacing: 0) {
            HStack {
                Button {
                    NSLog("Yummy: back pressed for title %d", title.id)
                    onBack()
                } label: { Label("Назад", systemImage: "chevron.left") }
                .buttonStyle(.plain)
                Spacer()
                BookmarkMenu(title: BookmarkTitle(
                    id: title.remoteIDs?.shikimoriID.map { "shiki:\($0)" } ?? "yummy:\(title.id)",
                    source: "YummyAnime", sourceID: String(title.id), title: title.title,
                    poster: title.posterURL?.absoluteString, category: .planned, yummyID: title.id))
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            UniversalTitleHeader(content: TitlePresentation(title))
            if loading {
                ProgressView("Загрузка серий…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Не удалось загрузить видео", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if episodes.isEmpty {
                ContentUnavailableView("Нет доступных серий", systemImage: "play.slash")
            } else {
                UnifiedEpisodeList(episodes: episodes, selectedID: selectedEpisodeID, requireOptions: true) { episode in
                    selectedEpisodeID = episode.id
                    selectedOptionID = episode.options.first?.id
                    showingPlayer = true
                }
            }
        }
        .padding(24)
        .frame(maxWidth: 1200, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        }
        }
        }
        }
        .background(Color(red: 0.045, green: 0.045, blue: 0.065))
        .task {
            do {
                episodes = try await CatalogPlaybackAPI.episodes(for: .yummy(title))
                guard !Task.isCancelled else { return }
                NSLog("Yummy: title %d loaded %d episodes", title.id, episodes.count)
                selectedEpisodeID = episodes.first?.id
                selectedOptionID = episodes.first?.options.first?.id
            } catch {
                let failure = error as NSError
                NSLog("Yummy: video list failed: %@ (%ld)", failure.domain, failure.code)
                self.error = error.localizedDescription
            }
            loading = false
        }
        .onChange(of: selectedEpisodeID) { _, _ in
            selectedOptionID = selectedEpisode?.options.first?.id
        }
        .onDisappear { NSLog("Yummy: screen disappeared for title %d", title.id) }
    }

    private var playerView: some View {
                PlayerFrame {
                    if let option = selectedOption,
                       case let .embedded(url) = option.location {
                        YummyEmbeddedPlayer(url: url, pageURL: title.pageURL)
                            .id(selectedOptionID)
                    } else {
                        ContentUnavailableView("Выберите озвучку", systemImage: "play.rectangle")
                    }
                } toolbar: {
                    PlayerToolbar {
                    Picker("Серия", selection: $selectedEpisodeID) {
                        ForEach(episodes) { episode in
                            Text("Серия \(episode.number.formatted())").tag(Optional(episode.id))
                        }
                    }
                    .frame(maxWidth: 180)
                    Picker("Озвучка", selection: $selectedOptionID) {
                        ForEach(selectedEpisode?.options ?? []) { option in
                            Text(option.label).tag(Optional(option.id))
                        }
                    }
                    .frame(maxWidth: 300)
                    }
                } controls: {
                    EmptyView()
                }
    }
}

struct YummyEmbeddedPlayer: NSViewRepresentable {
    let url: URL
    let pageURL: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = ScrollingPlayerWebView()
        view.navigationDelegate = context.coordinator
        NSLog("Yummy: loading embedded player host %@", url.host ?? "unknown")
        // Some Yummy players require an actual parent frame and reject top-level navigation.
        view.loadHTMLString(Self.playerHTML(url: url), baseURL: pageURL)
        return view
    }

    static func playerHTML(url: URL) -> String {
        let address = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body,iframe{margin:0;width:100%;height:100%;border:0;background:#000;overflow:hidden}</style>
        </head><body><iframe src="\(address)" allow="autoplay; fullscreen" allowfullscreen></iframe></body></html>
        """
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            NSLog("Yummy: player page loaded on host %@", webView.url?.host ?? "unknown")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let failure = error as NSError
            NSLog("Yummy: player navigation failed: %@ (%ld)", failure.domain, failure.code)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let failure = error as NSError
            NSLog("Yummy: player load failed: %@ (%ld)", failure.domain, failure.code)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse {
                NSLog("Yummy: player HTTP status %d", response.statusCode)
            }
            decisionHandler(.allow)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            NSLog("Yummy: player web content process terminated")
        }
    }
}

private final class ScrollingPlayerWebView: WKWebView {
    private var scrollMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        guard window != nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            var ancestor = self.superview
            while let view = ancestor {
                if let scrollView = view as? NSScrollView {
                    scrollView.scrollWheel(with: event)
                    return nil
                }
                ancestor = view.superview
            }
            return event
        }
    }

    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
    }
}
