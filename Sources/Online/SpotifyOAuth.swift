// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security
import UIKit

public struct SpotifyTokens: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date

    public init(accessToken: String, refreshToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

public enum SpotifyAccountError: Error, LocalizedError {
    case notConfigured
    case cancelled
    case invalidCallback
    case notConnected
    case http(status: Int, message: String)
    case invalidResponse
    case webLoginTimeout
    case webLoginFailed(String)
    case webSessionExpired

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Spotify sign-in is not set up in this build. Add a Spotify Client ID to Config/Spotify.xcconfig and rebuild."
        case .cancelled:
            return "Spotify sign-in was cancelled."
        case .invalidCallback:
            return "Spotify sign-in returned an unexpected response."
        case .notConnected:
            return "Connect your Spotify account first."
        case .http(let status, let message):
            return message.isEmpty ? "Spotify returned HTTP \(status)." : message
        case .invalidResponse:
            return "Spotify returned an unreadable response."
        case .webLoginTimeout:
            return "Spotify did not finish loading in time. Check your internet connection and try again."
        case .webLoginFailed(let message):
            return message
        case .webSessionExpired:
            return "Your Spotify login has expired. Disconnect and connect your Spotify account again."
        }
    }
}

public struct SpotifyPlaylistSummary: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let trackCount: Int
    public let owner: String?
    public let imageURLString: String?

    public init(
        id: String,
        name: String,
        trackCount: Int,
        owner: String? = nil,
        imageURLString: String? = nil
    ) {
        self.id = id
        self.name = name
        self.trackCount = trackCount
        self.owner = owner
        self.imageURLString = imageURLString
    }

    public var imageURL: URL? {
        imageURLString.flatMap(URL.init(string:))
    }
}

/// Values read from Config/Spotify.xcconfig through Info.plist.
public struct SpotifyAuthConfig: Sendable {
    public let clientID: String
    public let redirectURI: String

    public static let defaultRedirectURI = "rechord://spotify-callback"
    public static let clientIDDefaultsKey = "rechord.spotify.clientID"
    public static let scopes = [
        "user-read-private",
        "user-read-email",
        "user-library-read",
        "user-read-recently-played",
        "user-top-read",
        "playlist-read-private",
    ]

    public init(clientID: String, redirectURI: String = SpotifyAuthConfig.defaultRedirectURI) {
        self.clientID = clientID
        self.redirectURI = redirectURI
    }

