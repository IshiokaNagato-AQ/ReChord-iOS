// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CoreGraphics
import Foundation
import XCTest
@testable import ReChord

final class QueueLogicTests: XCTestCase {
    private func makeTrack(
        title: String,
        artist: String = "Artist",
        album: String = "Album A",
        videoId: String? = nil
    ) -> Track {
        Track(
            relativePath: videoId.map { "ytm://\($0)" } ?? "local/\(title).flac",
            fileName: "\(title).flac",
            format: videoId == nil ? .flac : .m4a,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: 180,
            youtubeVideoId: videoId
        )
    }

    func testPlaybackQueuePreviousTracksReorderAndReplaceUpNext() {
        let t0 = makeTrack(title: "Prev")
        let t1 = makeTrack(title: "Current")
        let t2 = makeTrack(title: "Next A")
        let t3 = makeTrack(title: "Next B")
        let t4 = makeTrack(title: "Next C")

        var queue = PlaybackQueue()
        queue.setQueue([t0, t1, t2, t3, t4], startAt: 1)

        XCTAssertEqual(queue.previousTracks.map(\.title), ["Prev"])
        XCTAssertEqual(queue.upNextTracks.map(\.title), ["Next A", "Next B", "Next C"])

        // Move "Next C" (offset 2) to offset 0
        queue.moveUpNext(from: 2, to: 0)
        XCTAssertEqual(queue.currentTrack?.title, "Current")
        XCTAssertEqual(queue.upNextTracks.map(\.title), ["Next C", "Next A", "Next B"])

        // Replace upcoming tracks cleanly without changing current track
        queue.replaceUpNext(with: [t3, t2])
        XCTAssertEqual(queue.currentTrack?.title, "Current")
        XCTAssertEqual(queue.upNextTracks.map(\.title), ["Next B", "Next A"])
    }

    func testQueueSectionPlanSplitsPreviouslyPlayedUserQueuedContextAndAutoPlay() {
        let prev = makeTrack(title: "Intro", album: "Main Album", videoId: "v0")
        let current = makeTrack(title: "Title Track", album: "Main Album", videoId: "v1")
        let userQueued = makeTrack(title: "Manual Pick", album: "Other Album", videoId: "v2")
        let sameAlbum = makeTrack(title: "Track 2", album: "Main Album", videoId: "v3")
        let radioAuto = makeTrack(title: "Radio Pick", album: "Different Album", videoId: "v4")

        var queue = PlaybackQueue()
        queue.setQueue([prev, current, userQueued, sameAlbum, radioAuto], startAt: 1)

        let plan = QueueSectionPlan.build(
            queue: queue,
            userQueuedIds: [userQueued.id],
            autoplayEnabled: true,
            contextTitle: "Main Album"
        )

        XCTAssertEqual(plan.previouslyPlayed.map(\.track.title), ["Intro"])
        XCTAssertEqual(plan.nextInQueue.map(\.track.title), ["Manual Pick"])
        XCTAssertEqual(plan.nextFromContext.map(\.track.title), ["Track 2"])
        XCTAssertEqual(plan.autoPlay.map(\.track.title), ["Radio Pick"])
        XCTAssertEqual(plan.contextTitle, "Main Album")

        // When AutoPlay is disabled, radio tracks stay under Next from <Source>
        let planNoAuto = QueueSectionPlan.build(
            queue: queue,
            userQueuedIds: [userQueued.id],
            autoplayEnabled: false,
            contextTitle: "Main Album"
        )
        XCTAssertTrue(planNoAuto.autoPlay.isEmpty)
        XCTAssertEqual(planNoAuto.nextFromContext.map(\.track.title), ["Track 2", "Radio Pick"])
    }

    func testQueueSwipeActionUses45PercentThreshold() {
        XCTAssertEqual(QueueSwipeAction.resolve(translationX: -180, rowWidth: 360), .remove)
        XCTAssertEqual(QueueSwipeAction.resolve(translationX: 162, rowWidth: 360), .addToQueue)
        XCTAssertNil(QueueSwipeAction.resolve(translationX: -120, rowWidth: 360))
        XCTAssertNil(QueueSwipeAction.resolve(translationX: 100, rowWidth: 360))
        XCTAssertNil(QueueSwipeAction.resolve(translationX: -200, rowWidth: 0))
    }

    func testQueueSelectionStateLifecycle() {
        var selection = QueueSelectionState()
        XCTAssertFalse(selection.isSelecting)
        XCTAssertEqual(selection.count, 0)

        selection.enter()
        XCTAssertTrue(selection.isSelecting)

        selection.toggle(queueIndex: 2)
        selection.toggle(queueIndex: 4)
        XCTAssertEqual(selection.selectedQueueIndices, [2, 4])
        XCTAssertEqual(selection.count, 2)

        selection.toggle(queueIndex: 2)
        XCTAssertEqual(selection.selectedQueueIndices, [4])

        selection.selectAll(indices: [2, 3, 4])
        XCTAssertEqual(selection.count, 3)

        selection.exit()
        XCTAssertFalse(selection.isSelecting)
        XCTAssertTrue(selection.selectedQueueIndices.isEmpty)
    }

    @MainActor
    func testUndoSnapshotRestoresRemovedTracksAndPreferences() {
        let suiteName = "rechord.tests.queue.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = QueuePreferencesStore(defaults: defaults)
        prefs.autoplayMode = .discovery
        prefs.autoplayEnabled = false

        // Verify persistence
        let reloaded = QueuePreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.autoplayMode, .discovery)
        XCTAssertFalse(reloaded.autoplayEnabled)

        let t0 = makeTrack(title: "Now", videoId: "n0")
        let t1 = makeTrack(title: "Up 1", videoId: "n1")
        let t2 = makeTrack(title: "Up 2", videoId: "n2")
        prefs.userQueuedTrackIds = [t1.id]

        let snapshot = QueueUndoSnapshot(
            message: "Removed \"Up 1\"",
            previousUpNext: [t1, t2],
            previousUserQueuedIds: prefs.userQueuedTrackIds
        )

        var queue = PlaybackQueue()
        queue.setQueue([t0, t1, t2], startAt: 0)
        queue.remove(at: 1)
        prefs.userQueuedTrackIds.remove(t1.id)
        XCTAssertEqual(queue.upNextTracks.map(\.title), ["Up 2"])

        // Restore from snapshot
        queue.replaceUpNext(with: snapshot.previousUpNext)
        prefs.userQueuedTrackIds = snapshot.previousUserQueuedIds
        XCTAssertEqual(queue.upNextTracks.map(\.title), ["Up 1", "Up 2"])
        XCTAssertTrue(prefs.userQueuedTrackIds.contains(t1.id))
    }
}
