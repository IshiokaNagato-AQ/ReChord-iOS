// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Monochrome & Relay lossless provider adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeSource.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeServers.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeSession.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeSessionParser.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/streaming/MonochromeStreamResolver.kt
//   - app/src/main/kotlin/re/muwmix/yuma/ui/screens/audiolab/quality/MonochromeServerProbe.kt

import Foundation
import Observation
import Security
import UIKit

public enum MonochromeServerKind: String, Codable, CaseIterable, Sendable {
    case streamer = "Streamer"
    case relay = "Relay"
}

public struct MonochromeServer: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { url }
    public let url: String
    public let kind: MonochromeServerKind
    public let name: String

    public init(url: String, kind: MonochromeServerKind, name: String) {
        self.url = url
        self.kind = kind
        self.name = name
    }

    public static let defaultServer = MonochromeServer(
        url: "https://tracks.monochrome.st",
        kind: .streamer,
        name: "tracks.monochrome.st"
    )
}

public enum MonochromeServerProbeResult: Equatable, Sendable {
    case checking
    case reachable(latencyMs: Int)
    case unreachable(String)
}

public struct MonochromeSessionToken: Equatable, Sendable {
    public let token: String
    public let expiresSec: Int64

    public init(token: String, expiresSec: Int64) {
        self.token = token
        self.expiresSec = expiresSec
    }
}

public struct MonochromeVerificationRequest: Identifiable, Equatable, Sendable {
    public let id: UUID

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

/// Validates and normalizes Monochrome session tokens & expiry timestamps.
public enum MonochromeSessionParser {
    public static let millisThreshold: Int64 = 10_000_000_000
    public static let defaultMinValidMarginSec: Int64 = 30
    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"^[0-9]{10}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}$"#,
        options: []
    )

    public static func parseAndValidate(
        rawToken: String,
        rawExpires: String,
        nowSec: Int64 = Int64(Date().timeIntervalSince1970),
        minMarginSec: Int64 = defaultMinValidMarginSec
    ) -> MonochromeSessionToken? {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(token.startIndex..., in: token)
        guard tokenRegex.firstMatch(in: token, range: range) != nil else { return nil }
        let expiresSec = normalizeExpirySec(token: token, rawExpires: rawExpires)
        guard expiresSec > nowSec + minMarginSec else { return nil }
        return MonochromeSessionToken(token: token, expiresSec: expiresSec)
    }

    public static func normalizeExpirySec(token: String, rawExpires: String) -> Int64 {
        let trimmed = rawExpires.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int64(trimmed) {
            if parsed > millisThreshold { return parsed / 1000 }
            if parsed > 0 { return parsed }
        }
        if let dot = token.firstIndex(of: "."),
           let prefix = Int64(token[..<dot]) {
            return prefix
        }
        return 0
    }
}

/// Keychain-backed store for user-verified Monochrome sessions (`ThisDeviceOnly`) and
/// foreground interactive verification coordination (with backoff, deduplication, and safe cancellation).
@Observable
public final class MonochromeSessionStore: @unchecked Sendable {
    public static let shared = MonochromeSessionStore(allowInteractivePrompt: true)

    public static let checkURL = URL(string: "https://monochrome.st/challenge")!
    public static let turnstileField = "cf-turnstile-response"
    public static let sessionExchangeURL = URL(string: "https://apiv2.monochrome.st/session")!
    public static let noSessionDurationSec: Int64 = 2400
    /// Cooldown durations (in seconds) after cancelled/failed verification attempts (matches YumaPlayer `CheckRestMs`).
    public static let checkBackoffSeconds: [Int64] = [0, 60, 300, 900]

    public static let sessionHosts: Set<String> = [
        "apiv2.monochrome.st",
        "apiv2n2.monochrome.st",
        "search-api.monochrome.st",
        "tracks.monochrome.st",
        "senl.monochrome.st",
    ]

    private static let keychainService = "com.rechord.ios.monochrome"
    private static let keychainAccount = "session"

    private struct StoredSession: Codable {
        let value: String
        let expiresAtSec: Int64
    }

    private let lock = NSLock()
    private let useKeychain: Bool
    private let allowInteractivePrompt: Bool
    private let session: URLSession
    private let ownsSession: Bool
    private let nowSecProvider: @Sendable () -> Int64
    private let isAppActiveProvider: (@MainActor @Sendable () -> Bool)?
    @ObservationIgnored private var cachedSession: StoredSession?
    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    @ObservationIgnored private var activeRequestID: UUID?
    @ObservationIgnored private var completedOutcomes: [UUID: Bool] = [:]
    @ObservationIgnored private var failedCheckCount: Int = 0
    @ObservationIgnored private var lastFailedCheckSec: Int64 = 0

