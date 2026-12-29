// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Disk song-cache design adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/playback/engine/MusicServiceCacheSpec.kt
//   - app/src/main/kotlin/re/muwmix/yuma/ui/screens/playlist/CachePlaylistViewModel.kt
//   - app/src/main/kotlin/re/muwmix/yuma/di/AppModule.kt

import Foundation

/// A half-open byte range `[start, end)` stored inside an `AudioDiskCache` entry.
public struct CachedByteRange: Codable, Equatable, Hashable, Sendable {
    public let start: Int64
    public let end: Int64

    public var length: Int64 { max(0, end - start) }

    public init?(start: Int64, end: Int64) {
        guard start >= 0, end > start else { return nil }
        self.start = start
        self.end = end
    }

    /// Merges overlapping and adjacent ranges into sorted, non-overlapping half-open intervals.
    public static func merge(_ ranges: [CachedByteRange]) -> [CachedByteRange] {
        let valid = ranges.filter { $0.start >= 0 && $0.end > $0.start }
        guard !valid.isEmpty else { return [] }
        let sorted = valid.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        var merged: [CachedByteRange] = []
        merged.reserveCapacity(sorted.count)
        var current = sorted[0]
        for next in sorted.dropFirst() {
            if next.start <= current.end {
                current = CachedByteRange(uncheckedStart: current.start, end: max(current.end, next.end))
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    /// Returns `true` only when `target` is 100% covered continuously by `mergedRanges`.
    public static func covers(_ mergedRanges: [CachedByteRange], target: Range<Int64>) -> Bool {
        guard target.lowerBound >= 0, target.upperBound > target.lowerBound else { return false }
        for r in mergedRanges {
            if r.start > target.lowerBound {
                return false
            }
            if r.start <= target.lowerBound && r.end >= target.upperBound {
                return true
            }
        }
        return false
    }

    private init(uncheckedStart: Int64, end: Int64) {
        self.start = uncheckedStart
        self.end = end
    }
}

/// Optional playback metadata stored alongside a cached audio entry so offline/airplane-mode
/// replay can reconstruct stream characteristics without hitting the network.
public struct AudioCacheStreamMetadata: Codable, Equatable, Sendable {
    public let mimeType: String
    public let bitrateKbps: Int?
    public let sampleRateHz: Int?
    public let durationSeconds: Double?
    public let clientName: String?
    public let bitDepth: Int?
    public let losslessOrigin: String?
    public let trackTitle: String?
    public let trackArtist: String?
    public let trackAlbum: String?
    public let trackArtworkURLString: String?

    public init(
        mimeType: String,
        bitrateKbps: Int? = nil,
        sampleRateHz: Int? = nil,
        durationSeconds: Double? = nil,
        clientName: String? = nil,
        bitDepth: Int? = nil,
        losslessOrigin: String? = nil,
        trackTitle: String? = nil,
        trackArtist: String? = nil,
        trackAlbum: String? = nil,
        trackArtworkURLString: String? = nil
    ) {
        self.mimeType = mimeType
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.durationSeconds = durationSeconds
        self.clientName = clientName
        self.bitDepth = bitDepth
        self.losslessOrigin = losslessOrigin
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.trackAlbum = trackAlbum
        self.trackArtworkURLString = trackArtworkURLString
    }
}

/// Persisted JSON index for a single `<key>.bin` + `<key>.json` song cache entry.
public struct AudioDiskCacheEntryIndex: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let version: Int
    public let key: String
    public let source: String
    public let videoId: String
    public let itag: Int
    public let totalLength: Int64
    public let mimeType: String
    public var ranges: [CachedByteRange]
    public let createdAt: Date
    public var lastAccessedAt: Date
    public let bitrateKbps: Int?
    public let sampleRateHz: Int?
    public let durationSeconds: Double?
    public let clientName: String?
    public let bitDepth: Int?
    public let losslessOrigin: String?
    public var trackTitle: String?
    public var trackArtist: String?
    public var trackAlbum: String?
    public var trackArtworkURLString: String?

    public var cachedBytes: Int64 {
        ranges.reduce(0) { $0 + $1.length }
    }

    public var isFullyCached: Bool {
        totalLength > 0 && CachedByteRange.covers(ranges, target: 0..<totalLength)
    }

    public init(
        version: Int = currentSchemaVersion,
        key: String,
        source: String,
        videoId: String,
        itag: Int,
        totalLength: Int64,
        mimeType: String,
        ranges: [CachedByteRange],
        createdAt: Date,
        lastAccessedAt: Date,
        bitrateKbps: Int? = nil,
        sampleRateHz: Int? = nil,
        durationSeconds: Double? = nil,
        clientName: String? = nil,
        bitDepth: Int? = nil,
        losslessOrigin: String? = nil,
        trackTitle: String? = nil,
        trackArtist: String? = nil,
        trackAlbum: String? = nil,
        trackArtworkURLString: String? = nil
    ) {
        self.version = version
        self.key = key
        self.source = source
        self.videoId = videoId
        self.itag = itag
        self.totalLength = totalLength
        self.mimeType = mimeType
        self.ranges = CachedByteRange.merge(ranges)
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.durationSeconds = durationSeconds
        self.clientName = clientName
        self.bitDepth = bitDepth
        self.losslessOrigin = losslessOrigin
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.trackAlbum = trackAlbum
        self.trackArtworkURLString = trackArtworkURLString
    }
}

/// Snapshot of disk song-cache utilization and active cap configuration.
public struct AudioDiskCacheUsage: Equatable, Sendable {
    public let totalBytes: Int64
    public let entryCount: Int
    public let fullyCachedCount: Int
    public let incompleteEntryCount: Int
    public let incompleteBytes: Int64
    public let capMB: Int
    public let capBytes: Int64?

    public init(
        totalBytes: Int64,
        entryCount: Int,
        fullyCachedCount: Int,
        incompleteEntryCount: Int = 0,
        incompleteBytes: Int64 = 0,
        capMB: Int,
        capBytes: Int64?
    ) {
        self.totalBytes = totalBytes
        self.entryCount = entryCount
        self.fullyCachedCount = fullyCachedCount
        self.incompleteEntryCount = incompleteEntryCount
        self.incompleteBytes = incompleteBytes
        self.capMB = capMB
        self.capBytes = capBytes
    }
}

/// Thread-safe, crash-resilient LRU disk cache for streamed online audio stored under
/// `Caches/ReChordAudioCache/`.
///
/// Design guarantees:
/// - Keys include `source`, `videoId`, `itag`, and `totalLength` (`v1_<source>_<videoId>_<itag>_<length>`),
///   preventing bytes from different formats or re-resolved stream lengths from ever mixing.
/// - All index and file mutations run exclusively on one private serial `DispatchQueue`.
/// - Binary bytes are written and synced before the `.json` index is atomically replaced via a temp file,
///   so an app kill mid-write drops the half-written range while keeping prior committed ranges intact.
/// - Container headers are validated by magic bytes (`ftyp` for MP4/M4A) before serving; any mismatch
///   or truncation deletes the entry and signals a cache miss so playback falls back to the network.
/// - Entries currently pinned by active playback are never evicted by LRU.
public final class AudioDiskCache: @unchecked Sendable {
    public static let shared = AudioDiskCache()

    public static let capUserDefaultsKey = "rechord.cache.maxSongCacheSizeMB"
    public static let skipCachingFlacUserDefaultsKey = "rechord.cache.skipCachingFlac"
    public static let defaultCapMB = 1024
    public static let unlimitedCapMB = -1
    public static let supportedCapOptionsMB: [Int] = [0, 128, 256, 512, 1024, 2048, 4096, 8192, -1]
    public static let defaultSource = "yt"
    public static let flacSource = "flac"
    public static let addonSource = "addon"

    private static let bytesPerMB: Int64 = 1024 * 1024
    private static let headerProbeLength = 12
    private static let ftypMagic: [UInt8] = [0x66, 0x74, 0x79, 0x70] // "ftyp"
    private static let ebmlMagic: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]
    private static let oggsMagic: [UInt8] = [0x4F, 0x67, 0x67, 0x53] // "OggS"
    private static let flacMagic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"
    private static let id3Magic: [UInt8] = [0x49, 0x44, 0x33] // "ID3"
    private static let riffMagic: [UInt8] = [0x52, 0x49, 0x46, 0x46] // "RIFF"
    private static let formMagic: [UInt8] = [0x46, 0x4F, 0x52, 0x4D] // "FORM"

    private let directory: URL
    private let userDefaults: UserDefaults
    private let nowProvider: @Sendable () -> Date
    private let queue = DispatchQueue(label: "com.rechord.audio.diskcache", qos: .utility)

    // All mutable state below is accessed exclusively on `queue`.
    private var entriesByKey: [String: AudioDiskCacheEntryIndex] = [:]
    private var pinnedKeyRefCounts: [String: Int] = [:]
    private var pendingDeleteAfterUnpinKeys: Set<String> = []
    private var accessSequenceByKey: [String: UInt64] = [:]
    private var accessCounter: UInt64 = 0
    private var maxBytesOverride: Int64?

    public init(
        directory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory ?? Self.defaultDirectoryURL()
        self.userDefaults = userDefaults
        self.nowProvider = now
        queue.sync {
            self.ensureDirectoryExistsLocked()
            self.loadAndRecoverLocked()
        }
    }

    public static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ReChordAudioCache", isDirectory: true)
    }

