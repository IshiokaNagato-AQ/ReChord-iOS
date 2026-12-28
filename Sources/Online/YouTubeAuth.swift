// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CryptoKit
import Foundation
import Observation
import Security
import SwiftUI
import UIKit
import WebKit

/// Pure helpers for filtering and validating YouTube login cookies (unit tested).
public enum YouTubeAuthSupport {
    /// Allowlist of HTTPS domains permitted inside the YouTube sign-in WebView (`BUG-17`).
    private static let allowedLoginDomains: [String] = [
        "youtube.com",
        "google.com",
        "gstatic.com",
        "googleusercontent.com",
        "googleapis.com",
        "ggpht.com",
        "recaptcha.net",
    ]

    public static func isAllowedLoginURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        return allowedLoginDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    /// Returns true only for cookies scoped to `youtube.com` or its subdomains (never `google.com`).
    public static func isYouTubeCookieDomain(_ domain: String) -> Bool {
        let normalized = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "youtube.com"
            || normalized == ".youtube.com"
            || normalized.hasSuffix(".youtube.com")
    }

    /// Returns true for main YouTube app hosts where `SetSID` has already completed
    /// (intentionally excludes `accounts.youtube.com` and `accounts.google.com`).
    public static func isYouTubeAppHost(_ host: String?) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        return host == "music.youtube.com"
            || host == "www.youtube.com"
            || host == "m.youtube.com"
            || host == "youtube.com"
    }

    /// Returns true when the cookie jar contains a real authenticated `.youtube.com` session
    /// (`LOGIN_INFO` plus at least one SAPISID signing cookie).
    public static func hasRequiredSessionCookies(_ cookies: [HTTPCookie]) -> Bool {
        buildCredentials(from: cookies) != nil
    }

    /// Builds YouTube-only credentials from WebView cookies, requiring `.youtube.com` domain,
    /// `LOGIN_INFO`, and at least one SAPISID cookie.
    public static func buildCredentials(from cookies: [HTTPCookie]) -> YouTubeAuthCredentials? {
        let ytCookies = cookies.filter { cookie in
            !cookie.value.isEmpty && isYouTubeCookieDomain(cookie.domain)
        }
        guard !ytCookies.isEmpty else { return nil }

        // Deduplicate by name, preferring broad `.youtube.com` cookies or replacing narrower ones cleanly.
        var byName: [String: HTTPCookie] = [:]
        for cookie in ytCookies {
            let domain = cookie.domain.lowercased()
            if let existing = byName[cookie.name] {
                let existingIsRoot = existing.domain.lowercased() == ".youtube.com" || existing.domain.lowercased() == "youtube.com"
                let currentIsRoot = domain == ".youtube.com" || domain == "youtube.com"
                if currentIsRoot && !existingIsRoot {
                    byName[cookie.name] = cookie
                }
            } else {
                byName[cookie.name] = cookie
            }
        }

        // `LOGIN_INFO` is the definitive `.youtube.com` logged-in marker (set by accounts.youtube.com/accounts/SetSID).
        guard let loginCookie = byName["LOGIN_INFO"],
              loginCookie.isSecure,
              !loginCookie.value.isEmpty
        else {
            return nil
        }

        let sapisidCookie = [byName["SAPISID"], byName["__Secure-3PAPISID"], byName["__Secure-1PAPISID"]]
            .compactMap { $0 }
            .first { $0.isSecure && !$0.value.isEmpty }
        guard let sapisid = sapisidCookie?.value, !sapisid.isEmpty else { return nil }

        let header = byName.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.value)" }
            .joined(separator: "; ")
        guard !header.isEmpty else { return nil }

        return YouTubeAuthCredentials(cookieHeader: header, sapisid: sapisid)
    }
}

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

    /// True when the stored `.youtube.com` cookie jar includes `LOGIN_INFO` (proving `SetSID` finished).
    public var hasLoginInfo: Bool {
        cookieValue(named: "LOGIN_INFO") != nil
    }

    /// Number of serialized cookies in `cookieHeader` (safe for diagnostics logging).
    public var cookieCount: Int {
        cookieHeader.split(separator: ";").reduce(0) { count, part in
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            return trimmed.contains("=") ? count + 1 : count
        }
    }

    /// Reconstructs `HTTPCookie` instances for injecting into a private `WKWebView` session.
    public func makeWebViewCookies(host: String = "m.youtube.com") -> [HTTPCookie] {
        var result: [HTTPCookie] = []
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { continue }

            // `__Host-` cookies require an exact host match (no leading dot).
            let domain = name.hasPrefix("__Host-") ? host : ".youtube.com"
            let properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: "/",
                .secure: "TRUE",
            ]
            if let cookie = HTTPCookie(properties: properties) {
                result.append(cookie)
            }
        }
        return result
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
        let data = Data(value.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            if addStatus != errSecSuccess {
                AppLog.log("YT-Auth", "Keychain add failed (status=\(addStatus))", level: .error)
            }
        } else if status != errSecSuccess {
            AppLog.log("YT-Auth", "Keychain update failed (status=\(status))", level: .error)
        }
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
    private nonisolated(unsafe) static var cachedCreds: YouTubeAuthCredentials? = YouTubeAuthStore.loadValidatedCredentials()

    public private(set) var isSignedIn: Bool

    private nonisolated static func loadValidatedCredentials() -> YouTubeAuthCredentials? {
        guard let stored = YouTubeCookieKeychain.read() else { return nil }
        // Earlier builds captured `.google.com` cookies at `accounts.youtube.com` before `SetSID`
        // wrote YouTube's `LOGIN_INFO`. Clear incomplete sessions so the user is prompted cleanly.
        guard stored.hasLoginInfo else {
            YouTubeCookieKeychain.clear()
            AppLog.log("YT-Auth", "Cleared incomplete YouTube session (missing LOGIN_INFO); sign in again")
            return nil
        }
        return stored
    }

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
        guard let creds = YouTubeAuthSupport.buildCredentials(from: cookies) else { return false }
        YouTubeCookieKeychain.save(creds)
        Self.credLock.lock()
        Self.cachedCreds = creds
        Self.credLock.unlock()
        isSignedIn = true
        AppLog.log("YT-Auth", "Saved YouTube session (\(creds.cookieCount) youtube.com cookies, loginInfo=\(creds.hasLoginInfo), schemes=\(creds.authSchemeSummary))")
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

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidate()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: YouTubeWebLoginView
        private var finished = false
        private static let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

        init(_ parent: YouTubeWebLoginView) {
            self.parent = parent
        }

        func invalidate() {
            finished = true
        }

        private func checkCookies(in webView: WKWebView) {
            guard !finished else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.finished else { return }
                guard YouTubeAuthSupport.hasRequiredSessionCookies(cookies) else { return }
                self.finished = true
                let onConnected = self.parent.onConnected
                DispatchQueue.main.async {
                    onConnected(cookies)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url,
                  YouTubeAuthSupport.isAllowedLoginURL(url)
            else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(Self.allowWithoutAppLink)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
                self.parent.isLoading = true
                self.parent.errorMessage = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
                self.parent.isLoading = false
            }
            guard YouTubeAuthSupport.isYouTubeAppHost(webView.url?.host) else { return }
            checkCookies(in: webView)
            // Retry once shortly after load in case WKHTTPCookieStore flushes `SetSID` cookies asynchronously.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak webView] in
                guard let self, let webView, !self.finished else { return }
                self.checkCookies(in: webView)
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
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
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
