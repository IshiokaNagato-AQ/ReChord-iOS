// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import ImageIO
import Observation
import UIKit

/// Persists imported folders, security-scoped track bookmarks, cached artwork, and indexed library views.
@MainActor
@Observable
public final class LibraryStore {
    public private(set) var tracks: [Track] = []
    public private(set) var folders: [ImportedFolder] = []
    public private(set) var isScanning: Bool = false
    public private(set) var scanStatus: String?
    public private(set) var lastError: String?

    private struct PersistedState: Codable {
        var schemaVersion: Int?
        var tracks: [Track]
        var folders: [ImportedFolder]
    }

    private let storageRoot: URL
    private let stateFileURL: URL
    private let artworkDirectoryURL: URL
    private let ioQueue = DispatchQueue(label: "com.rechord.library.io", qos: .utility)

    /// Bounded in-memory artwork cache so repeated list/Now Playing/Lock Screen reads never hit disk on `@MainActor` (`BUG-12`).
    private let artworkCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 250
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    public init(storageRoot: URL? = nil) {
        let base = storageRoot ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("ReChord", isDirectory: true)
        self.storageRoot = base
        self.stateFileURL = base.appendingPathComponent("library.json")
        self.artworkDirectoryURL = base.appendingPathComponent("Artwork", isDirectory: true)
        createDirectoriesIfNeeded()
        load()
    }

    // MARK: - Derived Collections

    public var albums: [AlbumGroup] {
        Self.groupAlbums(from: tracks)
    }

    public var artists: [ArtistGroup] {
        Self.groupArtists(from: tracks)
    }

