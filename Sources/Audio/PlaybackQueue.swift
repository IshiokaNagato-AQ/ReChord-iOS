// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    public var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

/// Pure, testable playback queue state supporting shuffle and repeat modes.
public struct PlaybackQueue: Equatable, Sendable {
    public private(set) var originalTracks: [Track] = []
    public private(set) var activeTracks: [Track] = []
    public private(set) var currentIndex: Int?
    public private(set) var isShuffled: Bool = false
    public var repeatMode: RepeatMode = .off

    public init() {}

    public var currentTrack: Track? {
        guard let currentIndex, activeTracks.indices.contains(currentIndex) else { return nil }
        return activeTracks[currentIndex]
    }

    public var upNextTracks: [Track] {
        guard let currentIndex, currentIndex + 1 < activeTracks.count else { return [] }
        return Array(activeTracks[(currentIndex + 1)...])
    }

    public var previousTracks: [Track] {
        guard let currentIndex, currentIndex > 0 else { return [] }
        return Array(activeTracks[0..<currentIndex])
    }

    public mutating func clear() {
        originalTracks = []
        activeTracks = []
        currentIndex = nil
    }

    public mutating func moveUpNext(from sourceOffset: Int, to destinationOffset: Int) {
        guard let currentIndex else { return }
        let start = currentIndex + 1
        let upNextCount = activeTracks.count - start
        guard upNextCount > 1,
              sourceOffset >= 0, sourceOffset < upNextCount,
              destinationOffset >= 0, destinationOffset < upNextCount,
              sourceOffset != destinationOffset
        else { return }

        let moved = activeTracks.remove(at: start + sourceOffset)
        activeTracks.insert(moved, at: start + destinationOffset)
        if !isShuffled {
            originalTracks = activeTracks
        }
    }

    public mutating func insert(_ track: Track, at index: Int) {
        let clamped = max(0, min(index, activeTracks.count))
        activeTracks.insert(track, at: clamped)
        if !isShuffled {
            originalTracks = activeTracks
        } else {
            originalTracks.append(track)
        }
        if let current = currentIndex, clamped <= current {
            currentIndex = current + 1
        } else if currentIndex == nil {
            currentIndex = 0
        }
    }

    public mutating func replaceUpNext(with tracks: [Track]) {
        guard let currentIndex else {
            setQueue(tracks, startAt: 0)
            return
        }
        let prefix = Array(activeTracks[0...currentIndex])
        activeTracks = prefix + tracks
        if !isShuffled {
            originalTracks = activeTracks
        }
    }

    public mutating func setQueue(_ tracks: [Track], startAt index: Int = 0) {
        originalTracks = tracks
        guard !tracks.isEmpty else {
            activeTracks = []
            currentIndex = nil
            return
        }
        let clamped = max(0, min(index, tracks.count - 1))
        if isShuffled {
            let selected = tracks[clamped]
            var others = tracks
            others.remove(at: clamped)
            others.shuffle()
            activeTracks = [selected] + others
            currentIndex = 0
        } else {
            activeTracks = tracks
            currentIndex = clamped
        }
    }

    /// Starts a freshly shuffled queue picking a random starting track instead of pinning index 0.
    public mutating func setShuffledQueue(_ tracks: [Track]) {
        isShuffled = true
        guard !tracks.isEmpty else {
            clear()
            return
        }
        let randomStart = Int.random(in: tracks.indices)
        setQueue(tracks, startAt: randomStart)
    }

    /// Starts an ordered queue with shuffle explicitly disabled.
    public mutating func setOrderedQueue(_ tracks: [Track], startAt index: Int = 0) {
        isShuffled = false
        setQueue(tracks, startAt: index)
    }

    public mutating func toggleShuffle() {
        isShuffled.toggle()
        guard let currentIndex, activeTracks.indices.contains(currentIndex) else { return }
        let current = activeTracks[currentIndex]
        if isShuffled {
            var others = originalTracks
            if let removeIdx = others.firstIndex(where: { $0.id == current.id }) {
                others.remove(at: removeIdx)
            }
            others.shuffle()
            activeTracks = [current] + others
            self.currentIndex = 0
        } else {
            activeTracks = originalTracks
            self.currentIndex = originalTracks.firstIndex(where: { $0.id == current.id }) ?? 0
        }
    }

    public mutating func enqueueNext(_ track: Track) {
        guard let currentIndex else {
            setQueue([track], startAt: 0)
            return
        }
        let insertIndex = min(currentIndex + 1, activeTracks.count)
        activeTracks.insert(track, at: insertIndex)
        if !isShuffled {
            originalTracks = activeTracks
        } else {
            let current = activeTracks[currentIndex]
            if let origIdx = originalTracks.firstIndex(where: { $0.id == current.id }) {
                originalTracks.insert(track, at: min(origIdx + 1, originalTracks.count))
            } else {
                originalTracks.append(track)
            }
        }
    }

    public mutating func append(_ track: Track) {
        if activeTracks.isEmpty {
            setQueue([track], startAt: 0)
        } else {
            activeTracks.append(track)
            originalTracks.append(track)
        }
    }

    public mutating func remove(at index: Int) {
        guard activeTracks.indices.contains(index) else { return }
        let removed = activeTracks.remove(at: index)
        if let origIdx = originalTracks.firstIndex(where: { $0.id == removed.id }) {
            originalTracks.remove(at: origIdx)
        }
        guard let current = currentIndex else { return }
        if activeTracks.isEmpty {
            currentIndex = nil
        } else if index < current {
            currentIndex = current - 1
        } else if index == current {
            currentIndex = min(current, activeTracks.count - 1)
        }
    }

    /// Returns the index that naturally follows `currentIndex` for gapless auto-advance.
    public func nextTrackIndex(forAutoAdvance: Bool) -> Int? {
        guard let currentIndex, !activeTracks.isEmpty else { return nil }
        if forAutoAdvance && repeatMode == .one {
            return currentIndex
        }
        if currentIndex + 1 < activeTracks.count {
            return currentIndex + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    public func previousTrackIndex() -> Int? {
        guard let currentIndex, !activeTracks.isEmpty else { return nil }
        if currentIndex > 0 {
            return currentIndex - 1
        }
        if repeatMode == .all {
            return activeTracks.count - 1
        }
        return nil
    }

    @discardableResult
    public mutating func select(index: Int) -> Track? {
        guard activeTracks.indices.contains(index) else { return nil }
        currentIndex = index
        return activeTracks[index]
    }
}
