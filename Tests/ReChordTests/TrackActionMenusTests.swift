// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class TrackActionMenusTests: XCTestCase {
    private func makeOnlineTrack(
        title: String = "Nightcall",
        artist: String = "Kavinsky",
        album: String = "OutRun",
        videoId: String? = "MV_3Dpw-BRY"
    ) -> Track {
        Track(
            relativePath: "yt/\(videoId ?? "none")",
            fileName: "\(videoId ?? "none").m4a",
            format: .m4a,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: 258,
            youtubeVideoId: videoId
        )
    }

    private func makeLocalTrack(
        title: String = "Time",
        artist: String = "Pink Floyd",
        album: String = "The Dark Side of the Moon"
    ) -> Track {
        Track(
            relativePath: "Pink Floyd/Time.flac",
            fileName: "Time.flac",
            format: .flac,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: 413,
            sampleRateHz: 96_000,
            bitDepth: 24
        )
    }

    func testOnlineTrackMenuIncludesRadioAndYouTubeShareURL() {
        let track = makeOnlineTrack()
        let actions = TrackMenuAvailability.availableActions(
            for: track,
            hasGoToArtist: true,
            hasGoToAlbum: true,
            canRemoveFromQueue: true,
            canRemoveFromLibrary: true // online tracks cannot be removed from local library
        )

        XCTAssertEqual(
            actions,
            [.playNext, .addToQueue, .toggleLike, .startRadio, .goToArtist, .goToAlbum, .share, .removeFromQueue]
        )

        let payload = TrackMenuAvailability.sharePayload(for: track)
        XCTAssertEqual(payload?.text, "Nightcall — Kavinsky")
        XCTAssertEqual(payload?.url?.absoluteString, "https://music.youtube.com/watch?v=MV_3Dpw-BRY")
    }

    func testLocalTrackMenuExcludesRadioAndIncludesRemoveFromLibrary() {
        let track = makeLocalTrack()
        let actions = TrackMenuAvailability.availableActions(
            for: track,
            hasGoToArtist: true,
            hasGoToAlbum: true,
            canRemoveFromQueue: false,
            canRemoveFromLibrary: true
        )

        XCTAssertFalse(actions.contains(.startRadio))
        XCTAssertTrue(actions.contains(.playNext))
        XCTAssertTrue(actions.contains(.addToQueue))
        XCTAssertTrue(actions.contains(.toggleLike))
        XCTAssertTrue(actions.contains(.goToArtist))
        XCTAssertTrue(actions.contains(.goToAlbum))
        XCTAssertTrue(actions.contains(.share))
        XCTAssertTrue(actions.contains(.removeFromLibrary))

        let payload = TrackMenuAvailability.sharePayload(for: track)
        XCTAssertEqual(payload?.text, "Time — Pink Floyd")
        XCTAssertNil(payload?.url)
    }

    func testTrackMenuOmitsArtistAndAlbumNavigationWhenMetadataIsPlaceholder() {
        let track = makeOnlineTrack(artist: "Unknown Artist", album: "YouTube Music")
        let actions = TrackMenuAvailability.availableActions(
            for: track,
            hasGoToArtist: true,
            hasGoToAlbum: true
        )

        XCTAssertFalse(actions.contains(.goToArtist))
        XCTAssertFalse(actions.contains(.goToAlbum))
    }

    func testCollectionMenuAvailabilityRespectsProvidedHandlersAndShare() {
        let full = CollectionMenuAvailability.availableActions(
            hasPlay: true,
            hasShuffle: true,
            hasPlayNext: true,
            hasAddToQueue: true,
            shareText: "Chill Mix"
        )
        XCTAssertEqual(full, [.play, .shuffle, .playNext, .addToQueue, .share])

        let minimal = CollectionMenuAvailability.availableActions(
            hasPlay: true,
            hasShuffle: false,
            hasPlayNext: false,
            hasAddToQueue: false,
            shareText: "   ",
            shareURL: nil
        )
        XCTAssertEqual(minimal, [.play])
    }
}
