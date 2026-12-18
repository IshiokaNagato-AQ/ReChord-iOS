// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Internal Spotify library endpoints (rootlist, collection v2, extended metadata)
// adapted to Swift from YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Foundation

/// Reads the user's playlists, playlist tracks, and Liked Songs through Spotify's internal
/// spclient endpoints. Used as a fallback when the public Web API rejects the login token.
final class SpotifySpclientLibrary {
    static let shared = SpotifySpclientLibrary()

    private let client = SpotifySpclientClient.shared
    private let collectionContentType = "application/vnd.collection-v2.spotify.proto"
    private let decorate = "revision,attributes,length,owner,capabilities,status_code"
    private let collectionPageSize = 300
    private let metadataBatchSize = 40

    // MARK: - Profile

    func profile(username: String) async throws -> SpotifyUserProfile {
        let data = try await client.getBytes(
            pathWithQuery: "user-profile-view/v3/profile/\(Self.encodePath(username))?playlist_limit=0&artist_limit=0",
            accept: "application/json"
        )
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SpotifyUserProfile(id: username, displayName: nil, avatarURLString: nil)
        }
        let profile = (root["profile"] as? [String: Any]) ?? root
        let displayName = (profile["display_name"] as? String)
            ?? (profile["displayName"] as? String)
            ?? (profile["name"] as? String)
        return SpotifyUserProfile(
            id: username,
            displayName: displayName,
            avatarURLString: Self.profileAvatar(profile)
        )
    }

    // MARK: - Playlists

    func userPlaylists(username: String, maxPlaylists: Int) async throws -> [SpotifyPlaylist] {
        let encodedUser = Self.encodePath(username)
        var result: [SpotifyPlaylist] = []
        var offset = 0
        let pageLength = 300
        var pages = 0
        while result.count < maxPlaylists && pages < 20 {
            pages += 1
            let path = "playlist/v2/user/\(encodedUser)/rootlist"
                + "?decorate=\(decorate)&from=\(offset)&length=\(pageLength)"
            let bytes = try await client.getBytes(pathWithQuery: path, accept: "application/x-protobuf")
            let response = SpotifyProto(bytes)
            let contents = response.message(field: 5)
            let items = contents?.messages(field: 3) ?? []
            let metadata = contents?.messages(field: 4) ?? []
            if items.isEmpty { break }

            for (index, item) in items.enumerated() {
                guard let rawUri = item.text(field: 1),
                      let uri = Self.canonicalMusicUri(rawUri),
                      uri.hasPrefix("spotify:playlist:")
                else { continue }
                let info = index < metadata.count ? metadata[index] : nil
                let status = info?.sint32(field: 9) ?? 0
                if (400...599).contains(status) { continue }
                let attrs = info?.message(field: 2)
                let name = Self.nonBlank(attrs?.text(field: 1)) ?? "Playlist"
                let description = Self.nonBlank(attrs?.text(field: 2))
                let artwork = Self.playlistImage(attrs: attrs)
                let ownerId = info?.text(field: 5) ?? ""
                let trackCount = info?.number(field: 3) ?? 0
                let id = uri.components(separatedBy: ":").last ?? uri
                result.append(SpotifyPlaylist(
                    id: id,
                    name: name,
                    description: description,
                    trackCount: trackCount,
                    owner: ownerId,
                    isCollaborative: false,
                    artworkURLString: artwork
                ))
            }

            let total = response.number(field: 2) ?? (offset + items.count)
            offset += items.count
            if offset >= total || items.count < pageLength { break }
        }
        return Array(result.prefix(maxPlaylists))
    }

    func playlistTracks(playlistId: String, limit: Int, offset: Int) async throws -> [SpotifyTrackReference] {
        let cleanId = (playlistId.components(separatedBy: ":").last ?? playlistId)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeOffset = max(0, offset)
        let safeLimit = max(1, limit)
        let path = "playlist/v2/playlist/\(cleanId)"
            + "?decorate=\(decorate)&from=\(safeOffset)&length=\(safeLimit)"
        let bytes = try await client.getBytes(pathWithQuery: path, accept: "application/x-protobuf")
        let list = SpotifyProto(bytes)
        let rows = list.message(field: 5)?.messages(field: 3) ?? []

        var uris: [String] = []
        for row in rows.prefix(safeLimit) {
            guard let rawUri = row.text(field: 1),
                  let canonical = Self.canonicalMusicUri(rawUri),
                  canonical.hasPrefix("spotify:track:")
            else { continue }
            uris.append(canonical)
        }
        let hydrated = try await hydrateTracks(uris: uris)
        var refs: [SpotifyTrackReference] = []
        for (index, uri) in uris.enumerated() {
            guard let track = hydrated[uri] else { continue }
            refs.append(SpotifyTrackReference(
                id: "\(cleanId)-\(safeOffset + index)-\(track.title)",
                title: track.title,
                artist: track.artist,
                durationSeconds: track.durationSeconds,
                artworkURLString: track.artworkURLString
            ))
        }
        return refs
    }

    // MARK: - Liked Songs

    func savedTrackURIs(username: String) async throws -> [String] {
        var found: [String] = []
        var addedAt: [String: Int] = [:]
        var token = ""
        var seenTokens: Set<String> = []
        var pages = 0
        while pages < 40 {
            pages += 1
            if !seenTokens.insert(token).inserted { break }
            let body = buildProto { writer in
                writer.writeString(field: 1, username)
                writer.writeString(field: 2, "collection")
                writer.writeString(field: 3, token)
                writer.writeInt32(field: 4, collectionPageSize)
            }
            let response = try await client.postBytes(
                pathWithQuery: "collection/v2/paging",
                body: body,
                contentType: collectionContentType,
                accept: collectionContentType
            )
            let proto = SpotifyProto(response)
            for item in proto.messages(field: 1) {
                guard let rawUri = item.text(field: 1),
                      let uri = Self.canonicalMusicUri(rawUri)
                else { continue }
                if item.number(field: 3) == 1 {
                    addedAt.removeValue(forKey: uri)
                } else {
                    if addedAt[uri] == nil { found.append(uri) }
                    addedAt[uri] = item.number(field: 2) ?? 0
                }
            }
            guard let next = proto.text(field: 2), !next.isEmpty else { break }
            token = next
        }
        return found
            .filter { addedAt[$0] != nil }
            .sorted { (addedAt[$0] ?? 0) > (addedAt[$1] ?? 0) }
    }

    func savedTracks(username: String, limit: Int, offset: Int) async throws -> [SpotifyTrackReference] {
        let trackURIs = try await savedTrackURIs(username: username)
            .filter { $0.hasPrefix("spotify:track:") }
        let safeOffset = max(0, offset)
        let page = safeOffset >= trackURIs.count
            ? []
            : Array(trackURIs.dropFirst(safeOffset).prefix(max(0, limit)))
        let hydrated = try await hydrateTracks(uris: page)
        var refs: [SpotifyTrackReference] = []
        for (index, uri) in page.enumerated() {
            guard let track = hydrated[uri] else { continue }
            refs.append(SpotifyTrackReference(
                id: "liked-\(safeOffset + index)-\(track.title)",
                title: track.title,
                artist: track.artist,
                durationSeconds: track.durationSeconds,
                artworkURLString: track.artworkURLString
            ))
        }
        return refs
    }

    func hydratedSavedTracks(username: String, maxTracks: Int) async throws -> [SpotifyTrackReference] {
        let trackURIs = try await savedTrackURIs(username: username)
            .filter { $0.hasPrefix("spotify:track:") }
        let page = Array(trackURIs.prefix(max(0, maxTracks)))
        let hydrated = try await hydrateTracks(uris: page)
        var refs: [SpotifyTrackReference] = []
        for (index, uri) in page.enumerated() {
            guard let track = hydrated[uri] else { continue }
            refs.append(SpotifyTrackReference(
                id: "liked-\(index)-\(track.title)",
                title: track.title,
                artist: track.artist,
                durationSeconds: track.durationSeconds,
                artworkURLString: track.artworkURLString
            ))
        }
        return refs
    }

    // MARK: - Metadata Hydration

    func hydrateTracks(uris: [String]) async throws -> [String: SpotifyTrackReference] {
        let trackURIs = uris.filter { $0.hasPrefix("spotify:track:") }
        let raw = try await fetchMetadata(uris: trackURIs)
        var result: [String: SpotifyTrackReference] = [:]
        for (uri, bytes) in raw {
            if let ref = Self.decodeMetadataTrack(SpotifyProto(bytes), fallbackURI: uri) {
                result[uri] = ref
            }
        }
        return result
    }

    private func fetchMetadata(uris: [String]) async throws -> [String: Data] {
        var seen: Set<String> = []
        var valid: [String] = []
        for uri in uris {
            guard let canonical = Self.canonicalMusicUri(uri),
                  Self.metadataKind(canonical) != nil,
                  seen.insert(canonical).inserted
            else { continue }
            valid.append(canonical)
        }
        if valid.isEmpty { return [:] }

        var result: [String: Data] = [:]
        var index = 0
        while index < valid.count {
            let chunk = Array(valid[index..<min(index + metadataBatchSize, valid.count)])
            let body = buildProto { writer in
                for uri in chunk {
                    guard let kind = Self.metadataKind(uri) else { continue }
                    writer.writeBytes(field: 2, buildProto { entry in
                        entry.writeString(field: 1, uri)
                        entry.writeBytes(field: 2, buildProto { selector in
                            selector.writeEnum(field: 1, kind)
                        })
                    })
                }
            }
            let response = try await client.postBytes(
                pathWithQuery: "extended-metadata/v0/extended-metadata",
                body: body,
                contentType: "application/x-protobuf",
                accept: "application/x-protobuf"
            )
            let decoded = Self.decodeMetadataMap(response)
            for (uri, bytes) in decoded {
                result[uri] = bytes
            }
            index += metadataBatchSize
        }
        return result
    }

    // MARK: - Protobuf Decoding

    static func decodeMetadataMap(_ response: Data) -> [String: Data] {
        var result: [String: Data] = [:]
        let root = SpotifyProto(response)
        for array in root.messages(field: 2) {
            let providerStatus = array.message(field: 1)?.number(field: 1) ?? 0
            if providerStatus != 0 && providerStatus != 200 { continue }
            for data in array.messages(field: 3) {
                let status = data.message(field: 1)?.number(field: 1) ?? 0
                if status != 0 && status != 200 { continue }
                guard let rawUri = data.text(field: 2),
                      let uri = canonicalMusicUri(rawUri),
                      let value = data.message(field: 3)?.bytes(field: 2)
                else { continue }
                result[uri] = value
            }
        }
        return result
    }

    static func decodeMetadataTrack(_ track: SpotifyProto, fallbackURI: String) -> SpotifyTrackReference? {
        guard let name = nonBlank(track.text(field: 2)) else { return nil }
        let uri = track.bytes(field: 1).flatMap { gidUri(kind: "track", gid: $0) } ?? fallbackURI
        let id = uri.components(separatedBy: ":").last ?? uri
        let artists = track.messages(field: 4)
            .compactMap { nonBlank($0.text(field: 2)) }
            .joined(separator: ", ")
        let durationMs = max(0, track.sint32(field: 7) ?? 0)
        var artwork: String?
        if let album = track.message(field: 3) {
            var images = album.message(field: 17)?.messages(field: 1) ?? []
            images.append(contentsOf: album.messages(field: 9))
            artwork = largestImage(images)
        }
        return SpotifyTrackReference(
            id: id,
            title: name,
            artist: artists,
            durationSeconds: Double(durationMs) / 1000.0,
            artworkURLString: artwork
        )
    }

    // MARK: - Helpers

    static func canonicalMusicUri(_ value: String) -> String? {
        let pieces = value.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ":")
        let kind: String
        let id: String
        if pieces.count == 3, pieces[0] == "spotify" {
            kind = pieces[1]
            id = pieces[2]
        } else if pieces.count == 5, pieces[0] == "spotify", pieces[1] == "user", pieces[3] == "playlist" {
            kind = "playlist"
            id = pieces[4]
        } else {
            return nil
        }
        let allowedKinds: Set<String> = ["track", "album", "artist", "playlist"]
        guard allowedKinds.contains(kind), (21...22).contains(id.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        return "spotify:\(kind):\(id)"
    }

    static func metadataKind(_ uri: String) -> Int? {
        if uri.hasPrefix("spotify:artist:") { return 8 }
        if uri.hasPrefix("spotify:album:") { return 9 }
        if uri.hasPrefix("spotify:track:") { return 10 }
        return nil
    }

    static func gidUri(kind: String, gid: Data?) -> String? {
        guard let gid, gid.count == 16 else { return nil }
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var bytes = [UInt8](gid)
        var digits: [Character] = []
        while bytes.contains(where: { $0 != 0 }) {
            var remainder = 0
            for index in bytes.indices {
                let acc = (remainder << 8) | Int(bytes[index])
                bytes[index] = UInt8(acc / 62)
                remainder = acc % 62
            }
            digits.append(alphabet[remainder])
        }
        let text = String(digits.reversed())
        if text.count > 22 { return nil }
        return "spotify:\(kind):" + String(repeating: "0", count: 22 - text.count) + text
    }

    static func playlistImage(attrs: SpotifyProto?) -> String? {
        guard let attrs else { return nil }
        for sized in attrs.messages(field: 13) {
            if let url = spotifyArtwork(sized.text(field: 2)) { return url }
        }
        guard let picture = attrs.bytes(field: 3) else { return nil }
        if picture.count == 20 {
            return "https://i.scdn.co/image/" + picture.map { String(format: "%02x", $0) }.joined()
        }
        return spotifyArtwork(String(decoding: picture, as: UTF8.self))
    }

    static func spotifyArtwork(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("spotify:image:") {
            let hex = String(raw.dropFirst("spotify:image:".count)).lowercased()
            guard hex.count == 40, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
            return "https://i.scdn.co/image/\(hex)"
        }
        return raw.hasPrefix("https://") ? raw : nil
    }

    private static func largestImage(_ images: [SpotifyProto]) -> String? {
        let sorted = images.sorted { ($0.sint32(field: 3) ?? 0) > ($1.sint32(field: 3) ?? 0) }
        for image in sorted {
            guard let data = image.bytes(field: 1), data.count == 20 else { continue }
            return "https://i.scdn.co/image/" + data.map { String(format: "%02x", $0) }.joined()
        }
        return nil
    }

    private static func profileAvatar(_ profile: [String: Any]) -> String? {
        for key in ["image_url", "imageUrl", "avatar_url", "picture"] {
            if let url = artworkURL(from: profile[key]) { return url }
        }
        if let images = profile["images"] as? [Any] {
            for item in images {
                if let url = artworkURL(from: item) { return url }
            }
        }
        return nil
    }

    private static func artworkURL(from value: Any?) -> String? {
        if let text = value as? String { return spotifyArtwork(text) }
        if let dict = value as? [String: Any] {
            for key in ["url", "uri", "image_url"] {
                if let url = spotifyArtwork(dict[key] as? String) { return url }
            }
        }
        return nil
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static func encodePath(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }
}
