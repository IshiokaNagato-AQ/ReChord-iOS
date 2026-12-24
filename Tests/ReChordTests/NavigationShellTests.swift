// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CoreGraphics
import XCTest
@testable import ReChord

final class NavigationShellTests: XCTestCase {
    func testTabOrderMatchesHomeExploreLibrarySearch() {
        XCTAssertEqual(ReChordTab.allCases, [.home, .explore, .library, .search])
        XCTAssertEqual(ReChordTab.pillTabs, [.home, .explore, .library])
        XCTAssertEqual(ReChordTab.allCases.map(\.title), ["Home", "Explore", "Library", "Search"])
    }

    func testBottomScrollClearanceClearsFloatingChrome() {
        XCTAssertGreaterThanOrEqual(ReChordTheme.bottomScrollClearance(hasActiveTrack: false), 140)
        XCTAssertGreaterThanOrEqual(ReChordTheme.bottomScrollClearance(hasActiveTrack: true), 210)
        XCTAssertGreaterThan(
            ReChordTheme.bottomScrollClearance(hasActiveTrack: true),
            ReChordTheme.bottomScrollClearance(hasActiveTrack: false)
        )
    }

    func testMiniPlayerGestureResolution() {
        // Horizontal swipe left -> next track
        XCTAssertEqual(
            MiniPlayerGestureAction.resolveDrag(translation: CGSize(width: -80, height: 10)),
            .next
        )
        // Horizontal swipe right -> previous track
        XCTAssertEqual(
            MiniPlayerGestureAction.resolveDrag(translation: CGSize(width: 80, height: -5)),
            .previous
        )
        // Vertical pull up -> expand Now Playing
        XCTAssertEqual(
            MiniPlayerGestureAction.resolveDrag(translation: CGSize(width: 10, height: -60)),
            .expand
        )
        // Shallow diagonal pull up fails vertical bias
        XCTAssertNil(
            MiniPlayerGestureAction.resolveDrag(translation: CGSize(width: 50, height: -50))
        )
        // Sub-threshold drag does nothing
        XCTAssertNil(
            MiniPlayerGestureAction.resolveDrag(translation: CGSize(width: 30, height: -20))
        )
    }

    func testSharedShimmerClockAndLosslessCycle() {
        // Shared shimmer clock wraps cleanly in -1 ... 1 over 1.4 s
        XCTAssertEqual(ReChordShimmerClock.phase(for: 0.0, period: 1.4), -1.0, accuracy: 0.001)
        XCTAssertEqual(ReChordShimmerClock.phase(for: 0.7, period: 1.4), 0.0, accuracy: 0.001)
        XCTAssertEqual(ReChordShimmerClock.phase(for: 2.1, period: 1.4), 0.0, accuracy: 0.001)

        // Lossless shimmer sweeps for 1.4 s and rests for 4.6 s (6.0 s cycle)
        XCTAssertEqual(ReChordShimmerClock.losslessShimmerProgress(for: 0.7) ?? -1, 0.5, accuracy: 0.001)
        XCTAssertNil(ReChordShimmerClock.losslessShimmerProgress(for: 2.0))
        XCTAssertNil(ReChordShimmerClock.losslessShimmerProgress(for: 5.9))
        XCTAssertEqual(ReChordShimmerClock.losslessShimmerProgress(for: 6.7) ?? -1, 0.5, accuracy: 0.001)
    }

    func testNowPlayingPresentationMapsMiniPlayerAndQueueRoutes() {
        XCTAssertFalse(NowPlayingPresentation.player.startsInQueue)
        XCTAssertTrue(NowPlayingPresentation.queue.startsInQueue)
        XCTAssertNotEqual(NowPlayingPresentation.player.id, NowPlayingPresentation.queue.id)
    }
}
