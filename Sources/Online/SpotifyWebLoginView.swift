// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import WebKit

/// Spotify sign-in page in a WKWebView. Calls `onConnected` with the `sp_dc` cookie
/// once Spotify sends the page back to open.spotify.com.
struct SpotifyWebLoginView: UIViewRepresentable {
    @Binding var isLoading: Bool
    let onConnected: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)
        webView.load(URLRequest(url: SpotifyWebSupport.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: SpotifyWebLoginView
        private var finished = false
        private let allowedHostSuffixes = [
            "spotify.com", "scdn.co", "google.com", "gstatic.com", "facebook.com", "apple.com",
        ]

        init(_ parent: SpotifyWebLoginView) {
            self.parent = parent
        }

        private func isAllowed(_ url: URL) -> Bool {
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
            return allowedHostSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(isAllowed(url) ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
            guard !finished,
                  let url = webView.url,
                  url.host?.lowercased() == "open.spotify.com"
            else {
                return
            }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard !self.finished else { return }
                guard let cookie = cookies.first(where: { $0.name == "sp_dc" }), !cookie.value.isEmpty else {
                    return
                }
                self.finished = true
                DispatchQueue.main.async {
                    self.parent.onConnected(cookie.value)
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
        }
    }
}

/// Sheet that hosts the Spotify sign-in page.
struct SpotifyWebLoginSheet: View {
    let onConnected: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.07, green: 0.07, blue: 0.07)
                    .ignoresSafeArea()
                SpotifyWebLoginView(isLoading: $isLoading, onConnected: { cookie in
                    onConnected(cookie)
                    dismiss()
                })
                if isLoading {
                    ProgressView("Loading Spotify…")
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .navigationTitle("Connect Spotify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}
