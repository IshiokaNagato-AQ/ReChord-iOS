// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

public struct ListeningHistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var track: Track
    public var playCount: Int
    public var lastPlayedAt: Date

    public init(id: String, track: Track, playCount: Int = 1, lastPlayedAt: Date = Date()) {
        self.id = id
        self.track = track
        self.playCount = playCount
        self.lastPlayedAt = lastPlayedAt
    }

    public static func stableKey(for track: Track) -> String {
        if let videoId = track.youtubeVideoId, !videoId.isEmpty {
            return "yt:\(videoId)"
        }
        return "local:\(track.relativePath)"
    }
}

/// Persists on-device listening history and play counts for Recents, Songs History, and Top Songs.
@MainActor
@Observable
public final class ListeningHistoryStore {
    public private(set) var entries: [ListeningHistoryEntry] = []

    private let maxEntries = 200
    private let storageRoot: URL
    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.rechord.history.io", qos: .utility)

    public init(storageRoot: URL? = nil) {
        let base = storageRoot ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("ReChord", isDirectory: true)
        self.storageRoot = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appendingPathComponent("history.json")
        load()
    }

    /// Most recently played tracks first.
    public var recentTracks: [Track] {
        Self.sortedRecent(entries).map(\.track)
    }

    /// Most frequently played tracks first, breaking ties by recency.
    public var topTracks: [Track] {
        Self.sortedTop(entries).map(\.track)
    }

    public func recordPlay(_ track: Track, at date: Date = Date()) {
        // Strip large embedded lyrics before persisting to history.json (`BUG-16`).
        var compactTrack = track
        compactTrack.embeddedLyrics = nil
        let key = ListeningHistoryEntry.stableKey(for: compactTrack)
        if let idx = entries.firstIndex(where: { $0.id == key }) {
            // Avoid double-counting rapid restarts of the same track within 5 seconds.
            if abs(date.timeIntervalSince(entries[idx].lastPlayedAt)) < 5 {
                entries[idx].track = compactTrack
                save()
                return
            }
            entries[idx].track = compactTrack
            entries[idx].playCount += 1
            entries[idx].lastPlayedAt = date
        } else {
            entries.insert(ListeningHistoryEntry(id: key, track: compactTrack, playCount: 1, lastPlayedAt: date), at: 0)
        }
        entries = Array(Self.sortedRecent(entries).prefix(maxEntries))
        save()
    }

    public func clear() {
        entries.removeAll()
        save()
    }

    nonisolated public static func sortedRecent(_ entries: [ListeningHistoryEntry]) -> [ListeningHistoryEntry] {
        entries.sorted { $0.lastPlayedAt > $1.lastPlayedAt }
    }

    nonisolated public static func sortedTop(_ entries: [ListeningHistoryEntry]) -> [ListeningHistoryEntry] {
        entries.sorted { lhs, rhs in
            if lhs.playCount != rhs.playCount {
                return lhs.playCount > rhs.playCount
            }
            return lhs.lastPlayedAt > rhs.lastPlayedAt
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL)
        else {
            return
        }
        do {
            let decoded = try JSONDecoder().decode([ListeningHistoryEntry].self, from: data)
            entries = Self.sortedRecent(decoded)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let backupURL = storageRoot.appendingPathComponent("history.json.corrupt.\(stamp)")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            AppLog.log("History", "Backed up unreadable history.json: \(error.localizedDescription)", level: .error)
        }
    }

    private func save() {
        let snapshot = entries
        let targetURL = fileURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
    }
}