    // MARK: - Key Building & Header Validation (Pure Static Helpers)

    /// Builds an isolated, filesystem-safe cache key of the form `v1_<source>_<videoId>_<itag>_<length>`.
    /// Returns `nil` if `source` or `videoId` is empty after sanitization or `totalLength <= 0`.
    public static func makeKey(
        source: String = defaultSource,
        videoId: String,
        itag: Int,
        totalLength: Int64
    ) -> String? {
        guard totalLength > 0, itag >= 0 else { return nil }
        let cleanSource = sanitizeKeyComponent(source)
        let cleanVideoId = sanitizeKeyComponent(videoId)
        guard !cleanSource.isEmpty, !cleanVideoId.isEmpty else { return nil }
        return "v1_\(cleanSource)_\(cleanVideoId)_\(itag)_\(totalLength)"
    }

    /// Extracts an integer `itag` query parameter from a YouTube media URL if present.
    public static func parseItag(from url: URL) -> Int? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "itag" })?.value,
              let itag = Int(raw), itag >= 0
        else {
            return nil
        }
        return itag
    }

    /// Validates container magic bytes at byte 0 (`ftyp` at bytes 4..7 for MP4/M4A, plus EBML/OggS/fLaC).
    public static func validateContainerHeader(_ header: Data, mimeType: String) -> Bool {
        let baseMime = mimeType
            .split(separator: ";", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""

        let bytes = [UInt8](header)
        if baseMime.contains("webm") {
            return bytes.count >= 4 && Array(bytes[0..<4]) == ebmlMagic
        }
        if baseMime.contains("ogg") {
            return bytes.count >= 4 && Array(bytes[0..<4]) == oggsMagic
        }
        if baseMime.contains("flac") {
            return bytes.count >= 4 && Array(bytes[0..<4]) == flacMagic
        }
        if baseMime.contains("mpeg") || baseMime.contains("mp3") {
            guard bytes.count >= 3 else { return false }
            if Array(bytes[0..<3]) == id3Magic { return true }
            return bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0
        }
        if baseMime.contains("wav") {
            return bytes.count >= 4 && Array(bytes[0..<4]) == riffMagic
        }
        if baseMime.contains("aiff") || baseMime.contains("aif") {
            return bytes.count >= 4 && Array(bytes[0..<4]) == formMagic
        }
        // Default / MP4 / M4A: ISO BMFF `ftyp` box has 4-byte big-endian size followed by "ftyp".
        guard bytes.count >= 8 else { return false }
        let boxSize = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        // Valid ftyp box size is either >= 8 or 1 (64-bit extended size). Reject 0 or tiny garbage.
        guard boxSize >= 8 || boxSize == 1 else { return false }
        return Array(bytes[4..<8]) == ftypMagic
    }

    public static func requiredHeaderLength(for mimeType: String) -> Int {
        let baseMime = mimeType
            .split(separator: ";", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        if baseMime.contains("mpeg") || baseMime.contains("mp3") {
            return 3
        }
        if baseMime.contains("webm") || baseMime.contains("ogg") || baseMime.contains("flac") || baseMime.contains("wav") || baseMime.contains("aif") {
            return 4
        }
        return 8
    }

    private static func sanitizeKeyComponent(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let scalars = raw.unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func normalizeCapMB(_ raw: Int) -> Int {
        if raw < 0 { return unlimitedCapMB }
        if raw == 0 { return 0 }
        return raw
    }

    // MARK: - Cap & Active-Playback Pinning

    /// Current configured cache cap in megabytes (`0` = off, `-1` = unlimited, default `1024`).
    public var capMB: Int {
        queue.sync { currentCapMBLocked() }
    }

    /// When `true`, large lossless streams (FLAC/ALAC/WAV/AIFF) bypass the temporary song cache
    /// so smaller cache limits hold far more AAC songs (manual FLAC downloads still work normally).
    public var skipCachingFlac: Bool {
        userDefaults.bool(forKey: Self.skipCachingFlacUserDefaultsKey)
    }

    public func setSkipCachingFlac(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.skipCachingFlacUserDefaultsKey)
    }

    public static func isSkipCachingFlacEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: skipCachingFlacUserDefaultsKey)
    }

    /// Updates the cache cap in `UserDefaults` and immediately runs LRU eviction off the caller's thread.
    public func setCapMB(_ newCapMB: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.setCapMBLocked(newCapMB)
                continuation.resume()
            }
        }
    }

    /// Synchronous cap update for background queues and unit tests.
    public func setCapMBSync(_ newCapMB: Int) {
        queue.sync {
            setCapMBLocked(newCapMB)
        }
    }

    /// Test-only hook allowing exact byte-level cap testing without writing hundreds of megabytes.
    internal func setCapBytesOverrideForTesting(_ bytes: Int64?) {
        queue.sync {
            maxBytesOverride = bytes
            evictIfNeededLocked()
        }
    }

    /// Pins a cache key so LRU eviction will never delete it while it is actively playing.
    public func pinActiveKey(_ key: String) {
        queue.async {
            self.pinnedKeyRefCounts[key, default: 0] += 1
        }
    }

    /// Synchronous pin helper for background queues and deterministic unit tests.
    public func pinActiveKeySync(_ key: String) {
        queue.sync {
            pinnedKeyRefCounts[key, default: 0] += 1
        }
    }

    /// Unpins a previously pinned key and runs eviction in case the cache exceeded its cap while pinned.
    public func unpinActiveKey(_ key: String) {
        queue.async {
            self.unpinActiveKeyLocked(key)
        }
    }

    /// Synchronous unpin helper for background queues and deterministic unit tests.
    public func unpinActiveKeySync(_ key: String) {
        queue.sync {
            unpinActiveKeyLocked(key)
        }
    }

    // MARK: - Async API (Main-Thread Safe)

    public func read(key: String, range: Range<Int64>) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.readLocked(key: key, range: range))
            }
        }
    }

    @discardableResult
    public func write(
        key: String,
        source: String = defaultSource,
        videoId: String,
        itag: Int,
        totalLength: Int64,
        range: Range<Int64>,
        data: Data,
        metadata: AudioCacheStreamMetadata
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let ok = self.writeLocked(
                    key: key,
                    source: source,
                    videoId: videoId,
                    itag: itag,
                    totalLength: totalLength,
                    range: range,
                    data: data,
                    metadata: metadata
                )
                continuation.resume(returning: ok)
            }
        }
    }

    /// Fire-and-forget asynchronous write preserving FIFO ordering on the serial cache queue.
    public func writeAsync(
        key: String,
        source: String = defaultSource,
        videoId: String,
        itag: Int,
        totalLength: Int64,
        range: Range<Int64>,
        data: Data,
        metadata: AudioCacheStreamMetadata
    ) {
        queue.async {
            _ = self.writeLocked(
                key: key,
                source: source,
                videoId: videoId,
                itag: itag,
                totalLength: totalLength,
                range: range,
                data: data,
                metadata: metadata
            )
        }
    }

    public func entry(forKey key: String) async -> AudioDiskCacheEntryIndex? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.entriesByKey[key])
            }
        }
    }

    /// Returns the most recently accessed, header-validated, 100%-cached entry for `(source, videoId)`,
    /// optionally filtered by `matching` (e.g., quality tier compatibility while online).
    /// Used for zero-network / airplane-mode replay.
    public func latestFullyCachedEntry(
        source: String = defaultSource,
        videoId: String,
        matching predicate: (@Sendable (AudioDiskCacheEntryIndex) -> Bool)? = nil
    ) async -> AudioDiskCacheEntryIndex? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(
                    returning: self.latestFullyCachedEntryLocked(
                        source: source,
                        videoId: videoId,
                        matching: predicate
                    )
                )
            }
        }
    }

    public func usageReport() async -> AudioDiskCacheUsage {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.usageReportLocked())
            }
        }
    }

    public func clearAll(preservingActive: Bool = true) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.clearAllLocked(preservingActive: preservingActive)
                continuation.resume()
            }
        }
    }

    /// Returns all tracked cache entries sorted most-recently-accessed first.
    public func allEntries() async -> [AudioDiskCacheEntryIndex] {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.allEntriesLocked())
            }
        }
    }

    /// Removes incomplete/partial cache stubs that cannot play offline, reclaiming storage immediately.
    @discardableResult
    public func purgeIncompleteEntries(preservingActive: Bool = true) async -> Int {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.purgeIncompleteEntriesLocked(preservingActive: preservingActive))
            }
        }
    }

    /// Deletes a single cached entry (deferring deletion until unpinned if currently playing).
    public func removeEntry(key: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.removeEntryOrDeferLocked(key: key)
                continuation.resume()
            }
        }
    }

    /// Deletes all cached entries for a `videoId` (used after a manual download finishes to guarantee zero duplication).
    public func removeAllEntries(forVideoId videoId: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.removeAllEntriesLocked(forVideoId: videoId)
                continuation.resume()
            }
        }
    }

    /// Promotes a 100%-cached, header-validated entry directly to `destinationURL` (APFS copy-on-write clone)
    /// and removes the cache copy (or defers removal until unpinned if playing) so the song is never stored twice.
    public func promoteFullyCachedEntry(key: String, to destinationURL: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.promoteFullyCachedEntryLocked(key: key, to: destinationURL))
            }
        }
    }

    // MARK: - Background-Queue Synchronous API (for OnlineStreamResourceLoader.delegateQueue & Tests)

    public func readSync(key: String, range: Range<Int64>) -> Data? {
        queue.sync { readLocked(key: key, range: range) }
    }

    @discardableResult
    public func writeSync(
        key: String,
        source: String = defaultSource,
        videoId: String,
        itag: Int,
        totalLength: Int64,
        range: Range<Int64>,
        data: Data,
        metadata: AudioCacheStreamMetadata
    ) -> Bool {
        queue.sync {
            writeLocked(
                key: key,
                source: source,
                videoId: videoId,
                itag: itag,
                totalLength: totalLength,
                range: range,
                data: data,
                metadata: metadata
            )
        }
    }

    public func entrySync(forKey key: String) -> AudioDiskCacheEntryIndex? {
        queue.sync { entriesByKey[key] }
    }

    public func latestFullyCachedEntrySync(
        source: String = defaultSource,
        videoId: String,
        matching predicate: (@Sendable (AudioDiskCacheEntryIndex) -> Bool)? = nil
    ) -> AudioDiskCacheEntryIndex? {
        queue.sync {
            latestFullyCachedEntryLocked(source: source, videoId: videoId, matching: predicate)
        }
    }

    public func usageReportSync() -> AudioDiskCacheUsage {
        queue.sync { usageReportLocked() }
    }

    public func clearAllSync(preservingActive: Bool = true) {
        queue.sync { clearAllLocked(preservingActive: preservingActive) }
    }

    public func removeEntrySync(key: String) {
        queue.sync { removeEntryOrDeferLocked(key: key) }
    }

    public func allEntriesSync() -> [AudioDiskCacheEntryIndex] {
        queue.sync { allEntriesLocked() }
    }

    @discardableResult
    public func purgeIncompleteEntriesSync(preservingActive: Bool = true) -> Int {
        queue.sync { purgeIncompleteEntriesLocked(preservingActive: preservingActive) }
    }

    public func removeAllEntriesSync(forVideoId videoId: String) {
        queue.sync { removeAllEntriesLocked(forVideoId: videoId) }
    }

    public func promoteFullyCachedEntrySync(key: String, to destinationURL: URL) -> Bool {
        queue.sync { promoteFullyCachedEntryLocked(key: key, to: destinationURL) }
    }

    // MARK: - Internal Locked Operations (Always Executed on `queue`)

    private func binURL(for key: String) -> URL {
        directory.appendingPathComponent("\(key).bin", isDirectory: false)
    }

    private func indexURL(for key: String) -> URL {
        directory.appendingPathComponent("\(key).json", isDirectory: false)
    }

    private func tempIndexURL(for key: String) -> URL {
        directory.appendingPathComponent("\(key).json.tmp", isDirectory: false)
    }

    private func ensureDirectoryExistsLocked() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dirURL = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dirURL.setResourceValues(values)
    }

    private func currentCapMBLocked() -> Int {
        if userDefaults.object(forKey: Self.capUserDefaultsKey) == nil {
            return Self.defaultCapMB
        }
        return Self.normalizeCapMB(userDefaults.integer(forKey: Self.capUserDefaultsKey))
    }

    /// Returns `nil` for unlimited, `0` for disabled, or positive byte budget.
    private func effectiveCapBytesLocked() -> Int64? {
        if let override = maxBytesOverride {
            if override < 0 { return nil }
            return override
        }
        let mb = currentCapMBLocked()
        if mb == Self.unlimitedCapMB { return nil }
        if mb <= 0 { return 0 }
        return Int64(mb) * Self.bytesPerMB
    }

    private func setCapMBLocked(_ newCapMB: Int) {
        let normalized = Self.normalizeCapMB(newCapMB)
        userDefaults.set(normalized, forKey: Self.capUserDefaultsKey)
        evictIfNeededLocked()
    }

    private func unpinActiveKeyLocked(_ key: String) {
        guard let count = pinnedKeyRefCounts[key] else { return }
        if count <= 1 {
            pinnedKeyRefCounts.removeValue(forKey: key)
            if pendingDeleteAfterUnpinKeys.remove(key) != nil {
                deleteEntryLocked(key: key)
            }
        } else {
            pinnedKeyRefCounts[key] = count - 1
        }
        evictIfNeededLocked()
    }

    private func isPinnedLocked(_ key: String) -> Bool {
        (pinnedKeyRefCounts[key] ?? 0) > 0
    }

    private func touchEntryLocked(_ key: String) -> AudioDiskCacheEntryIndex? {
        guard var entry = entriesByKey[key] else { return nil }
        accessCounter &+= 1
        accessSequenceByKey[key] = accessCounter
        entry.lastAccessedAt = nowProvider()
        entriesByKey[key] = entry
        _ = persistIndexAtomicallyLocked(entry)
        return entry
    }

    private func readLocked(key: String, range: Range<Int64>) -> Data? {
        guard range.lowerBound >= 0, range.upperBound > range.lowerBound else { return nil }
        guard let entry = entriesByKey[key] else { return nil }
        guard range.upperBound <= entry.totalLength else { return nil }
        guard CachedByteRange.covers(entry.ranges, target: range) else { return nil }

        // Require container header bytes at offset 0 to be cached and valid before serving any range.
        let requiredHeader = Int64(min(Int64(Self.requiredHeaderLength(for: entry.mimeType)), entry.totalLength))
        guard requiredHeader > 0, CachedByteRange.covers(entry.ranges, target: 0..<requiredHeader) else {
            return nil
        }

        let fileURL = binURL(for: key)
        guard let fileSize = fileSizeLocked(at: fileURL),
              fileSize >= range.upperBound,
              fileSize >= requiredHeader
        else {
            AppLog.log("Cache", "Corrupt/truncated entry videoId=\(entry.videoId) itag=\(entry.itag); evicting", level: .error)
            deleteEntryLocked(key: key)
            return nil
        }

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            deleteEntryLocked(key: key)
            return nil
        }
        defer { try? handle.close() }

        // Validate container magic bytes from disk before serving.
        let headerReadLen = Int(min(Int64(Self.headerProbeLength), min(fileSize, entry.totalLength)))
        guard let headerData = readBytesLocked(handle: handle, offset: 0, count: headerReadLen),
              headerData.count == headerReadLen,
              Self.validateContainerHeader(headerData, mimeType: entry.mimeType)
        else {
            AppLog.log("Cache", "Invalid container header videoId=\(entry.videoId) itag=\(entry.itag); evicting", level: .error)
            deleteEntryLocked(key: key)
            return nil
        }

        let byteCount = Int(range.upperBound - range.lowerBound)
        guard let payload = readBytesLocked(handle: handle, offset: range.lowerBound, count: byteCount),
              payload.count == byteCount
        else {
            deleteEntryLocked(key: key)
            return nil
        }

        _ = touchEntryLocked(key)
        return payload
    }

    private func writeLocked(
        key: String,
        source: String,
        videoId: String,
        itag: Int,
        totalLength: Int64,
        range: Range<Int64>,
        data: Data,
        metadata: AudioCacheStreamMetadata
    ) -> Bool {
        // Cap == 0 disables caching completely.
        if let capBytes = effectiveCapBytesLocked(), capBytes <= 0 {
            return false
        }
        // Optional storage optimization: skip writing large lossless streams into the temporary song cache.
        if userDefaults.bool(forKey: Self.skipCachingFlacUserDefaultsKey) {
            let lowerMime = metadata.mimeType.lowercased()
            if source == Self.flacSource
                || lowerMime.contains("flac")
                || lowerMime.contains("alac")
                || lowerMime.contains("wav")
                || lowerMime.contains("aiff") {
                return false
            }
        }
        guard totalLength > 0,
              range.lowerBound >= 0,
              range.upperBound > range.lowerBound,
              range.upperBound <= totalLength,
              Int64(data.count) == (range.upperBound - range.lowerBound)
        else {
            return false
        }

        // Verify the caller's key matches the canonical isolated key for (source, videoId, itag, totalLength).
        guard let expectedKey = Self.makeKey(source: source, videoId: videoId, itag: itag, totalLength: totalLength),
              expectedKey == key
        else {
            return false
        }

        // If this write already includes the container header at offset 0, validate magic bytes upfront.
        let requiredHeader = Self.requiredHeaderLength(for: metadata.mimeType)
        if range.lowerBound == 0 && data.count >= min(requiredHeader, Int(totalLength)) {
            if !Self.validateContainerHeader(data.prefix(Self.headerProbeLength), mimeType: metadata.mimeType) {
                AppLog.log("Cache", "Rejected bad container header on write videoId=\(videoId) itag=\(itag)", level: .error)
                deleteEntryLocked(key: key)
                return false
            }
        }

        ensureDirectoryExistsLocked()
        let fileURL = binURL(for: key)

        // Step 1 (Crash-safe write order): Write & sync binary bytes BEFORE updating the JSON index.
        // If the app is killed during this step, the existing JSON index does not include the new range,
        // so on next launch the half-written range is cleanly dropped.
        do {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(range.lowerBound))
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            return false
        }

        guard let newRange = CachedByteRange(start: range.lowerBound, end: range.upperBound) else {
            return false
        }

        let now = nowProvider()
        let updatedEntry: AudioDiskCacheEntryIndex
        if var existing = entriesByKey[key] {
            // Defensive check: never splice if totalLength or itag somehow differs.
            guard existing.totalLength == totalLength, existing.itag == itag, existing.videoId == videoId else {
                return false
            }
            existing.ranges = CachedByteRange.merge(existing.ranges + [newRange])
            existing.lastAccessedAt = now
            if existing.trackTitle == nil { existing.trackTitle = metadata.trackTitle }
            if existing.trackArtist == nil { existing.trackArtist = metadata.trackArtist }
            if existing.trackAlbum == nil { existing.trackAlbum = metadata.trackAlbum }
            if existing.trackArtworkURLString == nil { existing.trackArtworkURLString = metadata.trackArtworkURLString }
            updatedEntry = existing
        } else {
            updatedEntry = AudioDiskCacheEntryIndex(
                key: key,
                source: source,
                videoId: videoId,
                itag: itag,
                totalLength: totalLength,
                mimeType: metadata.mimeType,
                ranges: [newRange],
                createdAt: now,
                lastAccessedAt: now,
                bitrateKbps: metadata.bitrateKbps,
                sampleRateHz: metadata.sampleRateHz,
                durationSeconds: metadata.durationSeconds,
                clientName: metadata.clientName,
                bitDepth: metadata.bitDepth,
                losslessOrigin: metadata.losslessOrigin,
                trackTitle: metadata.trackTitle,
                trackArtist: metadata.trackArtist,
                trackAlbum: metadata.trackAlbum,
                trackArtworkURLString: metadata.trackArtworkURLString
            )
        }

        // If header bytes [0, requiredHeader) just became complete across multiple small writes, validate now.
        let headerNeeded = Int64(min(Int64(requiredHeader), totalLength))
        if CachedByteRange.covers(updatedEntry.ranges, target: 0..<headerNeeded) {
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                deleteEntryLocked(key: key)
                return false
            }
            defer { try? handle.close() }
            let probeCount = Int(min(Int64(Self.headerProbeLength), totalLength))
            let actualProbe = Int(min(Int64(probeCount), fileSizeLocked(at: fileURL) ?? 0))
            guard actualProbe >= Int(headerNeeded),
                  let headerBytes = readBytesLocked(handle: handle, offset: 0, count: actualProbe),
                  Self.validateContainerHeader(headerBytes, mimeType: updatedEntry.mimeType)
            else {
                AppLog.log("Cache", "Container header validation failed videoId=\(videoId) itag=\(itag); deleting entry", level: .error)
                deleteEntryLocked(key: key)
                return false
            }
        }

        // Step 2: Atomically commit updated JSON index (write temp + replace).
        guard persistIndexAtomicallyLocked(updatedEntry) else {
            return false
        }

        accessCounter &+= 1
        accessSequenceByKey[key] = accessCounter
        entriesByKey[key] = updatedEntry

        evictIfNeededLocked()
        return true
    }

    private func latestFullyCachedEntryLocked(
        source: String,
        videoId: String,
        matching predicate: ((AudioDiskCacheEntryIndex) -> Bool)? = nil
    ) -> AudioDiskCacheEntryIndex? {
        let cleanSource = Self.sanitizeKeyComponent(source)
        let cleanVideoId = Self.sanitizeKeyComponent(videoId)
        guard !cleanSource.isEmpty, !cleanVideoId.isEmpty else { return nil }

        let candidates = entriesByKey.values
            .filter { entry in
                entry.source == cleanSource
                    && entry.videoId == cleanVideoId
                    && entry.isFullyCached
                    && (predicate?(entry) ?? true)
            }
            .sorted { lhs, rhs in
                if lhs.lastAccessedAt != rhs.lastAccessedAt {
                    return lhs.lastAccessedAt > rhs.lastAccessedAt
                }
                return (accessSequenceByKey[lhs.key] ?? 0) > (accessSequenceByKey[rhs.key] ?? 0)
            }

        for candidate in candidates {
            let fileURL = binURL(for: candidate.key)
            let requiredHeader = Int64(min(Int64(Self.requiredHeaderLength(for: candidate.mimeType)), candidate.totalLength))
            guard let fileSize = fileSizeLocked(at: fileURL),
                  fileSize >= candidate.totalLength,
                  fileSize >= requiredHeader,
                  let handle = try? FileHandle(forReadingFrom: fileURL)
            else {
                deleteEntryLocked(key: candidate.key)
                continue
            }
            let probeLen = Int(min(Int64(Self.headerProbeLength), candidate.totalLength))
            let headerData = readBytesLocked(handle: handle, offset: 0, count: probeLen)
            try? handle.close()

            if let headerData, headerData.count == probeLen,
               Self.validateContainerHeader(headerData, mimeType: candidate.mimeType) {
                return candidate
            }
            deleteEntryLocked(key: candidate.key)
        }
        return nil
    }

    private func usageReportLocked() -> AudioDiskCacheUsage {
        var totalBytes: Int64 = 0
        var fullCount = 0
        var incompleteCount = 0
        var incompleteBytes: Int64 = 0
        for entry in entriesByKey.values {
            let bytes = entry.cachedBytes
            totalBytes += bytes
            if entry.isFullyCached {
                fullCount += 1
            } else {
                incompleteCount += 1
                incompleteBytes += bytes
            }
        }
        return AudioDiskCacheUsage(
            totalBytes: totalBytes,
            entryCount: entriesByKey.count,
            fullyCachedCount: fullCount,
            incompleteEntryCount: incompleteCount,
            incompleteBytes: incompleteBytes,
            capMB: currentCapMBLocked(),
            capBytes: effectiveCapBytesLocked()
        )
    }

    private func allEntriesLocked() -> [AudioDiskCacheEntryIndex] {
        entriesByKey.values
            .filter { !pendingDeleteAfterUnpinKeys.contains($0.key) }
            .sorted { lhs, rhs in
                if lhs.lastAccessedAt != rhs.lastAccessedAt {
                    return lhs.lastAccessedAt > rhs.lastAccessedAt
                }
                return (accessSequenceByKey[lhs.key] ?? 0) > (accessSequenceByKey[rhs.key] ?? 0)
            }
    }

    private func purgeIncompleteEntriesLocked(preservingActive: Bool) -> Int {
        var removed = 0
        for entry in entriesByKey.values where !entry.isFullyCached {
            if preservingActive && isPinnedLocked(entry.key) {
                continue
            }
            deleteEntryLocked(key: entry.key)
            removed += 1
        }
        return removed
    }

    private func removeEntryOrDeferLocked(key: String) {
        if isPinnedLocked(key) {
            pendingDeleteAfterUnpinKeys.insert(key)
        } else {
            deleteEntryLocked(key: key)
        }
    }

    private func removeAllEntriesLocked(forVideoId videoId: String) {
        let cleanVideoId = Self.sanitizeKeyComponent(videoId)
        guard !cleanVideoId.isEmpty else { return }
        let matchingKeys = entriesByKey.values
            .filter { $0.videoId == cleanVideoId }
            .map(\.key)
        for key in matchingKeys {
            removeEntryOrDeferLocked(key: key)
        }
    }

    private func promoteFullyCachedEntryLocked(key: String, to destinationURL: URL) -> Bool {
        guard let entry = entriesByKey[key], entry.isFullyCached else { return false }
        let sourceURL = binURL(for: key)
        let requiredHeader = Int64(min(Int64(Self.requiredHeaderLength(for: entry.mimeType)), entry.totalLength))
        guard let fileSize = fileSizeLocked(at: sourceURL),
              fileSize >= entry.totalLength,
              fileSize >= requiredHeader,
              let handle = try? FileHandle(forReadingFrom: sourceURL)
        else {
            deleteEntryLocked(key: key)
            return false
        }
        let probeLen = Int(min(Int64(Self.headerProbeLength), entry.totalLength))
        let headerData = readBytesLocked(handle: handle, offset: 0, count: probeLen)
        try? handle.close()

        guard let headerData, headerData.count == probeLen,
              Self.validateContainerHeader(headerData, mimeType: entry.mimeType)
        else {
            deleteEntryLocked(key: key)
            return false
        }

        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            let tmpURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).promote-\(UUID().uuidString).tmp")
            defer { try? fm.removeItem(at: tmpURL) }
            try fm.copyItem(at: sourceURL, to: tmpURL)
            if fileSize > entry.totalLength, let outHandle = try? FileHandle(forWritingTo: tmpURL) {
                try? outHandle.truncate(atOffset: UInt64(entry.totalLength))
                try? outHandle.close()
            }
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: destinationURL)
            }
        } catch {
            return false
        }

        // Zero duplication: remove the promoted entry (and any other cached variants of the same song) from temporary cache.
        removeAllEntriesLocked(forVideoId: entry.videoId)
        return true
    }

    private func clearAllLocked(preservingActive: Bool) {
        let keys = Array(entriesByKey.keys)
        for key in keys {
            if preservingActive && isPinnedLocked(key) {
                continue
            }
            deleteEntryLocked(key: key)
        }
        // Also sweep any stray temp/orphan files if nothing is pinned.
        if !preservingActive || pinnedKeyRefCounts.isEmpty {
            sweepStrayFilesLocked()
        }
    }

    private func evictIfNeededLocked() {
        guard let capBytes = effectiveCapBytesLocked() else { return } // unlimited

        var currentTotal: Int64 = entriesByKey.values.reduce(0) { $0 + $1.cachedBytes }
        guard currentTotal > capBytes else { return }

        // Storage optimization: evict incomplete/partial cache stubs FIRST (since they cannot
        // play offline anyway) before evicting fully cached songs, preserving strict LRU within each tier.
        let ordered = entriesByKey.values.sorted { lhs, rhs in
            if lhs.isFullyCached != rhs.isFullyCached {
                return !lhs.isFullyCached && rhs.isFullyCached
            }
            if lhs.lastAccessedAt != rhs.lastAccessedAt {
                return lhs.lastAccessedAt < rhs.lastAccessedAt
            }
            let seqL = accessSequenceByKey[lhs.key] ?? 0
            let seqR = accessSequenceByKey[rhs.key] ?? 0
            if seqL != seqR {
                return seqL < seqR
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.key < rhs.key
        }

        for entry in ordered {
            guard currentTotal > capBytes else { break }
            if isPinnedLocked(entry.key) {
                continue
            }
            currentTotal -= entry.cachedBytes
            deleteEntryLocked(key: entry.key)
        }
    }

    private func deleteEntryLocked(key: String) {
        entriesByKey.removeValue(forKey: key)
        accessSequenceByKey.removeValue(forKey: key)
        pendingDeleteAfterUnpinKeys.remove(key)
        try? FileManager.default.removeItem(at: binURL(for: key))
        try? FileManager.default.removeItem(at: indexURL(for: key))
        try? FileManager.default.removeItem(at: tempIndexURL(for: key))
    }

    private func persistIndexAtomicallyLocked(_ entry: AudioDiskCacheEntryIndex) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entry) else { return false }

        let targetURL = indexURL(for: entry.key)
        let tmpURL = tempIndexURL(for: entry.key)
        do {
            try data.write(to: tmpURL, options: [.atomic])
            if FileManager.default.fileExists(atPath: targetURL.path) {
                _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: targetURL)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
    }

    private func loadAndRecoverLocked() {
        entriesByKey.removeAll()
        accessSequenceByKey.removeAll()

        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var validKeys: Set<String> = []

        // First pass: remove stray temp files left from any crash mid-index-write, and load JSON indexes.
        for url in urls {
            let name = url.lastPathComponent
            if name.hasSuffix(".tmp") {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            guard name.hasSuffix(".json") else { continue }
            let keyFromName = String(name.dropLast(".json".count))

            guard let data = try? Data(contentsOf: url),
                  var index = try? decoder.decode(AudioDiskCacheEntryIndex.self, from: data),
                  index.version == AudioDiskCacheEntryIndex.currentSchemaVersion,
                  index.key == keyFromName,
                  index.totalLength > 0,
                  Self.makeKey(
                      source: index.source,
                      videoId: index.videoId,
                      itag: index.itag,
                      totalLength: index.totalLength
                  ) == index.key
            else {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: binURL(for: keyFromName))
                continue
            }

            let binaryURL = binURL(for: index.key)
            guard let binSize = fileSizeLocked(at: binaryURL), binSize > 0 else {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: binaryURL)
                continue
            }

            // Crash recovery: drop any range extending past `binSize` or `totalLength` (half-written/truncated range).
            let validRanges = CachedByteRange.merge(
                index.ranges.filter { $0.start >= 0 && $0.end <= binSize && $0.end <= index.totalLength }
            )
            guard !validRanges.isEmpty else {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: binaryURL)
                continue
            }

            // If byte 0 header is claimed cached, validate magic bytes immediately on recovery.
            let requiredHeader = Int64(min(Int64(Self.requiredHeaderLength(for: index.mimeType)), index.totalLength))
            if CachedByteRange.covers(validRanges, target: 0..<requiredHeader) {
                let probeLen = Int(min(Int64(Self.headerProbeLength), min(binSize, index.totalLength)))
                var headerOK = false
                if let handle = try? FileHandle(forReadingFrom: binaryURL) {
                    if let header = readBytesLocked(handle: handle, offset: 0, count: probeLen),
                       header.count == probeLen {
                        headerOK = Self.validateContainerHeader(header, mimeType: index.mimeType)
                    }
                    try? handle.close()
                }
                if !headerOK {
                    try? FileManager.default.removeItem(at: url)
                    try? FileManager.default.removeItem(at: binaryURL)
                    continue
                }
            }

            if validRanges != index.ranges {
                index.ranges = validRanges
                _ = persistIndexAtomicallyLocked(index)
            }

            entriesByKey[index.key] = index
            validKeys.insert(index.key)
        }

        // Second pass: remove orphan `.bin` files that have no valid `.json` index (e.g. kill before first commit).
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasSuffix(".bin") else { continue }
            let key = String(name.dropLast(".bin".count))
            if !validKeys.contains(key) {
                try? FileManager.default.removeItem(at: url)
            }
        }

        evictIfNeededLocked()
    }

    private func sweepStrayFilesLocked() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls {
            let name = url.lastPathComponent
            if name.hasSuffix(".tmp") {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            if name.hasSuffix(".bin") {
                let key = String(name.dropLast(".bin".count))
                if entriesByKey[key] == nil {
                    try? FileManager.default.removeItem(at: url)
                }
            } else if name.hasSuffix(".json") {
                let key = String(name.dropLast(".json".count))
                if entriesByKey[key] == nil {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    private func fileSizeLocked(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber
        else {
            return nil
        }
        return size.int64Value
    }

    private func readBytesLocked(handle: FileHandle, offset: Int64, count: Int) -> Data? {
        guard count > 0, offset >= 0 else { return nil }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: count)
        } catch {
            return nil
        }
    }
}
