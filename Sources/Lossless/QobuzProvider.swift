// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Qobuz Direct API client, MD5 request signing, web credentials extraction & login adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - flaccore/src/re/muwmix/yuma/flaccore/qbdlx/QbdlxSigner.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/qbdlx/QobuzWebCredentialsClient.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/qbdlx/QobuzLoginClient.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/qbdlx/QbdlxApiClient.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/qbdlx/QbdlxQobuzSource.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/streaming/QbdlxStreamResolver.kt

import CryptoKit
import Foundation
import Observation
import Security

public struct QobuzWebCreds: Codable, Equatable, Sendable {
    public let appId: String
    public let appSecret: String

    public init(appId: String, appSecret: String) {
        self.appId = appId
        self.appSecret = appSecret
    }
}

/// User-owned Qobuz credentials persisted strictly in iOS Keychain (`ThisDeviceOnly`).
public struct QobuzUserCredentials: Codable, Equatable, Sendable {
    public let token: String
    public let appId: String
    public let appSecret: String
    public let email: String?
    public var isDead: Bool

    public init(
        token: String,
        appId: String,
        appSecret: String,
        email: String? = nil,
        isDead: Bool = false
    ) {
        self.token = token
        self.appId = appId
        self.appSecret = appSecret
        self.email = email
        self.isDead = isDead
    }
}

public enum QobuzLoginResult: Equatable, Sendable {
    case success(QobuzUserCredentials)
    case invalidCredentials
    case freeAccount
    case error(String)
}

public enum QobuzFileResolveResult: Equatable, Sendable {
    case ok(url: URL, codec: String, bitDepth: Int, sampleRateHz: Int)
    case tokenDead
    case regionLocked
}

public enum QobuzApiError: Error, Equatable, Sendable {
    case authFailed(Int)
    case httpError(Int)
    case invalidResponse
}

/// CryptoKit `Insecure.MD5` signer for Qobuz `track/getFileUrl` requests.
public struct QobuzSigner: Sendable {
    private let clock: @Sendable () -> Int64

