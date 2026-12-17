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
}