    public static func fromBundle(_ bundle: Bundle = .main) -> SpotifyAuthConfig {
        let rawID = (bundle.object(forInfoDictionaryKey: "SpotifyClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRedirect = (bundle.object(forInfoDictionaryKey: "SpotifyRedirectURI") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let storedID = (UserDefaults.standard.string(forKey: clientIDDefaultsKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildID = rawID.isEmpty || rawID.contains("$(") ? storedID : rawID
        return SpotifyAuthConfig(
            clientID: buildID,
            redirectURI: rawRedirect.isEmpty ? defaultRedirectURI : rawRedirect
        )
    }

    public var isConfigured: Bool {
        !clientID.isEmpty && !clientID.contains("$(")
    }

    public var callbackScheme: String {
        URL(string: redirectURI)?.scheme ?? "rechord"
    }
}

/// Pure OAuth helpers: PKCE, sign-in URL, callback parsing, token and API parsing.
public enum SpotifyPKCE {
    public static func codeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in bytes.indices {
                bytes[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return base64URL(Data(bytes))
    }

    public static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func makeState() -> String {
        codeVerifier()
    }

    public static func authorizationURL(config: SpotifyAuthConfig, verifier: String, state: String) -> URL? {
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "scope", value: SpotifyAuthConfig.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge(for: verifier)),
            URLQueryItem(name: "state", value: state),
        ]
        return components?.url
    }

    /// Returns the authorization code when the state matches, otherwise nil.
    public static func authorizationCode(from callbackURL: URL, expectedState: String) -> String? {
        guard !expectedState.isEmpty,
              let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "rechord" || scheme == "rechord-preview",
              let items = components.queryItems
        else {
            return nil
        }
        if let error = items.first(where: { $0.name == "error" })?.value, !error.isEmpty {
            return nil
        }
        let state = items.first(where: { $0.name == "state" })?.value
        let code = items.first(where: { $0.name == "code" })?.value
        guard state == expectedState, let code, !code.isEmpty else { return nil }
        return code
    }

    /// Strict allowlist for Spotify Web API endpoints before attaching Bearer / Client-Token headers (`BUG-19`).
    public static func validatedSpotifyAPIURL(_ pathOrURL: String) -> URL? {
        let text = pathOrURL.hasPrefix("http") ? pathOrURL : "https://api.spotify.com" + pathOrURL
        guard let url = URL(string: text),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "api.spotify.com"
        else {
            return nil
        }
        return url
    }
}

public enum SpotifyTokenClient {
    public static func formBody(_ params: [String: String]) -> Data {
        let pairs = params
            .sorted { $0.key < $1.key }
            .map { key, value in
                "\(formEscape(key))=\(formEscape(value))"
            }
        return Data(pairs.joined(separator: "&").utf8)
    }

    static func formEscape(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    public static func parseTokens(data: Data, previousRefreshToken: String? = nil, now: Date = Date()) throws -> SpotifyTokens {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = root["access_token"] as? String,
              !accessToken.isEmpty
        else {
            throw SpotifyAccountError.invalidResponse
        }
        let refreshToken = (root["refresh_token"] as? String) ?? previousRefreshToken ?? ""
        let expiresIn = (root["expires_in"] as? Double) ?? Double(root["expires_in"] as? Int ?? 3600)
        return SpotifyTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: now.addingTimeInterval(expiresIn)
        )
    }

    public static func exchangeCode(
        _ code: String,
        verifier: String,
        config: SpotifyAuthConfig,
        session: URLSession = .shared
    ) async throws -> SpotifyTokens {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": config.redirectURI,
            "client_id": config.clientID,
            "code_verifier": verifier,
        ])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw SpotifyAccountError.http(status: status, message: "")
        }
        return try parseTokens(data: data, previousRefreshToken: nil)
    }

    public static func refresh(
        _ refreshToken: String,
        config: SpotifyAuthConfig,
        session: URLSession = .shared
    ) async throws -> SpotifyTokens {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": config.clientID,
        ])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw SpotifyAccountError.http(status: status, message: "")
        }
        return try parseTokens(data: data, previousRefreshToken: refreshToken)
    }
}

/// Pure parsers for the Spotify Web API JSON used by the account screen (unit tested).
public enum SpotifyAPIParsers {
    public static func profileDisplayName(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let name = root["display_name"] as? String, !name.isEmpty { return name }
        if let id = root["id"] as? String, !id.isEmpty { return id }
        return nil
    }

    public static func errorMessage(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = root["error"] as? [String: Any],
              let message = error["message"] as? String,
              !message.isEmpty
        else {
            return nil
        }
        return message
    }

    /// Returns the absolute URL of the next page, if any.
    public static func nextPageURL(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let next = root["next"] as? String,
              !next.isEmpty
        else {
            return nil
        }
        return next
    }

