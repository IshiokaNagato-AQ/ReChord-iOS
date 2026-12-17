// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation
import UIKit

/// Persists imported folders, security-scoped track bookmarks, artwork cache, and indexed library views.
@MainActor
@Observable
public final class LibraryStore {
    public private(set) var tracks: [Track] = []
    public private(set) var folders: [ImportedFolder] = []
    public private(set) var isScanning: Bool = false
    public private(set) var scanStatus: String?
    public private(set) var lastError: String?

    private struct PersistedState: Codable {
        var tracks: [Track]
        var folders: [ImportedFolder]
    }

    private let storageRoot: URL
    private let stateFileURL: URL
    private let artworkDirectoryURL: URL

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

    public func artworkImage(for fileName: String?) -> UIImage? {
        guard let fileName else { return nil }
        let url = artworkDirectoryURL.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    public func artworkURL(for fileName: String?) -> URL? {
        guard let fileName else { return nil }
        return artworkDirectoryURL.appendingPathComponent(fileName)
    }

    // MARK: - Importing from Files App

    public func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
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
                    let folder = ImportedFolder(displayName: url.lastPathComponent, bookmarkData: folderBookmark)
                    if !folders.contains(where: { $0.displayName == folder.displayName }) {
                        folders.append(folder)
                    }
                    let scanned = await scanFolder(url: url, folderId: folder.id, existingPaths: &existingPaths)
                    newlyIndexed.append(contentsOf: scanned)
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
        guard !folders.isEmpty else { return }
        isScanning = true
        lastError = nil
        scanStatus = "Rescanning imported folders…"
        defer {
            isScanning = false
            scanStatus = nil
        }

        var existingPaths = Set(tracks.map(\.relativePath))
        var added: [Track] = []

        for idx in folders.indices {
            let folder = folders[idx]
            do {
                let resolved = try BookmarkStore.resolve(folder.bookmarkData)
                if let refreshed = resolved.refreshedBookmarkData {
                    folders[idx].bookmarkData = refreshed
                }
                let scanned = await scanFolder(url: resolved.url, folderId: folder.id, existingPaths: &existingPaths)
                added.append(contentsOf: scanned)
            } catch {
                lastError = "Could not access folder \"\(folder.displayName)\": \(error.localizedDescription)"
            }
        }

        if !added.isEmpty {
            tracks.append(contentsOf: added)
            tracks = Self.sortSongsDefault(tracks)
        }
        save()
    }

    public func removeFolder(_ folder: ImportedFolder) {
        folders.removeAll { $0.id == folder.id }
        tracks.removeAll { $0.folderBookmarkId == folder.id }
        save()
    }

    public func removeTrack(_ track: Track) {
        tracks.removeAll { $0.id == track.id }
        save()
    }

    public func updateBookmark(for trackId: UUID, refreshedData: Data) {
        if let idx = tracks.firstIndex(where: { $0.id == trackId }) {
            tracks[idx].bookmarkData = refreshedData
            save()
        }
    }

    // MARK: - Scanning Internals

    private func scanFolder(url: URL, folderId: UUID, existingPaths: inout Set<String>) async -> [Track] {
        var results: [Track] = []
        let audioURLs: [URL] = (try? BookmarkStore.withScopedAccess(to: url) { scopedRoot in
            let enumerator = FileManager.default.enumerator(
                at: scopedRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            var found: [URL] = []
            while let next = enumerator?.nextObject() as? URL {
                if AudioFileFormat.supportedExtensions.contains(next.pathExtension.lowercased()) {
                    found.append(next)
                }
            }
            return found
        }) ?? []

        let rootPath = url.standardizedFileURL.path
        for (index, fileURL) in audioURLs.enumerated() {
            scanStatus = "Indexing \(index + 1) of \(audioURLs.count)…"
            let rel = fileURL.standardizedFileURL.path.replacingOccurrences(of: rootPath, with: url.lastPathComponent)
            if let track = await indexSingleFile(url: fileURL, folderId: folderId, relativePath: rel, existingPaths: &existingPaths) {
                results.append(track)
            }
        }
        return results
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
        // Deduplicate artwork by simple deterministic content hash to keep storage small for albums.
        let hash = Self.fnv1a64Hex(data)
        let fileName = "\(hash).img"
        let destination = artworkDirectoryURL.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? data.write(to: destination, options: .atomic)
        }
        return fileName
    }

    private func createDirectoriesIfNeeded() {
        try? FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: artworkDirectoryURL, withIntermediateDirectories: true)
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data)
        else {
            return
        }
        tracks = state.tracks
        folders = state.folders
    }

    private func save() {
        let state = PersistedState(tracks: tracks, folders: folders)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    // MARK: - Pure Grouping & Sorting Helpers (Unit Tested)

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
