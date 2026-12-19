// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import WebKit

/// Spotify sign-in page in a WKWebView. Calls `onConnected` with the `sp_dc` cookie
/// once Spotify sends the page back to open.spotify.com.
struct SpotifyWebLoginView: UIViewRepresentable {
    @Binding var isLoading: Bool
    @Binding var errorMessage: String?
    let onConnected: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Private session: the app keeps only the sp_dc cookie in the Keychain.
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = SpotifyWebSupport.chromeUserAgent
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
        /// WebKit's `_WKNavigationActionPolicyAllowWithoutTryingAppLink` prevents iOS Universal Links
        /// from bouncing `https://open.spotify.com/` out of the WKWebView into the native Spotify app.
        private static let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

        init(_ parent: SpotifyWebLoginView) {
            self.parent = parent
        }

        private func isAllowed(_ url: URL) -> Bool {
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
            return allowedHostSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
        }

        private func checkForSessionCookie(in webView: WKWebView) {
            guard !finished else { return }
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

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if !isAllowed(url) {
                decisionHandler(.cancel)
                return
            }
            if url.host?.lowercased() == "open.spotify.com" {
                checkForSessionCookie(in: webView)
            }
            decisionHandler(Self.allowWithoutAppLink)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
                self.parent.errorMessage = nil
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
            checkForSessionCookie(in: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            showFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            showFailure(error)
        }

        private func showFailure(_ error: Error) {
            let ns = error as NSError
            // Blocked redirects and cancelled loads are normal; do not show an error for them.
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.errorMessage = "Could not load Spotify. Check your internet connection and try again."
            }
        }
    }
}

/// Sheet that hosts the Spotify sign-in page.
struct SpotifyWebLoginSheet: View {
    let onConnected: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.07, green: 0.07, blue: 0.07)
                    .ignoresSafeArea()
                SpotifyWebLoginView(
                    isLoading: $isLoading,
                    errorMessage: $errorMessage,
                    onConnected: { cookie in
                        onConnected(cookie)
                        dismiss()
                    }
                )
                .id(reloadID)
                if isLoading {
                    ProgressView("Loading Spotify…")
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage)
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.primary)
                        Button("Try Again") {
                            self.errorMessage = nil
                            isLoading = true
                            reloadID = UUID()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(24)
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