    public init(clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }) {
        self.clock = clock
    }

    public func requestTs() -> Int64 {
        clock()
    }

    public func signGetFileUrl(ts: Int64, trackId: Int64, formatId: Int, appSecret: String) -> String {
        Self.md5Hex("trackgetFileUrlformat_id\(formatId)intentstreamtrack_id\(trackId)\(ts)\(appSecret)")
    }

    public static func md5Hex(_ input: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Auto-extracts Qobuz web player `app_id` (9 digits) and `app_secret` (32-char hex)
/// from `https://open.qobuz.com/` `/resources/*.js` bundles.
public final class QobuzWebCredentialsClient: @unchecked Sendable {
    public static let defaultOrigin = "https://open.qobuz.com"
    private static let userAgent =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    private static let chunkRegex = try! NSRegularExpression(pattern: #"/resources/[^"']+\.js"#, options: [])
    private static let credsRegex = try! NSRegularExpression(
        pattern: #"app_id:"(\d{9})",app_secret:"([a-f0-9]{32})""#,
        options: []
    )

    private let urlSession: URLSession
    public let baseURL: String

    public init(baseURL: String = defaultOrigin, urlSession: URLSession? = nil) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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

    public func fetch() async -> QobuzWebCreds? {
        guard let html = await fetchText(urlString: "\(baseURL)/") else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        var seen = Set<String>()
        var chunks: [String] = []
        for match in Self.chunkRegex.matches(in: html, range: range) {
            if let r = Range(match.range, in: html) {
                let path = String(html[r])
                if seen.insert(path).inserted {
                    chunks.append(path)
                }
            }
        }
        for chunkPath in chunks {
            if Task.isCancelled { return nil }
            guard let js = await fetchText(urlString: "\(baseURL)\(chunkPath)") else { continue }
            if let creds = Self.extractCreds(from: js) {
                AppLog.log("Lossless", "Qobuz web credentials extracted (chunks=\(chunks.count))")
                return creds
            }
        }
        AppLog.log("Lossless", "Qobuz web credentials not found across \(chunks.count) bundles", level: .error)
        return nil
    }

    public static func extractCreds(from js: String) -> QobuzWebCreds? {
        let range = NSRange(js.startIndex..., in: js)
        guard let match = credsRegex.firstMatch(in: js, range: range),
              match.numberOfRanges >= 3,
              let idRange = Range(match.range(at: 1), in: js),
              let secretRange = Range(match.range(at: 2), in: js)
        else {
            return nil
        }
        return QobuzWebCreds(appId: String(js[idRange]), appSecret: String(js[secretRange]))
    }

    private func fetchText(urlString: String) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}

/// Keychain-backed store for the user's Qobuz credentials (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
@Observable
public final class QobuzCredentialStore: @unchecked Sendable {
    public static let shared = QobuzCredentialStore()

    private static let keychainService = "com.rechord.ios.qobuz"
    private static let keychainAccount = "userCredentials"

    private let lock = NSLock()
    private let useKeychain: Bool
    private var stored: QobuzUserCredentials?

    public private(set) var isConnected: Bool = false
    public private(set) var accountEmail: String? = nil
    public private(set) var needsReauth: Bool = false

    public init(useKeychain: Bool = true, initialCredentials: QobuzUserCredentials? = nil) {
        self.useKeychain = useKeychain
        let loaded = initialCredentials ?? (useKeychain ? Self.readFromKeychain() : nil)
        self.stored = loaded
        self.isConnected = (loaded != nil)
        self.accountEmail = loaded?.email
        self.needsReauth = loaded?.isDead ?? false
    }

    public func currentCredentials() -> QobuzUserCredentials? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    public func activeLiveCredentials() -> QobuzUserCredentials? {
        lock.lock()
        defer { lock.unlock() }
        guard let creds = stored, !creds.isDead else { return nil }
        return creds
    }

    public func save(_ credentials: QobuzUserCredentials) {
        lock.lock()
        stored = credentials
        lock.unlock()
        if useKeychain {
            Self.writeToKeychain(credentials)
        }
        let email = credentials.email
        let dead = credentials.isDead
        Task { @MainActor in
            self.isConnected = true
            self.accountEmail = email
            self.needsReauth = dead
        }
    }

    public func markDead() {
        lock.lock()
        guard var current = stored else {
            lock.unlock()
            return
        }
        current.isDead = true
        stored = current
        lock.unlock()
        if useKeychain {
            Self.writeToKeychain(current)
        }
        Task { @MainActor in
            self.needsReauth = true
        }
        AppLog.log("Lossless", "Qobuz token marked expired/dead; user reconnect required", level: .error)
    }

    public func disconnect() {
        lock.lock()
        stored = nil
        lock.unlock()
        if useKeychain {
            Self.clearKeychain()
        }
        Task { @MainActor in
            self.isConnected = false
            self.accountEmail = nil
            self.needsReauth = false
        }
        AppLog.log("Lossless", "Qobuz account disconnected")
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
    }

    private static func writeToKeychain(_ creds: QobuzUserCredentials) {
        guard let data = try? JSONEncoder().encode(creds) else { return }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(item as CFDictionary, nil)
        }
    }

    private static func readFromKeychain() -> QobuzUserCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else {
            return nil
        }
        return try? JSONDecoder().decode(QobuzUserCredentials.self, from: data)
    }

    private static func clearKeychain() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

/// Authenticates a user's paid Qobuz account via email/password or `X-User-Auth-Token`,
/// rejecting free accounts that lack lossless/hi-res streaming entitlements.
public final class QobuzLoginClient: @unchecked Sendable {
    public static let defaultOrigin = "https://www.qobuz.com"
    public static let maxTokenLength = 512
    private static let userAgent =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

    private let urlSession: URLSession
    private let webCredentialsFetcher: @Sendable () async -> QobuzWebCreds?
    public let baseURL: String

    public init(
        baseURL: String = defaultOrigin,
        urlSession: URLSession? = nil,
        webCredentialsFetcher: (@Sendable () async -> QobuzWebCreds?)? = nil
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let session: URLSession
        if let urlSession {
            session = urlSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            session = URLSession(configuration: cfg)
        }
        self.urlSession = session
        if let webCredentialsFetcher {
            self.webCredentialsFetcher = webCredentialsFetcher
        } else {
            let webClient = QobuzWebCredentialsClient(urlSession: session)
            self.webCredentialsFetcher = { await webClient.fetch() }
        }
    }

    public func login(email: String, password: String) async -> QobuzLoginResult {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            return .invalidCredentials
        }
        guard let creds = await webCredentialsFetcher() else {
            return .error("Could not fetch Qobuz web credentials.")
        }

        guard var comps = URLComponents(string: "\(baseURL)/api.json/0.2/user/login") else {
            return .error("Invalid Qobuz API URL.")
        }
        comps.queryItems = [
            URLQueryItem(name: "email", value: trimmedEmail),
            URLQueryItem(name: "password", value: QobuzSigner.md5Hex(password)),
            URLQueryItem(name: "app_id", value: creds.appId),
        ]
        guard let url = comps.url else { return .error("Invalid Qobuz login URL.") }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .error("Unreadable response from Qobuz.")
            }
            return Self.classifyLoginResponse(statusCode: http.statusCode, data: data, webCreds: creds)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    public func loginWithToken(_ rawToken: String) async -> QobuzLoginResult {
        guard let cleaned = Self.cleanToken(rawToken) else {
            return .invalidCredentials
        }
        guard let creds = await webCredentialsFetcher() else {
            return .error("Could not fetch Qobuz web credentials.")
        }

        guard var comps = URLComponents(string: "\(baseURL)/api.json/0.2/user/get") else {
            return .error("Invalid Qobuz API URL.")
        }
        comps.queryItems = [URLQueryItem(name: "app_id", value: creds.appId)]
        guard let url = comps.url else { return .error("Invalid Qobuz user URL.") }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        req.setValue(cleaned, forHTTPHeaderField: "X-User-Auth-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .error("Unreadable response from Qobuz.")
            }
            return Self.classifyTokenResponse(statusCode: http.statusCode, data: data, token: cleaned, webCreds: creds)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    /// Validates user-supplied manual `(appId, appSecret, token)` credentials directly against
    /// `user/get` without scraping `open.qobuz.com` JS bundles (future-proofing fallback).
    public func loginWithManualCredentials(
        appId rawAppId: String,
        appSecret rawAppSecret: String,
        token rawToken: String
    ) async -> QobuzLoginResult {
        let appId = rawAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        let appSecret = rawAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appId.isEmpty,
              appId.allSatisfy(\.isNumber),
              !appSecret.isEmpty,
              !appSecret.contains(where: { $0.isWhitespace }),
              let cleanedToken = Self.cleanToken(rawToken)
        else {
            return .invalidCredentials
        }

        let creds = QobuzWebCreds(appId: appId, appSecret: appSecret)
        guard var comps = URLComponents(string: "\(baseURL)/api.json/0.2/user/get") else {
            return .error("Invalid Qobuz API URL.")
        }
        comps.queryItems = [URLQueryItem(name: "app_id", value: creds.appId)]
        guard let url = comps.url else { return .error("Invalid Qobuz user URL.") }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        req.setValue(cleanedToken, forHTTPHeaderField: "X-User-Auth-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .error("Unreadable response from Qobuz.")
            }
            return Self.classifyTokenResponse(statusCode: http.statusCode, data: data, token: cleanedToken, webCreds: creds)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    public static func cleanToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxTokenLength else { return nil }
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return nil
            }
        }
        return trimmed
    }

    public static func classifyLoginResponse(
        statusCode: Int,
        data: Data,
        webCreds: QobuzWebCreds
    ) -> QobuzLoginResult {
        if statusCode == 400 || statusCode == 401 { return .invalidCredentials }
        guard (200..<300).contains(statusCode) else { return .error("Qobuz returned HTTP \(statusCode)") }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .error("Unreadable Qobuz login response.")
        }
        guard let token = (root["user_auth_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return .invalidCredentials
        }
        let userDict = root["user"] as? [String: Any]
        if let userDict, isFreeAccount(userDict: userDict) {
            return .freeAccount
        }
        let email = (userDict?["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(
            QobuzUserCredentials(
                token: token,
                appId: webCreds.appId,
                appSecret: webCreds.appSecret,
                email: (email?.isEmpty == false) ? email : nil,
                isDead: false
            )
        )
    }

    public static func classifyTokenResponse(
        statusCode: Int,
        data: Data,
        token: String,
        webCreds: QobuzWebCreds
    ) -> QobuzLoginResult {
        if statusCode == 400 || statusCode == 401 { return .invalidCredentials }
        guard (200..<300).contains(statusCode) else { return .error("Qobuz returned HTTP \(statusCode)") }
        guard let userDict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .error("Unreadable Qobuz account response.")
        }
        if isFreeAccount(userDict: userDict) {
            return .freeAccount
        }
        let email = (userDict["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(
            QobuzUserCredentials(
                token: token,
                appId: webCreds.appId,
                appSecret: webCreds.appSecret,
                email: (email?.isEmpty == false) ? email : nil,
                isDead: false
            )
        )
    }

    private static func isFreeAccount(userDict: [String: Any]) -> Bool {
        if let credential = userDict["credential"] as? [String: Any],
           let params = credential["parameters"] as? [String: Any] {
            let lossless = params["lossless_streaming"] as? Bool
            let hiRes = params["hires_streaming"] as? Bool
            return lossless == false && hiRes != true
        }
        let sub = userDict["subscription"]
        return sub == nil || sub is NSNull
    }
}

