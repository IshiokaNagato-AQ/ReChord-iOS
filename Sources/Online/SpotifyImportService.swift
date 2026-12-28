// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

public struct SpotifyTrackReference: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Double
    public let imageURLString: String?
    public let isrc: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Double = 0,
        imageURLString: String? = nil,
        isrc: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.imageURLString = imageURLString
        self.isrc = isrc
    }

    public var imageURL: URL? {
        imageURLString.flatMap(URL.init(string:))
    }

    public var searchQuery: String {
        "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct SpotifyImportResult: Equatable, Sendable {
    public let collectionTitle: String
    public let tracks: [SpotifyTrackReference]

    public init(collectionTitle: String, tracks: [SpotifyTrackReference]) {
        self.collectionTitle = collectionTitle
        self.tracks = tracks
    }
}

public enum SpotifyImportError: Error, LocalizedError {
    case invalidSpotifyURL
    case metadataNotFound
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidSpotifyURL:
            return "Please paste a valid open.spotify.com track, album, or playlist link."
        case .metadataNotFound:
            return "Could not read tracks from that Spotify link (it may be private)."
        case .httpError(let code):
            return "Spotify returned HTTP \(code)."
        }
    }
}

/// Imports public Spotify track, album, or playlist tracklists via Spotify's public embed metadata,
/// then resolves playback through YouTube Music (Spotify audio streams themselves are DRM-protected).
public enum SpotifyImportService {
    public struct ParsedSpotifyLink: Equatable, Sendable {
        public let kind: String // "track", "album", or "playlist"
        public let id: String
    }

    public static func parseSpotifyURL(_ raw: String) -> ParsedSpotifyLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              host == "spotify.com" || host.hasSuffix(".spotify.com")
        else {
            return nil
        }
        let segments = url.pathComponents.filter { $0 != "/" && !$0.hasPrefix("intl-") }
        guard let kindIdx = segments.firstIndex(where: { $0 == "track" || $0 == "album" || $0 == "playlist" }),
              kindIdx + 1 < segments.count
        else {
            return nil
        }
        let id = segments[kindIdx + 1]
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return ParsedSpotifyLink(kind: segments[kindIdx], id: id)
    }

    /// Fetches public tracklist metadata from `https://open.spotify.com/embed/<kind>/<id>`.
    public static func fetchMetadata(for rawURL: String, session: URLSession = .shared) async throws -> SpotifyImportResult {
        guard let parsed = parseSpotifyURL(rawURL),
              let embedURL = URL(string: "https://open.spotify.com/embed/\(parsed.kind)/\(parsed.id)")
        else {
            throw SpotifyImportError.invalidSpotifyURL
        }

        var request = URLRequest(url: embedURL)
        request.timeoutInterval = 15
        request.setValue(YouTubeMusicClient.webUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SpotifyImportError.httpError(http.statusCode)
        }
        guard let html = String(data: data, encoding: .utf8),
              let result = parseEmbedHTML(html)
        else {
            throw SpotifyImportError.metadataNotFound
        }
        return result
    }

    /// Pure parser extracting `__NEXT_DATA__` tracklist from Spotify's public embed HTML (unit tested).
    public static func parseEmbedHTML(_ html: String) -> SpotifyImportResult? {
        guard let markerRange = html.range(of: "id=\"__NEXT_DATA__\""),
              let jsonStartTagEnd = html[markerRange.upperBound...].firstIndex(of: ">")
        else {
            return nil
        }
        let contentStart = html.index(after: jsonStartTagEnd)
        guard let scriptEnd = html[contentStart...].range(of: "</script>") else {
            return nil
        }
        let jsonString = String(html[contentStart..<scriptEnd.lowerBound])
        guard let jsonData = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let state = pageProps["state"] as? [String: Any],
              let dataDict = state["data"] as? [String: Any],
              let entity = dataDict["entity"] as? [String: Any]
        else {
            return nil
        }

        let collectionTitle = (entity["name"] as? String)
            ?? (entity["title"] as? String)
            ?? "Spotify Import"

        // Playlist / Album embeds provide `trackList: [{ title, subtitle, duration }]`.
        if let trackList = entity["trackList"] as? [[String: Any]], !trackList.isEmpty {
            let parsedTracks: [SpotifyTrackReference] = trackList.enumerated().compactMap { idx, item in
                guard let title = item["title"] as? String, !title.isEmpty else { return nil }
                let artist = (item["subtitle"] as? String) ?? ""
                let durationMs = (item["duration"] as? Double) ?? Double((item["duration"] as? Int) ?? 0)
                return SpotifyTrackReference(
                    id: "\(idx)-\(title)",
                    title: title,
                    artist: artist,
                    durationSeconds: durationMs / 1000.0
                )
            }
            if !parsedTracks.isEmpty {
                return SpotifyImportResult(collectionTitle: collectionTitle, tracks: parsedTracks)
            }
        }

        // Single-track embeds provide `name` + `artists: [{ name }]` + `duration`.
        if let trackTitle = entity["name"] as? String, !trackTitle.isEmpty {
            let artists = (entity["artists"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .joined(separator: ", ") ?? ""
            let durationMs = (entity["duration"] as? Double) ?? Double((entity["duration"] as? Int) ?? 0)
            let single = SpotifyTrackReference(
                id: "0-\(trackTitle)",
                title: trackTitle,
                artist: artists,
                durationSeconds: durationMs / 1000.0
            )
            return SpotifyImportResult(collectionTitle: trackTitle, tracks: [single])
        }

        return nil
    }
}
