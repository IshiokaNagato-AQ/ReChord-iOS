// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Security

/// Keychain-backed Spotify session storage.
/// Holds the login5 access grant, the Android client token, and the login5 credential used for restore.
public final class SpotifyTokenStore: @unchecked Sendable {
    public static let shared = SpotifyTokenStore()

    private let service = "com.rechord.ios.spotify"
    private let account = "session"
    private let lock = NSLock()

    private struct StoredSession: Codable {
        var accessToken: String?
        var accessExpiresAt: Date?
        var clientToken: String?
        var clientTokenExpiresAt: Date?
        var username: String?
        var credentialUsername: String?
        var credentialData: Data?
        var deviceId: String?
    }

    private var session = StoredSession()

    private init() {
        lock.lock()
        defer { lock.unlock() }
        if let loaded = loadSession() {
            session = loaded
        }
        if session.deviceId == nil || session.deviceId?.isEmpty == true {
            session.deviceId = UUID().uuidString
            persistLocked()
        }
    }

    public var deviceId: String {
        withLock {
            if let existing = session.deviceId, !existing.isEmpty {
                return existing
            }
            let generated = UUID().uuidString
            session.deviceId = generated
            persistLocked()
            return generated
        }
    }

    public var credentialUsername: String? {
        withLock { session.credentialUsername }
    }

    /// Spotify username returned by login5 (used for internal spclient paths).
    public var username: String? {
        withLock {
            if let username = session.username, !username.isEmpty { return username }
            return session.credentialUsername
        }
    }

    public var hasCredential: Bool {
        withLock {
            session.credentialUsername != nil && session.credentialData != nil
        }
    }

    public var storedCredential: SpotifyStoredCredential? {
        withLock {
            guard let username = session.credentialUsername,
                  let data = session.credentialData,
                  !username.isEmpty,
                  !data.isEmpty
            else {
                return nil
            }
            return SpotifyStoredCredential(username: username, bytes: data)
        }
    }

    public var validAccessToken: String? {
        withLock {
            guard let token = session.accessToken,
                  let expiry = session.accessExpiresAt,
                  expiry.timeIntervalSinceNow > 0
            else {
                return nil
            }
            return token
        }
    }

    public func cachedAccessGrant() -> (token: String, expiresAt: Date)? {
        withLock {
            guard let token = session.accessToken, let expiry = session.accessExpiresAt else { return nil }
            return (token, expiry)
        }
    }

    public func cachedClientToken() -> (token: String, expiresAt: Date)? {
        withLock {
            guard let token = session.clientToken, let expiry = session.clientTokenExpiresAt else { return nil }
            return (token, expiry)
        }
    }

    public func saveGrants(
        accessToken: String?,
        accessExpiresAt: Date?,
        clientToken: String?,
        clientTokenExpiresAt: Date?,
        credential: SpotifyStoredCredential?,
        username: String? = nil
    ) {
        withLock {
            if let username, !username.isEmpty {
                session.username = username
            }
            if let accessToken {
                session.accessToken = accessToken
            }
            if let accessExpiresAt {
                session.accessExpiresAt = accessExpiresAt
            }
            if let clientToken {
                session.clientToken = clientToken
            }
            if let clientTokenExpiresAt {
                session.clientTokenExpiresAt = clientTokenExpiresAt
            }
            if let credential {
                session.credentialUsername = credential.username
                session.credentialData = credential.bytes
            }
            persistLocked()
        }
    }

    /// Clears tokens and credential (logout), but keeps the device ID.
    public func clearSession() {
        withLock {
            let deviceId = session.deviceId
            session = StoredSession(deviceId: deviceId)
            persistLocked()
        }
    }

    // MARK: - Private

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private func loadSession() -> StoredSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else {
            return nil
        }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }
}
