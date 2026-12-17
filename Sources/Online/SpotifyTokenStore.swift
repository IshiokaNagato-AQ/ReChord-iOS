// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// OAuth2 token storage for Spotify. Tokens live in memory (keychain not added yet to avoid
/// entitlement/provisioning changes; in production this should move to SecItem).
public final class SpotifyTokenStore {
    public static let shared = SpotifyTokenStore()

    private let queue = DispatchQueue(label: "com.rechord.spotify.tokens", qos: .userInitiated)

    private var accessToken: String?
    private var refreshToken: String?
    private var accessTokenExpiry: Date?

    public var isAuthenticated: Bool {
        accessToken != nil && (accessTokenExpiry.map { $0 > Date() } ?? false)
    }

    public var currentAccessToken: String? {
        queue.sync { accessToken }
    }

    public func store(_ accessToken: String, refreshToken: String?, expiresIn seconds: Int) {
        queue.async {
            self.accessToken = accessToken
            self.refreshToken = refreshToken
            self.accessTokenExpiry = Date().addingTimeInterval(TimeInterval(seconds))
        }
    }

    public func clear() {
        queue.async {
            self.accessToken = nil
            self.refreshToken = nil
            self.accessTokenExpiry = nil
        }
    }

    public var currentRefreshToken: String? {
        queue.sync { refreshToken }
    }
}
