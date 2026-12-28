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
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = SpotifyWebSupport.mobileSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)
        AppLog.log("Spotify-Auth", "Opening Spotify login WebView (\(SpotifyWebSupport.redactedURLSummary(SpotifyWebSupport.loginURL)))")
        webView.load(URLRequest(url: SpotifyWebSupport.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidate()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let parent: SpotifyWebLoginView
        private var finished = false
        /// WebKit's `_WKNavigationActionPolicyAllowWithoutTryingAppLink` prevents iOS Universal Links
        /// from bouncing `https://open.spotify.com/` out of the WKWebView into the native Spotify app.
        private static let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

        init(_ parent: SpotifyWebLoginView) {
            self.parent = parent
        }

        func invalidate() {
            finished = true
        }

        private func isSpotifyHost(_ url: URL?) -> Bool {
            guard let host = url?.host?.lowercased() else { return false }
            return host == "spotify.com" || host.hasSuffix(".spotify.com")
        }

        private func checkForSessionCookie(in webView: WKWebView) {
            guard !finished else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self, weak webView] cookies in
                guard let self, !self.finished else { return }
                guard let cookie = cookies.first(where: { SpotifyWebSupport.isValidSpotifySessionCookie($0) }) else {
                    return
                }
                self.finished = true
                let onConnected = self.parent.onConnected
                let redactedURL = SpotifyWebSupport.redactedURLSummary(webView?.url)
                DispatchQueue.main.async {
                    AppLog.log("Spotify-Auth", "Captured sp_dc cookie (\(redactedURL))")
                    onConnected(cookie.value)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            guard let url = navigationAction.request.url,
                  SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: isMainFrame)
            else {
                AppLog.log("Spotify-Auth", "Login blocked navigation (\(SpotifyWebSupport.redactedURLSummary(navigationAction.request.url)), main=\(isMainFrame))")
                decisionHandler(.cancel)
                return
            }
            if isMainFrame {
                AppLog.log("Spotify-Auth", "Login navigate (\(SpotifyWebSupport.redactedURLSummary(url)))")
            }
            if isSpotifyHost(url) {
                checkForSessionCookie(in: webView)
            }
            decisionHandler(Self.allowWithoutAppLink)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil,
               let url = navigationAction.request.url,
               SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: true) {
                AppLog.log("Spotify-Auth", "Login popup loaded in-place (\(SpotifyWebSupport.redactedURLSummary(url)))")
                webView.load(navigationAction.request)
            } else {
                AppLog.log("Spotify-Auth", "Login popup blocked (\(SpotifyWebSupport.redactedURLSummary(navigationAction.request.url)))")
            }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
                self.parent.isLoading = true
                self.parent.errorMessage = nil
            }
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            AppLog.log("Spotify-Auth", "Login redirect (\(SpotifyWebSupport.redactedURLSummary(webView.url)))")
            if isSpotifyHost(webView.url) {
                checkForSessionCookie(in: webView)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
                self.parent.isLoading = false
            }
            AppLog.log("Spotify-Auth", "Login loaded (\(SpotifyWebSupport.redactedURLSummary(webView.url)))")
            guard !finished, isSpotifyHost(webView.url) else {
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
            if SpotifyWebSupport.isIgnorableWebViewError(error) { return }
            let ns = error as NSError
            AppLog.log("Spotify-Auth", "Login navigation error [\(ns.domain) \(ns.code)]")
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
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
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Image(systemName: "envelope.badge.shield.half.filled")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Google sign-in is blocked inside in-app browsers. Enter your Gmail address above to sign in with Spotify's 6-digit email code.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(red: 0.08, green: 0.08, blue: 0.09))
                .overlay(alignment: .top) {
                    Divider().background(.white.opacity(0.1))
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}
