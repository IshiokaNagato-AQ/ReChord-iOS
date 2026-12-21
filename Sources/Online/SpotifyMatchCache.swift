// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// Cached YouTube Music match for a single Spotify track reference.
public struct SpotifyMatchedTrackEntry: Codable, Equatable, Sendable {
    public let spotifyTrackId: String
    public let videoId: String
    public let title: String
    public let artist: String
    public let album: String
    public let durationSeconds: Double
    public let artworkURLString: String?
    public let cachedAt: Date

    public init(
        spotifyTrackId: String,
        videoId: String,
        title: String,
        artist: String,
        album: String = "YouTube Music",
        durationSeconds: Double = 0,
        artworkURLString: String? = nil,
        cachedAt: Date = Date()
    ) {
        self.spotifyTrackId = spotifyTrackId
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURLString = artworkURLString
        self.cachedAt = cachedAt
    }

    public func makeTrack(fallbackReference: SpotifyTrackReference? = nil) -> Track {
        Track(
            relativePath: "ytm://\(videoId)",
            fileName: "\(videoId).m4a",
            format: .m4a,
            title: title.isEmpty ? (fallbackReference?.title ?? "Unknown Title") : title,
            artist: artist.isEmpty ? (fallbackReference?.artist ?? "YouTube Music") : artist,
            album: album.isEmpty ? (fallbackReference?.album ?? "YouTube Music") : album,
            durationSeconds: durationSeconds > 0 ? durationSeconds : (fallbackReference?.durationSeconds ?? 0),
            artworkURLString: artworkURLString ?? fallbackReference?.imageURLString,
            youtubeVideoId: videoId
        )
    }
}

/// Thread-safe in-memory + size-capped Caches disk cache mapping Spotify track IDs to YouTube video IDs.
public final class SpotifyMatchCache: @unchecked Sendable {
    public static let shared = SpotifyMatchCache()

    public static let defaultMaxEntries = 1_000
    public static let defaultMaxBytes = 512 * 1024 // 512 KB cap in Caches

    private let lock = NSLock()
    private let fileURL: URL?
    private let maxEntries: Int
    private let maxBytes: Int
    private var entries: [String: SpotifyMatchedTrackEntry] = [:]

    public init(
        cacheFileURL: URL? = SpotifyMatchCache.defaultCacheURL(),
        maxEntries: Int = SpotifyMatchCache.defaultMaxEntries,
        maxBytes: Int = SpotifyMatchCache.defaultMaxBytes
    ) {
        self.fileURL = cacheFileURL
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1_024, maxBytes)
        loadFromDisk()
    }

    public static func defaultCacheURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("rechord-spotify-match-cache.json")
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func videoId(for spotifyTrackId: String) -> String? {
        entry(for: spotifyTrackId)?.videoId
    }

    public func entry(for spotifyTrackId: String) -> SpotifyMatchedTrackEntry? {
        guard !spotifyTrackId.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries[spotifyTrackId]
    }

    public func store(_ entry: SpotifyMatchedTrackEntry) {
        guard !entry.spotifyTrackId.isEmpty, !entry.videoId.isEmpty else { return }
        lock.lock()
        entries[entry.spotifyTrackId] = entry
        pruneLocked()
        let snapshot = Array(entries.values)
        lock.unlock()
        persist(snapshot)
    }

    public func store(
        spotifyTrackId: String,
        track: Track,
        now: Date = Date()
    ) {
        guard let videoId = track.youtubeVideoId, !videoId.isEmpty else { return }
        store(SpotifyMatchedTrackEntry(
            spotifyTrackId: spotifyTrackId,
            videoId: videoId,
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationSeconds: track.durationSeconds,
            artworkURLString: track.artworkURLString,
            cachedAt: now
        ))
    }

    public func removeAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func pruneLocked() {
        guard entries.count > maxEntries else { return }
        let sorted = entries.values.sorted { $0.cachedAt > $1.cachedAt }
        let kept = sorted.prefix(maxEntries)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.spotifyTrackId, $0) })
    }

    private func loadFromDisk() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SpotifyMatchedTrackEntry].self, from: data)
        else {
            return
        }
        lock.lock()
        for item in decoded where !item.spotifyTrackId.isEmpty && !item.videoId.isEmpty {
            entries[item.spotifyTrackId] = item
        }
        pruneLocked()
        lock.unlock()
    }

    private func persist(_ snapshot: [SpotifyMatchedTrackEntry]) {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        var ordered = snapshot.sorted { $0.cachedAt > $1.cachedAt }
        guard var data = try? encoder.encode(ordered) else { return }

        while data.count > maxBytes && ordered.count > 1 {
            let nextCount = max(1, (ordered.count * 3) / 4)
            ordered = Array(ordered.prefix(nextCount))
            guard let trimmed = try? encoder.encode(ordered) else { return }
            data = trimmed
        }

        if data.count > maxBytes {
            return
        }

        if ordered.count < snapshot.count {
            lock.lock()
            entries = Dictionary(uniqueKeysWithValues: ordered.map { ($0.spotifyTrackId, $0) })
            lock.unlock()
        }

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