    public private(set) var sessionRequiredNotice: Bool = false
    public private(set) var pendingVerificationRequest: MonochromeVerificationRequest?
    /// Incremented on `@MainActor` whenever session state changes so SwiftUI rows live-refresh.
    public private(set) var sessionRevision: Int = 0

    public init(
        useKeychain: Bool = true,
        allowInteractivePrompt: Bool = false,
        urlSession: URLSession? = nil,
        nowSec: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        isAppActive: (@MainActor @Sendable () -> Bool)? = nil
    ) {
        self.useKeychain = useKeychain
        self.allowInteractivePrompt = allowInteractivePrompt
        self.nowSecProvider = nowSec
        self.isAppActiveProvider = isAppActive
        if let urlSession {
            self.session = urlSession
            self.ownsSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: cfg)
            self.ownsSession = true
        }
        if useKeychain {
            self.cachedSession = Self.readFromKeychain()
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    public var hasActiveSession: Bool {
        _ = sessionRevision
        return currentValidToken() != nil
    }

    public var hasVerifiedSession: Bool {
        activeSessionExpiryDate != nil
    }

    /// True while an interactive verification sheet is currently active and awaiting the user.
    public var isAwaitingInteractiveVerification: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeRequestID != nil
    }

    public var activeSessionExpiryDate: Date? {
        _ = sessionRevision
        lock.lock()
        defer { lock.unlock() }
        guard let stored = cachedSession, stored.expiresAtSec > nowSecProvider() else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(stored.expiresAtSec))
    }

    public func needsSession(for serverURL: String) -> Bool {
        guard let host = URL(string: serverURL)?.host?.lowercased() else { return false }
        return Self.sessionHosts.contains(host)
    }

    public func currentValidToken() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = cachedSession, stored.expiresAtSec > nowSecProvider(), !stored.value.isEmpty else {
            return nil
        }
        return stored.value
    }

    public func withSession(urlString: String, token: String?) -> String {
        guard let token, !token.isEmpty else { return urlString }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        let sep = urlString.contains("?") ? "&" : "?"
        return "\(urlString)\(sep)s=\(encoded)"
    }

    public func saveSession(value: String, expiresAtSec: Int64) {
        let stored = StoredSession(value: value, expiresAtSec: expiresAtSec)
        lock.lock()
        cachedSession = stored
        failedCheckCount = 0
        lastFailedCheckSec = 0
        lock.unlock()
        if useKeychain {
            Self.writeToKeychain(stored)
        }
        bumpSessionRevision(clearRequiredNotice: true)
    }

    public func markSessionRequired() {
        Task { @MainActor in
            self.sessionRequiredNotice = true
        }
    }

    public func resetVerificationBackoff() {
        lock.lock()
        failedCheckCount = 0
        lastFailedCheckSec = 0
        lock.unlock()
    }

    public func clearSession() {
        lock.lock()
        cachedSession = nil
        lock.unlock()
        if useKeychain {
            Self.clearKeychain()
        }
        bumpSessionRevision(clearRequiredNotice: false)
        AppLog.log("Lossless", "Monochrome session cleared")
    }

    private func bumpSessionRevision(clearRequiredNotice: Bool) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if clearRequiredNotice {
                    self.sessionRequiredNotice = false
                }
                self.sessionRevision &+= 1
            }
        } else {
            Task { @MainActor in
                if clearRequiredNotice {
                    self.sessionRequiredNotice = false
                }
                self.sessionRevision &+= 1
            }
        }
    }

    /// Requests an interactive user verification sheet when the app is active in the foreground
    /// and outside failure/cancel cooldown. Safe under task cancellation: if the caller's timeout
    /// cancels, only that caller wakes up (`false`) while keeping any visible sheet open for the user.
    public func requestInteractiveVerificationIfEligible() async -> Bool {
        guard allowInteractivePrompt else { return false }
        let isForeground = await MainActor.run {
            if let custom = self.isAppActiveProvider {
                return custom()
            }
            return UIApplication.shared.applicationState == .active
        }
        guard isForeground else { return false }

        let now = nowSecProvider()
        lock.lock()
        let backoffIndex = min(failedCheckCount, Self.checkBackoffSeconds.count - 1)
        let cooldown = Self.checkBackoffSeconds[backoffIndex]
        if activeRequestID == nil, failedCheckCount > 0, (now - lastFailedCheckSec) < cooldown {
            lock.unlock()
            return false
        }
        let shouldPresent: Bool
        let requestID: UUID
        if let existing = activeRequestID {
            requestID = existing
            shouldPresent = false
        } else {
            requestID = UUID()
            activeRequestID = requestID
            shouldPresent = true
        }
        lock.unlock()

        if shouldPresent {
            let req = MonochromeVerificationRequest(id: requestID)
            await MainActor.run {
                self.pendingVerificationRequest = req
            }
            AppLog.log("Lossless", "Presenting interactive Monochrome verification sheet")
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if activeRequestID != requestID {
                    let outcome = completedOutcomes[requestID] ?? false
                    lock.unlock()
                    continuation.resume(returning: outcome)
                    return
                }
                waiters[waiterID] = continuation
                lock.unlock()
            }
        } onCancel: {
            self.cancelWaiter(id: waiterID)
        }
    }

    /// Resolves any active interactive verification request when the user completes or dismisses the sheet.
    public func completeInteractiveVerification(succeeded: Bool) {
        lock.lock()
        let completedID = activeRequestID
        activeRequestID = nil
        if let completedID {
            completedOutcomes[completedID] = succeeded
            if completedOutcomes.count > 16 {
                completedOutcomes.removeAll()
                completedOutcomes[completedID] = succeeded
            }
        }
        if succeeded {
            failedCheckCount = 0
            lastFailedCheckSec = 0
        } else if completedID != nil {
            failedCheckCount = min(failedCheckCount + 1, Self.checkBackoffSeconds.count - 1)
            lastFailedCheckSec = nowSecProvider()
        }
        let pending = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()

        Task { @MainActor in
            self.pendingVerificationRequest = nil
            if succeeded {
                self.sessionRequiredNotice = false
            }
        }

        for continuation in pending {
            continuation.resume(returning: succeeded)
        }
    }

    /// Dismisses an active request that could not be presented because another modal was already open,
    /// waking waiting callers immediately without penalizing backoff.
    public func cancelUnpresentedVerificationRequest(id: UUID) {
        lock.lock()
        guard activeRequestID == id else {
            lock.unlock()
            return
        }
        activeRequestID = nil
        completedOutcomes[id] = false
        let pending = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()

        Task { @MainActor in
            if self.pendingVerificationRequest?.id == id {
                self.pendingVerificationRequest = nil
            }
        }

        for continuation in pending {
            continuation.resume(returning: false)
        }
    }

    private func cancelWaiter(id: UUID) {
        lock.lock()
        let continuation = waiters.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(returning: false)
    }

    /// Exchanges a user-completed verification token for a Monochrome streaming session.
    @discardableResult
    public func exchangeVerificationToken(_ turnstileToken: String, exchangeURL: URL? = nil) async -> Bool {
        let trimmed = turnstileToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var request = URLRequest(url: exchangeURL ?? Self.sessionExchangeURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(MonochromeProvider.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": trimmed])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                AppLog.log("Lossless", "Monochrome session exchange rejected", level: .error)
                return false
            }
            let value = (root["session"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let now = nowSecProvider()
            let rawExpires: String = {
                if let num = root["expires"] as? Int64 { return String(num) }
                if let num = root["expires"] as? Int { return String(num) }
                if let str = root["expires"] as? String { return str }
                return ""
            }()

            let expiresAtSec: Int64
            if value.isEmpty {
                expiresAtSec = now + Self.noSessionDurationSec
            } else {
                let normalized = MonochromeSessionParser.normalizeExpirySec(token: value, rawExpires: rawExpires)
                expiresAtSec = normalized > now ? normalized : (now + Self.noSessionDurationSec)
            }
            saveSession(value: value, expiresAtSec: expiresAtSec)
            AppLog.log("Lossless", "Monochrome session active (expiresIn=\(max(0, expiresAtSec - now))s)")
            return true
        } catch {
            AppLog.log("Lossless", "Monochrome session exchange error: \(error.localizedDescription)", level: .error)
            return false
        }
    }

    private static var baseKeychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
    }

    private static func writeToKeychain(_ session: StoredSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseKeychainQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseKeychainQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(item as CFDictionary, nil)
        }
    }

    private static func readFromKeychain() -> StoredSession? {
        var query = baseKeychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else {
            return nil
        }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    private static func clearKeychain() {
        SecItemDelete(baseKeychainQuery as CFDictionary)
    }
}

