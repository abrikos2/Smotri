import SwiftUI
import WebKit

struct YummyPlayerView: View {
    let title: YummyTitle
    let onBack: () -> Void

    var body: some View {
        UnifiedSourceDetailView(source: .yummy(title), onBack: onBack)
    }
}


/// Use the provider's own page and controls, not extracted iframe streams.
/// The page has a separate, nonpersistent store and optional user-selected proxy.
struct YummyProviderPageView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var reloadID = UUID()
    @State private var useProxy = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: { Label("К плееру Smotri", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction)
                Text("YummyAnime · веб-плеер").font(.headline)
                Spacer()
                if HappProxySettings.enabled {
                    Toggle("Через прокси", isOn: $useProxy)
                        .toggleStyle(.switch)
                        .onChange(of: useProxy) { _, _ in reloadID = UUID() }
                }
                Button { reloadID = UUID() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Перезагрузить страницу")
                Link("Открыть в браузере", destination: url)
            }
            .padding(12)
            Divider()
            Text("Выбери серию, озвучку и плеер на странице. Действуют ограничения сайта; история AVPlayer не обновляется.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(8)
            if isYummyProviderPage(url) {
                YummyProviderWebView(url: url, useProxy: useProxy).id(reloadID)
            } else {
                ContentUnavailableView("Недопустимый адрес", systemImage: "exclamationmark.triangle")
            }
        }
        .frame(minWidth: 800, idealWidth: 1100, minHeight: 600, idealHeight: 720)
    }
}

private struct YummyProviderWebView: NSViewRepresentable {
    let url: URL
    let useProxy: Bool

    func makeCoordinator() -> Coordinator { Coordinator(page: url) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if useProxy && HappProxySettings.enabled {
            config.websiteDataStore.proxyConfigurations = HappProxySettings.configuration(
                socks: HappProxySettings.usesSOCKS,
                standalone: HappProxySettings.usesStandaloneXray).proxyConfigurations
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        if isYummyProviderPage(url) {
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
        view.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let page: URL
        init(page: URL) { self.page = page }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Let the page's ordinary child frames work under WebKit's default
            // security policies. Do not follow popups or unrelated top-level pages.
            if let frame = navigationAction.targetFrame, !frame.isMainFrame {
                decisionHandler(.allow)
                return
            }
            guard navigationAction.targetFrame != nil,
                  let target = navigationAction.request.url,
                  isYummyProviderPage(target),
                  target.path == page.path else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
