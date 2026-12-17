// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// Authenticated Spotify Web API client for reading the user's playlists and tracks.
public final class SpotifyAPIClient {
    public static let shared = SpotifyAPIClient()

    private let baseURL = "https://api.spotify.com/v1"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches the current user's playlists (requires `playlist-read-private` scope).
    public func fetchUserPlaylists(limit: Int = 50) async throws -> [SpotifyPlaylist] {
        let token = try await SpotifyAuthService.shared.ensureValidToken()
        var components = URLComponents(string: "\(baseURL)/me/playlists")
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components?.url else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url, token: token)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]]
        else {
            throw SpotifyAPIError.invalidResponse
        }
        return items.compactMap { SpotifyPlaylist(json: $0) }
    }

    /// Fetches tracks from a playlist (paginated).
    public func fetchPlaylistTracks(playlistId: String, limit: Int = 100, offset: Int = 0) async throws -> [SpotifyTrackReference] {
        let token = try await SpotifyAuthService.shared.ensureValidToken()
        var components = URLComponents(string: "\(baseURL)/playlists/\(playlistId)/tracks")
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "fields", value: "items(track(name,artists(name),duration_ms)),next"),
        ]
        guard let url = components?.url else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url, token: token)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]]
        else {
            throw SpotifyAPIError.invalidResponse
        }
        return items.compactMap { item in
            guard let track = item["track"] as? [String: Any],
                  let name = track["name"] as? String, !name.isEmpty
            else { return nil }
            let artists = (track["artists"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .joined(separator: ", ") ?? ""
            let durationMs = (track["duration_ms"] as? Int) ?? 0
            return SpotifyTrackReference(
                id: "\(playlistId)-\(name)",
                title: name,
                artist: artists,
                durationSeconds: Double(durationMs) / 1000.0
            )
        }
    }

    /// Fetches all tracks from a playlist, following pagination up to `maxTracks`.
    public func fetchAllPlaylistTracks(playlistId: String, maxTracks: Int = 500) async throws -> [SpotifyTrackReference] {
        var allTracks: [SpotifyTrackReference] = []
        var offset = 0
        let pageSize = 100
        while offset < maxTracks {
            let page = try await fetchPlaylistTracks(playlistId: playlistId, limit: pageSize, offset: offset)
            allTracks.append(contentsOf: page)
            if page.count < pageSize { break }
            offset += pageSize
        }
        return Array(allTracks.prefix(maxTracks))
    }

    /// Fetches the current user's profile (requires `user-read-private` scope for email, but basic profile works with public scope).
    public func fetchCurrentUser() async throws -> SpotifyUserProfile {
        let token = try await SpotifyAuthService.shared.ensureValidToken()
        guard let url = URL(string: "\(baseURL)/me") else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url, token: token)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyAPIError.invalidResponse
        }
        return SpotifyUserProfile(json: root)
    }

    // MARK: - Private

    private func authenticatedGet(url: URL, token: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 {
                // Token expired; try once refresh then retry.
                try await SpotifyAuthService.shared.refreshAccessToken()
                guard let newToken = SpotifyTokenStore.shared.currentAccessToken else {
                    throw SpotifyAPIError.unauthorized
                }
                var retry = URLRequest(url: url)
                retry.httpMethod = "GET"
                retry.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
                retry.timeoutInterval = 15
                let (retryData, retryResponse) = try await session.data(for: retry)
                if let retryHTTP = retryResponse as? HTTPURLResponse,
                   !(200...299).contains(retryHTTP.statusCode) {
                    throw SpotifyAPIError.httpError(retryHTTP.statusCode)
                }
                return retryData
            }
            if !(200...299).contains(http.statusCode) {
                throw SpotifyAPIError.httpError(http.statusCode)
            }
        }
        return data
    }
}

public struct SpotifyPlaylist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let trackCount: Int
    public let owner: String
    public let isCollaborative: Bool
    public let artworkURLString: String?
    public let artworkImage: UIImage? { nil }

    public init(id: String, name: String, description: String? = nil, trackCount: Int = 0, owner: String = "", isCollaborative: Bool = false) {
        self.id = id
        self.name = name
        self.description = description
        self.trackCount = trackCount
        self.owner = owner
        self.isCollaborative = isCollaborative
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty,
              let name = json["name"] as? String
        else { return nil }
        self.id = id
        self.name = name
        self.description = json["description"] as? String
        self.trackCount = (json["tracks"] as? [String: Any])?["total"] as? Int ?? 0
        self.owner = (json["owner"] as? [String: Any])?["display_name"] as? String ?? ""
        self.isCollaborative = json["collaborative"] as? Bool ?? false
    }
}

public struct SpotifyUserProfile: Sendable {
    public let id: String
    public let displayName: String?
    public let email: String?
    public let country: String?
    public let product: String?

    init(json: [String: Any]) {
        self.id = json["id"] as? String ?? ""
        self.displayName = json["display_name"] as? String
        self.email = json["email"] as? String
        self.country = json["country"] as? String
        self.product = json["product"] as? String
    }
}

public enum SpotifyAPIError: Error, LocalizedError {
    case invalidURL
    case invalidResponse
    case unauthorized
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid Spotify API URL."
        case .invalidResponse:
            return "Spotify API returned an invalid response."
        case .unauthorized:
            return "Spotify authorization failed. Reconnect your account."
        case .httpError(let code):
            return "Spotify API request failed (HTTP \(code))."
        }
    }
}
