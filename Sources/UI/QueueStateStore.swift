// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Queue state, sectioning, swipe, selection, and undo logic adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/PlayerQueue.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/QueueSwipeRow.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/QueueSelection.kt

import CoreGraphics
import Foundation
import Observation

// MARK: - Autoplay Mode

/// AutoPlay recommendation style matching Android `AutoplayModeHeaderPill` (`Familiar | Discovery`).
public enum AutoplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case familiar
    case discovery

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .familiar: return "Familiar"
        case .discovery: return "Discovery"
        }
    }

    public var subtitle: String {
        switch self {
        case .familiar: return "Similar music, selected to play next"
        case .discovery: return "Fresh discoveries inspired by what's playing"
        }
    }
}

// MARK: - Queue Sectioning

public enum QueueSectionKind: String, Equatable, Sendable {
    case previouslyPlayed
    case nextInQueue
    case nextFromContext
    case autoPlay
}

public struct QueueRowItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let track: Track
    public let queueIndex: Int
    public let upNextOffset: Int?
    public let section: QueueSectionKind

    public init(track: Track, queueIndex: Int, upNextOffset: Int?, section: QueueSectionKind) {
        self.id = "\(section.rawValue)_\(queueIndex)_\(track.id.uuidString)"
        self.track = track
        self.queueIndex = queueIndex
        self.upNextOffset = upNextOffset
        self.section = section
    }
}

/// Pure, testable queue sectioning plan matching Android `PlayerQueue.kt`.
public struct QueueSectionPlan: Equatable, Sendable {
    public let previouslyPlayed: [QueueRowItem]
    public let nextInQueue: [QueueRowItem]
    public let nextFromContext: [QueueRowItem]
    public let autoPlay: [QueueRowItem]
    public let contextTitle: String

    public static func build(
        queue: PlaybackQueue,
        userQueuedIds: Set<UUID>,
        autoplayEnabled: Bool,
        contextTitle: String? = nil,
        autoAddedTrackIds: Set<UUID>? = nil
    ) -> QueueSectionPlan {
        let resolvedContext: String = {
            if let title = contextTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            if let album = queue.currentTrack?.album.trimmingCharacters(in: .whitespacesAndNewlines),
               !album.isEmpty, album.lowercased() != "unknown album" {
                return album
            }
            return queue.currentTrack?.isOnline == true ? "YouTube Music" : "Library"
        }()

        let prevItems: [QueueRowItem] = queue.previousTracks.enumerated().map { idx, track in
            QueueRowItem(track: track, queueIndex: idx, upNextOffset: nil, section: .previouslyPlayed)
        }

        let startIndex = (queue.currentIndex ?? -1) + 1
        let upNext = queue.upNextTracks

        var nextInQueue: [QueueRowItem] = []
        var remaining: [(offset: Int, track: Track)] = []

        for (offset, track) in upNext.enumerated() {
            if userQueuedIds.contains(track.id) {
                nextInQueue.append(
                    QueueRowItem(
                        track: track,
                        queueIndex: startIndex + offset,
                        upNextOffset: offset,
                        section: .nextInQueue
                    )
                )
            } else {
                remaining.append((offset, track))
            }
        }

        var nextFrom: [QueueRowItem] = []
        var autoPlayItems: [QueueRowItem] = []

        // If AutoPlay is enabled and current track is online, treat trailing online radio tracks
        // from a different album/artist context (or all remaining online tracks when single-track radio)
        // as AutoPlay; otherwise keep them under "Next from <Source>".
        let currentIsOnline = queue.currentTrack?.isOnline == true
        let currentAlbum = queue.currentTrack?.album.lowercased() ?? ""

        for entry in remaining {
            let isLikelyAutoPlay: Bool
            if let autoAddedTrackIds {
                isLikelyAutoPlay = autoplayEnabled && autoAddedTrackIds.contains(entry.track.id)
            } else {
                isLikelyAutoPlay = autoplayEnabled
                    && currentIsOnline
                    && entry.track.isOnline
                    && (currentAlbum.isEmpty || entry.track.album.lowercased() != currentAlbum)
            }

            if isLikelyAutoPlay {
                autoPlayItems.append(
                    QueueRowItem(
                        track: entry.track,
                        queueIndex: startIndex + entry.offset,
                        upNextOffset: entry.offset,
                        section: .autoPlay
                    )
                )
            } else {
                nextFrom.append(
                    QueueRowItem(
                        track: entry.track,
                        queueIndex: startIndex + entry.offset,
                        upNextOffset: entry.offset,
                        section: .nextFromContext
                    )
                )
            }
        }

        return QueueSectionPlan(
            previouslyPlayed: prevItems,
            nextInQueue: nextInQueue,
            nextFromContext: nextFrom,
            autoPlay: autoPlayItems,
            contextTitle: resolvedContext
        )
    }
}

