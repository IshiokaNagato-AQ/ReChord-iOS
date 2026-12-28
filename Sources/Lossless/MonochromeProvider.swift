// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Monochrome & Relay lossless provider adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeSource.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeServers.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeSession.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/MonochromeSessionParser.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/streaming/MonochromeStreamResolver.kt

import Foundation
import Observation
import Security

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

public struct MonochromeSessionToken: Equatable, Sendable {
    public let token: String
    public let expiresSec: Int64

    public init(token: String, expiresSec: Int64) {
        self.token = token
        self.expiresSec = expiresSec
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

/// Keychain-backed store for user-verified Monochrome sessions (`ThisDeviceOnly`).
@Observable
public final class MonochromeSessionStore: @unchecked Sendable {
    public static let shared = MonochromeSessionStore()

    public static let checkURL = URL(string: "https://monochrome.st/challenge")!
    public static let turnstileField = "cf-turnstile-response"
    public static let sessionExchangeURL = URL(string: "https://apiv2.monochrome.st/session")!
    public static let noSessionDurationSec: Int64 = 2400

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
    private let session: URLSession
    private let nowSecProvider: @Sendable () -> Int64
    private var cachedSession: StoredSession?
    public private(set) var sessionRequiredNotice: Bool = false

    public init(
        useKeychain: Bool = true,
        urlSession: URLSession? = nil,
        nowSec: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }
    ) {
        self.useKeychain = useKeychain
        self.nowSecProvider = nowSec
        if let urlSession {
            self.session = urlSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: cfg)
        }
        if useKeychain {
            self.cachedSession = Self.readFromKeychain()
        }
    }

    public var hasActiveSession: Bool {
        currentValidToken() != nil
    }

    public var hasVerifiedSession: Bool {
        activeSessionExpiryDate != nil
    }

    public var activeSessionExpiryDate: Date? {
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
        lock.unlock()
        if useKeychain {
            Self.writeToKeychain(stored)
        }
        Task { @MainActor in
            self.sessionRequiredNotice = false
        }
    }

    public func markSessionRequired() {
        Task { @MainActor in
            self.sessionRequiredNotice = true
        }
    }

