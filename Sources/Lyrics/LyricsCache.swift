// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// Disk-persisted lyrics cache entry supporting both positive documents and ~24h negative misses.
public struct LyricsCacheEntry: Codable, Equatable, Sendable {
    public let key: String
    public let document: LyricsDocument?
    public let cachedAt: Date

    public init(key: String, document: LyricsDocument?, cachedAt: Date = Date()) {
        self.key = key
        self.document = document
        self.cachedAt = cachedAt
    }

    public var isNegative: Bool { document == nil }
}

/// Result of querying `LyricsCache`.
public enum LyricsCacheLookupResult: Equatable, Sendable {
    case hit(LyricsDocument)
    case negativeHit
    case miss
}

/// Thread-safe in-memory + size-capped `Caches` disk cache for lyrics with ~24h negative caching.
public final class LyricsCache: @unchecked Sendable {
    public static let shared = LyricsCache()

    public static let defaultMaxEntries = 500
    public static let defaultMaxBytes = 2 * 1024 * 1024 // 2 MB cap in Caches
    public static let defaultNegativeTTLSeconds: TimeInterval = 24 * 60 * 60

    private let lock = NSLock()
    private let fileURL: URL?
    private let maxEntries: Int
    private let maxBytes: Int
    private let negativeTTLSeconds: TimeInterval
    private var entries: [String: LyricsCacheEntry] = [:]

    public init(
        cacheFileURL: URL? = LyricsCache.defaultCacheURL(),
        maxEntries: Int = LyricsCache.defaultMaxEntries,
        maxBytes: Int = LyricsCache.defaultMaxBytes,
        negativeTTLSeconds: TimeInterval = LyricsCache.defaultNegativeTTLSeconds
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
            .appendingPathComponent("rechord-lyrics-cache-v2.json")
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func lookup(for key: String, now: Date = Date()) -> LyricsCacheLookupResult {
        guard !key.isEmpty else { return .miss }
        lock.lock()
        guard let entry = entries[key] else {
            lock.unlock()
            return .miss
        }
        if let doc = entry.document {
            lock.unlock()
            return .hit(doc)
        }
        // Negative cache entry: expires after ~24 hours
        if now.timeIntervalSince(entry.cachedAt) < negativeTTLSeconds {
            lock.unlock()
            return .negativeHit
        }
        entries.removeValue(forKey: key)
        let snapshot = Array(entries.values)
        lock.unlock()
        persist(snapshot)
        return .miss
    }

    public func storePositive(_ document: LyricsDocument, for key: String, now: Date = Date()) {
        guard !key.isEmpty else { return }
        store(LyricsCacheEntry(key: key, document: document, cachedAt: now))
    }

    public func storeNegative(for key: String, now: Date = Date()) {
        guard !key.isEmpty else { return }
        store(LyricsCacheEntry(key: key, document: nil, cachedAt: now))
    }

    public func removeAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func store(_ entry: LyricsCacheEntry) {
        lock.lock()
        entries[entry.key] = entry
        pruneLocked()
        let snapshot = Array(entries.values)
        lock.unlock()
        persist(snapshot)
    }

    private func pruneLocked() {
        guard entries.count > maxEntries else { return }
        let sorted = entries.values.sorted { $0.cachedAt > $1.cachedAt }
        let kept = sorted.prefix(maxEntries)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0) })
    }

    private func loadFromDisk() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([LyricsCacheEntry].self, from: data)
        else {
            return
        }
        lock.lock()
        for item in decoded where !item.key.isEmpty {
            entries[item.key] = item
        }
        pruneLocked()
        lock.unlock()
    }

    private func persist(_ snapshot: [LyricsCacheEntry]) {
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
            entries = Dictionary(uniqueKeysWithValues: ordered.map { ($0.key, $0) })
            lock.unlock()
        }

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Persists per-song timing offsets (`0.1 s` steps), romanization toggle, and animation style.
public final class LyricsPreferencesStore: @unchecked Sendable {
    public static let shared = LyricsPreferencesStore()

    private static let offsetsKey = "rechord.lyrics.offsetsByTrack"
    private static let romanizationKey = "rechord.lyrics.romanizationEnabled"
    private static let animationStyleKey = "rechord.lyrics.animationStyle"

    private let lock = NSLock()
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var romanizationEnabled: Bool {
        get { defaults.bool(forKey: Self.romanizationKey) }
        set { defaults.set(newValue, forKey: Self.romanizationKey) }
    }

    public var animationStyle: LyricsAnimationStyle {
        get {
            guard let raw = defaults.string(forKey: Self.animationStyleKey),
                  let style = LyricsAnimationStyle(rawValue: raw)
            else {
                return .motion
            }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Self.animationStyleKey) }
    }

    public func offsetSeconds(for trackKey: String) -> Double {
        guard !trackKey.isEmpty else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        let map = defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double] ?? [:]
        return map[trackKey] ?? 0
    }

    @discardableResult
    public func adjustOffset(for trackKey: String, by deltaSeconds: Double) -> Double {
        guard !trackKey.isEmpty else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        var map = defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double] ?? [:]
        let raw = (map[trackKey] ?? 0) + deltaSeconds
        let clamped = max(-10.0, min(10.0, (raw * 10.0).rounded() / 10.0))
        if abs(clamped) < 0.001 {
            map.removeValue(forKey: trackKey)
            defaults.set(map, forKey: Self.offsetsKey)
            return 0
        }
        map[trackKey] = clamped
        defaults.set(map, forKey: Self.offsetsKey)
        return clamped
    }

    public func resetOffset(for trackKey: String) {
        guard !trackKey.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var map = defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double] ?? [:]
        map.removeValue(forKey: trackKey)
        defaults.set(map, forKey: Self.offsetsKey)
    }
}
