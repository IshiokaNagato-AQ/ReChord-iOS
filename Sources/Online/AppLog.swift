// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Lightweight in-app diagnostic log ring buffer for debugging streaming and playback on-device.
@Observable
public final class AppLog: @unchecked Sendable {
    public static let shared = AppLog()

    private let lock = NSLock()
    private let maxEntries = 300
    private var storage: [String] = []
    private let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    /// Published snapshot updated on the main actor so SwiftUI views refresh automatically.
    public private(set) var entries: [String] = []

    private init() {}

    public static func log(_ tag: String, _ message: String) {
        shared.append(tag: tag, message: message)
    }

    public func append(tag: String, message: String) {
        let line: String
        let snapshot: [String]

        lock.lock()
        let ts = formatter.string(from: Date())
        line = "[\(ts)] [\(tag)] \(message)"
        storage.append(line)
        if storage.count > maxEntries {
            storage.removeFirst(storage.count - maxEntries)
        }
        snapshot = storage
        lock.unlock()

        print(line)
        Task { @MainActor [weak self] in
            self?.entries = snapshot
        }
    }

    public func clear() {
        lock.lock()
        storage.removeAll()
        lock.unlock()

        Task { @MainActor [weak self] in
            self?.entries = []
        }
    }

    public var formattedExport: String {
        lock.lock()
        let lines = storage
        lock.unlock()
        return "ReChord log (\(lines.count) entries)\n" + lines.joined(separator: "\n")
    }
}
