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
                    fieldName: MonochromeSessionStore.turnstileField
                ) { token in
                    guard !isExchanging else { return }
                    isExchanging = true
                    statusText = "Activating Monochrome session…"
                    Task {
                        let ok = await sessionStore.exchangeVerificationToken(token)
                        await MainActor.run {
                            isExchanging = false
                            if ok {
                                onCompleted?(true)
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
                        onCompleted?(false)
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct MonochromeChallengeWebView: UIViewRepresentable {
    let url: URL
    let fieldName: String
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
            var delivered = false;
            function checkField() {
                if (delivered) return;
                var input = document.querySelector('input[name="\(fieldName)"]');
                if (input && input.value && input.value.length > 10) {
                    delivered = true;
                    window.webkit.messageHandlers.rechordMonoToken.postMessage(input.value);
                }
            }
            setInterval(checkField, 500);
        })();
        """
        let userScript = WKUserScript(source: observerScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        contentController.addUserScript(userScript)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = MonochromeProvider.userAgent
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "rechordMonoToken")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let fieldName: String
        let onTokenReceived: (String) -> Void
        private var delivered = false

        init(fieldName: String, onTokenReceived: @escaping (String) -> Void) {
            self.fieldName = fieldName
            self.onTokenReceived = onTokenReceived
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !delivered,
                  message.name == "rechordMonoToken",
                  let token = message.body as? String,
                  !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                return
            }
            delivered = true
            DispatchQueue.main.async { [onTokenReceived] in
                onTokenReceived(token)
            }
        }
    }
}
