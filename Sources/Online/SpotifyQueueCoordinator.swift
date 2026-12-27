// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Narrow playback sink so `SpotifyQueueCoordinator` can orchestrate ordered queues and
/// lookahead pre-matching without editing `PlaybackController` and with full unit-test isolation.
@MainActor
public protocol SpotifyPlaybackSink: AnyObject {
    var activeTracks: [Track] { get }
    var currentIndex: Int? { get }
    var currentTrack: Track? { get }
    func play(tracks: [Track], startingAt index: Int)
    func enqueueNext(_ track: Track)
    func removeFromQueue(at index: Int)
    func playOnlineTrackWithRadio(_ track: Track)
}

@MainActor
public final class PlaybackControllerSink: SpotifyPlaybackSink {
    private let playback: PlaybackController

    public init(playback: PlaybackController) {
        self.playback = playback
    }

    public var activeTracks: [Track] { playback.queue.activeTracks }
    public var currentIndex: Int? { playback.queue.currentIndex }
    public var currentTrack: Track? { playback.currentTrack }

    public func play(tracks: [Track], startingAt index: Int) {
        playback.play(tracks: tracks, startingAt: index)
    }

    public func enqueueNext(_ track: Track) {
        playback.enqueueNext(track)
    }

    public func removeFromQueue(at index: Int) {
        playback.removeFromQueue(at: index)
    }

    public func playOnlineTrackWithRadio(_ track: Track) {
        playback.playOnlineTrackWithRadio(track)
    }
}

/// Manages ordered Spotify tracklist playback:
/// - Queues the playlist/list tracks in order (never falls back to YouTube radio automatically)
/// - Pre-matches the next 2 tracks while the current track plays
/// - Skips unmatchable tracks and marks them unavailable so rows grey out visibly
/// - Supports an explicit user-triggered "Start radio" action
@MainActor
@Observable
public final class SpotifyQueueCoordinator {
    public private(set) var unavailableTrackIds: Set<String> = []
    public private(set) var matchingTrackId: String?
    public private(set) var isStartingPlayback: Bool = false
    public private(set) var lastErrorMessage: String?

    public let prematchLookahead: Int

    private let matcher: SpotifyTrackMatcher
    private var activeSessionId: UUID?
    private var sessionReferences: [SpotifyTrackReference] = []
    private var nextCursorToMatch: Int = 0
    private var sessionTrackIds: Set<UUID> = []
    private var prematchTask: Task<Void, Never>?
    private var prematchingSessionId: UUID?

    public init(
        matcher: SpotifyTrackMatcher = .shared,
        prematchLookahead: Int = 2
    ) {
        self.matcher = matcher
        self.prematchLookahead = max(1, prematchLookahead)
    }

    public func isUnavailable(_ spotifyTrackId: String) -> Bool {
        unavailableTrackIds.contains(spotifyTrackId)
    }

    public func clearUnavailableStatus() {
        unavailableTrackIds.removeAll()
    }

    /// Starts ordered playback from `list` at `index` (or shuffled order if `shuffle == true`).
    /// Immediately queues the first matchable track (skipping unmatchable ones) and pre-matches
    /// the next `prematchLookahead` (2) tracks in order without triggering YouTube radio.
    public func playList(
        _ list: [SpotifyTrackReference],
        startingAt index: Int = 0,
        shuffle: Bool = false,
        sink: any SpotifyPlaybackSink
    ) async {
        guard !list.isEmpty else { return }

        prematchTask?.cancel()
        prematchTask = nil
        prematchingSessionId = nil

        let sessionId = UUID()
        activeSessionId = sessionId
        sessionTrackIds.removeAll()
        lastErrorMessage = nil
        isStartingPlayback = true

        let ordered: [SpotifyTrackReference]
        if shuffle {
            ordered = list.shuffled()
        } else {
            let safeIndex = max(0, min(index, list.count - 1))
            ordered = Array(list[safeIndex...])
        }
        sessionReferences = ordered
        nextCursorToMatch = 0

        var startedTrack: Track?
        while nextCursorToMatch < sessionReferences.count {
            guard activeSessionId == sessionId, !Task.isCancelled else {
                isStartingPlayback = false
                matchingTrackId = nil
                return
            }
            let ref = sessionReferences[nextCursorToMatch]
            nextCursorToMatch += 1
            matchingTrackId = ref.id

            if let matched = await matcher.match(ref) {
                guard activeSessionId == sessionId, !Task.isCancelled else {
                    isStartingPlayback = false
                    matchingTrackId = nil
                    return
                }
                unavailableTrackIds.remove(ref.id)
                startedTrack = matched
                break
            } else {
                unavailableTrackIds.insert(ref.id)
                AppLog.log("Spotify-Match", "Marked unavailable & skipped \"\(ref.title)\" (id=\(ref.id))", level: .info)
            }
        }

        matchingTrackId = nil
        isStartingPlayback = false

        guard activeSessionId == sessionId, !Task.isCancelled else { return }

        guard let firstTrack = startedTrack else {
            lastErrorMessage = "No playable matches found on YouTube Music."
            activeSessionId = nil
            sessionReferences = []
            return
        }

        sessionTrackIds.insert(firstTrack.id)
        sink.play(tracks: [firstTrack], startingAt: 0)

        // Pre-match the next 2 tracks in exact order while the current track plays.
        // Serialized through `prematchTask` so a synchronous `handleCurrentTrackChanged`
        // triggered by `sink.play` cannot race with or cancel this session's prematch pass.
        await runSerializedPrematch(for: sessionId, sink: sink)
    }

