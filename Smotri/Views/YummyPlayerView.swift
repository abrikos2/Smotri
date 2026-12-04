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
/// The page uses a dedicated persistent WebKit profile and ordinary website login.
/// No native API credentials or browser cookies are imported.
struct YummyProviderPageView: View {
    let url: URL
    var reference: ProviderWebReference? = nil
    private var provider: PlaybackProviderID { reference?.provider ?? .yummy }
    private var validPage: Bool { provider == .animeGo ? isAnimeGoProviderPage(url) : isYummyProviderPage(url) }
    @Environment(\.dismiss) private var dismiss
    @State private var reloadID = UUID()
    @State private var useProxy = false
    @State private var entryURL: URL?
    @State private var status = "Загрузка…"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: { Label("К плееру Smotri", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction)
                Text(provider.rawValue + " · веб-плеер").font(.headline)
                Spacer()
                if HappProxySettings.enabled {
                    Toggle("Через прокси", isOn: $useProxy)
                        .toggleStyle(.switch)
                        .onChange(of: useProxy) { _, _ in reloadID = UUID() }
                }
                Button("На сайт") {
                    entryURL = URL(string: provider == .animeGo ? "https://animego.me/" : "https://old.yummyani.me/")
                    reloadID = UUID()
                }.help("Обычный вход и настройки учётной записи на сайте")
                Button("К релизу") {
                    entryURL = nil
                    reloadID = UUID()
                }
                Button { reloadID = UUID() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Перезагрузить страницу")
                Link("Открыть в браузере", destination: url)
            }
            .padding(12)
            Divider()
            Text("При необходимости войди в аккаунт через «На сайт», затем нажми «К релизу». Действуют ограничения сайта; история AVPlayer не обновляется.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(8)
            Text(status).font(.caption.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled).padding(.bottom, 6)
            if let reference {
                Text("Выбрано: серия \(episodeDisplayTitle(reference.episode).replacingOccurrences(of: "Серия ", with: "")) · \(reference.studio) · \(reference.player). Подтверди выбор в плеере сайта.")
                    .font(.caption).foregroundStyle(.secondary).padding(6)
            }
            if validPage {
                YummyProviderWebView(url: entryURL ?? url, provider: provider, useProxy: useProxy, status: $status).id(reloadID)
            } else {
                ContentUnavailableView("Недопустимый адрес", systemImage: "exclamationmark.triangle")
            }
        }
        .frame(minWidth: 800, idealWidth: 1100, minHeight: 600, idealHeight: 720)
    }
}

private struct YummyProviderWebView: NSViewRepresentable {
    let url: URL
    let provider: PlaybackProviderID
    let useProxy: Bool
    @Binding var status: String

    func makeCoordinator() -> Coordinator { Coordinator(status: $status, provider: provider) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // A separate persistent profile retains only the user's normal site session.
        // Set the proxy every time, including clearing it for direct mode.
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: provider == .animeGo ? "11D14FD0-8037-449F-9B9D-AF15A2D44917" : "D91185D6-4813-4DF1-83BE-C9566B4EAB09")!)
        config.websiteDataStore.proxyConfigurations = useProxy && HappProxySettings.enabled
            ? HappProxySettings.configuration(socks: HappProxySettings.usesSOCKS,
                standalone: HappProxySettings.usesStandaloneXray).proxyConfigurations
            : []
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        if provider == .animeGo ? isAnimeGoWebsiteOrigin(url) : isYummyWebsiteOrigin(url) {
            view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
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
        let status: Binding<String>
        let provider: PlaybackProviderID
        init(status: Binding<String>, provider: PlaybackProviderID) { self.status = status; self.provider = provider }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            status.wrappedValue = "Загрузка…"
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
                let host = http.url?.host ?? "unknown"
                // Do not display query strings, paths containing account data, or response bodies.
                status.wrappedValue = "HTTP \(http.statusCode) · \(host)"
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let code = error as NSError
            status.wrappedValue = "Ошибка загрузки: \(code.domain) (\(code.code))"
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let code = error as NSError
            status.wrappedValue = "Ошибка страницы: \(code.domain) (\(code.code))"
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Let the page's ordinary child frames work under WebKit's default
            // security policies. Permit normal same-origin account navigation,
            // not popups or unrelated top-level pages.
            if let frame = navigationAction.targetFrame, !frame.isMainFrame {
                decisionHandler(.allow)
                return
            }
            guard navigationAction.targetFrame != nil,
                  let target = navigationAction.request.url,
                  (provider == .animeGo ? isAnimeGoWebsiteOrigin(target) : isYummyWebsiteOrigin(target)) else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
