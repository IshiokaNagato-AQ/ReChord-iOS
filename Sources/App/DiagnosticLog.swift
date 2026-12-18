// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// On-device backend log shared by YouTube Music, Spotify, and playback code.
/// Entries are kept in memory and appended to a plain-text file so users can view,
/// copy, or share them from Settings when diagnosing failures.
public final class DiagnosticLog: @unchecked Sendable {
    public struct Entry: Identifiable, Codable, Sendable {
        public let id: UUID
        public let date: Date
        public let category: String
        public let message: String

        public var formatted: String {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss.SSS"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            return "[\(formatter.string(from: date))] [\(category)] \(message)"
        }
    }

    public static let shared = DiagnosticLog()
    public static let didChangeNotification = Notification.Name("ReChordDiagnosticLogDidChange")

    private let lock = NSLock()
    private var storage: [Entry] = []
    private let maxEntries = 1500
    private let fileURL: URL

    private init() {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let folder = base.appendingPathComponent("Diagnostics", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("rechord-diagnostics.log")
        loadFromDisk()
    }

    /// Appends one line to the backend log. Safe to call from any thread.
    public func log(_ category: String, _ message: String) {
        let entry = Entry(id: UUID(), date: Date(), category: category, message: message)
        lock.lock()
        storage.append(entry)
        if storage.count > maxEntries {
            storage.removeFirst(storage.count - maxEntries)
        }
        appendToDisk(entry)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    public func entries() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public func exportText() -> String {
        let header = "ReChord backend log (\(entries().count) entries)\n"
        return header + entries().map(\.formatted).joined(separator: "\n")
    }

    public func clear() {
        lock.lock()
        storage.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    // MARK: - Disk

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8)
        else {
            return
        }
        let decoder = JSONDecoder()
        var loaded: [Entry] = []
        for line in text.split(separator: "\n") {
            guard let lineData = String(line).data(using: .utf8),
                  let entry = try? decoder.decode(Entry.self, from: lineData)
            else {
                continue
            }
            loaded.append(entry)
        }
        if loaded.count > maxEntries {
            loaded.removeFirst(loaded.count - maxEntries)
        }
        storage = loaded
    }

    /// Must be called while `lock` is held.
    private func appendToDisk(_ entry: Entry) {
        guard let data = try? JSONEncoder().encode(entry),
              var line = String(data: data, encoding: .utf8)
        else {
            return
        }
        line.append("\n")
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            try? line.data(using: .utf8)?.write(to: fileURL, options: .atomic)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else {
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }
}