    public func search(query: String) -> [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return tracks }
        return tracks.filter { track in
            track.title.localizedCaseInsensitiveContains(q)
                || track.artist.localizedCaseInsensitiveContains(q)
                || track.album.localizedCaseInsensitiveContains(q)
                || (track.albumArtist?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    /// Returns cached, downsampled artwork image for `fileName` (`BUG-12`).
    public func artworkImage(for fileName: String?, maxPixelSize: Int = 600) -> UIImage? {
        guard let safeName = Self.sanitizedArtworkFileName(fileName) else { return nil }
        let cacheKey = "\(safeName)@\(maxPixelSize)" as NSString
        if let cached = artworkCache.object(forKey: cacheKey) {
            return cached
        }
        let url = artworkDirectoryURL.appendingPathComponent(safeName)
        guard let image = Self.loadDownsampledImage(at: url, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        artworkCache.setObject(image, forKey: cacheKey, cost: max(1, cost))
        return image
    }

    public func artworkURL(for fileName: String?) -> URL? {
        guard let safeName = Self.sanitizedArtworkFileName(fileName) else { return nil }
        return artworkDirectoryURL.appendingPathComponent(safeName)
    }

    public func clearArtworkMemoryCache() {
        artworkCache.removeAllObjects()
    }

    // MARK: - Importing from Files App

    public func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty, !isScanning else { return }
        isScanning = true
        lastError = nil
        scanStatus = "Scanning selected items…"
        defer {
            isScanning = false
            scanStatus = nil
        }

        var existingPaths = Set(tracks.map(\.relativePath))
        var newlyIndexed: [Track] = []

        for url in urls {
            let isDir = isDirectory(url: url)
            if isDir {
                do {
                    let folderBookmark = try BookmarkStore.makeBookmark(for: url)
                    let canonicalPath = url.resolvingSymlinksInPath().standardizedFileURL.path
                    let targetFolderId: UUID
                    if let existingIdx = existingFolderIndex(matchingPath: canonicalPath, fallbackName: url.lastPathComponent) {
                        folders[existingIdx].bookmarkData = folderBookmark
                        targetFolderId = folders[existingIdx].id
                    } else {
                        let folder = ImportedFolder(displayName: url.lastPathComponent, bookmarkData: folderBookmark)
                        folders.append(folder)
                        targetFolderId = folder.id
                    }
                    let result = await scanFolder(url: url, folderId: targetFolderId, existingPaths: &existingPaths)
                    newlyIndexed.append(contentsOf: result.newTracks)
                } catch {
                    lastError = error.localizedDescription
                }
            } else {
                if let track = await indexSingleFile(url: url, folderId: nil, relativePath: url.lastPathComponent, existingPaths: &existingPaths) {
                    newlyIndexed.append(track)
                }
            }
        }

        if !newlyIndexed.isEmpty {
            tracks.append(contentsOf: newlyIndexed)
            tracks = Self.sortSongsDefault(tracks)
            save()
        } else if !folders.isEmpty {
            save()
        }
    }

    public func rescanFolders() async {
        guard !folders.isEmpty, !isScanning else { return }
        isScanning = true
        lastError = nil
        scanStatus = "Rescanning imported folders…"
        defer {
            isScanning = false
            scanStatus = nil
        }

        // Snapshot folders so concurrent `removeFolder` cannot cause an index-out-of-bounds crash (`BUG-13`).
        let snapshotFolders = folders
        var existingPaths = Set(tracks.map(\.relativePath))
        var added: [Track] = []
        var prunedAny = false

        for folder in snapshotFolders {
            guard folders.contains(where: { $0.id == folder.id }) else { continue }
            do {
                let resolved = try BookmarkStore.resolve(folder.bookmarkData)
                if let refreshed = resolved.refreshedBookmarkData,
                   let liveIdx = folders.firstIndex(where: { $0.id == folder.id }) {
                    folders[liveIdx].bookmarkData = refreshed
                }
                let result = await scanFolder(url: resolved.url, folderId: folder.id, existingPaths: &existingPaths)
                added.append(contentsOf: result.newTracks)

                // Prune ghost tracks that were deleted/moved from this folder (`BUG-13`).
                if result.enumerationSucceeded {
                    let beforeCount = tracks.count
                    tracks.removeAll { track in
                        track.folderBookmarkId == folder.id && !result.discoveredPaths.contains(track.relativePath)
                    }
                    if tracks.count != beforeCount {
                        prunedAny = true
                    }
                }
            } catch {
                lastError = "Could not access folder \"\(folder.displayName)\": \(error.localizedDescription)"
            }
        }

        if !added.isEmpty {
            tracks.append(contentsOf: added)
            tracks = Self.sortSongsDefault(tracks)
        }
        if prunedAny {
            pruneOrphanedArtworkFiles()
        }
        save()
    }

    public func removeFolder(_ folder: ImportedFolder) {
        folders.removeAll { $0.id == folder.id }
        tracks.removeAll { $0.folderBookmarkId == folder.id }
        pruneOrphanedArtworkFiles()
        save()
    }

    public func removeTrack(_ track: Track) {
        tracks.removeAll { $0.id == track.id }
        pruneOrphanedArtworkFiles()
        save()
    }

    public func updateBookmark(for trackId: UUID, refreshedData: Data) {
        if let idx = tracks.firstIndex(where: { $0.id == trackId }) {
            tracks[idx].bookmarkData = refreshedData
            save()
        }
    }

    // MARK: - Scanning Internals

    private struct FolderScanResult {
        var newTracks: [Track]
        var discoveredPaths: Set<String>
        var enumerationSucceeded: Bool
    }

    /// Keeps parent folder security-scoped access active across BOTH enumeration and all child file
    /// bookmark/tag operations so iOS Files/iCloud/USB imports never lose access mid-scan (`BUG-11`, `B1.3`).
    private func scanFolder(url: URL, folderId: UUID, existingPaths: inout Set<String>) async -> FolderScanResult {
        do {
            return try await BookmarkStore.withScopedAccess(to: url) { scopedRoot in
                let enumerator = FileManager.default.enumerator(
                    at: scopedRoot,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
                var audioURLs: [URL] = []
                while let next = enumerator?.nextObject() as? URL {
                    if AudioFileFormat.supportedExtensions.contains(next.pathExtension.lowercased()) {
                        audioURLs.append(next)
                    }
                }

                let canonicalRoot = scopedRoot.resolvingSymlinksInPath().standardizedFileURL.path
                var results: [Track] = []
                var discovered: Set<String> = []

                for (index, fileURL) in audioURLs.enumerated() {
                    scanStatus = "Indexing \(index + 1) of \(audioURLs.count)…"
                    let rel = Self.makeRelativePath(
                        fileURL: fileURL,
                        canonicalRootPath: canonicalRoot,
                        folderDisplayName: scopedRoot.lastPathComponent
                    )
                    discovered.insert(rel)
                    if let track = await indexSingleFile(
                        url: fileURL,
                        folderId: folderId,
                        relativePath: rel,
                        existingPaths: &existingPaths
                    ) {
                        results.append(track)
                    }
                }
                return FolderScanResult(newTracks: results, discoveredPaths: discovered, enumerationSucceeded: true)
            }
        } catch {
            return FolderScanResult(newTracks: [], discoveredPaths: [], enumerationSucceeded: false)
        }
    }

    private func existingFolderIndex(matchingPath canonicalPath: String, fallbackName: String) -> Int? {
        for (idx, folder) in folders.enumerated() {
            if let resolved = try? BookmarkStore.resolve(folder.bookmarkData) {
                let existingPath = resolved.url.resolvingSymlinksInPath().standardizedFileURL.path
                if existingPath == canonicalPath {
                    return idx
                }
            }
        }
        return nil
    }

    private func indexSingleFile(
        url: URL,
        folderId: UUID?,
        relativePath: String,
        existingPaths: inout Set<String>
    ) async -> Track? {
        guard AudioFileFormat.supportedExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        guard !existingPaths.contains(relativePath) else { return nil }

        guard let bookmark = try? BookmarkStore.makeBookmark(for: url) else {
            return nil
        }

        let parsed: ParsedAudioMetadata = (try? await BookmarkStore.withScopedAccess(to: url) { scopedURL in
            await AudioTagReader.read(url: scopedURL)
        }) ?? ParsedAudioMetadata(format: AudioFileFormat.from(fileExtension: url.pathExtension))

        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let artworkFileName = saveArtworkIfPresent(parsed.artworkData)

        let track = Track(
            bookmarkData: bookmark,
            folderBookmarkId: folderId,
            relativePath: relativePath,
            fileName: url.lastPathComponent,
            format: parsed.format,
            title: parsed.title ?? fallbackTitle,
            artist: parsed.artist ?? "Unknown Artist",
            album: parsed.album ?? "Unknown Album",
            albumArtist: parsed.albumArtist,
            trackNumber: parsed.trackNumber,
            discNumber: parsed.discNumber,
            year: parsed.year,
            genre: parsed.genre,
            durationSeconds: parsed.durationSeconds,
            sampleRateHz: parsed.sampleRateHz,
            bitDepth: parsed.bitDepth,
            channels: parsed.channels,
            bitrateKbps: parsed.bitrateKbps,
            artworkFileName: artworkFileName,
            replayGain: parsed.replayGain,
            gapless: parsed.gapless,
            embeddedLyrics: parsed.embeddedLyrics
        )
        existingPaths.insert(relativePath)
        return track
    }

    private func isDirectory(url: URL) -> Bool {
        (try? BookmarkStore.withScopedAccess(to: url) { scoped in
            (try? scoped.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        }) ?? false
    }

    private func saveArtworkIfPresent(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let hash = Self.fnv1a64Hex(data)
        let fileName = "\(hash).img"
        let destination = artworkDirectoryURL.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? data.write(to: destination, options: .atomic)
        }
        return fileName
    }

    private func pruneOrphanedArtworkFiles() {
        let referenced = Set(tracks.compactMap { Self.sanitizedArtworkFileName($0.artworkFileName) })
        let dir = artworkDirectoryURL
        ioQueue.async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                return
            }
            for file in files where file.pathExtension == "img" && !referenced.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func createDirectoriesIfNeeded() {
        try? FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: artworkDirectoryURL, withIntermediateDirectories: true)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: stateFileURL.path),
              let data = try? Data(contentsOf: stateFileURL)
        else {
            return
        }
        do {
            let state = try JSONDecoder().decode(PersistedState.self, from: data)
            tracks = state.tracks
            folders = state.folders
        } catch {
            // Back up corrupt library index instead of silently overwriting on next save (`BUG-16`).
            let stamp = Int(Date().timeIntervalSince1970)
            let backupURL = storageRoot.appendingPathComponent("library.json.corrupt.\(stamp)")
            try? FileManager.default.copyItem(at: stateFileURL, to: backupURL)
            lastError = "Library index could not be read; backed up original file."
            AppLog.log("Library", "Backed up unreadable library.json: \(error.localizedDescription)", level: .error)
        }
    }

    private func save() {
        let state = PersistedState(schemaVersion: 1, tracks: tracks, folders: folders)
        let targetURL = stateFileURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
    }

    // MARK: - Pure Helpers (Unit Tested)

    nonisolated static func sanitizedArtworkFileName(_ fileName: String?) -> String? {
        guard let raw = fileName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let leaf = (raw as NSString).lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != "..", leaf != "/", !leaf.contains("/") else { return nil }
        return leaf
    }

    nonisolated static func makeRelativePath(
        fileURL: URL,
        canonicalRootPath: String,
        folderDisplayName: String
    ) -> String {
        let canonicalFile = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        if canonicalFile.hasPrefix(canonicalRootPath) {
            let suffix = canonicalFile.dropFirst(canonicalRootPath.count)
            return folderDisplayName + suffix
        }
        return "\(folderDisplayName)/\(fileURL.lastPathComponent)"
    }

    nonisolated private static func loadDownsampledImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    nonisolated public static func sortAlbumTracks(_ tracks: [Track]) -> [Track] {
        tracks.sorted { lhs, rhs in
            let ld = lhs.discNumber ?? 1
            let rd = rhs.discNumber ?? 1
            if ld != rd { return ld < rd }
            let lt = lhs.trackNumber ?? Int.max
            let rt = rhs.trackNumber ?? Int.max
            if lt != rt { return lt < rt }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    nonisolated public static func sortSongsDefault(_ tracks: [Track]) -> [Track] {
        tracks.sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    nonisolated public static func groupAlbums(from tracks: [Track]) -> [AlbumGroup] {
        let grouped = Dictionary(grouping: tracks) { track in
            "\(track.album.lowercased())||\(track.effectiveAlbumArtist.lowercased())"
        }
        return grouped.map { key, items in
            let sorted = sortAlbumTracks(items)
            let first = sorted[0]
            let artwork = sorted.compactMap(\.artworkFileName).first
            let year = sorted.compactMap(\.year).first
            return AlbumGroup(
                id: key,
                title: first.album,
                artist: first.effectiveAlbumArtist,
                year: year,
                artworkFileName: artwork,
                tracks: sorted
            )
        }
        .sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    nonisolated public static func groupArtists(from tracks: [Track]) -> [ArtistGroup] {
        let grouped = Dictionary(grouping: tracks) { $0.effectiveAlbumArtist.lowercased() }
        return grouped.map { key, items in
            let name = items[0].effectiveAlbumArtist
            let albumKeys = Set(items.map { $0.album.lowercased() })
            return ArtistGroup(
                id: key,
                name: name,
                tracks: sortAlbumTracks(items),
                albumCount: albumKeys.count
            )
        }
        .sorted { lhs, rhs in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    nonisolated private static func fnv1a64Hex(_ data: Data) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }
}
