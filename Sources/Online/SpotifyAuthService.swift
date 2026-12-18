// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Spotify login flow modeled on YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Foundation

/// Authorization pair sent to Spotify API requests: user access token + Android client token.
public struct SpotifyAuthorization: Sendable {
    public let accessToken: String
    public let clientToken: String

    public init(accessToken: String, clientToken: String) {
        self.accessToken = accessToken
        self.clientToken = clientToken
    }
}

/// Native Spotify account linking without a developer app.
/// The user signs in inside the app with an email verification code or password.
public final class SpotifyAuthService: @unchecked Sendable {
    public static let shared = SpotifyAuthService()

    private let store = SpotifyTokenStore.shared
    private let clientTokenClient = SpotifyClientTokenClient()
    private let login5Client = SpotifyLogin5Client()
    private let lock = NSLock()
    private var cachedClientGrant: SpotifyClientTokenGrant?
    private var cachedLoginGrant: SpotifyLoginGrant?

    private init() {}

    public var isAuthenticated: Bool {
        store.hasCredential || store.validAccessToken != nil
    }

    /// Spotify username saved from the login credential (used as a fallback account label).
    public var accountName: String {
        store.username ?? ""
    }

    // MARK: - Session Restore

    /// Restores a saved session on launch. Refreshes the access token from the saved credential when needed.
    @discardableResult
    public func restoreSession() async -> Bool {
        let login = currentLoginGrant()
        let client = currentClientGrant()
        if let login, login.isValid, let client, client.isValid {
            return true
        }
        guard let credential = store.storedCredential else {
            return store.validAccessToken != nil
        }
        do {
            let clientGrant = try await ensureClientToken()
            let grant = try await login5Client.restoreWithCredential(
                clientToken: clientGrant.token,
                deviceId: store.deviceId,
                userAgent: SpotifyAndroidIdentity.userAgent,
                saved: credential
            )
            save(grant: grant, clientToken: clientGrant)
            return true
        } catch SpotifyAuthError.notAuthenticated {
            signOut()
            return false
        } catch {
            // Keep the saved credential on network errors so the user can retry.
            return store.validAccessToken != nil
        }
    }

    // MARK: - Login

    /// Signs in with a Spotify email verification code.
    /// `onCodeChallenge` is called with the number of digits Spotify expects and returns the code.
    public func loginWithEmailCode(
        email: String,
        onCodeChallenge: @escaping (Int) async throws -> String
    ) async throws {
        DiagnosticLog.shared.log("Spotify-Auth", "Email code sign-in started")
        do {
            let client = try await ensureClientToken()
            let grant = try await login5Client.loginWithEmailCode(
                clientToken: client.token,
                deviceId: store.deviceId,
                userAgent: SpotifyAndroidIdentity.userAgent,
                email: email,
                onCodeChallenge: onCodeChallenge
            )
            save(grant: grant, clientToken: client)
            DiagnosticLog.shared.log("Spotify-Auth", "Email code sign-in succeeded (account=\(grant.username ?? "unknown"))")
        } catch {
            DiagnosticLog.shared.log("Spotify-Auth", "Email code sign-in failed: \(error.localizedDescription)")
            throw error
        }
    }

    /// Signs in with a Spotify email/username and password.
    public func loginWithPassword(
        usernameOrEmail: String,
        password: String,
        onCodeChallenge: @escaping (Int) async throws -> String
    ) async throws {
        DiagnosticLog.shared.log("Spotify-Auth", "Password sign-in started")
        do {
            let client = try await ensureClientToken()
            let grant = try await login5Client.loginWithPassword(
                clientToken: client.token,
                deviceId: store.deviceId,
                userAgent: SpotifyAndroidIdentity.userAgent,
                usernameOrEmail: usernameOrEmail,
                password: password,
                onCodeChallenge: onCodeChallenge
            )
            save(grant: grant, clientToken: client)
            DiagnosticLog.shared.log("Spotify-Auth", "Password sign-in succeeded (account=\(grant.username ?? "unknown"))")
        } catch {
            DiagnosticLog.shared.log("Spotify-Auth", "Password sign-in failed: \(error.localizedDescription)")
            throw error
        }
    }

    public func signOut() {
        withLock {
            cachedClientGrant = nil
            cachedLoginGrant = nil
        }
        store.clearSession()
        DiagnosticLog.shared.log("Spotify-Auth", "Signed out")
    }

    // MARK: - Authorization for API Requests