/// Manages custom Monochrome Relay/Streamer servers, health probes, and a 10-minute down-server circuit breaker.
@Observable
public final class MonochromeServerStore: @unchecked Sendable {
    public static let shared = MonochromeServerStore()
    public static let serversKey = "rechord.lossless.monochrome.servers"
    public static let unreachableRetryInterval: TimeInterval = 10 * 60

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private var downEntries: [String: (reason: String, markedAt: Date)] = [:]

    public private(set) var customServers: [MonochromeServer] = []
    /// Incremented on `@MainActor` when down-state changes so SwiftUI server rows live-refresh.
    public private(set) var statusRevision: Int = 0

    public init(
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.nowProvider = now
        if let data = defaults.data(forKey: Self.serversKey),
           let decoded = try? JSONDecoder().decode([MonochromeServer].self, from: data) {
            self.customServers = decoded
        }
    }

    public var allServers: [MonochromeServer] {
        lock.lock()
        let added = customServers
        lock.unlock()
        return added + [MonochromeServer.defaultServer]
    }

    public func usableServers() -> [MonochromeServer] {
        let all = allServers
        let healthy = all.filter { downReason(for: $0.url) == nil }
        return healthy.isEmpty ? all : healthy
    }

    @discardableResult
    public func addServer(url rawURL: String, kind: MonochromeServerKind = .relay, name: String? = nil) -> Bool {
        guard let normalized = Self.normalizeServerURL(rawURL) else { return false }
        let serverName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (URL(string: normalized)?.host ?? normalized)

        lock.lock()
        let exists = (customServers + [MonochromeServer.defaultServer]).contains { $0.url == normalized }
        guard !exists else {
            lock.unlock()
            return false
        }
        let next = customServers + [MonochromeServer(url: normalized, kind: kind, name: serverName)]
        customServers = next
        downEntries.removeValue(forKey: normalized)
        lock.unlock()
        persist(next)
        bumpStatusRevision()
        return true
    }