/// Direct Qobuz API lossless FLAC provider using the user's Keychain-stored credentials.
public final class QobuzProvider: @unchecked Sendable {
    public static let shared = QobuzProvider(rateLimiter: .shared)
    public static let defaultOrigin = "https://www.qobuz.com"
    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    private static let etspRegex = try! NSRegularExpression(pattern: #"[?&]etsp=(\d+)"#, options: [])

    private struct QobuzTrackHit {
        let id: Int64
        let title: String
        let artist: String
        let isrc: String?
        let durationSec: Int
        let streamable: Bool
        let coverArtUrl: String?
    }

    private let credentialStore: QobuzCredentialStore
    private let signer: QobuzSigner
    private let urlSession: URLSession
    private let rateLimiter: AggregatorRateLimiter?
    public let baseURL: String

    public init(
        baseURL: String = defaultOrigin,
        credentialStore: QobuzCredentialStore = .shared,
        signer: QobuzSigner = QobuzSigner(),
        urlSession: URLSession? = nil,
        rateLimiter: AggregatorRateLimiter? = nil
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.credentialStore = credentialStore
        self.signer = signer
        self.rateLimiter = rateLimiter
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
        guard let creds = credentialStore.activeLiveCredentials() else {
            return nil
        }

        if let rateLimiter {
            let acquired = await rateLimiter.acquire(sourceId: AggregatorRateLimiter.qobuzSourceId)
            if !acquired {
                AppLog.log("Lossless", "Qobuz rate-limit cooldown active; skipping \"\(query.title)\"")
                return nil
            }
        }

        do {
            guard let best = try await searchBestTrack(query: query, creds: creds) else {
                await rateLimiter?.reportSuccess(sourceId: AggregatorRateLimiter.qobuzSourceId)
                return nil
            }
            let fileOutcome = try await getFileUrl(
                trackId: best.id,
                formatId: requestedQuality.rawValue,
                creds: creds
            )
            await rateLimiter?.reportSuccess(sourceId: AggregatorRateLimiter.qobuzSourceId)
            switch fileOutcome {
            case let .ok(url, codec, bitDepth, sampleRateHz):
                let expiresAtMs = Self.parseEtspMs(from: url.absoluteString)
                    ?? (Int64(Date().timeIntervalSince1970 * 1000) + 30 * 60 * 1000)
                return FlacStreamUrl(
                    url: url,
                    headers: [:],
                    expiresAtMs: expiresAtMs,
                    codec: codec,
                    bitsPerSample: bitDepth > 0 ? bitDepth : nil,
                    sampleRateHz: sampleRateHz > 0 ? sampleRateHz : nil,
                    bitrateKbps: nil,
                    coverArtUrl: best.coverArtUrl,
                    origin: "Qobuz",
                    formatId: requestedQuality.rawValue
                )
            case .tokenDead:
                credentialStore.markDead()
                return nil
            case .regionLocked:
                AppLog.log("Lossless", "Qobuz track region-locked/unavailable for \"\(query.title)\"")
                return nil
            }
        } catch QobuzApiError.authFailed {
            credentialStore.markDead()
            return nil
        } catch QobuzApiError.httpError(let code) where code == 429 {
            await rateLimiter?.reportRateLimited(sourceId: AggregatorRateLimiter.qobuzSourceId)
            AppLog.log("Lossless", "Qobuz rate limited (HTTP 429) for \"\(query.title)\"")
            return nil
        } catch {
            if !Task.isCancelled {
                await rateLimiter?.reportFailure(sourceId: AggregatorRateLimiter.qobuzSourceId)
                AppLog.log("Lossless", "Qobuz resolve error: \(error.localizedDescription)")
            }
            return nil
        }
    }

    private func searchBestTrack(query: TrackQuery, creds: QobuzUserCredentials) async throws -> QobuzTrackHit? {
        for term in query.searchTerms() {
            if Task.isCancelled { return nil }
            guard var comps = URLComponents(string: "\(baseURL)/api.json/0.2/catalog/search") else { continue }
            comps.queryItems = [
                URLQueryItem(name: "query", value: term),
                URLQueryItem(name: "type", value: "tracks"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "app_id", value: creds.appId),
            ]
            guard let url = comps.url else { continue }
            let data = try await get(url: url, creds: creds)
            let hits = Self.parseSearchResults(data: data)
            let scored: [(hit: QobuzTrackHit, score: Float)] = hits.map { hit in
                let conf = QobuzCandidateMatcher.confidence(
                    query: query,
                    candTitle: hit.title,
                    candArtist: hit.artist,
                    candIsrc: hit.isrc,
                    candDurationSec: hit.durationSec,
                    candStreamable: hit.streamable
                )
                return (hit, conf)
            }
            if let best = scored
                .filter({ $0.score >= QobuzCandidateMatcher.minConfidence })
                .max(by: { $0.score < $1.score }) {
                return best.hit
            }
        }
        return nil
    }

    public func getFileUrl(
        trackId: Int64,
        formatId: Int,
        creds: QobuzUserCredentials
    ) async throws -> QobuzFileResolveResult {
        let ts = signer.requestTs()
        let sig = signer.signGetFileUrl(ts: ts, trackId: trackId, formatId: formatId, appSecret: creds.appSecret)

        guard var comps = URLComponents(string: "\(baseURL)/api.json/0.2/track/getFileUrl") else {
            throw QobuzApiError.invalidResponse
        }
        comps.queryItems = [
            URLQueryItem(name: "track_id", value: String(trackId)),
            URLQueryItem(name: "format_id", value: String(formatId)),
            URLQueryItem(name: "app_id", value: creds.appId),
            URLQueryItem(name: "request_ts", value: String(ts)),
            URLQueryItem(name: "request_sig", value: sig),
            URLQueryItem(name: "intent", value: "stream"),
        ]
        guard let url = comps.url else { throw QobuzApiError.invalidResponse }
        let data = try await get(url: url, creds: creds)
        return Self.classifyFileUrlPayload(data: data)
    }

    private func get(url: URL, creds: QobuzUserCredentials) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        req.setValue(creds.token, forHTTPHeaderField: "X-User-Auth-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw QobuzApiError.invalidResponse
        }
        if http.statusCode == 401 {
            throw QobuzApiError.authFailed(401)
        }
        if http.statusCode == 403,
           let bodyText = String(data: data, encoding: .utf8),
           bodyText.localizedCaseInsensitiveContains("USER_BLOCKED") {
            throw QobuzApiError.authFailed(403)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw QobuzApiError.httpError(http.statusCode)
        }
        return data
    }