    /// Returns a valid access token + client token, refreshing the login grant when expired.
    public func ensureAuthorization() async throws -> SpotifyAuthorization {
        if let login = currentLoginGrant(), login.isValid,
           let client = currentClientGrant(), client.isValid {
            return SpotifyAuthorization(accessToken: login.accessToken, clientToken: client.token)
        }
        if let login = currentLoginGrant(), login.isValid {
            let client = try await ensureClientToken()
            return SpotifyAuthorization(accessToken: login.accessToken, clientToken: client.token)
        }
        try await refreshAccessToken()
        guard let login = currentLoginGrant(), login.isValid else {
            throw SpotifyAuthError.notAuthenticated
        }
        let client = try await ensureClientToken()
        return SpotifyAuthorization(accessToken: login.accessToken, clientToken: client.token)
    }

    public func ensureValidToken() async throws -> String {
        try await ensureAuthorization().accessToken
    }

    public func refreshAccessToken() async throws {
        guard let credential = store.storedCredential else {
            throw SpotifyAuthError.notAuthenticated
        }
        let client = try await ensureClientToken()
        withLock { cachedLoginGrant = nil }
        let grant = try await login5Client.restoreWithCredential(
            clientToken: client.token,
            deviceId: store.deviceId,
            userAgent: SpotifyAndroidIdentity.userAgent,
            saved: credential
        )
        save(grant: grant, clientToken: client)
    }

    // MARK: - Private

    private func currentClientGrant() -> SpotifyClientTokenGrant? {
        lock.lock()
        defer { lock.unlock() }
        if let cachedClientGrant, cachedClientGrant.isValid {
            return cachedClientGrant
        }
        if let cached = store.cachedClientToken() {
            let grant = SpotifyClientTokenGrant(token: cached.token, validUntil: cached.expiresAt, domains: [])
            cachedClientGrant = grant
            return grant
        }
        return nil
    }

    private func currentLoginGrant() -> SpotifyLoginGrant? {
        lock.lock()
        defer { lock.unlock() }
        if let cachedLoginGrant, cachedLoginGrant.isValid {
            return cachedLoginGrant
        }
        if let cached = store.cachedAccessGrant() {
            let grant = SpotifyLoginGrant(
                accessToken: cached.token,
                expiresAt: cached.expiresAt,
                credential: nil,
                username: store.username
            )
            cachedLoginGrant = grant
            return grant
        }
        return nil
    }

    private func ensureClientToken() async throws -> SpotifyClientTokenGrant {
        if let existing = currentClientGrant(), existing.isValid {
            return existing
        }
        let grant = try await clientTokenClient.acquire(deviceId: store.deviceId)
        withLock { cachedClientGrant = grant }
        store.saveGrants(
            accessToken: nil,
            accessExpiresAt: nil,
            clientToken: grant.token,
            clientTokenExpiresAt: grant.validUntil,
            credential: nil
        )
        return grant
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func save(grant: SpotifyLoginGrant, clientToken: SpotifyClientTokenGrant) {
        DiagnosticLog.shared.log("Spotify-Auth", "Session saved (account=\(grant.username ?? "unknown"), token valid until \(grant.expiresAt))")
        withLock {
            cachedLoginGrant = grant
            cachedClientGrant = clientToken
        }
        store.saveGrants(
            accessToken: grant.accessToken,
            accessExpiresAt: grant.expiresAt,
            clientToken: clientToken.token,
            clientTokenExpiresAt: clientToken.validUntil,
            credential: grant.credential,
            username: grant.username
        )
    }
}

public enum SpotifyAuthError: Error, LocalizedError {
    case notAuthenticated
    case invalidCredentials
    case invalidVerificationCode
    case noAccount
    case tooManyAttempts
    case rateLimited
    case cancelled
    case unsupportedChallenge
    case protocolRefused
    case server(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "Not connected to Spotify. Sign in first."
        case .invalidCredentials:
            return "Invalid Spotify email, username, or password."
        case .invalidVerificationCode:
            return "Invalid or expired verification code."
        case .noAccount:
            return "No Spotify account found for this email."
        case .tooManyAttempts:
            return "Too many attempts. Please try again later."
        case .rateLimited:
            return "Spotify rate limited this request. Please try again later."
        case .cancelled:
            return "Spotify sign-in was cancelled."
        case .unsupportedChallenge:
            return "Spotify requested an extra verification step that is not supported. Try email code sign-in instead."
        case .protocolRefused:
            return "Spotify rejected the sign-in protocol version. Please try again."
        case .server(let message):
            return message
        case .network(let message):
            return "Network error: \(message)"
        }
    }
}
