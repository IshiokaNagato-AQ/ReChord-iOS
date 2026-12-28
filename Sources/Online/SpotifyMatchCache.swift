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
    public let isrc: String?
    public let cachedAt: Date

    public init(
        spotifyTrackId: String,
        videoId: String,
        title: String,
        artist: String,
        album: String = "YouTube Music",
        durationSeconds: Double = 0,
        artworkURLString: String? = nil,
        isrc: String? = nil,
        cachedAt: Date = Date()
    ) {
        self.spotifyTrackId = spotifyTrackId
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURLString = artworkURLString
        self.isrc = isrc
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
            youtubeVideoId: videoId,
            isrc: isrc ?? fallbackReference?.isrc
        )
    }
}

/// Lookup outcome from `SpotifyMatchCache` (supports 24-hour negative miss caching).
public enum SpotifyMatchCacheLookup: Equatable, Sendable {
    case hit(SpotifyMatchedTrackEntry)
    case negativeHit
    case miss
}

/// Thread-safe in-memory + size-capped Caches disk cache mapping Spotify track IDs to YouTube video IDs,
/// plus 24-hour negative caching for unmatchable tracks (`B4`).
public final class SpotifyMatchCache: @unchecked Sendable {
    public static let shared = SpotifyMatchCache()

    public static let defaultMaxEntries = 1_000
    public static let defaultMaxBytes = 512 * 1024 // 512 KB cap in Caches
    public static let defaultNegativeTTLSeconds: TimeInterval = 24 * 60 * 60

    private struct NegativeEntry: Codable, Equatable, Sendable {
        let spotifyTrackId: String
        let cachedAt: Date
    }

    private struct DiskPayload: Codable {
        var positives: [SpotifyMatchedTrackEntry]
        var negatives: [NegativeEntry]
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private let maxEntries: Int
    private let maxBytes: Int
    private let negativeTTLSeconds: TimeInterval
    private var entries: [String: SpotifyMatchedTrackEntry] = [:]
    private var negativeEntries: [String: Date] = [:]

    public init(
        cacheFileURL: URL? = SpotifyMatchCache.defaultCacheURL(),
        maxEntries: Int = SpotifyMatchCache.defaultMaxEntries,
        maxBytes: Int = SpotifyMatchCache.defaultMaxBytes,
        negativeTTLSeconds: TimeInterval = SpotifyMatchCache.defaultNegativeTTLSeconds
    ) {
        self.fileURL = cacheFileURL
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1_024, maxBytes)
        self.negativeTTLSeconds = max(60, negativeTTLSeconds)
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

    /// Looks up a positive match or non-expired 24h negative miss for `spotifyTrackId`.
    public func lookup(for spotifyTrackId: String, now: Date = Date()) -> SpotifyMatchCacheLookup {
        guard !spotifyTrackId.isEmpty else { return .miss }
        lock.lock()
        if let positive = entries[spotifyTrackId] {
            lock.unlock()
            return .hit(positive)
        }
        if let cachedAt = negativeEntries[spotifyTrackId] {
            if now.timeIntervalSince(cachedAt) < negativeTTLSeconds {
                lock.unlock()
                return .negativeHit
            }
            negativeEntries.removeValue(forKey: spotifyTrackId)
            let snapshot = snapshotLocked()
            lock.unlock()
            persist(snapshot)
            return .miss
        }
        lock.unlock()
        return .miss
    }

    public func store(_ entry: SpotifyMatchedTrackEntry) {
        guard !entry.spotifyTrackId.isEmpty, !entry.videoId.isEmpty else { return }
        lock.lock()
        entries[entry.spotifyTrackId] = entry
        negativeEntries.removeValue(forKey: entry.spotifyTrackId)
        pruneLocked()
        let snapshot = snapshotLocked()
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
            isrc: track.isrc,
            cachedAt: now
        ))
    }

    /// Persists a 24-hour negative ("no match") cache entry so unmatchable tracks are not re-queried every session.
    public func storeNegative(spotifyTrackId: String, now: Date = Date()) {
        guard !spotifyTrackId.isEmpty else { return }
        lock.lock()
        if entries[spotifyTrackId] != nil {
            lock.unlock()
            return
        }
        negativeEntries[spotifyTrackId] = now
        pruneLocked()
        let snapshot = snapshotLocked()
        lock.unlock()
        persist(snapshot)
    }

    public func removeAll() {
        lock.lock()
        entries.removeAll()
        negativeEntries.removeAll()
        lock.unlock()
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func snapshotLocked() -> DiskPayload {
        DiskPayload(
            positives: Array(entries.values),
            negatives: negativeEntries.map { NegativeEntry(spotifyTrackId: $0.key, cachedAt: $0.value) }
        )
    }

    private func pruneLocked() {
        if entries.count > maxEntries {
            let sorted = entries.values.sorted { $0.cachedAt > $1.cachedAt }
            let kept = sorted.prefix(maxEntries)
            entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.spotifyTrackId, $0) })
        }
        if negativeEntries.count > maxEntries {
            let sorted = negativeEntries.sorted { $0.value > $1.value }
            let kept = sorted.prefix(maxEntries)
            negativeEntries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }

    private func loadFromDisk() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL)
        else {
            return
        }
        let decoder = JSONDecoder()
        if let payload = try? decoder.decode(DiskPayload.self, from: data) {
            lock.lock()
            for item in payload.positives where !item.spotifyTrackId.isEmpty && !item.videoId.isEmpty {
                entries[item.spotifyTrackId] = item
            }
            for neg in payload.negatives where !neg.spotifyTrackId.isEmpty && entries[neg.spotifyTrackId] == nil {
                negativeEntries[neg.spotifyTrackId] = neg.cachedAt
            }
            pruneLocked()
            lock.unlock()
            return
        }
        // Backwards-compatible fallback for legacy `[SpotifyMatchedTrackEntry]` cache files.
        if let decoded = try? decoder.decode([SpotifyMatchedTrackEntry].self, from: data) {
            lock.lock()
            for item in decoded where !item.spotifyTrackId.isEmpty && !item.videoId.isEmpty {
                entries[item.spotifyTrackId] = item
            }
            pruneLocked()
            lock.unlock()
        }
    }

    private func persist(_ snapshot: DiskPayload) {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        var orderedPos = snapshot.positives.sorted { $0.cachedAt > $1.cachedAt }
        var orderedNeg = snapshot.negatives.sorted { $0.cachedAt > $1.cachedAt }
        guard var data = try? encoder.encode(DiskPayload(positives: orderedPos, negatives: orderedNeg)) else { return }

        while data.count > maxBytes && (orderedPos.count > 1 || !orderedNeg.isEmpty) {
            if !orderedNeg.isEmpty {
                orderedNeg = Array(orderedNeg.prefix(orderedNeg.count / 2))
            } else {
                let nextCount = max(1, (orderedPos.count * 3) / 4)
                orderedPos = Array(orderedPos.prefix(nextCount))
            }
            guard let trimmed = try? encoder.encode(DiskPayload(positives: orderedPos, negatives: orderedNeg)) else { return }
            data = trimmed
        }

        if data.count > maxBytes {
            return
        }

        if orderedPos.count < snapshot.positives.count || orderedNeg.count < snapshot.negatives.count {
            lock.lock()
            entries = Dictionary(uniqueKeysWithValues: orderedPos.map { ($0.spotifyTrackId, $0) })
            negativeEntries = Dictionary(uniqueKeysWithValues: orderedNeg.map { ($0.spotifyTrackId, $0.cachedAt) })
            lock.unlock()
        }

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