// MARK: - Swipe Action Classification

/// 45% horizontal swipe gesture classifier matching Android `QueueSwipeRow.kt`.
public enum QueueSwipeAction: Equatable, Sendable {
    case remove
    case addToQueue

    public static func resolve(
        translationX: CGFloat,
        rowWidth: CGFloat,
        thresholdRatio: CGFloat = 0.45
    ) -> QueueSwipeAction? {
        guard rowWidth > 0 else { return nil }
        let threshold = rowWidth * thresholdRatio
        if translationX <= -threshold {
            return .remove
        }
        if translationX >= threshold {
            return .addToQueue
        }
        return nil
    }
}

// MARK: - Multi-Select State

/// Pure multi-selection state matching Android `QueueSelection.kt`.
public struct QueueSelectionState: Equatable, Sendable {
    public private(set) var isSelecting: Bool = false
    public private(set) var selectedQueueIndices: Set<Int> = []

    public init(isSelecting: Bool = false, selectedQueueIndices: Set<Int> = []) {
        self.isSelecting = isSelecting
        self.selectedQueueIndices = selectedQueueIndices
    }

    public mutating func enter() {
        isSelecting = true
    }

    public mutating func exit() {
        isSelecting = false
        selectedQueueIndices.removeAll()
    }

    public mutating func toggleSelectionMode() {
        if isSelecting {
            exit()
        } else {
            enter()
        }
    }

    public mutating func toggle(queueIndex: Int) {
        if selectedQueueIndices.contains(queueIndex) {
            selectedQueueIndices.remove(queueIndex)
        } else {
            selectedQueueIndices.insert(queueIndex)
        }
    }

    public mutating func selectAll(indices: [Int]) {
        selectedQueueIndices = Set(indices)
    }

    public mutating func clearSelection() {
        selectedQueueIndices.removeAll()
    }

    public var count: Int { selectedQueueIndices.count }
}

// MARK: - Undo Snapshot

/// Immutable snapshot of upcoming queue tracks + user-queued IDs for Undo toast restoration.
public struct QueueUndoSnapshot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let message: String
    public let previousUpNext: [Track]
    public let previousUserQueuedIds: Set<UUID>

    public init(
        id: UUID = UUID(),
        message: String,
        previousUpNext: [Track],
        previousUserQueuedIds: Set<UUID>
    ) {
        self.id = id
        self.message = message
        self.previousUpNext = previousUpNext
        self.previousUserQueuedIds = previousUserQueuedIds
    }
}

// MARK: - Persisted Queue & Like Preferences

/// UserDefaults-backed preferences for Queue AutoPlay, Familiar/Discovery mode, and Liked tracks.
@MainActor
@Observable
public final class QueuePreferencesStore {
    public static let shared = QueuePreferencesStore()

    public static let autoplayEnabledKey = "rechord.queue.autoplayEnabled"
    public static let autoplayModeKey = "rechord.queue.autoplayMode"
    public static let likedTrackIdsKey = "rechord.player.likedTrackIds"

    private let defaults: UserDefaults

    public var autoplayEnabled: Bool {
        didSet { defaults.set(autoplayEnabled, forKey: Self.autoplayEnabledKey) }
    }

    public var autoplayMode: AutoplayMode {
        didSet { defaults.set(autoplayMode.rawValue, forKey: Self.autoplayModeKey) }
    }

    public private(set) var likedTrackKeys: Set<String> {
        didSet { defaults.set(Array(likedTrackKeys), forKey: Self.likedTrackIdsKey) }
    }

