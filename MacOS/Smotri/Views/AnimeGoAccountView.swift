import SwiftUI
import WebKit

struct AnimeGoAccountView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page = AnimeGoAccountPage()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Аккаунт AnimeGo").font(.headline)
                Spacer()
                Button("Назад") { page.webView.goBack() }
                    .disabled(!page.canGoBack)
                Button("Страница входа") { page.openLogin() }
                Button("Закрыть") { dismiss() }
            }
            .padding()
            Text("Войдите на сайте AnimeGo. Сессия сохраняется в приложении.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 8)
            if let error = page.error {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Button("Повторить") { page.openLogin() }
                    Spacer()
                }.padding(8)
            }
            AnimeGoAccountWebView(webView: page.webView)
        }
        .frame(minWidth: 700, minHeight: 600)
    }
}

@MainActor
@Observable
private final class AnimeGoAccountPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    var error: String?
    var canGoBack = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        openLogin()
    }

    func openLogin() {
        guard let url = URL(string: "https://animego.org/login") else { return }
        error = nil
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        error = nil
        canGoBack = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = error.localizedDescription }
        canGoBack = webView.canGoBack
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
}

private struct AnimeGoAccountWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