    /// Explicit user-triggered "Start radio" action for a Spotify track.
    public func startRadio(
        for reference: SpotifyTrackReference,
        sink: any SpotifyPlaybackSink
    ) async {
        prematchTask?.cancel()
        prematchTask = nil
        prematchingSessionId = nil
        activeSessionId = nil
        sessionReferences = []
        sessionTrackIds.removeAll()
        lastErrorMessage = nil
        isStartingPlayback = true
        matchingTrackId = reference.id

        let matched = await matcher.match(reference)

        matchingTrackId = nil
        isStartingPlayback = false

        guard let matched else {
            unavailableTrackIds.insert(reference.id)
            lastErrorMessage = "No YouTube Music match found for \"\(reference.title)\"."
            return
        }

        unavailableTrackIds.remove(reference.id)
        sink.playOnlineTrackWithRadio(matched)
    }

    /// Call whenever `playback.currentTrack` changes so the coordinator pre-matches the next 2 tracks
    /// as the user progresses through a Spotify list (and stops if the user switches away from Spotify).
    public func handleCurrentTrackChanged(
        _ currentTrack: Track?,
        sink: any SpotifyPlaybackSink
    ) {
        // Do not tear down a session that is still matching its initial track before `sink.play` runs (`B1.5`).
        guard !isStartingPlayback else { return }
        guard let sessionId = activeSessionId else { return }
        guard let currentTrack, sessionTrackIds.contains(currentTrack.id) else {
            // User switched to a non-Spotify track or stopped playback; end the Spotify session.
            prematchTask?.cancel()
            prematchTask = nil
            prematchingSessionId = nil
            activeSessionId = nil
            sessionReferences = []
            sessionTrackIds.removeAll()
            return
        }

        // If a prematch pass is already running for this exact session, let it finish cleanly
        // rather than cancelling it mid-flight (B1.5 race fix).
        if prematchingSessionId == sessionId, prematchTask != nil {
            return
        }

        prematchTask?.cancel()
        prematchingSessionId = sessionId
        prematchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.prematchingSessionId == sessionId {
                    self.prematchingSessionId = nil
                    self.prematchTask = nil
                }
            }
            await self.prematchAheadIfNeeded(for: sessionId, sink: sink)
        }
    }

    private func runSerializedPrematch(for sessionId: UUID, sink: any SpotifyPlaybackSink) async {
        if prematchingSessionId == sessionId, let existing = prematchTask {
            await existing.value
            return
        }
        prematchTask?.cancel()
        prematchingSessionId = sessionId
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.prematchingSessionId == sessionId {
                    self.prematchingSessionId = nil
                    self.prematchTask = nil
                }
            }
            await self.prematchAheadIfNeeded(for: sessionId, sink: sink)
        }
        prematchTask = task
        await task.value
    }

    /// Pre-matches until at least `prematchLookahead` (2) tracks are queued ahead of the current track.
    public func prematchAheadIfNeeded(
        for sessionId: UUID? = nil,
        sink: any SpotifyPlaybackSink
    ) async {
        let targetSession = sessionId ?? activeSessionId
        guard let targetSession, activeSessionId == targetSession else { return }

        while activeSessionId == targetSession,
              !Task.isCancelled,
              nextCursorToMatch < sessionReferences.count,
              remainingQueuedAhead(in: sink) < prematchLookahead {
            let ref = sessionReferences[nextCursorToMatch]
            nextCursorToMatch += 1

            if let matched = await matcher.match(ref) {
                guard activeSessionId == targetSession, !Task.isCancelled else { return }
                unavailableTrackIds.remove(ref.id)
                sessionTrackIds.insert(matched.id)
                appendPreservingOrder(matched, to: sink)
                AppLog.log(
                    "Spotify-Match",
                    "Pre-matched & queued \"\(ref.title)\" (ahead=\(remainingQueuedAhead(in: sink)))",
                    level: .debug
                )
            } else {
                guard activeSessionId == targetSession, !Task.isCancelled else { return }
                unavailableTrackIds.insert(ref.id)
                AppLog.log("Spotify-Match", "Skipped unavailable upcoming track \"\(ref.title)\" (id=\(ref.id))", level: .info)
            }
        }
    }

    private func remainingQueuedAhead(in sink: any SpotifyPlaybackSink) -> Int {
        guard let idx = sink.currentIndex else { return 0 }
        return max(0, sink.activeTracks.count - 1 - idx)
    }

    /// Appends `track` to the tail of `sink`'s queue in exact FIFO order using only
    /// `PlaybackController`'s public `enqueueNext` / `removeFromQueue` API.
    private func appendPreservingOrder(_ track: Track, to sink: any SpotifyPlaybackSink) {
        guard let currentIdx = sink.currentIndex else {
            sink.enqueueNext(track)
            return
        }
        let existingUpNext: [Track]
        if currentIdx + 1 < sink.activeTracks.count {
            existingUpNext = Array(sink.activeTracks[(currentIdx + 1)...])
        } else {
            existingUpNext = []
        }

        if existingUpNext.isEmpty {
            sink.enqueueNext(track)
            return
        }

        for _ in 0..<existingUpNext.count {
            sink.removeFromQueue(at: currentIdx + 1)
        }

        let combined = existingUpNext + [track]
        for item in combined.reversed() {
            sink.enqueueNext(item)
        }
    }
}