    public func removeServer(url: String) {
        lock.lock()
        let next = customServers.filter { $0.url != url }
        customServers = next
        downEntries.removeValue(forKey: url)
        lock.unlock()
        persist(next)
        bumpStatusRevision()
    }

    public func markDown(url: String, reason: String) {
        lock.lock()
        downEntries[url] = (reason, nowProvider())
        lock.unlock()
        bumpStatusRevision()
    }

    public func clearDown(url: String) {
        lock.lock()
        let removed = downEntries.removeValue(forKey: url) != nil
        lock.unlock()
        if removed {
            bumpStatusRevision()
        }
    }

    public func downReason(for url: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = downEntries[url] else { return nil }
        if nowProvider().timeIntervalSince(entry.markedAt) < Self.unreachableRetryInterval {
            return entry.reason
        }
        return nil
    }

    /// Probes a Monochrome Streamer or Relay server's search endpoint and reports reachability + latency.
    public static func probeServer(
        _ server: MonochromeServer,
        urlSession: URLSession? = nil
    ) async -> MonochromeServerProbeResult {
        guard var comps = URLComponents(string: server.url) else {
            return .unreachable("Invalid URL")
        }
        let cleanPath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = cleanPath.isEmpty ? "" : "/\(cleanPath)"
        switch server.kind {
        case .streamer:
            comps.path = "\(prefix)/search/tracks"
            comps.queryItems = [
                URLQueryItem(name: "q", value: "music"),
                URLQueryItem(name: "limit", value: "1"),
            ]
        case .relay:
            comps.path = "\(prefix)/search"
            comps.queryItems = [
                URLQueryItem(name: "q", value: "music"),
                URLQueryItem(name: "n", value: "1"),
            ]
        }
        guard let url = comps.url else { return .unreachable("Invalid URL") }

        let session: URLSession
        let ownsSession: Bool
        if let urlSession {
            session = urlSession
            ownsSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 8
            session = URLSession(configuration: cfg)
            ownsSession = true
        }
        defer {
            if ownsSession {
                session.finishTasksAndInvalidate()
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(MonochromeProvider.userAgent, forHTTPHeaderField: "User-Agent")
        if server.kind == .relay {
            req.setValue("relay/2", forHTTPHeaderField: "X-Relay-Client")
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let (data, response) = try await session.data(for: req)
            let latencyMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
            guard let http = response as? HTTPURLResponse else {
                return .unreachable("Unreadable response")
            }
            guard (200..<300).contains(http.statusCode) else {
                return .unreachable("HTTP \(http.statusCode)")
            }
            guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
                return .unreachable("Invalid JSON")
            }
            return .reachable(latencyMs: max(1, latencyMs))
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    private func bumpStatusRevision() {
        Task { @MainActor in
            self.statusRevision &+= 1
        }
    }

    private func persist(_ list: [MonochromeServer]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: Self.serversKey)
        }
    }

    public static func normalizeServerURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "%20")
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let comps = URLComponents(string: withScheme),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = comps.host, !host.isEmpty
        else {
            return nil
        }
        var clean = "\(scheme)://\(host)"
        if let port = comps.port {
            clean += ":\(port)"
        }
        let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !path.isEmpty {
            clean += "/\(path)"
        }
        return clean
    }
}

public enum MonochromeResolveResult: Equatable, Sendable {
    case found(url: URL, headers: [String: String], flacInfo: FlacInfo, matched: CatalogTrack, serverName: String)
    case notFound(String)
    case unavailable(String)
}

