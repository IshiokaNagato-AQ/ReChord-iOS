// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import WebKit

/// Interactive user-driven `WKWebView` sheet for Monochrome session verification.
/// Never automates or bypasses verification — presents the live verification page directly
/// to the user and exchanges the resulting token only after the user completes it.
struct MonochromeWebCheckSheet: View {
    var sessionStore: MonochromeSessionStore = .shared
    var onCompleted: ((Bool) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var statusText = "Complete the verification below to activate a Monochrome FLAC session."
    @State private var isExchanging = false
    @State private var didReportOutcome = false
    @State private var reloadTrigger = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if isExchanging {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "checkmark.shield")
                            .foregroundStyle(.secondary)
                    }
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

                MonochromeChallengeWebView(
                    url: MonochromeSessionStore.checkURL,
                    fieldName: MonochromeSessionStore.turnstileField,
                    reloadTrigger: reloadTrigger
                ) { token in
                    guard !isExchanging else { return }
                    isExchanging = true
                    statusText = "Activating Monochrome session…"
                    Task {
                        let ok = await sessionStore.exchangeVerificationToken(token)
                        await MainActor.run {
                            isExchanging = false
                            if ok {
                                reportOutcomeOnce(true)
                                dismiss()
                            } else {
                                statusText = "Session exchange failed. Please try again."
                            }
                        }
                    }
                }
            }
            .navigationTitle("Monochrome Verification")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        reportOutcomeOnce(false)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isExchanging = false
                        statusText = "Complete the verification below to activate a Monochrome FLAC session."
                        reloadTrigger &+= 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Reload Verification Page")
                }
            }
            .onDisappear {
                // Guarantees swipe-to-dismiss resolves any awaiting playback verification continuation.
                reportOutcomeOnce(false)
            }
        }
    }

    private func reportOutcomeOnce(_ succeeded: Bool) {
        guard !didReportOutcome else { return }
        didReportOutcome = true
        onCompleted?(succeeded)
    }
}

/// Pure host allow-list helper for `MonochromeChallengeWebView` main-frame navigation & script message guards.
internal enum MonochromeChallengeNavigationPolicy {
    static func shouldAllowMainFrameNavigation(to url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return false
        }
        let host = url.host?.lowercased() ?? ""
        return host == "monochrome.st" || host.hasSuffix(".monochrome.st")
    }

    static func shouldAcceptScriptMessage(
        isMainFrame: Bool,
        frameURL: URL?,
        securityOriginProtocol: String? = nil,
        securityOriginHost: String? = nil
    ) -> Bool {
        guard isMainFrame, shouldAllowMainFrameNavigation(to: frameURL) else {
            return false
        }
        if let proto = securityOriginProtocol {
            guard proto.lowercased() == "https" else { return false }
        }
        if let host = securityOriginHost {
            let normalizedHost = host.lowercased()
            guard normalizedHost == "monochrome.st" || normalizedHost.hasSuffix(".monochrome.st") else {
                return false
            }
        }
        return true
    }
}

private struct MonochromeChallengeWebView: UIViewRepresentable {
    let url: URL
    let fieldName: String
    let reloadTrigger: Int
    let onTokenReceived: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(fieldName: fieldName, onTokenReceived: onTokenReceived)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "rechordMonoToken")

        // Passive observer: watches the form field populated ONLY after the user completes
        // the interactive verification challenge themselves. Performs zero clicks or automation.
        let observerScript = """
        (function() {
            var lastSent = "";
            function checkField() {
                var inputs = document.getElementsByName("\(fieldName)");
                var input = inputs && inputs.length > 0 ? inputs[0] : document.querySelector('input[name="\(fieldName)"]');
                if (input && input.value && input.value.length > 10 && input.value !== lastSent) {
                    lastSent = input.value;
                    window.webkit.messageHandlers.rechordMonoToken.postMessage(input.value);
                }
            }
            setInterval(checkField, 400);
        })();
        """
        let userScript = WKUserScript(source: observerScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        contentController.addUserScript(userScript)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .mobile

        // Use the genuine native iOS WebKit User-Agent (never spoof a desktop Chrome UA inside
        // WKWebView, which breaks mobile viewport scaling and causes legitimate verification to fail).
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReloadTrigger != reloadTrigger {
            context.coordinator.lastReloadTrigger = reloadTrigger
            context.coordinator.resetDeliveredToken()
            uiView.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "rechordMonoToken")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let fieldName: String
        let onTokenReceived: (String) -> Void
        var lastReloadTrigger: Int = 0
        private var lastDeliveredToken: String?

        init(fieldName: String, onTokenReceived: @escaping (String) -> Void) {
            self.fieldName = fieldName
            self.onTokenReceived = onTokenReceived
        }

        func resetDeliveredToken() {
            lastDeliveredToken = nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            // Allow subframes (verification widget iframe), restrict main-frame navigations to monochrome.st.
            if let target = navigationAction.targetFrame, !target.isMainFrame {
                decisionHandler(.allow)
                return
            }
            if MonochromeChallengeNavigationPolicy.shouldAllowMainFrameNavigation(to: navigationAction.request.url) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "rechordMonoToken",
                  MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
                      isMainFrame: message.frameInfo.isMainFrame,
                      frameURL: message.frameInfo.request.url,
                      securityOriginProtocol: message.frameInfo.securityOrigin.`protocol`,
                      securityOriginHost: message.frameInfo.securityOrigin.host
                  ),
                  let raw = message.body as? String
            else {
                return
            }
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, token != lastDeliveredToken else {
                return
            }
            lastDeliveredToken = token
            DispatchQueue.main.async { [onTokenReceived] in
                onTokenReceived(token)
            }
        }
    }
}