    public func clearSession() {
        lock.lock()
        cachedSession = nil
        lock.unlock()
        if useKeychain {
            Self.clearKeychain()
        }
        AppLog.log("Lossless", "Monochrome session cleared")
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

/// Manages custom Monochrome Relay/Streamer servers and a 10-minute down-server circuit breaker.
@Observable
public final class MonochromeServerStore: @unchecked Sendable {
    public static let shared = MonochromeServerStore()
    public static let serversKey = "rechord.lossless.monochrome.servers"
    public static let unreachableRetryInterval: TimeInterval = 10 * 60

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let nowProvider: @Sendable () -> Date
    private var downEntries: [String: (reason: String, markedAt: Date)] = [:]

    public private(set) var customServers: [MonochromeServer] = []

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
        return true
    }

    public func removeServer(url: String) {
        lock.lock()
        let next = customServers.filter { $0.url != url }
        customServers = next
        downEntries.removeValue(forKey: url)
        lock.unlock()
        persist(next)
    }

    public func markDown(url: String, reason: String) {
        lock.lock()
        downEntries[url] = (reason, nowProvider())
        lock.unlock()
    }

    public func clearDown(url: String) {
        lock.lock()
        downEntries.removeValue(forKey: url)
        lock.unlock()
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
    public static let shared = MonochromeProvider()
    public static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
    public static let defaultTTLMs: Int64 = 30 * 60 * 1000
    public static let missMemoryInterval: TimeInterval = 30 * 60

    private static let searchLimit = 8
    private static let relayArtistSplitRegex = try! NSRegularExpression(pattern: #"(?<! )&(?! )"#, options: [])

    private let serverStore: MonochromeServerStore
    private let sessionStore: MonochromeSessionStore
    private let urlSession: URLSession
    private let nowProvider: @Sendable () -> Date
    private let cacheLock = NSLock()
    private var matchCache: [String: CatalogTrack] = [:]
    private var missCache: [String: Date] = [:]

    public init(
        serverStore: MonochromeServerStore = .shared,
        sessionStore: MonochromeSessionStore = .shared,
        urlSession: URLSession? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.serverStore = serverStore
        self.sessionStore = sessionStore
        self.nowProvider = now
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 12
            self.urlSession = URLSession(configuration: cfg)
        }
    }

    public func resolveStream(query: TrackQuery, requestedQuality: FlacQuality) async -> FlacStreamUrl? {
        let result = await resolve(query: query)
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

    public func resolve(query: TrackQuery) async -> MonochromeResolveResult {
        let servers = serverStore.usableServers()
        var lastResult: MonochromeResolveResult = .notFound("Not on Monochrome")
        for server in servers {
            if Task.isCancelled { return .unavailable("Cancelled") }
            let result = await resolve(on: server, query: query)
            if case .found = result {
                return result
            }
            lastResult = result
        }
        return lastResult
    }

    private func resolve(on server: MonochromeServer, query: TrackQuery) async -> MonochromeResolveResult {
        let cacheKey = "\(server.url)|\(query.title)|\(query.artist)"
        cacheLock.lock()
        let cachedMiss = missCache[cacheKey]
        let cachedMatch = matchCache[cacheKey]
        cacheLock.unlock()

        if let cachedMiss, nowProvider().timeIntervalSince(cachedMiss) < Self.missMemoryInterval {
            return .notFound("Not on \(server.name)")
        }

        let matchedTrack: CatalogTrack
        if let cachedMatch {
            matchedTrack = cachedMatch
        } else {
            let primaryArtist = query.artist.split(separator: ",", maxSplits: 1).first
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? query.artist
            let searchQuery = "\(primaryArtist) \(FlacTrackMatcher.core(query.title))"
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let searchRequest = buildSearchRequest(server: server, query: searchQuery) else {
                return .unavailable("Invalid search URL")
            }

            let data: Data
            let http: HTTPURLResponse
            do {
                let (d, resp) = try await urlSession.data(for: searchRequest)
                guard let h = resp as? HTTPURLResponse else {
                    serverStore.markDown(url: server.url, reason: "Unreadable response")
                    return .unavailable("\(server.name) returned an unreadable response")
                }
                data = d
                http = h
            } catch {
                serverStore.markDown(url: server.url, reason: error.localizedDescription)
                return .unavailable("\(server.name) unreachable")
            }

            if http.statusCode == 429 {
                return .unavailable("\(server.name) rate limited (429)")
            }
            guard (200..<300).contains(http.statusCode) else {
                serverStore.markDown(url: server.url, reason: "HTTP \(http.statusCode)")
                return .unavailable("\(server.name) answered HTTP \(http.statusCode)")
            }
            serverStore.clearDown(url: server.url)

            let candidates = parseSearchTracks(kind: server.kind, data: data)
            guard let best = FlacTrackMatcher.ranked(query: query, candidates: candidates).first else {
                cacheLock.lock()
                missCache[cacheKey] = nowProvider()
                cacheLock.unlock()
                return .notFound("No matching recording on \(server.name)")
            }
            cacheLock.lock()
            matchCache[cacheKey] = best.track
            cacheLock.unlock()
            matchedTrack = best.track
        }

        guard let opened = await openAndProbe(server: server, trackId: matchedTrack.id) else {
            return .unavailable("\(server.name) gave no playable FLAC stream")
        }
        guard let flacInfo = FlacStreamInfo.parse(opened.head) else {
            return .unavailable("\(server.name) stream is not FLAC")
        }

        return .found(
            url: opened.url,
            headers: opened.headers,
            flacInfo: flacInfo,
            matched: matchedTrack,
            serverName: server.name
        )
    }

    private struct OpenedStream {
        let url: URL
        let headers: [String: String]
        let head: Data
    }

    private func openAndProbe(server: MonochromeServer, trackId: String) async -> OpenedStream? {
        switch server.kind {
        case .streamer:
            return await openStreamer(server: server, trackId: trackId)
        case .relay:
            let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trackId
            guard let probeURL = URL(string: "\(server.url)/s/\(encodedId)?q=flac") else { return nil }
            var req = URLRequest(url: probeURL)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("relay/2", forHTTPHeaderField: "X-Relay-Client")
            req.setValue("bytes=0-41", forHTTPHeaderField: "Range")
            do {
                let (data, resp) = try await urlSession.data(for: req)
                guard let http = resp as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      http.statusCode != 416,
                      let relayLink = http.value(forHTTPHeaderField: "X-Relay-Stream"),
                      let origin = Self.origin(of: server.url),
                      relayLink.hasPrefix("\(origin)/"),
                      let streamURL = URL(string: relayLink)
                else {
                    return nil
                }
                return OpenedStream(
                    url: streamURL,
                    headers: [
                        "User-Agent": Self.userAgent,
                        "X-Relay-Client": "relay/2",
                    ],
                    head: data
                )
            } catch {
                return nil
            }
        }
    }

    private func openStreamer(server: MonochromeServer, trackId: String) async -> OpenedStream? {
        let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trackId
        let baseString = "\(server.url)/track/\(encodedId)"
        let needsSession = sessionStore.needsSession(for: server.url)
        let activeToken = needsSession ? sessionStore.currentValidToken() : nil
        let targetString = sessionStore.withSession(urlString: baseString, token: activeToken)
        guard let targetURL = URL(string: targetString) else { return nil }

        var req = URLRequest(url: targetURL)
        req.httpMethod = "GET"
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-41", forHTTPHeaderField: "Range")

        do {
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            if http.statusCode == 401 && needsSession {
                sessionStore.clearSession()
                sessionStore.markSessionRequired()
                AppLog.log("Lossless", "Monochrome session verification required (HTTP 401)")
                return nil
            }
            guard (200..<300).contains(http.statusCode), http.statusCode != 416 else {
                return nil
            }
            return OpenedStream(
                url: targetURL,
                headers: ["User-Agent": Self.userAgent],
                head: data
            )
        } catch {
            return nil
        }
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

    private static func origin(of urlString: String) -> String? {
        guard let comps = URLComponents(string: urlString),
              let scheme = comps.scheme,
              let host = comps.host
        else {
            return nil
        }
        if let port = comps.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}