    /// Reads tracks from saved tracks, recently played, top tracks, or playlist items responses.
    public static func tracks(from data: Data) -> [SpotifyTrackReference] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [Any]
        else {
            return []
        }
        var tracks: [SpotifyTrackReference] = []
        var seen = Set<String>()
        for entry in items {
            guard let entryDict = entry as? [String: Any] else { continue }
            let trackDict = (entryDict["track"] as? [String: Any])
                ?? (entryDict["item"] as? [String: Any])
                ?? entryDict
            guard let track = parseTrack(trackDict) else { continue }
            if seen.insert(track.id).inserted {
                tracks.append(track)
            }
        }
        return tracks
    }

    static func parseTrack(_ dict: [String: Any]) -> SpotifyTrackReference? {
        if (dict["is_local"] as? Bool) == true { return nil }
        guard let title = dict["name"] as? String, !title.isEmpty else { return nil }
        let id = (dict["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title.lowercased()
        let artists = (dict["artists"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
            .filter { !$0.isEmpty }
        let albumDict = dict["album"] as? [String: Any]
        let albumName = albumDict?["name"] as? String
        let imageURL = (albumDict?["images"] as? [[String: Any]])?
            .compactMap { $0["url"] as? String }
            .first
        let durationMs = (dict["duration_ms"] as? Double) ?? Double(dict["duration_ms"] as? Int ?? 0)
        let rawIsrc = ((dict["external_ids"] as? [String: Any])?["isrc"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isrc = (rawIsrc?.isEmpty == false) ? rawIsrc : nil
        return SpotifyTrackReference(
            id: "spotify-\(id)",
            title: title,
            artist: artists.joined(separator: ", "),
            album: albumName,
            durationSeconds: durationMs / 1000.0,
            imageURLString: imageURL,
            isrc: isrc
        )
    }

    public static func playlists(from data: Data) -> [SpotifyPlaylistSummary] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [Any]
        else {
            return []
        }
        var playlists: [SpotifyPlaylistSummary] = []
        for entry in items {
            guard let dict = entry as? [String: Any],
                  let id = dict["id"] as? String, !id.isEmpty,
                  let name = dict["name"] as? String, !name.isEmpty
            else {
                continue
            }
            let tracks = dict["tracks"] as? [String: Any]
            let count = (tracks?["total"] as? Int) ?? 0
            let owner = (dict["owner"] as? [String: Any])?["display_name"] as? String
            let imageURL = (dict["images"] as? [[String: Any]])?
                .compactMap { $0["url"] as? String }
                .first
            playlists.append(SpotifyPlaylistSummary(
                id: id,
                name: name,
                trackCount: count,
                owner: owner,
                imageURLString: imageURL
            ))
        }
        return playlists
    }
}

/// Keychain storage for the Spotify tokens.
enum SpotifyTokenStore {
    private static let service = "com.rechord.ios.spotify"
    private static let account = "tokens"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ tokens: SpotifyTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            if addStatus != errSecSuccess {
                AppLog.log("Spotify-Auth", "Keychain token add failed (status=\(addStatus))", level: .error)
            }
        } else if status != errSecSuccess {
            AppLog.log("Spotify-Auth", "Keychain token update failed (status=\(status))", level: .error)
        }
    }

    static func read() -> SpotifyTokens? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else {
            return nil
        }
        return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

/// Runs the Spotify sign-in page in the system web sheet and returns the callback URL.
@MainActor
final class SpotifyAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?

    func authorize(url: URL, callbackScheme: String) async throws -> URL {
        guard continuation == nil else {
            throw SpotifyAccountError.cancelled
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.finish(callbackURL: callbackURL, error: error)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                finish(callbackURL: nil, error: SpotifyAccountError.invalidCallback)
            }
        }
    }

    private func finish(callbackURL: URL?, error: Error?) {
        session = nil
        let pending = continuation
        continuation = nil
        if let callbackURL {
            pending?.resume(returning: callbackURL)
        } else if let sessionError = error as? ASWebAuthenticationSessionError, sessionError.code == .canceledLogin {
            pending?.resume(throwing: SpotifyAccountError.cancelled)
        } else {
            pending?.resume(throwing: error ?? SpotifyAccountError.invalidCallback)
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow }) ?? UIWindow()
        }
    }
}

/// Owns the Spotify account connection for the "Connect Spotify Account" feature.
@MainActor
@Observable
public final class SpotifyAccountStore {
    public private(set) var accountName: String?
    public private(set) var isConnected: Bool = false
    public private(set) var isBusy: Bool = false
    public private(set) var errorMessage: String?

    private enum Method {
        case clientID
        case web
    }

    private var config: SpotifyAuthConfig
    private let session: URLSession
    private var tokens: SpotifyTokens?
    private var authSession: SpotifyAuthSession?
    private let webTokens = SpotifyWebTokenProvider()
    private var webCookie: String?
    private var method: Method?
    private let accountNameKey = "rechord.spotify.accountName"