/// Lossless FLAC provider backed by Monochrome Streamer and custom Relay servers.
public final class MonochromeProvider: @unchecked Sendable {
    public static let shared = MonochromeProvider(rateLimiter: .shared)
    public static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
    public static let defaultTTLMs: Int64 = 30 * 60 * 1000
    public static let missMemoryInterval: TimeInterval = 30 * 60

    private static let searchLimit = 8
    private static let maxCacheEntries = 500
    private static let maxProbeBytes = 42
    private static let maxCandidatesToProbe = 2
    private static let relayArtistSplitRegex = try! NSRegularExpression(pattern: #"(?<! )&(?! )"#, options: [])
    private static let strictPathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/\\;")
        return set
    }()

    private let serverStore: MonochromeServerStore
    private let sessionStore: MonochromeSessionStore
    private let urlSession: URLSession
    private let ownsSession: Bool
    private let nowProvider: @Sendable () -> Date
    private let rateLimitDelayOverrideNs: UInt64?
    private let rateLimiter: AggregatorRateLimiter?
    private let cacheLock = NSLock()
    private var matchCache: [String: CatalogTrack] = [:]
    private var missCache: [String: Date] = [:]

    public init(
        serverStore: MonochromeServerStore = .shared,
        sessionStore: MonochromeSessionStore = .shared,
        urlSession: URLSession? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        rateLimitDelayOverrideNs: UInt64? = nil,
        rateLimiter: AggregatorRateLimiter? = nil
    ) {
        self.serverStore = serverStore
        self.sessionStore = sessionStore
        self.nowProvider = now
        self.rateLimitDelayOverrideNs = rateLimitDelayOverrideNs
        self.rateLimiter = rateLimiter
        if let urlSession {
            self.urlSession = urlSession
            self.ownsSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 12
            self.urlSession = URLSession(configuration: cfg)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            urlSession.finishTasksAndInvalidate()
        }
    }

