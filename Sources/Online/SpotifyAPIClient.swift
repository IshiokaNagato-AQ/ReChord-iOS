// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import UIKit

/// Authenticated Spotify client for reading the user's profile, playlists, and liked songs.
/// Uses the native login5 access token with Android client headers (no developer app required).
/// Tries the public Web API first and falls back to Spotify's internal spclient endpoints
/// (ported from YumaPlayer) when the Web API rejects the login token.
public final class SpotifyAPIClient {
    public static let shared = SpotifyAPIClient()

    private let baseURL = "https://api.spotify.com/v1"
    private let session: URLSession
    private let spclient = SpotifySpclientLibrary.shared

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Profile

    /// Fetches the current user's profile (display name and avatar).
    public func fetchCurrentUser() async throws -> SpotifyUserProfile {
        do {
            return try await fetchCurrentUserREST()
        } catch {
            DiagnosticLog.shared.log("Spotify-API", "Profile REST failed: \(error.localizedDescription); trying spclient")
            if let username = spclientUsername(),
               let profile = try? await spclient.profile(username: username) {
                DiagnosticLog.shared.log("Spotify-API", "Profile loaded via spclient")
                return profile
            }
            throw error
        }
    }

    private func fetchCurrentUserREST() async throws -> SpotifyUserProfile {
        guard let url = URL(string: "\(baseURL)/me") else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyAPIError.invalidResponse
        }
        return SpotifyUserProfile(json: root)
    }

    // MARK: - Playlists

    /// Fetches the current user's playlists, following pagination up to `maxPlaylists`.
    public func fetchUserPlaylists(maxPlaylists: Int = 200) async throws -> [SpotifyPlaylist] {
        do {
            return try await fetchUserPlaylistsREST(maxPlaylists: maxPlaylists)
        } catch {
            DiagnosticLog.shared.log("Spotify-API", "Playlists REST failed: \(error.localizedDescription); trying spclient")
            if let username = spclientUsername() {
                do {
                    let result = try await spclient.userPlaylists(username: username, maxPlaylists: maxPlaylists)
                    DiagnosticLog.shared.log("Spotify-API", "Playlists loaded via spclient: \(result.count)")
                    return result
                } catch {
                    DiagnosticLog.shared.log("Spotify-API", "Playlists spclient failed: \(error.localizedDescription)")
                    // Fall through and report the original Web API error.
                }
            }
            throw error
        }
    }

    private func fetchUserPlaylistsREST(maxPlaylists: Int) async throws -> [SpotifyPlaylist] {
        let pageSize = 50
        var all: [SpotifyPlaylist] = []
        var offset = 0
        while all.count < maxPlaylists {
            var components = URLComponents(string: "\(baseURL)/me/playlists")
            components?.queryItems = [
                URLQueryItem(name: "limit", value: String(pageSize)),
                URLQueryItem(name: "offset", value: String(offset)),
            ]
            guard let url = components?.url else {
                throw SpotifyAPIError.invalidURL
            }
            let data = try await authenticatedGet(url: url)
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = root["items"] as? [[String: Any]]
            else {
                throw SpotifyAPIError.invalidResponse
            }
            all.append(contentsOf: items.compactMap { SpotifyPlaylist(json: $0) })
            guard items.count == pageSize, root["next"] is String else { break }
            offset += pageSize
        }
        return Array(all.prefix(maxPlaylists))
    }

    /// Fetches a page of tracks from a playlist.
    /// Tries the public Web API first, then Spotify's internal playlist endpoint.
    public func fetchPlaylistTracks(
        playlistId: String,
        limit: Int = 50,
        offset: Int = 0
    ) async throws -> [SpotifyTrackReference] {
        do {
            return try await fetchPlaylistTracksREST(playlistId: playlistId, limit: limit, offset: offset)
        } catch {
            DiagnosticLog.shared.log("Spotify-API", "Playlist tracks REST failed (\(playlistId)): \(error.localizedDescription); trying spclient")
            do {
                let tracks = try await spclient.playlistTracks(playlistId: playlistId, limit: limit, offset: offset)
                DiagnosticLog.shared.log("Spotify-API", "Playlist tracks loaded via spclient: \(tracks.count)")
                return tracks
            } catch {
                DiagnosticLog.shared.log("Spotify-API", "Playlist tracks spclient failed: \(error.localizedDescription)")
                throw error
            }
        }
    }

    private func fetchPlaylistTracksREST(
        playlistId: String,
        limit: Int,
        offset: Int
    ) async throws -> [SpotifyTrackReference] {
        do {
            return try await fetchPlaylistPage(
                endpoint: "items",
                trackKey: "item",
                playlistId: playlistId,
                limit: limit,
                offset: offset
            )
        } catch SpotifyAPIError.httpError(let code) where code == 400 || code == 403 || code == 404 {
            return try await fetchPlaylistPage(
                endpoint: "tracks",
                trackKey: "track",
                playlistId: playlistId,
                limit: limit,
                offset: offset
            )
        }
    }

    /// Fetches all tracks from a playlist, following pagination up to `maxTracks`.
    public func fetchAllPlaylistTracks(playlistId: String, maxTracks: Int = 500) async throws -> [SpotifyTrackReference] {
        var allTracks: [SpotifyTrackReference] = []
        var offset = 0
        let pageSize = 50
        while offset < maxTracks {
            let page = try await fetchPlaylistTracks(playlistId: playlistId, limit: pageSize, offset: offset)
            allTracks.append(contentsOf: page)
            if page.count < pageSize { break }
            offset += pageSize
        }
        return Array(allTracks.prefix(maxTracks))
    }

    // MARK: - Liked Songs

    /// Fetches a page of the user's Liked Songs.
    /// Tries the public Web API first, then Spotify's internal collection endpoint.
    public func fetchSavedTracks(limit: Int = 50, offset: Int = 0) async throws -> [SpotifyTrackReference] {
        do {
            return try await fetchSavedTracksREST(limit: limit, offset: offset)
        } catch {
            DiagnosticLog.shared.log("Spotify-API", "Liked Songs REST failed: \(error.localizedDescription); trying spclient")
            if let username = spclientUsername() {
                do {
                    let tracks = try await spclient.savedTracks(username: username, limit: limit, offset: offset)
                    DiagnosticLog.shared.log("Spotify-API", "Liked Songs loaded via spclient: \(tracks.count)")
                    return tracks
                } catch {
                    DiagnosticLog.shared.log("Spotify-API", "Liked Songs spclient failed: \(error.localizedDescription)")
                    // Fall through and report the original Web API error.
                }
            }
            throw error
        }
    }

    private func fetchSavedTracksREST(limit: Int, offset: Int) async throws -> [SpotifyTrackReference] {
        var components = URLComponents(string: "\(baseURL)/me/tracks")
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(min(limit, 50))),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        guard let url = components?.url else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]]
        else {
            throw SpotifyAPIError.invalidResponse
        }
        return items.enumerated().compactMap { index, item in
            guard let track = (item["track"] as? [String: Any]) ?? (item["item"] as? [String: Any]) else {
                return nil
            }
            return Self.parseTrack(track, idPrefix: "liked", index: offset + index)
        }
    }

    /// Total number of Liked Songs for the user.
    public func fetchSavedTrackCount() async throws -> Int {
        do {
            return try await fetchSavedTrackCountREST()
        } catch {
            DiagnosticLog.shared.log("Spotify-API", "Liked Songs count REST failed: \(error.localizedDescription); trying spclient")
            if let username = spclientUsername() {
                do {
                    let uris = try await spclient.savedTrackURIs(username: username)
                    let count = uris.filter { $0.hasPrefix("spotify:track:") }.count
                    DiagnosticLog.shared.log("Spotify-API", "Liked Songs count loaded via spclient: \(count)")
                    return count
                } catch {
                    DiagnosticLog.shared.log("Spotify-API", "Liked Songs count spclient failed: \(error.localizedDescription)")
                    // Fall through and report the original Web API error.
                }
            }
            throw error
        }
    }

    private func fetchSavedTrackCountREST() async throws -> Int {
        guard let url = URL(string: "\(baseURL)/me/tracks?limit=1") else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyAPIError.invalidResponse
        }
        return (root["total"] as? Int) ?? 0
    }

    /// Fetches all Liked Songs, following pagination up to `maxTracks`.
    public func fetchAllSavedTracks(maxTracks: Int = 500) async throws -> [SpotifyTrackReference] {
        do {
            var allTracks: [SpotifyTrackReference] = []
            var offset = 0
            let pageSize = 50
            while offset < maxTracks {
                let page = try await fetchSavedTracksREST(limit: pageSize, offset: offset)
                allTracks.append(contentsOf: page)
                if page.count < pageSize { break }
                offset += pageSize
            }
            return Array(allTracks.prefix(maxTracks))
        } catch {
            DiagnosticLog.shared.log("Spotify-API", "All Liked Songs REST failed: \(error.localizedDescription); trying spclient")
            if let username = spclientUsername() {
                do {
                    let tracks = try await spclient.hydratedSavedTracks(username: username, maxTracks: maxTracks)
                    DiagnosticLog.shared.log("Spotify-API", "All Liked Songs loaded via spclient: \(tracks.count)")
                    return tracks
                } catch {
                    DiagnosticLog.shared.log("Spotify-API", "All Liked Songs spclient failed: \(error.localizedDescription)")
                    // Fall through and report the original Web API error.
                }
            }
            throw error
        }
    }

    // MARK: - Web API Helpers

    private func fetchPlaylistPage(
        endpoint: String,
        trackKey: String,
        playlistId: String,
        limit: Int,
        offset: Int
    ) async throws -> [SpotifyTrackReference] {
        let fields = "items(\(trackKey)(name,artists(name),duration_ms,album(images))),next"
        var components = URLComponents(string: "\(baseURL)/playlists/\(playlistId)/\(endpoint)")
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(min(limit, 50))),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "fields", value: fields),
        ]
        guard let url = components?.url else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await authenticatedGet(url: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]]
        else {
            throw SpotifyAPIError.invalidResponse
        }
        return items.enumerated().compactMap { index, item in
            let track = (item["item"] as? [String: Any]) ?? (item["track"] as? [String: Any])
            guard let track else { return nil }
            return Self.parseTrack(track, idPrefix: playlistId, index: offset + index)
        }
    }

    private static func parseTrack(_ track: [String: Any], idPrefix: String, index: Int) -> SpotifyTrackReference? {
        guard let name = track["name"] as? String, !name.isEmpty else { return nil }
        let artists = (track["artists"] as? [[String: Any]])?
            .compactMap { $0["name"] as? String }
            .joined(separator: ", ") ?? ""
        let durationMs = (track["duration_ms"] as? Int) ?? 0
        let albumImages = (track["album"] as? [String: Any])?["images"] as? [[String: Any]]
        let artworkURL = albumImages?.compactMap { $0["url"] as? String }.first
        return SpotifyTrackReference(
            id: "\(idPrefix)-\(index)-\(name)",
            title: name,
            artist: artists,
            durationSeconds: Double(durationMs) / 1000.0,
            artworkURLString: artworkURL
        )
    }

    private func spclientUsername() -> String? {
        let name = SpotifyAuthService.shared.accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func authenticatedGet(url: URL) async throws -> Data {
        let authorization = try await SpotifyAuthService.shared.ensureAuthorization()
        let (data, response) = try await sendGet(url: url, authorization: authorization)
        guard let http = response as? HTTPURLResponse else {
            DiagnosticLog.shared.log("Spotify-API", "GET \(url.path): no HTTP response")
            return data
        }
        if http.statusCode == 401 {
            DiagnosticLog.shared.log("Spotify-API", "GET \(url.path) HTTP 401; refreshing token")
            do {
                try await SpotifyAuthService.shared.refreshAccessToken()
            } catch {
                throw SpotifyAPIError.unauthorized
            }
            let refreshed = try await SpotifyAuthService.shared.ensureAuthorization()
            let (retryData, retryResponse) = try await sendGet(url: url, authorization: refreshed)
            if let retryHTTP = retryResponse as? HTTPURLResponse,
               !(200...299).contains(retryHTTP.statusCode) {
                DiagnosticLog.shared.log("Spotify-API", "GET \(url.path) retry HTTP \(retryHTTP.statusCode)")
                if retryHTTP.statusCode == 401 {
                    throw SpotifyAPIError.unauthorized
                }
                throw SpotifyAPIError.httpError(retryHTTP.statusCode)
            }
            DiagnosticLog.shared.log("Spotify-API", "GET \(url.path) HTTP \((retryResponse as? HTTPURLResponse)?.statusCode ?? 0) after refresh")
            return retryData
        }
        if !(200...299).contains(http.statusCode) {
            DiagnosticLog.shared.log("Spotify-API", "GET \(url.path) HTTP \(http.statusCode)")
            throw SpotifyAPIError.httpError(http.statusCode)
        }
        DiagnosticLog.shared.log("Spotify-API", "GET \(url.path) HTTP \(http.statusCode) (\(data.count) bytes)")
        return data
    }

    private func sendGet(url: URL, authorization: SpotifyAuthorization) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(authorization.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(authorization.clientToken, forHTTPHeaderField: "client-token")
        request.setValue(SpotifyAndroidIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(SpotifyAndroidIdentity.platform, forHTTPHeaderField: "App-Platform")
        request.setValue(SpotifyAndroidIdentity.clientVersion, forHTTPHeaderField: "Spotify-App-Version")
        request.setValue(SpotifyAndroidIdentity.clientId, forHTTPHeaderField: "X-Client-Id")
        request.setValue(Locale.current.identifier.replacingOccurrences(of: "_", with: "-"), forHTTPHeaderField: "Accept-Language")
        return try await session.data(for: request)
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
    public var artworkImage: UIImage? { nil }

    public init(
        id: String,
        name: String,
        description: String? = nil,
        trackCount: Int = 0,
        owner: String = "",
        isCollaborative: Bool = false,
        artworkURLString: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.trackCount = trackCount
        self.owner = owner
        self.isCollaborative = isCollaborative
        self.artworkURLString = artworkURLString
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
        let images = json["images"] as? [[String: Any]]
        self.artworkURLString = images?.compactMap { $0["url"] as? String }.first
    }
}

public struct SpotifyUserProfile: Sendable {
    public let id: String
    public let displayName: String?
    public let email: String?
    public let country: String?
    public let product: String?
    public let avatarURLString: String?

    init(id: String, displayName: String?, avatarURLString: String?) {
        self.id = id
        self.displayName = displayName
        self.email = nil
        self.country = nil
        self.product = nil
        self.avatarURLString = avatarURLString
    }

    init(json: [String: Any]) {
        self.id = json["id"] as? String ?? ""
        self.displayName = json["display_name"] as? String
        self.email = json["email"] as? String
        self.country = json["country"] as? String
        self.product = json["product"] as? String
        let images = json["images"] as? [[String: Any]]
        self.avatarURLString = images?.compactMap { $0["url"] as? String }.first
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
            return "Spotify authorization failed. Sign in again."
        case .httpError(let code):
            return "Spotify API request failed (HTTP \(code))."
        }
    }
}
