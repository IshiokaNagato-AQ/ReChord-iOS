// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// In-memory resolved stream URL cache adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/playback/resolvers/StreamUrlCache.kt

import Foundation

/// Scoped cache key separating cached resolved URLs by `(videoId, source, qualityTag)`.
public struct StreamUrlCacheKey: Hashable, Sendable {
    public let videoId: String
    public let source: String
    public let qualityTag: String

    public init(videoId: String, source: String, qualityTag: String) {
        self.videoId = videoId
        self.source = source
        self.qualityTag = qualityTag
    }
}

/// Thread-safe in-memory cache of resolved FLAC and YouTube stream URLs with expiry safety margin.
public final class StreamUrlCache: @unchecked Sendable {
    public static let shared = StreamUrlCache()

    /// Reject entries expiring within 60 seconds (matches YumaPlayer `STREAM_URL_EXPIRY_SAFETY_MS`).
    public static let expirySafetyMs: Int64 = 60_000
    public static let defaultMaxSize = 256
    public static let defaultFallbackTTLMs: Int64 = 25 * 60 * 1000

    private struct Entry {
        let stream: ResolvedAudioStream
        let expiresAtMs: Int64
        var lastAccessSeq: UInt64
    }

    private let lock = NSLock()
    private let maxSize: Int
    private let nowMsProvider: @Sendable () -> Int64
    private var entries: [StreamUrlCacheKey: Entry] = [:]
    private var accessSeq: UInt64 = 0

    public init(
        maxSize: Int = StreamUrlCache.defaultMaxSize,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.maxSize = max(1, maxSize)
        self.nowMsProvider = nowMs
    }

    public func get(key: StreamUrlCacheKey) -> ResolvedAudioStream? {
        let now = nowMsProvider()
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[key] else { return nil }
        if entry.expiresAtMs > now + Self.expirySafetyMs {
            accessSeq &+= 1
            entry.lastAccessSeq = accessSeq
            entries[key] = entry
            return entry.stream
        }
        entries.removeValue(forKey: key)
        return nil
    }

    public func put(
        key: StreamUrlCacheKey,
        stream: ResolvedAudioStream,
        explicitExpiresAtMs: Int64? = nil
    ) {
        guard !stream.isFromDiskCache else { return }
        let now = nowMsProvider()
        let expiresAt = Self.computeExpiresAtMs(
            url: stream.url,
            explicitExpiresAtMs: explicitExpiresAtMs,
            nowMs: now
        )
        guard expiresAt > now + Self.expirySafetyMs else { return }

        lock.lock()
        defer { lock.unlock() }
        if entries.count >= maxSize && entries[key] == nil {
            if let oldestKey = entries.min(by: { $0.value.lastAccessSeq < $1.value.lastAccessSeq })?.key {
                entries.removeValue(forKey: oldestKey)
            }
        }
        accessSeq &+= 1
        entries[key] = Entry(stream: stream, expiresAtMs: expiresAt, lastAccessSeq: accessSeq)
    }

    public func remove(key: StreamUrlCacheKey) {
        lock.lock()
        entries.removeValue(forKey: key)
        lock.unlock()
    }

    /// Invalidates all cached URLs for a given `videoId` (e.g. after a mid-song 401/403/410 failure).
    public func removeAll(forVideoId videoId: String) {
        lock.lock()
        entries = entries.filter { $0.key.videoId != videoId }
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Extracts expiry timestamp in milliseconds from explicit provider metadata, YouTube `expire=`,
    /// or Qobuz `etsp=`, falling back to `nowMs + defaultFallbackTTLMs`.
    public static func computeExpiresAtMs(
        url: URL,
        explicitExpiresAtMs: Int64? = nil,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Int64 {
        if let explicit = explicitExpiresAtMs, explicit > 0 {
            return explicit
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let items = comps.queryItems {
            for name in ["expire", "etsp"] {
                if let raw = items.first(where: { $0.name == name })?.value,
                   let secs = Int64(raw), secs > 0 {
                    return secs > 10_000_000_000 ? secs : secs * 1000
                }
            }
        }
        return nowMs + defaultFallbackTTLMs
    }
}