    public static func classifyFileUrlPayload(data: Data) -> QobuzFileResolveResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .regionLocked
        }
        let sample = (root["sample"] as? Bool) ?? false
        let formatId = (root["format_id"] as? Int) ?? 0
        let restrictions = (root["restrictions"] as? [[String: Any]]) ?? []
        let hasUnauthRestriction = restrictions.contains { item in
            let code = (item["code"] as? String) ?? ""
            return code.caseInsensitiveCompare("UserUnauthenticated") == .orderedSame
        }

        if sample || formatId == 5 || hasUnauthRestriction {
            return .tokenDead
        }

        guard let rawURL = root["url"] as? String,
              !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: rawURL),
              formatId >= 6
        else {
            return .regionLocked
        }

        let bitDepth = (root["bit_depth"] as? Int) ?? 16
        let samplingRateKHz: Double = {
            if let d = root["sampling_rate"] as? Double { return d }
            if let i = root["sampling_rate"] as? Int { return Double(i) }
            if let s = root["sampling_rate"] as? String, let d = Double(s) { return d }
            return 44.1
        }()
        let sampleRateHz = Int((samplingRateKHz * 1000.0).rounded())
        return .ok(url: url, codec: "flac", bitDepth: bitDepth, sampleRateHz: sampleRateHz)
    }

    public static func parseEtspMs(from urlString: String) -> Int64? {
        let range = NSRange(urlString.startIndex..., in: urlString)
        guard let match = etspRegex.firstMatch(in: urlString, range: range),
              match.numberOfRanges >= 2,
              let numRange = Range(match.range(at: 1), in: urlString),
              let secs = Int64(urlString[numRange])
        else {
            return nil
        }
        return secs * 1000
    }

    private static func parseSearchResults(data: Data) -> [QobuzTrackHit] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracksObj = root["tracks"] as? [String: Any],
              let items = tracksObj["items"] as? [[String: Any]]
        else {
            return []
        }
        return items.compactMap { item in
            let id: Int64? = (item["id"] as? Int64) ?? (item["id"] as? Int).map(Int64.init)
            guard let id, id > 0,
                  let title = item["title"] as? String, !title.isEmpty
            else {
                return nil
            }
            let performer = (item["performer"] as? [String: Any])?["name"] as? String ?? ""
            let isrc = item["isrc"] as? String
            let duration = (item["duration"] as? Int) ?? 0
            let streamable = (item["streamable"] as? Bool) ?? true
            let image = ((item["album"] as? [String: Any])?["image"] as? [String: Any])
            let cover = (image?["large"] as? String) ?? (image?["thumbnail"] as? String) ?? (image?["small"] as? String)
            return QobuzTrackHit(
                id: id,
                title: title,
                artist: performer,
                isrc: isrc,
                durationSec: duration,
                streamable: streamable,
                coverArtUrl: cover
            )
        }
    }
}