    /// Strictly encodes a single URL path segment (excluding `/`, `\`, `;`, and control chars; rejecting `.` and `..`).
    public static func encodePathSegment(_ raw: String) -> String? {
        guard !raw.isEmpty, raw != ".", raw != ".." else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            return nil
        }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }
        return raw.addingPercentEncoding(withAllowedCharacters: strictPathSegmentAllowed)
    }

    public func resolveStream(
        query: TrackQuery,
        requestedQuality: FlacQuality,
        allowInteractiveVerification: Bool = true
    ) async -> FlacStreamUrl? {
        let result = await resolve(query: query, allowInteractiveVerification: allowInteractiveVerification)
        switch result {
        case let .found(url, headers, flacInfo, _, serverName):
            let expiresAtMs = Int64(nowProvider().timeIntervalSince1970 * 1000) + Self.defaultTTLMs
            let origin = serverName == MonochromeServer.defaultServer.name ? "Monochrome" : "Relay (\(serverName))"
            return FlacStreamUrl(
                url: url,
                headers: headers,
                expiresAtMs: expiresAtMs,
                codec: "flac",
                bitsPerSample: flacInfo.bitsPerSample,
                sampleRateHz: flacInfo.sampleRateHz,
                bitrateKbps: nil,
                coverArtUrl: nil,
                origin: origin,
                formatId: requestedQuality.rawValue
            )
        case .notFound, .unavailable:
            return nil
        }
    }

    public func resolve(
        query: TrackQuery,
        allowInteractiveVerification: Bool = true
    ) async -> MonochromeResolveResult {
        let servers = serverStore.usableServers()
        var lastResult: MonochromeResolveResult = .notFound("Not on Monochrome")
        for server in servers {
            if Task.isCancelled { return .unavailable("Cancelled") }
            let result = await resolve(
                on: server,
                query: query,
                allowInteractiveVerification: allowInteractiveVerification
            )
            if case .found = result {
                return result
            }
            lastResult = result
        }
        return lastResult
    }

    private func resolve(
        on server: MonochromeServer,
        query: TrackQuery,
        allowInteractiveVerification: Bool
    ) async -> MonochromeResolveResult {
        let cacheKey = "\(server.url)|\(query.title)|\(query.artist)"
        cacheLock.lock()
        let cachedMiss = missCache[cacheKey]
        let cachedMatch = matchCache[cacheKey]
        cacheLock.unlock()

        if let cachedMiss, nowProvider().timeIntervalSince(cachedMiss) < Self.missMemoryInterval {
            return .notFound("Not on \(server.name)")
        }

        if let cachedMatch {
            switch await openAndProbe(
                server: server,
                trackId: cachedMatch.id,
                allowInteractiveVerification: allowInteractiveVerification
            ) {
            case .opened(let opened):
                if let flacInfo = FlacStreamInfo.parse(opened.head) {
                    return .found(
                        url: opened.url,
                        headers: opened.headers,
                        flacInfo: flacInfo,
                        matched: cachedMatch,
                        serverName: server.name
                    )
                }
                evictMatchCache(key: cacheKey)
            case .abortServer(let reason):
                return .unavailable(reason)
            case .unavailable:
                evictMatchCache(key: cacheKey)
            }
        }

        let primaryArtist = query.artist.split(separator: ",", maxSplits: 1).first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? query.artist
        let searchQuery = "\(primaryArtist) \(FlacTrackMatcher.core(query.title))"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let searchRequest = buildSearchRequest(server: server, query: searchQuery) else {
            return .unavailable("Invalid search URL")
        }

        if let rateLimiter {
            let acquired = await rateLimiter.acquire(sourceId: AggregatorRateLimiter.monochromeSourceId)
            if !acquired {
                return .unavailable("\(server.name) rate-limit cooldown active")
            }
        }

        let data: Data
        let http: HTTPURLResponse
        do {
            let (d, resp) = try await urlSession.data(for: searchRequest)
            guard let h = resp as? HTTPURLResponse else {
                await rateLimiter?.reportFailure(sourceId: AggregatorRateLimiter.monochromeSourceId)
                serverStore.markDown(url: server.url, reason: "Unreadable response")
                return .unavailable("\(server.name) returned an unreadable response")
            }
            data = d
            http = h
        } catch {
            if Self.isCancellationError(error) {
                return .unavailable("Cancelled")
            }
            await rateLimiter?.reportFailure(sourceId: AggregatorRateLimiter.monochromeSourceId)
            serverStore.markDown(url: server.url, reason: error.localizedDescription)
            return .unavailable("\(server.name) unreachable")
        }

        if http.statusCode == 429 {
            let delayNs = retryAfterDelayNs(from: http, defaultSeconds: 2, maxSeconds: 10)
            await rateLimiter?.reportRateLimited(
                sourceId: AggregatorRateLimiter.monochromeSourceId,
                retryAfterMs: Int64(delayNs / 1_000_000)
            )
            try? await Task.sleep(nanoseconds: delayNs)
            return .unavailable("\(server.name) rate limited (429)")
        }
        guard (200..<300).contains(http.statusCode) else {
            await rateLimiter?.reportFailure(sourceId: AggregatorRateLimiter.monochromeSourceId)
            serverStore.markDown(url: server.url, reason: "HTTP \(http.statusCode)")
            return .unavailable("\(server.name) answered HTTP \(http.statusCode)")
        }
        await rateLimiter?.reportSuccess(sourceId: AggregatorRateLimiter.monochromeSourceId)
        serverStore.clearDown(url: server.url)

        let candidates = parseSearchTracks(kind: server.kind, data: data)
        let ranked = FlacTrackMatcher.ranked(query: query, candidates: candidates)
        guard !ranked.isEmpty else {
            storeMissCache(key: cacheKey, date: nowProvider())
            return .notFound("No matching recording on \(server.name)")
        }

        for candidate in ranked.prefix(Self.maxCandidatesToProbe) {
            if Task.isCancelled { return .unavailable("Cancelled") }
            switch await openAndProbe(
                server: server,
                trackId: candidate.track.id,
                allowInteractiveVerification: allowInteractiveVerification
            ) {
            case .opened(let opened):
                guard let flacInfo = FlacStreamInfo.parse(opened.head) else {
                    continue
                }
                storeMatchCache(key: cacheKey, track: candidate.track)
                return .found(
                    url: opened.url,
                    headers: opened.headers,
                    flacInfo: flacInfo,
                    matched: candidate.track,
                    serverName: server.name
                )
            case .abortServer(let reason):
                return .unavailable(reason)
            case .unavailable:
                continue
            }
        }

        return .unavailable("\(server.name) gave no playable FLAC stream")
    }

    private func storeMatchCache(key: String, track: CatalogTrack) {
        cacheLock.lock()
        if matchCache.count >= Self.maxCacheEntries {
            matchCache.removeAll(keepingCapacity: true)
        }
        matchCache[key] = track
        cacheLock.unlock()
    }

    private func evictMatchCache(key: String) {
        cacheLock.lock()
        matchCache.removeValue(forKey: key)
        cacheLock.unlock()
    }

    private func storeMissCache(key: String, date: Date) {
        cacheLock.lock()
        if missCache.count >= Self.maxCacheEntries {
            missCache.removeAll(keepingCapacity: true)
        }
        missCache[key] = date
        cacheLock.unlock()
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private struct OpenedStream {
        let url: URL
        let headers: [String: String]
        let head: Data
    }

    private enum ProbeOutcome {
        case opened(OpenedStream)
        case unavailable
        case abortServer(String)
    }

    private func readHeadBytes(for request: URLRequest, maxBytes: Int = maxProbeBytes) async throws -> (Data, HTTPURLResponse, URL?) {
        let (asyncBytes, resp) = try await urlSession.bytes(for: request)
        guard let http = resp as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode), http.statusCode != 416 else {
            return (Data(), http, resp.url)
        }
        var head = Data()
        head.reserveCapacity(maxBytes)
        for try await byte in asyncBytes {
            head.append(byte)
            if head.count >= maxBytes {
                break
            }
        }
        return (head, http, resp.url)
    }

    private func openAndProbe(
        server: MonochromeServer,
        trackId: String,
        allowInteractiveVerification: Bool
    ) async -> ProbeOutcome {
        switch server.kind {
        case .streamer:
            return await openStreamer(
                server: server,
                trackId: trackId,
                allowInteractiveVerification: allowInteractiveVerification
            )
        case .relay:
            guard let encodedId = Self.encodePathSegment(trackId),
                  let probeURL = URL(string: "\(server.url)/s/\(encodedId)?q=flac")
            else {
                return .unavailable
            }
            var req = URLRequest(url: probeURL)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("relay/2", forHTTPHeaderField: "X-Relay-Client")
            req.setValue("bytes=0-\(Self.maxProbeBytes - 1)", forHTTPHeaderField: "Range")
            do {
                let (data, http, _) = try await readHeadBytes(for: req)
                if http.statusCode == 429 {
                    let delayNs = retryAfterDelayNs(from: http, defaultSeconds: 3, maxSeconds: 12)
                    try? await Task.sleep(nanoseconds: delayNs)
                    return .abortServer("\(server.name) rate limited (429)")
                }
                guard (200..<300).contains(http.statusCode),
                      http.statusCode != 416,
                      let rawRelayLink = http.value(forHTTPHeaderField: "X-Relay-Stream")
                else {
                    return .unavailable
                }
                let relayLink = rawRelayLink.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isSameRelayOrigin(streamURLString: relayLink, serverURLString: server.url),
                      let streamURL = URL(string: relayLink)
                else {
                    return .unavailable
                }
                return .opened(OpenedStream(
                    url: streamURL,
                    headers: [
                        "User-Agent": Self.userAgent,
                        "X-Relay-Client": "relay/2",
                    ],
                    head: data
                ))
            } catch {
                if Self.isCancellationError(error) {
                    return .abortServer("Cancelled")
                }
                return .unavailable
            }
        }
    }

    private func openStreamer(
        server: MonochromeServer,
        trackId: String,
        allowInteractiveVerification: Bool
    ) async -> ProbeOutcome {
        guard let encodedId = Self.encodePathSegment(trackId) else {
            return .unavailable
        }
        let baseString = "\(server.url)/track/\(encodedId)"
        let needsSession = sessionStore.needsSession(for: server.url)

        for attempt in 0..<2 {
            if Task.isCancelled { return .abortServer("Cancelled") }
            let activeToken = needsSession ? sessionStore.currentValidToken() : nil
            let targetString = sessionStore.withSession(urlString: baseString, token: activeToken)
            guard let targetURL = URL(string: targetString) else { return .unavailable }

            var req = URLRequest(url: targetURL)
            req.httpMethod = "GET"
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("bytes=0-\(Self.maxProbeBytes - 1)", forHTTPHeaderField: "Range")

            do {
                let (data, http, finalURL) = try await readHeadBytes(for: req)
                if http.statusCode == 429 {
                    let delayNs = retryAfterDelayNs(from: http, defaultSeconds: 3, maxSeconds: 12)
                    try? await Task.sleep(nanoseconds: delayNs)
                    return .abortServer("\(server.name) rate limited (429)")
                }
                if http.statusCode == 401 && needsSession {
                    sessionStore.clearSession()
                    sessionStore.markSessionRequired()
                    if attempt == 0 && allowInteractiveVerification {
                        AppLog.log("Lossless", "Monochrome requires session verification (HTTP 401); requesting interactive check")
                        let verified = await sessionStore.requestInteractiveVerificationIfEligible()
                        if verified {
                            continue
                        }
                    } else if attempt == 0 {
                        AppLog.log("Lossless", "Monochrome requires session verification (HTTP 401); skipping prompt during background prefetch")
                    } else {
                        AppLog.log("Lossless", "Monochrome session verification rejected after retry (HTTP 401)")
                    }
                    return .abortServer("\(server.name) requires session verification (401)")
                }
                guard (200..<300).contains(http.statusCode), http.statusCode != 416 else {
                    return .unavailable
                }
                // Prefer a valid HTTPS redirected CDN URL so chunked streaming does not re-trigger
                // streamer redirects and rate limits on every 1 MB range request.
                let resolvedURL: URL = {
                    if let finalURL,
                       finalURL.scheme?.lowercased() == "https",
                       let host = finalURL.host, !host.isEmpty {
                        return finalURL
                    }
                    return targetURL
                }()
                return .opened(OpenedStream(
                    url: resolvedURL,
                    headers: ["User-Agent": Self.userAgent],
                    head: data
                ))
            } catch {
                if Self.isCancellationError(error) {
                    return .abortServer("Cancelled")
                }
                return .unavailable
            }
        }
        return .unavailable
    }

    private func retryAfterDelayNs(
        from response: HTTPURLResponse,
        defaultSeconds: Int,
        maxSeconds: Int
    ) -> UInt64 {
        if let override = rateLimitDelayOverrideNs {
            return override
        }
        let headerVal = response.value(forHTTPHeaderField: "Retry-After")
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let clamped = min(maxSeconds, max(1, headerVal ?? defaultSeconds))
        return UInt64(clamped) * 1_000_000_000
    }

    private func buildSearchRequest(server: MonochromeServer, query: String) -> URLRequest? {
        guard var comps = URLComponents(string: server.url) else { return nil }
        switch server.kind {
        case .streamer:
            comps.path = (comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "" : comps.path) + "/search/tracks"
            comps.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: String(Self.searchLimit)),
            ]
        case .relay:
            comps.path = (comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "" : comps.path) + "/search"
            comps.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "n", value: String(Self.searchLimit)),
            ]
        }
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if server.kind == .relay {
            req.setValue("relay/2", forHTTPHeaderField: "X-Relay-Client")
        }
        return req
    }

    public func parseSearchTracks(kind: MonochromeServerKind, data: Data) -> [CatalogTrack] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        switch kind {
        case .streamer:
            guard let tracks = root["tracks"] as? [[String: Any]] else { return [] }
            return tracks.compactMap { item in
                if let playable = item["playable"] as? Bool, !playable { return nil }
                let id = Self.stringValue(item["trackId"]) ?? Self.stringValue(item["id"])
                guard let id, !id.isEmpty,
                      let title = item["title"] as? String, !title.isEmpty
                else {
                    return nil
                }
                let artists = (item["artistNames"] as? [String]) ?? []
                let durationMs: Int64? = Self.int64Value(item["duration"]).map { $0 > 10_000 ? $0 : $0 * 1000 }
                return CatalogTrack(
                    id: id,
                    title: title,
                    artist: artists.joined(separator: ", "),
                    album: (item["albumTitle"] as? String) ?? (item["releaseTitle"] as? String),
                    durationMs: durationMs,
                    isrc: item["isrc"] as? String
                )
            }
        case .relay:
            guard let rows = root["data"] as? [[String: Any]] else { return [] }
            return rows.compactMap { item in
                guard let id = Self.stringValue(item["id"]), !id.isEmpty,
                      let title = item["title"] as? String, !title.isEmpty
                else {
                    return nil
                }
                let rawArtist = (item["artist"] as? String) ?? ""
                let artist = Self.splitRelayArtists(rawArtist)
                let album = (item["album"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                let durationMs: Int64? = Self.int64Value(item["duration"]).map { $0 > 10_000 ? $0 : $0 * 1000 }
                return CatalogTrack(
                    id: id,
                    title: title,
                    artist: artist,
                    album: album,
                    durationMs: durationMs,
                    isrc: item["isrc"] as? String
                )
            }
        }
    }

    private static func splitRelayArtists(_ raw: String) -> String {
        let range = NSRange(raw.startIndex..., in: raw)
        let matches = relayArtistSplitRegex.matches(in: raw, range: range)
        if matches.isEmpty { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        var parts: [String] = []
        var cursor = raw.startIndex
        for m in matches {
            if let r = Range(m.range, in: raw) {
                parts.append(String(raw[cursor..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
                cursor = r.upperBound
            }
        }
        parts.append(String(raw[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines))
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func stringValue(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let i = any as? Int64 { return String(i) }
        if let i = any as? Int { return String(i) }
        return nil
    }

    private static func int64Value(_ any: Any?) -> Int64? {
        if let i = any as? Int64 { return i }
        if let i = any as? Int { return Int64(i) }
        if let d = any as? Double { return Int64(d) }
        if let s = any as? String { return Int64(s) }
        return nil
    }

    public static func origin(of urlString: String) -> String? {
        guard let comps = URLComponents(string: urlString),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = comps.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        if comps.user != nil || comps.password != nil {
            return nil
        }
        if let port = comps.port {
            let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            if !isDefaultPort {
                return "\(scheme)://\(host):\(port)"
            }
        }
        return "\(scheme)://\(host)"
    }

    public static func isSameRelayOrigin(streamURLString: String, serverURLString: String) -> Bool {
        guard let serverOrigin = origin(of: serverURLString),
              let streamOrigin = origin(of: streamURLString)
        else {
            return false
        }
        return streamOrigin.lowercased() == serverOrigin.lowercased()
    }
}
