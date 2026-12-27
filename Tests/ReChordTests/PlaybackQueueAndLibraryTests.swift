// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class PlaybackQueueAndLibraryTests: XCTestCase {

    private func makeTrack(
        title: String,
        artist: String = "Artist",
        album: String = "Album",
        albumArtist: String? = nil,
        disc: Int? = 1,
        track: Int? = nil
    ) -> Track {
        Track(
            bookmarkData: Data([0x01]),
            relativePath: "\(album)/\(title).flac",
            fileName: "\(title).flac",
            format: .flac,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            trackNumber: track,
            discNumber: disc,
            durationSeconds: 180,
            sampleRateHz: 96_000,
            bitDepth: 24,
            channels: 2
        )
    }

    func testAlbumSortingRespectsDiscAndTrackOrder() {
        let tracks = [
            makeTrack(title: "Bonus Untagged", disc: 1, track: nil),
            makeTrack(title: "Disc 2 Track 1", disc: 2, track: 1),
            makeTrack(title: "Disc 1 Track 3", disc: 1, track: 3),
            makeTrack(title: "Disc 1 Track 1", disc: 1, track: 1),
        ]

        let sorted = LibraryStore.sortAlbumTracks(tracks)
        XCTAssertEqual(sorted.map(\.title), [
            "Disc 1 Track 1",
            "Disc 1 Track 3",
            "Bonus Untagged",
            "Disc 2 Track 1",
        ])
    }

    func testAlbumGroupingMergesCompilationByAlbumArtist() {
        let tracks = [
            makeTrack(title: "Song A", artist: "Performer 1", album: "OST", albumArtist: "Various Artists", track: 1),
            makeTrack(title: "Song B", artist: "Performer 2", album: "OST", albumArtist: "Various Artists", track: 2),
        ]

        let albums = LibraryStore.groupAlbums(from: tracks)
        XCTAssertEqual(albums.count, 1)
        XCTAssertEqual(albums[0].artist, "Various Artists")
        XCTAssertEqual(albums[0].tracks.count, 2)
    }

    func testQueueRepeatModesAndAutoAdvance() {
        let t1 = makeTrack(title: "One", track: 1)
        let t2 = makeTrack(title: "Two", track: 2)
        var queue = PlaybackQueue()
        queue.setQueue([t1, t2], startAt: 1)

        // Repeat off -> no next track after last.
        queue.repeatMode = .off
        XCTAssertNil(queue.nextTrackIndex(forAutoAdvance: true))

        // Repeat all -> wraps to 0.
        queue.repeatMode = .all
        XCTAssertEqual(queue.nextTrackIndex(forAutoAdvance: true), 0)

        // Repeat one -> stays on current track on auto-advance, advances on manual skip.
        queue.repeatMode = .one
        XCTAssertEqual(queue.nextTrackIndex(forAutoAdvance: true), 1)
        XCTAssertNil(queue.nextTrackIndex(forAutoAdvance: false))
    }

    func testShuffleKeepsCurrentTrackAtIndexZero() {
        let tracks = (1...6).map { makeTrack(title: "Track \($0)", track: $0) }
        var queue = PlaybackQueue()
        queue.setQueue(tracks, startAt: 3)
        let currentID = queue.currentTrack?.id

        queue.toggleShuffle()
        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.currentTrack?.id, currentID)

        queue.toggleShuffle()
        XCTAssertFalse(queue.isShuffled)
        XCTAssertEqual(queue.currentTrack?.id, currentID)
        XCTAssertEqual(queue.currentIndex, 3)
    }

    func testQueueClearResetsAllState() {
        let tracks = (1...3).map { makeTrack(title: "Track \($0)", track: $0) }
        var queue = PlaybackQueue()
        queue.setQueue(tracks, startAt: 1)
        XCTAssertEqual(queue.activeTracks.count, 3)

        queue.clear()
        XCTAssertTrue(queue.activeTracks.isEmpty)
        XCTAssertTrue(queue.originalTracks.isEmpty)
        XCTAssertNil(queue.currentIndex)
        XCTAssertNil(queue.currentTrack)
    }

    func testShuffleAndUnshufflePreservesEnqueuedTracksAndDuplicates() {
        let t1 = makeTrack(title: "One", track: 1)
        let t2 = makeTrack(title: "Two", track: 2)
        let t3 = makeTrack(title: "Three", track: 3)
        let enqueued = makeTrack(title: "Inserted", track: 99)

        var queue = PlaybackQueue()
        queue.setQueue([t1, t2, t3], startAt: 0)
        queue.toggleShuffle()
        queue.enqueueNext(enqueued)

        XCTAssertEqual(queue.activeTracks.count, 4)
        XCTAssertEqual(queue.activeTracks[1].id, enqueued.id)

        queue.toggleShuffle()
        XCTAssertFalse(queue.isShuffled)
        XCTAssertEqual(queue.activeTracks.count, 4)
        XCTAssertTrue(queue.activeTracks.contains(where: { $0.id == enqueued.id }))

        // Duplicate removal removes only one occurrence, not all matching IDs.
        queue.append(t2)
        let countBefore = queue.activeTracks.filter { $0.id == t2.id }.count
        XCTAssertEqual(countBefore, 2)
        if let dupIdx = queue.activeTracks.lastIndex(where: { $0.id == t2.id }) {
            queue.remove(at: dupIdx)
        }
        XCTAssertEqual(queue.activeTracks.filter { $0.id == t2.id }.count, 1)
        XCTAssertEqual(queue.originalTracks.filter { $0.id == t2.id }.count, 1)
    }

    func testEOFDetectionForReplayDeadlockGuard() {
        XCTAssertTrue(PlaybackController.isAtEndOfTrack(currentTimeSeconds: 180.0, durationSeconds: 180.0))
        XCTAssertTrue(PlaybackController.isAtEndOfTrack(currentTimeSeconds: 179.8, durationSeconds: 180.0))
        XCTAssertFalse(PlaybackController.isAtEndOfTrack(currentTimeSeconds: 90.0, durationSeconds: 180.0))
        XCTAssertFalse(PlaybackController.isAtEndOfTrack(currentTimeSeconds: 0.0, durationSeconds: 0.0))
    }

    func testAutoplayPreferencesDefaultsAndOverrides() {
        let suite = "rechord.test.autoplay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(PlaybackController.isAutoplayEnabled(defaults: defaults))
        XCTAssertEqual(PlaybackController.currentAutoplayMode(defaults: defaults), "familiar")

        defaults.set(false, forKey: "rechord.queue.autoplayEnabled")
        defaults.set("discovery", forKey: "rechord.queue.autoplayMode")
        XCTAssertFalse(PlaybackController.isAutoplayEnabled(defaults: defaults))
        XCTAssertEqual(PlaybackController.currentAutoplayMode(defaults: defaults), "discovery")
    }

    // MARK: - B7 / BUG-16: LibraryStore Sanitizers, Corrupt JSON Backup & Supported Extensions

    @MainActor
    func testLibraryStoreBacksUpCorruptIndexAndSanitizesArtworkPaths() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-lib-corrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let corruptURL = tempDir.appendingPathComponent("library.json")
        try Data("{not valid json".utf8).write(to: corruptURL)

        let store = LibraryStore(storageRoot: tempDir)
        XCTAssertTrue(store.tracks.isEmpty)
        XCTAssertNotNil(store.lastError)

        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("library.json.corrupt.") }))

        XCTAssertEqual(LibraryStore.sanitizedArtworkFileName("../../evil.img"), "evil.img")
        XCTAssertNil(LibraryStore.sanitizedArtworkFileName(".."))
        XCTAssertTrue(AudioFileFormat.supportedExtensions.contains("wav"))
        XCTAssertTrue(AudioFileFormat.supportedExtensions.contains("aiff"))
        XCTAssertTrue(AudioFileFormat.supportedExtensions.contains("aac"))
    }
}