    /// Session-local set of track UUIDs added explicitly via "Play Next" / swipe-right "Add to queue".
    public var userQueuedTrackIds: Set<UUID> = []

    /// Optional context label (e.g. playlist or album name) shown in "Playing from …" / "Next from …".
    public var activeSourceName: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.autoplayEnabledKey) != nil {
            self.autoplayEnabled = defaults.bool(forKey: Self.autoplayEnabledKey)
        } else {
            self.autoplayEnabled = true
        }
        if let raw = defaults.string(forKey: Self.autoplayModeKey),
           let parsed = AutoplayMode(rawValue: raw) {
            self.autoplayMode = parsed
        } else {
            self.autoplayMode = .familiar
        }
        let savedLikes = defaults.stringArray(forKey: Self.likedTrackIdsKey) ?? []
        self.likedTrackKeys = Set(savedLikes)
    }

    public static func likeKey(for track: Track) -> String {
        if let videoId = track.youtubeVideoId, !videoId.isEmpty {
            return "ytm:\(videoId)"
        }
        return "local:\(track.relativePath)"
    }

    public func isLiked(_ track: Track) -> Bool {
        likedTrackKeys.contains(Self.likeKey(for: track))
    }

    @discardableResult
    public func toggleLike(_ track: Track) -> Bool {
        let key = Self.likeKey(for: track)
        if likedTrackKeys.contains(key) {
            likedTrackKeys.remove(key)
            return false
        } else {
            likedTrackKeys.insert(key)
            return true
        }
    }

    public func toggleAutoplay() {
        autoplayEnabled.toggle()
    }
}

// MARK: - PlaybackController Non-Invasive Queue Sync

/// Synchronizes reorder, bulk-remove, and undo operations onto `PlaybackController` using only its
/// existing public `removeFromQueue(at:)` and `enqueueNext(_:)` APIs without interrupting playback.
@MainActor
public enum PlaybackQueueSync {
    public static func replaceUpNext(on playback: PlaybackController, with newUpNext: [Track]) {
        guard let currentIndex = playback.queue.currentIndex else { return }
        let start = currentIndex + 1
        while playback.queue.activeTracks.count > start {
            playback.removeFromQueue(at: playback.queue.activeTracks.count - 1)
        }
        for track in newUpNext.reversed() {
            playback.enqueueNext(track)
        }
    }

    public static func moveUpNext(
        on playback: PlaybackController,
        from sourceOffset: Int,
        to destinationOffset: Int
    ) {
        var upNext = playback.queue.upNextTracks
        guard upNext.indices.contains(sourceOffset),
              destinationOffset >= 0, destinationOffset < upNext.count,
              sourceOffset != destinationOffset
        else { return }
        let moved = upNext.remove(at: sourceOffset)
        upNext.insert(moved, at: destinationOffset)
        replaceUpNext(on: playback, with: upNext)
    }

    public static func removeQueueIndices(
        _ indices: Set<Int>,
        on playback: PlaybackController,
        preferences: QueuePreferencesStore,
        message: String
    ) -> QueueUndoSnapshot? {
        guard let currentIndex = playback.queue.currentIndex else { return nil }
        let validUpcoming = indices.filter { $0 > currentIndex && playback.queue.activeTracks.indices.contains($0) }
        guard !validUpcoming.isEmpty else { return nil }

        let snapshot = QueueUndoSnapshot(
            message: message,
            previousUpNext: playback.queue.upNextTracks,
            previousUserQueuedIds: preferences.userQueuedTrackIds
        )

        for idx in validUpcoming.sorted(by: >) {
            let trackId = playback.queue.activeTracks[idx].id
            preferences.userQueuedTrackIds.remove(trackId)
            playback.removeFromQueue(at: idx)
        }
        return snapshot
    }

    public static func restore(
        snapshot: QueueUndoSnapshot,
        on playback: PlaybackController,
        preferences: QueuePreferencesStore
    ) {
        preferences.userQueuedTrackIds = snapshot.previousUserQueuedIds
        replaceUpNext(on: playback, with: snapshot.previousUpNext)
    }
}
