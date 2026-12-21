// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CryptoKit
import Foundation
import Observation
import Security
import SwiftUI
import UIKit
import WebKit

/// Snapshot of stored YouTube session credentials safe to read from background tasks.
public struct YouTubeAuthCredentials: Sendable {
    public let cookieHeader: String
    public let sapisid: String

    public init(cookieHeader: String, sapisid: String) {
        self.cookieHeader = cookieHeader
        self.sapisid = sapisid
    }

    /// Reads an individual cookie value from the serialized `Cookie` header.
    public func cookieValue(named name: String) -> String? {
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            if key == name {
                let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// Privacy-safe summary of which SAPISID hash schemes can be signed (no secrets).
    public var authSchemeSummary: String {
        var names: [String] = []
        if (cookieValue(named: "SAPISID") ?? sapisid).isEmpty == false {
            names.append("SAPISIDHASH")
        }
        if cookieValue(named: "__Secure-1PAPISID") != nil {
            names.append("1P")
        }
        if cookieValue(named: "__Secure-3PAPISID") != nil {
            names.append("3P")
        }
        return names.isEmpty ? "none" : names.joined(separator: "+")
    }

    /// Computes YouTube's combined `SAPISIDHASH`, `SAPISID1PHASH`, and `SAPISID3PHASH`
    /// authorization header from the corresponding cookies so age-restricted tracks pass verification.
    public func authorizationHeader(origin: String = "https://www.youtube.com", now: Date = Date()) -> String {
        let timestamp = Int(now.timeIntervalSince1970)
        var parts: [String] = []

        if let s0 = cookieValue(named: "SAPISID") ?? (sapisid.isEmpty ? nil : sapisid) {
            parts.append("SAPISIDHASH \(timestamp)_\(Self.sha1Hex("\(timestamp) \(s0) \(origin)"))")
        }
        if let s1 = cookieValue(named: "__Secure-1PAPISID") {
            parts.append("SAPISID1PHASH \(timestamp)_\(Self.sha1Hex("\(timestamp) \(s1) \(origin)"))")
        }
        if let s3 = cookieValue(named: "__Secure-3PAPISID") {
            parts.append("SAPISID3PHASH \(timestamp)_\(Self.sha1Hex("\(timestamp) \(s3) \(origin)"))")
        }
        return parts.joined(separator: " ")
    }

    private static func sha1Hex(_ raw: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Keychain storage for YouTube session cookies (used to unlock age-restricted/explicit tracks).
enum YouTubeCookieKeychain {
    private static let service = "com.rechord.ios.youtube.auth"
    private static let cookieAccount = "cookie_header"
    private static let sapisidAccount = "sapisid"

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ creds: YouTubeAuthCredentials) {
        saveString(creds.cookieHeader, account: cookieAccount)
        saveString(creds.sapisid, account: sapisidAccount)
    }

    static func read() -> YouTubeAuthCredentials? {
        guard let cookie = readString(account: cookieAccount),
              let sapisid = readString(account: sapisidAccount),
              !cookie.isEmpty, !sapisid.isEmpty
        else {
            return nil
        }
        return YouTubeAuthCredentials(cookieHeader: cookie, sapisid: sapisid)
    }

    static func clear() {
        SecItemDelete(query(account: cookieAccount) as CFDictionary)
        SecItemDelete(query(account: sapisidAccount) as CFDictionary)
    }

    private static func saveString(_ value: String, account: String) {
        let base = query(account: account)
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func readString(account: String) -> String? {
        var q = query(account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8),
              !str.isEmpty
        else {
            return nil
        }
        return str
    }
}

/// Manages optional YouTube sign-in so ReChord can pass age-restriction checks on explicit tracks.
@MainActor
@Observable
public final class YouTubeAuthStore {
    public static let shared = YouTubeAuthStore()

    private static let credLock = NSLock()
    private nonisolated(unsafe) static var cachedCreds: YouTubeAuthCredentials? = YouTubeCookieKeychain.read()

    public private(set) var isSignedIn: Bool

    private init() {
        self.isSignedIn = Self.currentCredentials() != nil
    }

    /// Thread-safe accessor used by `YouTubeMusicClient` on background tasks.
    public nonisolated static func currentCredentials() -> YouTubeAuthCredentials? {
        credLock.lock()
        defer { credLock.unlock() }
        return cachedCreds
    }

    public func saveCookies(_ cookies: [HTTPCookie]) -> Bool {
        let ytCookies = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            return domain.contains("youtube.com") || domain.contains("google.com")
        }
        let sapisid = ytCookies.first(where: { $0.name == "SAPISID" })?.value
            ?? ytCookies.first(where: { $0.name == "__Secure-3PAPISID" })?.value
            ?? ytCookies.first(where: { $0.name == "__Secure-1PAPISID" })?.value
        guard let sapisid, !sapisid.isEmpty else { return false }

        // Deduplicate cookie names, preferring youtube.com cookies over generic google.com ones.
        var byName: [String: String] = [:]
        for cookie in ytCookies where !cookie.value.isEmpty {
            if byName[cookie.name] == nil || cookie.domain.lowercased().contains("youtube.com") {
                byName[cookie.name] = cookie.value
            }
        }
        let header = byName.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
        guard !header.isEmpty else { return false }

        let creds = YouTubeAuthCredentials(cookieHeader: header, sapisid: sapisid)
        YouTubeCookieKeychain.save(creds)
        Self.credLock.lock()
        Self.cachedCreds = creds
        Self.credLock.unlock()
        isSignedIn = true
        AppLog.log("YT-Auth", "Saved YouTube session (\(byName.count) cookies, schemes=\(creds.authSchemeSummary))")
        return true
    }

    public func signOut() {
        YouTubeCookieKeychain.clear()
        Self.credLock.lock()
        Self.cachedCreds = nil
        Self.credLock.unlock()
        isSignedIn = false
        AppLog.log("YT-Auth", "Signed out of YouTube")
    }
}

/// In-app WKWebView for signing into YouTube Music without bouncing to the native YouTube app.
struct YouTubeWebLoginView: UIViewRepresentable {
    @Binding var isLoading: Bool
    @Binding var errorMessage: String?
    let onConnected: ([HTTPCookie]) -> Void

    private static let loginURL = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F")!
    private static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.safariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: Self.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: YouTubeWebLoginView
        private var finished = false
        private static let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

        init(_ parent: YouTubeWebLoginView) {
            self.parent = parent
        }

        private func checkCookies(in webView: WKWebView) {
            guard !finished else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard !self.finished else { return }
                let hasAuth = cookies.contains {
                    ($0.name == "SAPISID" || $0.name == "__Secure-3PAPISID") && !$0.value.isEmpty
                }
                guard hasAuth else { return }
                self.finished = true
                DispatchQueue.main.async {
                    self.parent.onConnected(cookies)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url,
                  url.scheme?.lowercased() == "https"
            else {
                decisionHandler(.cancel)
                return
            }
            if let host = url.host?.lowercased(),
               host.hasSuffix("youtube.com") {
                checkCookies(in: webView)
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
            if let host = webView.url?.host?.lowercased(), host.hasSuffix("youtube.com") {
                checkCookies(in: webView)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleError(error)
        }

        private func handleError(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.errorMessage = "Could not load YouTube sign-in. Check your connection and try again."
            }
        }
    }
}

/// Modal sheet for optional YouTube sign-in from Audio & Settings.
struct YouTubeWebLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()

    var body: some View {
        NavigationStack {
            ZStack {
                YouTubeWebLoginView(
                    isLoading: $isLoading,
                    errorMessage: $errorMessage,
                    onConnected: { cookies in
                        if YouTubeAuthStore.shared.saveCookies(cookies) {
                            dismiss()
                        }
                    }
                )
                .id(reloadID)

                if isLoading {
                    ProgressView("Loading YouTube…")
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage)
                            .font(.callout)
                            .multilineTextAlignment(.center)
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
            .navigationTitle("Sign In to YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}