    public init(config: SpotifyAuthConfig = .fromBundle(), session: URLSession? = nil) {
        self.config = config
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 20
            self.session = URLSession(configuration: cfg)
        }
        let saved = SpotifyTokenStore.read()
        let savedCookie = SpotifyWebCookieStore.read()
        self.tokens = saved
        self.webCookie = savedCookie
        if savedCookie != nil {
            self.method = .web
            self.isConnected = true
        } else if saved != nil {
            self.method = .clientID
            self.isConnected = true
        }
        if self.isConnected {
            self.accountName = UserDefaults.standard.string(forKey: accountNameKey)
        }
    }

    public var isConfigured: Bool { config.isConfigured }

    public func clearError() {
        errorMessage = nil
    }

    /// Saves a Spotify Client ID typed on the phone and uses it right away.
    public func saveClientID(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Enter a Spotify Client ID."
            return
        }
        UserDefaults.standard.set(trimmed, forKey: SpotifyAuthConfig.clientIDDefaultsKey)
        config = SpotifyAuthConfig(clientID: trimmed, redirectURI: config.redirectURI)
        errorMessage = nil
    }

    public func connect() async {
        errorMessage = nil
        guard config.isConfigured else {
            errorMessage = SpotifyAccountError.notConfigured.localizedDescription
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let verifier = SpotifyPKCE.codeVerifier()
            let state = SpotifyPKCE.makeState()
            guard let url = SpotifyPKCE.authorizationURL(config: config, verifier: verifier, state: state) else {
                throw SpotifyAccountError.invalidCallback
            }
            let runner = SpotifyAuthSession()
            authSession = runner
            let callbackURL = try await runner.authorize(url: url, callbackScheme: config.callbackScheme)
            authSession = nil
            guard let code = SpotifyPKCE.authorizationCode(from: callbackURL, expectedState: state) else {
                throw SpotifyAccountError.invalidCallback
            }
            let newTokens = try await SpotifyTokenClient.exchangeCode(code, verifier: verifier, config: config, session: session)
            tokens = newTokens
            SpotifyTokenStore.save(newTokens)
            method = .clientID
            isConnected = true
            await loadAccountName()
        } catch {
            authSession = nil
            errorMessage = error.localizedDescription
        }
    }

    /// Finishes the WebView login (the original ReChord method): keeps the `sp_dc` cookie
    /// and mints one web-player token to check that it works. No Client ID is needed.
    public func connectWithWebLogin(cookie: String) async {
        errorMessage = nil
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            AppLog.log("Spotify-Auth", "Web login returned empty session cookie")
            errorMessage = "Spotify login did not return a session cookie."
            return
        }
        isBusy = true
        defer { isBusy = false }
        AppLog.log("Spotify-Auth", "Validating web session cookie")
        do {
            _ = try await webTokens.token(cookie: trimmed, forceRefresh: true)
            SpotifyWebCookieStore.save(trimmed)
            webCookie = trimmed
            method = .web
            isConnected = true
            AppLog.log("Spotify-Auth", "Spotify web session connected")
            await loadAccountName()
        } catch {
            AppLog.log("Spotify-Auth", "Spotify web session validation failed (\(Self.redactedErrorTag(error)))")
            errorMessage = error.localizedDescription
        }
    }

    private static func redactedErrorTag(_ error: Error) -> String {
        if let accountError = error as? SpotifyAccountError {
            switch accountError {
            case .notConfigured: return "notConfigured"
            case .cancelled: return "cancelled"
            case .invalidCallback: return "invalidCallback"
            case .notConnected: return "notConnected"
            case .http(let status, _): return "http-\(status)"
            case .invalidResponse: return "invalidResponse"
            case .webLoginTimeout: return "webLoginTimeout"
            case .webLoginFailed: return "webLoginFailed"
            case .webSessionExpired: return "webSessionExpired"
            }
        }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    /// Connects using a manually pasted `sp_dc` cookie value (accepts optional `sp_dc=` prefix).
    public func connectWithPastedCookie(_ raw: String) async {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("sp_dc=") {
            cleaned = String(cleaned.dropFirst("sp_dc=".count))
        }
        if let semi = cleaned.firstIndex(of: ";") {
            cleaned = String(cleaned[..<semi])
        }
        await connectWithWebLogin(cookie: cleaned)
    }

    public func disconnect() {
        tokens = nil
        SpotifyTokenStore.clear()
        webCookie = nil
        SpotifyWebCookieStore.clear()
        webTokens.invalidate()
        method = nil
        UserDefaults.standard.removeObject(forKey: accountNameKey)
        accountName = nil
        isConnected = false
        errorMessage = nil
    }

    public func loadAccountName() async {
        do {
            let data: Data
            if method == .web {
                data = try await webGet("/v1/me")
            } else {
                data = try await get("/v1/me")
            }
            if let name = SpotifyAPIParsers.profileDisplayName(from: data) {
                accountName = name
                UserDefaults.standard.set(name, forKey: accountNameKey)
            }
        } catch {
            // The account name is optional; keep the connection if this fails.
        }
    }

    public func likedTracks() async throws -> [SpotifyTrackReference] {
        if method == .web {
            return try await webLibrary { headers in
                try await SpotifyWebLibrary.likedTracks(headers: headers)
            }
        }
        return try await pagedTracks(first: "/v1/me/tracks?limit=50", maxPages: 4)
    }

    public func recentlyPlayed() async throws -> [SpotifyTrackReference] {
        if method == .web {
            let data = try await webGet("/v1/me/player/recently-played?limit=50")
            return SpotifyAPIParsers.tracks(from: data)
        }
        let data = try await get("/v1/me/player/recently-played?limit=50")
        return SpotifyAPIParsers.tracks(from: data)
    }

    public func topTracks() async throws -> [SpotifyTrackReference] {
        if method == .web {
            let data = try await webGet("/v1/me/top/tracks?limit=50&time_range=medium_term")
            return SpotifyAPIParsers.tracks(from: data)
        }
        let data = try await get("/v1/me/top/tracks?limit=50&time_range=medium_term")
        return SpotifyAPIParsers.tracks(from: data)
    }

    public func playlists() async throws -> [SpotifyPlaylistSummary] {
        if method == .web {
            return try await webLibrary { headers in
                try await SpotifyWebLibrary.playlists(headers: headers)
            }
        }
        let data = try await get("/v1/me/playlists?limit=50")
        return SpotifyAPIParsers.playlists(from: data)
    }

    public func recentPlaylists() async throws -> [SpotifyPlaylistSummary] {
        if method == .web {
            return try await webLibrary { headers in
                try await SpotifyWebLibrary.playlists(headers: headers, order: "Recents")
            }
        }
        return try await playlists()
    }

    public func playlistTracks(id: String) async throws -> [SpotifyTrackReference] {
        if method == .web {
            if id == "liked" { return try await likedTracks() }
            return try await webLibrary { headers in
                try await SpotifyWebLibrary.playlistTracks(id: id, headers: headers)
            }
        }
        let sanitizedId = id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        guard !sanitizedId.isEmpty else { throw SpotifyAccountError.invalidResponse }
        let encoded = sanitizedId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sanitizedId
        do {
            let data = try await get("/v1/playlists/\(encoded)/items?limit=100")
            return SpotifyAPIParsers.tracks(from: data)
        } catch SpotifyAccountError.http(let status, _) where status == 404 || status == 400 {
            let data = try await get("/v1/playlists/\(encoded)/tracks?limit=100")
            return SpotifyAPIParsers.tracks(from: data)
        }
    }

    /// Runs a web-library call and tries once more with a fresh bearer token when Spotify answers 401.
    private func webLibrary<T>(_ call: ([String: String]) async throws -> T) async throws -> T {
        do {
            return try await call(try await webAuthorizedHeaders())
        } catch SpotifyAccountError.http(let status, _) where status == 401 {
            webTokens.invalidate()
            return try await call(try await webAuthorizedHeaders(forceRefresh: true))
        }
    }

    private func webAuthorizedHeaders(forceRefresh: Bool = false) async throws -> [String: String] {
        guard let cookie = webCookie else { throw SpotifyAccountError.notConnected }
        let harvested = try await webTokens.token(cookie: cookie, forceRefresh: forceRefresh)
        let clientToken = await webTokens.clientToken(for: harvested)
        return SpotifyWebLibrary.headers(bearer: harvested.accessToken, clientToken: clientToken)
    }

    private func webGet(_ path: String, allowRetry: Bool = true) async throws -> Data {
        let headers = try await webAuthorizedHeaders()
        guard let url = SpotifyPKCE.validatedSpotifyAPIURL(path) else { throw SpotifyAccountError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpotifyAccountError.invalidResponse }
        if http.statusCode == 401, allowRetry {
            AppLog.log("Spotify-Auth", "Web API \(SpotifyWebSupport.redactedURLSummary(url)) HTTP 401, refreshing token")
            webTokens.invalidate()
            return try await webGet(path, allowRetry: false)
        }
        if http.statusCode == 401, !allowRetry {
            AppLog.log("Spotify-Auth", "Web API \(SpotifyWebSupport.redactedURLSummary(url)) HTTP 401 after refresh")
            throw SpotifyAccountError.webSessionExpired
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 429 {
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After") ?? "unknown"
                AppLog.log("Spotify-Auth", "Web API \(SpotifyWebSupport.redactedURLSummary(url)) HTTP 429 (retry-after=\(retryAfter))")
                let message = "retry-after=\(retryAfter)"
                throw SpotifyAccountError.http(status: 429, message: message)
            }
            AppLog.log("Spotify-Auth", "Web API \(SpotifyWebSupport.redactedURLSummary(url)) HTTP \(http.statusCode)")
            let message = SpotifyAPIParsers.errorMessage(from: data) ?? ""
            throw SpotifyAccountError.http(status: http.statusCode, message: message)
        }
        return data
    }

    private func pagedTracks(first: String, maxPages: Int) async throws -> [SpotifyTrackReference] {
        var collected: [SpotifyTrackReference] = []
        var next: String? = first
        var page = 0
        while let path = next, page < maxPages {
            let data = try await get(path)
            collected.append(contentsOf: SpotifyAPIParsers.tracks(from: data))
            next = SpotifyAPIParsers.nextPageURL(from: data)
            page += 1
        }
        return collected
    }

    private func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = tokens else { throw SpotifyAccountError.notConnected }
        if !forceRefresh, current.expiresAt > Date().addingTimeInterval(30) {
            return current.accessToken
        }
        guard !current.refreshToken.isEmpty else { throw SpotifyAccountError.notConnected }
        let refreshed = try await SpotifyTokenClient.refresh(current.refreshToken, config: config, session: session)
        tokens = refreshed
        SpotifyTokenStore.save(refreshed)
        return refreshed.accessToken
    }

    private func get(_ pathOrURL: String, allowRefreshRetry: Bool = true) async throws -> Data {
        let token = try await validAccessToken()
        guard let url = SpotifyPKCE.validatedSpotifyAPIURL(pathOrURL) else { throw SpotifyAccountError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpotifyAccountError.invalidResponse }
        if http.statusCode == 401, allowRefreshRetry {
            // Attempt one forced refresh before invalidating the OAuth session (`BUG-23`).
            if (try? await validAccessToken(forceRefresh: true)) != nil {
                return try await get(pathOrURL, allowRefreshRetry: false)
            }
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 {
                // The token was revoked or expired; ask the user to connect again.
                disconnect()
                throw SpotifyAccountError.notConnected
            }
            let message = SpotifyAPIParsers.errorMessage(from: data) ?? ""
            throw SpotifyAccountError.http(status: http.statusCode, message: message)
        }
        return data
    }
}
