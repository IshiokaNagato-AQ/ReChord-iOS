// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CryptoKit
import Foundation
import Observation
import UIKit

/// Permanent on-device store for manually downloaded songs.
///
/// Storage layout:
/// - Audio files live under `Documents/Downloads/` (visible in Apple Files via `UIFileSharingEnabled`)
///   with clean human-readable filenames (`Artist - Title.flac` / `.m4a`).
/// - Index (`downloads.json`), temp `.part` staging, and deduplicated/compressed album artwork live
///   under `Application Support/ReChordDownloads/` so the user's Files folder stays clean.
/// - Both directories are excluded from iCloud backup (`isExcludedFromBackup = true`).
@MainActor
@Observable
public final class DownloadStore {
    public static let shared = DownloadStore()

    /// Minimum free storage headroom required before starting a new download (250 MB).
    public static let minimumFreeDiskSpaceBytes: Int64 = 250 * 1024 * 1024
    public static let minimumCrispArtworkDimension: CGFloat = 600
    private static let maxArtworkDimension: CGFloat = 1200
    private static let artworkJPEGQuality: CGFloat = 0.90

    public private(set) var records: [DownloadedTrackRecord] = []

    @ObservationIgnored public let downloadsDirectory: URL
    @ObservationIgnored public let metadataDirectory: URL
    @ObservationIgnored public let artworkDirectory: URL
    @ObservationIgnored public let stagingDirectory: URL
    @ObservationIgnored private let indexFileURL: URL

    /// Thread-safe mirror for non-MainActor callers (`PlaybackController` background tasks, `StreamPrefetcher`).
    private final class SyncLookupMirror: @unchecked Sendable {
        private let lock = NSLock()
        private var recordsByVideoId: [String: DownloadedTrackRecord] = [:]

        func replaceAll(with records: [DownloadedTrackRecord]) {
            var map: [String: DownloadedTrackRecord] = [:]
            map.reserveCapacity(records.count)
            for rec in records {
                map[rec.videoId] = rec
            }
            lock.lock()
            recordsByVideoId = map
            lock.unlock()
        }

        func record(forVideoId key: String) -> DownloadedTrackRecord? {
            lock.lock()
            defer { lock.unlock() }
            return recordsByVideoId[key]
        }
    }

    @ObservationIgnored private let lookupMirror = SyncLookupMirror()
    @ObservationIgnored private var artworkMemoryCache: [String: UIImage] = [:]

    public init(
        downloadsDirectory: URL? = nil,
        metadataDirectory: URL? = nil
    ) {
        let fm = FileManager.default
        let resolvedDownloads = downloadsDirectory ?? Self.defaultDownloadsDirectoryURL()
        let resolvedMetadata = metadataDirectory ?? Self.defaultMetadataDirectoryURL()
        self.downloadsDirectory = resolvedDownloads
        self.metadataDirectory = resolvedMetadata
        self.artworkDirectory = resolvedMetadata.appendingPathComponent("Artwork", isDirectory: true)
        self.stagingDirectory = resolvedMetadata.appendingPathComponent("Staging", isDirectory: true)
        self.indexFileURL = resolvedMetadata.appendingPathComponent("downloads.json", isDirectory: false)

        Self.ensureExcludedDirectory(resolvedDownloads, fm: fm)
        Self.ensureExcludedDirectory(resolvedMetadata, fm: fm)
        Self.ensureExcludedDirectory(artworkDirectory, fm: fm)
        Self.ensureExcludedDirectory(stagingDirectory, fm: fm)

        loadAndReconcile()
        sweepStrayStagingFiles()
        garbageCollectOrphanArtwork()
    }

    public static func defaultDownloadsDirectoryURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("Downloads", isDirectory: true)
    }

    public static func defaultMetadataDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("ReChordDownloads", isDirectory: true)
    }

    private static func ensureExcludedDirectory(_ url: URL, fm: FileManager) {
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    // MARK: - Non-Isolated Fast Lookup (for PlaybackController & StreamPrefetcher)

    /// Thread-safe check usable from any actor/queue to see if a `videoId` is permanently downloaded on disk.
    nonisolated public func isDownloadedSync(videoId: String) -> Bool {
        localPlaybackRecordSync(forVideoId: videoId) != nil
    }

    /// Thread-safe lookup returning both the record and verified local `file://` URL if the file exists on disk.
    nonisolated public func localPlaybackRecordSync(forVideoId videoId: String) -> (record: DownloadedTrackRecord, fileURL: URL)? {
        let key = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let record = lookupMirror.record(forVideoId: key) else { return nil }
        let url = downloadsDirectory.appendingPathComponent(record.fileName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (record, url)
    }

    // MARK: - MainActor Queries

    public func isDownloaded(videoId: String) -> Bool {
        let key = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        return records.contains { $0.videoId == key }
    }

    public func isDownloaded(_ track: Track) -> Bool {
        guard let videoId = track.youtubeVideoId, !videoId.isEmpty else { return false }
        return isDownloaded(videoId: videoId)
    }

    public func record(forVideoId videoId: String) -> DownloadedTrackRecord? {
        let key = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        return records.first { $0.videoId == key }
    }

    public func fileURL(for record: DownloadedTrackRecord) -> URL {
        downloadsDirectory.appendingPathComponent(record.fileName, isDirectory: false)
    }

    public func existingFileNames() -> Set<String> {
        var names = Set(records.map(\.fileName))
        if let onDisk = try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path) {
            names.formUnion(onDisk)
        }
        return names
    }

    public func allocateFileName(artist: String, title: String, mimeType: String) -> String {
        DownloadFilenameSanitizer.makeFileName(
            artist: artist,
            title: title,
            mimeType: mimeType,
            existingNames: existingFileNames()
        )
    }

    public func sortedRecords(by sortOrder: DownloadSortOrder, query: String = "") -> [DownloadedTrackRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [DownloadedTrackRecord] = trimmed.isEmpty ? records : records.filter { rec in
            rec.track.title.lowercased().contains(trimmed)
                || rec.track.artist.lowercased().contains(trimmed)
                || rec.track.album.lowercased().contains(trimmed)
                || rec.formatBadge.lowercased().contains(trimmed)
        }
        switch sortOrder {
        case .recent:
            return filtered.sorted { $0.downloadedAt > $1.downloadedAt }
        case .largestFirst:
            return filtered.sorted { lhs, rhs in
                if lhs.fileSizeBytes != rhs.fileSizeBytes {
                    return lhs.fileSizeBytes > rhs.fileSizeBytes
                }
                return lhs.downloadedAt > rhs.downloadedAt
            }
        case .title:
            return filtered.sorted {
                $0.track.title.localizedCaseInsensitiveCompare($1.track.title) == .orderedAscending
            }
        case .artist:
            return filtered.sorted { lhs, rhs in
                let cmp = lhs.track.artist.localizedCaseInsensitiveCompare(rhs.track.artist)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.track.title.localizedCaseInsensitiveCompare(rhs.track.title) == .orderedAscending
            }
        }
    }

    // MARK: - Mutations

    public func addOrReplaceRecord(_ record: DownloadedTrackRecord) {
        var sanitized = record
        sanitized.track.embeddedLyrics = nil

        if let existingIdx = records.firstIndex(where: { $0.videoId == sanitized.videoId }) {
            let previous = records[existingIdx]
            if previous.fileName != sanitized.fileName {
                let oldURL = downloadsDirectory.appendingPathComponent(previous.fileName, isDirectory: false)
                try? FileManager.default.removeItem(at: oldURL)
            }
            records[existingIdx] = sanitized
        } else {
            records.insert(sanitized, at: 0)
        }

        records.sort { $0.downloadedAt > $1.downloadedAt }
        syncMirror()
        persistIndex()
        garbageCollectOrphanArtwork()
    }

    public func removeDownload(videoId: String) {
        removeDownloads(videoIds: [videoId])
    }

    public func removeDownloads(videoIds: Set<String>) {
        guard !videoIds.isEmpty else { return }
        let fm = FileManager.default
        var removedAny = false
        records.removeAll { record in
            guard videoIds.contains(record.videoId) else { return false }
            let url = downloadsDirectory.appendingPathComponent(record.fileName, isDirectory: false)
            try? fm.removeItem(at: url)
            removedAny = true
            return true
        }
        if removedAny {
            syncMirror()
            persistIndex()
            garbageCollectOrphanArtwork()
        }
    }

    public func removeAllDownloads() {
        let fm = FileManager.default
        for record in records {
            let url = downloadsDirectory.appendingPathComponent(record.fileName, isDirectory: false)
            try? fm.removeItem(at: url)
        }
        records.removeAll()
        syncMirror()
        persistIndex()
        garbageCollectOrphanArtwork()
        sweepStrayStagingFiles()
    }

    /// Re-verifies records against disk (in case the user deleted a file directly in Apple Files).
    public func reconcileWithDisk() {
        let fm = FileManager.default
        let beforeCount = records.count
        records.removeAll { record in
            let url = downloadsDirectory.appendingPathComponent(record.fileName, isDirectory: false)
            return !fm.fileExists(atPath: url.path)
        }
        if records.count != beforeCount {
            syncMirror()
            persistIndex()
            garbageCollectOrphanArtwork()
        }
    }

    // MARK: - Deduplicated & Compressed Cover Art

    public static func artworkFileName(forURLString urlString: String) -> String {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(hex).jpg"
    }

    /// Stores cover art deduplicated by URL hash and downscaled/compressed to <= 1200px JPEG.
    /// Returns the stored filename relative to `artworkDirectory`.
    @discardableResult
    public func saveDeduplicatedArtwork(
        data: Data,
        sourceURLString: String,
        overwrite: Bool = false
    ) -> String? {
        let trimmed = sourceURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !data.isEmpty else { return nil }
        let fileName = Self.artworkFileName(forURLString: trimmed)
        let targetURL = artworkDirectory.appendingPathComponent(fileName, isDirectory: false)
        if !overwrite && FileManager.default.fileExists(atPath: targetURL.path) {
            return fileName
        }

        let outputData: Data
        if let image = UIImage(data: data) {
            let resized = Self.downscaleImageIfNeeded(image, maxDimension: Self.maxArtworkDimension)
            outputData = resized.jpegData(compressionQuality: Self.artworkJPEGQuality) ?? data
        } else {
            outputData = data
        }

        do {
            try outputData.write(to: targetURL, options: [.atomic])
            artworkMemoryCache.removeValue(forKey: fileName)
            return fileName
        } catch {
            return nil
        }
    }

    /// Returns the longest pixel dimension of the saved artwork image for `record`, or `nil` if missing/unreadable.
    public func artworkPixelDimension(for record: DownloadedTrackRecord) -> CGFloat? {
        guard let image = artworkImage(for: record) else { return nil }
        return max(image.size.width * image.scale, image.size.height * image.scale)
    }

    /// Updates a record's stored artwork filename (used when upgrading previously saved low-res thumbnails to HD).
    public func updateArtworkFileName(_ fileName: String, forVideoId videoId: String) {
        guard let idx = records.firstIndex(where: { $0.videoId == videoId }) else { return }
        guard records[idx].artworkFileName != fileName else { return }
        records[idx].artworkFileName = fileName
        syncMirror()
        persistIndex()
        garbageCollectOrphanArtwork()
    }

    public func artworkImage(for record: DownloadedTrackRecord) -> UIImage? {
        guard let fileName = record.artworkFileName, !fileName.isEmpty else { return nil }
        if let cached = artworkMemoryCache[fileName] {
            return cached
        }
        let url = artworkDirectory.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            return nil
        }
        if artworkMemoryCache.count > 120 {
            artworkMemoryCache.removeAll(keepingCapacity: true)
        }
        artworkMemoryCache[fileName] = image
        return image
    }

    public func artworkImage(forVideoId videoId: String) -> UIImage? {
        guard let rec = record(forVideoId: videoId) else { return nil }
        return artworkImage(for: rec)
    }

    @discardableResult
    public func garbageCollectOrphanArtwork() -> Int {
        let referenced = Set(records.compactMap(\.artworkFileName))
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: artworkDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var removed = 0
        for fileURL in files {
            let name = fileURL.lastPathComponent
            if !referenced.contains(name) {
                try? FileManager.default.removeItem(at: fileURL)
                artworkMemoryCache.removeValue(forKey: name)
                removed += 1
            }
        }
        return removed
    }

    @discardableResult
    public func sweepStrayStagingFiles(excluding activePartNames: Set<String> = []) -> Int {
        let fm = FileManager.default
        var removed = 0
        for dir in [stagingDirectory, downloadsDirectory] {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for url in files {
                let name = url.lastPathComponent
                let isTemp = name.hasSuffix(".part") || name.hasSuffix(".tmp")
                guard isTemp, !activePartNames.contains(name) else { continue }
                try? fm.removeItem(at: url)
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Storage Breakdown & Disk Space Guard

    public func storageSummary() -> DownloadStorageSummary {
        var totalBytes: Int64 = 0
        var flacCount = 0
        var flacBytes: Int64 = 0
        var aacCount = 0
        var aacBytes: Int64 = 0
        var otherCount = 0
        var otherBytes: Int64 = 0

        for record in records {
            let bytes = max(0, record.fileSizeBytes)
            totalBytes += bytes
            if record.isFLAC {
                flacCount += 1
                flacBytes += bytes
            } else if record.formatBadge == "AAC" {
                aacCount += 1
                aacBytes += bytes
            } else {
                otherCount += 1
                otherBytes += bytes
            }
        }

        var artworkBytes: Int64 = 0
        var artworkFileCount = 0
        if let artFiles = try? FileManager.default.contentsOfDirectory(
            at: artworkDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for artURL in artFiles {
                artworkFileCount += 1
                if let size = (try? artURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                    artworkBytes += Int64(size)
                }
            }
        }

        return DownloadStorageSummary(
            totalBytes: totalBytes + artworkBytes,
            trackCount: records.count,
            flacCount: flacCount,
            flacBytes: flacBytes,
            aacCount: aacCount,
            aacBytes: aacBytes,
            otherCount: otherCount,
            otherBytes: otherBytes,
            artworkBytes: artworkBytes,
            artworkFileCount: artworkFileCount
        )
    }

    nonisolated public func freeDiskSpaceBytes() -> Int64? {
        guard let values = try? downloadsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage
        else {
            return nil
        }
        return available
    }

    // MARK: - Persistence & Recovery

    private func loadAndReconcile() {
        guard FileManager.default.fileExists(atPath: indexFileURL.path),
              let data = try? Data(contentsOf: indexFileURL)
        else {
            records = []
            syncMirror()
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([DownloadedTrackRecord].self, from: data) else {
            AppLog.log("Downloads", "Corrupt downloads.json; resetting index", level: .error)
            records = []
            syncMirror()
            return
        }

        let fm = FileManager.default
        var valid: [DownloadedTrackRecord] = []
        valid.reserveCapacity(decoded.count)
        for var rec in decoded {
            let fileURL = downloadsDirectory.appendingPathComponent(rec.fileName, isDirectory: false)
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let actualSize = (attrs[.size] as? NSNumber)?.int64Value,
               actualSize > 0 {
                rec.fileSizeBytes = actualSize
                valid.append(rec)
            }
        }
        records = valid.sorted { $0.downloadedAt > $1.downloadedAt }
        syncMirror()
        if valid.count != decoded.count {
            persistIndex()
        }
    }

    private func persistIndex() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records) else { return }
        let tmpURL = metadataDirectory.appendingPathComponent("downloads.json.tmp", isDirectory: false)
        do {
            try data.write(to: tmpURL, options: [.atomic])
            if FileManager.default.fileExists(atPath: indexFileURL.path) {
                _ = try FileManager.default.replaceItemAt(indexFileURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: indexFileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            AppLog.log("Downloads", "Failed to save downloads.json: \(error.localizedDescription)", level: .error)
        }
    }

    private func syncMirror() {
        lookupMirror.replaceAll(with: records)
    }

    private static func downscaleImageIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
