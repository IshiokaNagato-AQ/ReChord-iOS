// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CoreGraphics
import XCTest
@testable import ReChord

final class NowPlayingDefaultTests: XCTestCase {
    private func makeTrack(title: String, album: String = "Finale", videoId: String? = nil) -> Track {
        Track(
            relativePath: videoId.map { "ytm://\($0)" } ?? "local/\(title).flac",
            fileName: "\(title).flac",
            format: videoId == nil ? .flac : .m4a,
            title: title,
            artist: "Red Velvet",
            album: album,
            durationSeconds: 210,
            youtubeVideoId: videoId
        )
    }

    func testArtworkSwipeActionClassification() {
        XCTAssertEqual(NowPlayingArtworkSwipeAction.resolve(translation: CGSize(width: -90, height: 10)), .next)
        XCTAssertEqual(NowPlayingArtworkSwipeAction.resolve(translation: CGSize(width: 90, height: -8)), .previous)
        XCTAssertEqual(NowPlayingArtworkSwipeAction.resolve(translation: CGSize(width: 10, height: -90)), .openQueue)
        XCTAssertEqual(NowPlayingArtworkSwipeAction.resolve(translation: CGSize(width: -12, height: 110)), .dismiss)
        XCTAssertNil(NowPlayingArtworkSwipeAction.resolve(translation: CGSize(width: 30, height: 25)))
    }

    func testOriginCaptionResolution() {
        let track = makeTrack(title: "Psycho", album: "The ReVe Festival")
        XCTAssertEqual(
            NowPlayingOriginCaption.resolve(activeSourceName: "Looks Can Kill", track: track),
            "Playing from Looks Can Kill"
        )
        XCTAssertEqual(
            NowPlayingOriginCaption.resolve(activeSourceName: nil, track: track),
            "Playing from The ReVe Festival"
        )
        let onlineNoAlbum = makeTrack(title: "Song", album: "Unknown Album", videoId: "abc123")
        XCTAssertEqual(
            NowPlayingOriginCaption.resolve(activeSourceName: "", track: onlineNoAlbum),
            "Playing from YouTube Music"
        )
        let localNoAlbum = makeTrack(title: "Song", album: "", videoId: nil)
        XCTAssertEqual(
            NowPlayingOriginCaption.resolve(activeSourceName: nil, track: localNoAlbum),
            "Playing from Library"
        )
    }

    func testSyncedLyricStripSplitsWordTimedLines() {
        let doc = LyricsDocument(
            provider: "BetterLyrics",
            syncMode: .wordSynced,
            lines: [
                LyricsLine(
                    id: 0,
                    startTime: 10.0,
                    endTime: 16.0,
                    text: "Hey now we'll be okay",
                    words: [
                        LyricsWord(id: 0, startTime: 10.0, endTime: 12.0, text: "Hey now "),
                        LyricsWord(id: 1, startTime: 12.0, endTime: 16.0, text: "we'll be okay"),
                    ]
                )
            ]
        )

        let midLine = NowPlayingLyricStripModel.resolve(
            state: .loaded(doc),
            currentTimeSeconds: 11.0,
            offsetSeconds: 0,
            romanizationEnabled: false
        )
        XCTAssertEqual(midLine?.sungPrefix, "Hey now ")
        XCTAssertEqual(midLine?.unsungSuffix, "we'll be okay")

        let notFound = NowPlayingLyricStripModel.resolve(
            state: .notFound,
            currentTimeSeconds: 11.0,
            offsetSeconds: 0,
            romanizationEnabled: false
        )
        XCTAssertNil(notFound)
    }

    func testThemeStyleDifferentiatesDarkAmoledAndLight() {
        let dark = NowPlayingThemeStyle.resolve(palette: .dark, mesh: .fallback)
        let amoled = NowPlayingThemeStyle.resolve(palette: .amoled, mesh: .fallback)
        let light = NowPlayingThemeStyle.resolve(palette: .light, mesh: .fallback)

        XCTAssertFalse(dark.isLightMode)
        XCTAssertFalse(dark.isTrueBlack)

        XCTAssertFalse(amoled.isLightMode)
        XCTAssertTrue(amoled.isTrueBlack)

        XCTAssertTrue(light.isLightMode)
        XCTAssertFalse(light.isTrueBlack)
    }
}
