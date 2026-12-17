// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// Spotify OAuth2 client credentials flow for authorizing access to a user's Spotify account.
/// Requires a registered Spotify app with a redirect URI configured in the Spotify Developer Dashboard.
public final class SpotifyAuthService {
    public static let shared = SpotifyAuthService()

    // These should be configured in the Spotify Developer Dashboard for your app.
    // Replace with your own values before connecting an account.
    public static let clientId = "YOUR_SPOTIFY_CLIENT_ID"
    public static let redirectURI = "rechord://spotify-callback"
    public static let scopes = "playlist-read-private playlist-read-collaborative user-library-read"

    private let tokenEndpoint = "https://accounts.spotify.com/api/token"
    private let authorizeEndpoint = "https://accounts.spotify.com/authorize"

    public var isAuthenticated: Bool {
        SpotifyTokenStore.shared.isAuthenticated
    }

    /// Builds the Spotify Accounts authorization URL for the authorization code flow.
    public func makeAuthorizationURL(state: String) -> URL? {
        var components = URLComponents(string: authorizeEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "show_dialog", value: "true"),
        ]
        return components?.url
    }

    /// Exchanges an authorization code for an access + refresh token.
    public func exchangeCode(_ code: String) async throws {
        guard let url = URL(string: tokenEndpoint) else {
            throw SpotifyAuthError.invalidTokenEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "client_id": Self.clientId,
        ]
        request.httpBody = body.map { "\($0.key)=\($0.value)" }.joined(separator: "&").data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyAuthError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw SpotifyAuthError.httpError(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyAuthError.invalidResponse
        }
        guard let accessToken = json["access_token"] as? String else {
            throw SpotifyAuthError.invalidResponse
        }
        let refreshToken = json["refresh_token"] as? String
        let expiresIn = (json["expires_in"] as? Int) ?? 3600

        SpotifyTokenStore.shared.store(accessToken, refreshToken: refreshToken, expiresIn: expiresIn)
    }

    /// Refreshes an expired access token using the stored refresh token.
    public func refreshAccessToken() async throws {
        guard let refreshToken = SpotifyTokenStore.shared.currentRefreshToken else {
            throw SpotifyAuthError.notAuthenticated
        }
        guard let url = URL(string: tokenEndpoint) else {
            throw SpotifyAuthError.invalidTokenEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.clientId,
        ]
        request.httpBody = body.map { "\($0.key)=\($0.value)" }.joined(separator: "&").data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyAuthError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw SpotifyAuthError.httpError(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyAuthError.invalidResponse
        }
        guard let accessToken = json["access_token"] as? String else {
            throw SpotifyAuthError.invalidResponse
        }
        let newRefreshToken = json["refresh_token"] as? String ?? refreshToken
        let expiresIn = (json["expires_in"] as? Int) ?? 3600

        SpotifyTokenStore.shared.store(accessToken, refreshToken: newRefreshToken, expiresIn: expiresIn)
    }

    /// Clears stored tokens (logout).
    public func signOut() {
        SpotifyTokenStore.shared.clear()
    }

    /// Ensures a valid access token is available, refreshing if needed.
    public func ensureValidToken() async throws -> String {
        if SpotifyTokenStore.shared.isAuthenticated,
           let token = SpotifyTokenStore.shared.currentAccessToken {
            return token
        }
        try await refreshAccessToken()
        guard let token = SpotifyTokenStore.shared.currentAccessToken else {
            throw SpotifyAuthError.notAuthenticated
        }
        return token
    }
}

public enum SpotifyAuthError: Error, LocalizedError {
    case notAuthenticated
    case invalidTokenEndpoint
    case invalidResponse
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "Not authenticated with Spotify. Connect your account first."
        case .invalidTokenEndpoint:
            return "Invalid Spotify token endpoint."
        case .invalidResponse:
            return "Spotify returned an invalid response."
        case .httpError(let code):
            return "Spotify auth request failed (HTTP \(code))."
        }
    }
}
