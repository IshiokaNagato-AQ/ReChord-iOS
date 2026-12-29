// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import Foundation
import Network
import Observation
import SwiftUI
import UIKit

/// Severity level for diagnostic log entries.
public enum AppLogLevel: String, CaseIterable, Codable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case error = "ERROR"
}

/// Structured representation of a single diagnostic log line.
public struct AppLogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: String
    public let level: AppLogLevel
    public let category: String
    public let message: String
    public let line: String

    public init(
        id: UUID = UUID(),
        timestamp: String,
        level: AppLogLevel,
        category: String,
        message: String,
        line: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
        self.line = line
    }

    /// Parses a persisted log line back into a structured entry.
    /// Supports both `[yyyy-MM-dd HH:mm:ss.SSS] [LEVEL] [Category] message`
    /// and legacy `[HH:mm:ss.SSS] [Category] message`.
    public static func parse(line: String) -> AppLogEntry? {
        let trimmed = line.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }

        // Extract up to 3 leading bracketed tokens: [timestamp] [level?] [category] message
        var cursor = trimmed.startIndex
        var brackets: [String] = []
        for _ in 0..<3 {
            while cursor < trimmed.endIndex && trimmed[cursor] == " " {
                cursor = trimmed.index(after: cursor)
            }
            guard cursor < trimmed.endIndex, trimmed[cursor] == "[" else { break }
            guard let close = trimmed[cursor...].firstIndex(of: "]") else { break }
            let innerStart = trimmed.index(after: cursor)
            brackets.append(String(trimmed[innerStart..<close]))
            cursor = trimmed.index(after: close)
        }

        let remainder = String(trimmed[cursor...]).trimmingCharacters(in: .whitespaces)

        if brackets.count >= 3, let level = AppLogLevel(rawValue: brackets[1].uppercased()) {
            return AppLogEntry(
                timestamp: brackets[0],
                level: level,
                category: brackets[2],
                message: remainder,
                line: trimmed
            )
        } else if brackets.count >= 2 {
            return AppLogEntry(
                timestamp: brackets[0],
                level: .info,
                category: brackets[1],
                message: remainder,
                line: trimmed
            )
        } else {
            return AppLogEntry(
                timestamp: "",
                level: .info,
                category: "General",
                message: trimmed,
                line: trimmed
            )
        }
    }
}

/// Persistent, privacy-redacted in-app diagnostic log ring buffer for on-device debugging.
@Observable
public final class AppLog: @unchecked Sendable {
    public static let shared = AppLog()

    public static let defaultMaxEntries = 2000
    public static let defaultMaxFileBytes = 1_048_576 // ~1 MB

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.rechord.applog.io", qos: .utility)
    private let maxEntries: Int
    private let maxFileBytes: Int
    private let flushInterval: TimeInterval
    private let batchFlushCount = 50

    public let logFileURL: URL?

    private var storage: [AppLogEntry] = []
    private var pendingDiskLines: [String] = []
    private var scheduledFlushWorkItem: DispatchWorkItem?
    private var clearGeneration: UInt64 = 0
    private var publishGeneration: UInt64 = 0

    private let formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return df
    }()

    /// Published snapshot updated on the main actor so SwiftUI views refresh automatically.
    public private(set) var entries: [String] = []

    /// Published structured entries for category/level filtering in the Diagnostics UI.
    public private(set) var structuredEntries: [AppLogEntry] = []

    /// Sorted unique category names currently present in memory.
    public var availableCategories: [String] {
        Array(Set(structuredEntries.map(\.category))).sorted()
    }

    public static func defaultLogFileURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return caches
            .appendingPathComponent("ReChord", isDirectory: true)
            .appendingPathComponent("diagnostics.log", isDirectory: false)
    }

    public init(
        fileURL: URL? = AppLog.defaultLogFileURL(),
        maxEntries: Int = AppLog.defaultMaxEntries,
        maxFileBytes: Int = AppLog.defaultMaxFileBytes,
        flushInterval: TimeInterval = 0.5
    ) {
        self.logFileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        self.maxFileBytes = max(256, maxFileBytes)
        self.flushInterval = max(0.05, flushInterval)

        if fileURL != nil {
            loadPersistedLogsAsync()
        }
    }

    /// Backwards-compatible public logging entry point. Defaults to `.info`.
    public static func log(_ tag: String, _ message: String, level: AppLogLevel = .info) {
        shared.append(tag: tag, message: message, level: level)
    }

    public func append(tag: String, message: String, level: AppLogLevel = .info) {
        let safeTag = Self.redact(tag)
        let safeMessage = Self.redact(message)

        let entry: AppLogEntry
        let snapshotEntries: [AppLogEntry]
        let snapshotLines: [String]
        let shouldFlushImmediately: Bool

        lock.lock()
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [\(level.rawValue)] [\(safeTag)] \(safeMessage)"
        entry = AppLogEntry(
            timestamp: ts,
            level: level,
            category: safeTag,
            message: safeMessage,
            line: line
        )
        storage.append(entry)
        if storage.count > maxEntries {
            storage.removeFirst(storage.count - maxEntries)
        }
        if logFileURL != nil {
            pendingDiskLines.append(line)
        }
        shouldFlushImmediately = pendingDiskLines.count >= batchFlushCount
        publishGeneration &+= 1
        let gen = publishGeneration
        snapshotEntries = storage
        snapshotLines = storage.map(\.line)
        lock.unlock()

        #if DEBUG
        print(entry.line)
        #endif
        publishToMainActor(entries: snapshotLines, structured: snapshotEntries, generation: gen)

        if logFileURL != nil {
            scheduleDiskFlush(immediate: shouldFlushImmediately)
        }
    }

    /// Clears both in-memory entries and the persisted log file on disk.
    public func clear() {
        lock.lock()
        clearGeneration &+= 1
        publishGeneration &+= 1
        let gen = publishGeneration
        storage.removeAll()
        pendingDiskLines.removeAll()
        scheduledFlushWorkItem?.cancel()
        scheduledFlushWorkItem = nil
        let fileURL = logFileURL
        lock.unlock()

        publishToMainActor(entries: [], structured: [], generation: gen)

        if let fileURL {
            ioQueue.async {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    /// Schedules an immediate asynchronous flush of any buffered lines to disk.
    public func flushAsync() {
        guard logFileURL != nil else { return }
        scheduleDiskFlush(immediate: true)
    }

    /// Synchronously flushes buffered lines to disk. Intended for tests.
    public func flushSync() {
        lock.lock()
        scheduledFlushWorkItem?.cancel()
        scheduledFlushWorkItem = nil
        lock.unlock()
        ioQueue.sync {
            self.performDiskFlushOnIOQueue()
        }
    }

    /// Waits for any pending background I/O (including initial load and clear) to finish. Intended for tests.
    public func waitForIOQueueSync() {
        ioQueue.sync {}
    }

    public func currentLines() -> [String] {
        lock.lock()
        let lines = storage.map(\.line)
        lock.unlock()
        return lines
    }

    public func filteredEntries(category: String?) -> [AppLogEntry] {
        guard let category, !category.isEmpty, category != "All" else {
            return structuredEntries
        }
        return structuredEntries.filter { $0.category == category }
    }

    public var formattedExport: String {
        lock.lock()
        let lines = storage.map(\.line)
        lock.unlock()
        return "\(AppBranding.currentDisplayName) log (\(lines.count) entries)\n" + lines.joined(separator: "\n")
    }

    public func formattedExport(category: String?) -> String {
        let matched = filteredEntries(category: category).map(\.line)
        let headerCategory = (category == nil || category == "All") ? "" : " [\(category!)]"
        return "\(AppBranding.currentDisplayName) log\(headerCategory) (\(matched.count) entries)\n" + matched.joined(separator: "\n")
    }

    // MARK: - Privacy Redaction

    private static let urlRegex = try! NSRegularExpression(
        pattern: #"https?://[^\s"'<>)\]]+"#,
        options: [.caseInsensitive]
    )
    private static let customSchemeCallbackRegex = try! NSRegularExpression(
        pattern: #"(?i)\brechord(?:-preview)?://[^\s"'<>)\]]+"#,
        options: []
    )
    private static let queryStringRegex = try! NSRegularExpression(
        pattern: #"\?[A-Za-z0-9._~:/?\[\]@!$&'()*+,;=%-]+"#,
        options: []
    )
    private static let fragmentRegex = try! NSRegularExpression(
        pattern: #"#[A-Za-z0-9._~:/?\[\]@!$&'()*+,;=%-]+"#,
        options: []
    )
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
        options: []
    )
    /// Redacts entire `Cookie:` / `Set-Cookie:` header lines so multi-cookie headers never leak trailing cookies (`BUG-23`).
    private static let fullCookieHeaderRegex = try! NSRegularExpression(
        pattern: #"(?i)\b((?:set-)?cookie\s*:\s*)[^\r\n]+"#,
        options: []
    )
    private static let cookieRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(sp_dc|sp_key|sapisid|__secure-3papisid|__secure-1papisid|__secure-3psid|__secure-1psid|__secure-3psidts|__secure-1psidts|login_info|sidcc|hsid|ssid|apisid|sid)\s*([:=])\s*[^\s;,"'\]]+"#,
        options: []
    )
    private static let authHeaderRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(authorization\s*:\s*(?:bearer|sapisidhash|basic)\s+|bearer\s+|sapisidhash\s+|client-token\s*:\s*|x-goog-visitor-id\s*:\s*|access_token\s*[:=]\s*|refresh_token\s*[:=]\s*|client_token\s*[:=]\s*|client_secret\s*[:=]\s*|code_verifier\s*[:=]\s*|id_token\s*[:=]\s*|password\s*[:=]\s*|code\s*=\s*|token\s*[:=]\s*)[^\s;,"'&\]]+"#,
        options: []
    )
    private static let jwtRegex = try! NSRegularExpression(
        pattern: #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]*"#,
        options: []
    )
    private static let longSpotifyTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:AQA|BQ[A-Za-z0-9])[A-Za-z0-9_\-]{20,}\b"#,
        options: []
    )

    /// Sanitizes any log text so URLs keep only `scheme://host` and query strings,
    /// cookies, tokens, JWTs, and email addresses are never stored in memory or on disk.
    public static func redact(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var result = input

        // 1. Reduce full http(s) URLs to scheme://host only (strip path, query, fragment, userinfo).
        let urlMatches = urlRegex.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in urlMatches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            var candidate = String(result[range])
            var trailingPunctuation = ""
            while let last = candidate.last, ",.;:!?".contains(last) {
                trailingPunctuation.insert(last, at: trailingPunctuation.startIndex)
                candidate.removeLast()
            }
            let replacement: String
            if let components = URLComponents(string: candidate),
               let scheme = components.scheme?.lowercased(),
               let host = components.host?.lowercased(),
               !host.isEmpty {
                replacement = "\(scheme)://\(host)"
            } else {
                replacement = "[redacted-url]"
            }
            result.replaceSubrange(range, with: replacement + trailingPunctuation)
        }

        // 1b. Redact custom OAuth callback URLs (`rechord://...`, `rechord-preview://...`).
        result = customSchemeCallbackRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "[redacted-callback]"
        )

        // 2. Strip any remaining bare query strings and URL fragments.
        result = queryStringRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: ""
        )
        result = fragmentRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: ""
        )

        // 3. Redact email addresses.
        result = emailRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "[redacted-email]"
        )

        // 4. Redact full Cookie: / Set-Cookie: header values and standalone cookie key=value pairs.
        result = fullCookieHeaderRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1[redacted]"
        )
        result = cookieRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1$2[redacted]"
        )

        // 5. Redact auth headers and token=value parameters.
        result = authHeaderRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1[redacted]"
        )

        // 6. Redact raw JWTs.
        result = jwtRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "[redacted-jwt]"
        )

        // 7. Redact raw Spotify sp_dc / OAuth bearer token prefixes.
        result = longSpotifyTokenRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "[redacted-token]"
        )

        return result
    }

    // MARK: - Persistence & Rotation (ioQueue)

    private func loadPersistedLogsAsync() {
        guard let fileURL = logFileURL else { return }
        lock.lock()
        let loadClearGen = clearGeneration
        lock.unlock()

        ioQueue.async { [weak self] in
            guard let self else { return }
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8),
                  !text.isEmpty else {
                return
            }

            let loadedEntries: [AppLogEntry] = text
                .split(whereSeparator: \.isNewline)
                .compactMap { rawLine in
                    let redacted = Self.redact(String(rawLine))
                    return AppLogEntry.parse(line: redacted)
                }

            guard !loadedEntries.isEmpty else { return }

            let snapshotEntries: [AppLogEntry]
            let snapshotLines: [String]
            let gen: UInt64

            self.lock.lock()
            // Do not resurrect logs if `clear()` was called while disk load was in flight (`BUG-23`).
            guard self.clearGeneration == loadClearGen else {
                self.lock.unlock()
                return
            }
            var merged = loadedEntries + self.storage
            if merged.count > self.maxEntries {
                merged.removeFirst(merged.count - self.maxEntries)
            }
            self.storage = merged
            self.publishGeneration &+= 1
            gen = self.publishGeneration
            snapshotEntries = merged
            snapshotLines = merged.map(\.line)
            self.lock.unlock()

            self.publishToMainActor(entries: snapshotLines, structured: snapshotEntries, generation: gen)
        }
    }

    private func scheduleDiskFlush(immediate: Bool) {
        lock.lock()
        if immediate {
            scheduledFlushWorkItem?.cancel()
            scheduledFlushWorkItem = nil
            lock.unlock()
            ioQueue.async { [weak self] in
                self?.performDiskFlushOnIOQueue()
            }
            return
        }

        guard scheduledFlushWorkItem == nil else {
            lock.unlock()
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.scheduledFlushWorkItem = nil
            self.lock.unlock()
            self.performDiskFlushOnIOQueue()
        }
        scheduledFlushWorkItem = workItem
        let delay = flushInterval
        lock.unlock()

        ioQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func performDiskFlushOnIOQueue() {
        guard let fileURL = logFileURL else { return }

        lock.lock()
        let linesToWrite = pendingDiskLines
        pendingDiskLines.removeAll()
        lock.unlock()

        guard !linesToWrite.isEmpty else { return }

        let payloadText = linesToWrite.joined(separator: "\n") + "\n"
        guard let payloadData = payloadText.data(using: .utf8) else { return }

        let fm = FileManager.default
        let dirURL = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(
                atPath: fileURL.path,
                contents: nil,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }

        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: payloadData)
            } catch {
                return
            }
        } else {
            try? payloadData.write(to: fileURL, options: .atomic)
        }

        rotateIfNeededOnIOQueue(fileURL: fileURL)
    }

    private func rotateIfNeededOnIOQueue(fileURL: URL) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.intValue > maxFileBytes else {
            return
        }

        guard let existing = try? Data(contentsOf: fileURL),
              existing.count > maxFileBytes else {
            return
        }

        let trimmed = Self.trimOldestBytes(existing, maxBytes: maxFileBytes)
        try? trimmed.write(to: fileURL, options: .atomic)
    }

    /// Drops the oldest bytes so the resulting data is `<= maxBytes`, advancing to the
    /// next newline boundary when possible so the first remaining line stays intact.
    public static func trimOldestBytes(_ data: Data, maxBytes: Int) -> Data {
        guard maxBytes > 0, data.count > maxBytes else { return data }
        let startOffset = data.count - maxBytes
        let suffix = data.subdata(in: startOffset..<data.count)
        if let newlineIndex = suffix.firstIndex(of: 0x0A) { // '\n'
            let nextIndex = suffix.index(after: newlineIndex)
            if nextIndex < suffix.endIndex {
                return Data(suffix[nextIndex..<suffix.endIndex])
            }
        }
        return suffix
    }

    private func publishToMainActor(entries: [String], structured: [AppLogEntry], generation: UInt64) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isLatest = (generation == self.publishGeneration)
            self.lock.unlock()
            guard isLatest else { return }
            self.entries = entries
            self.structuredEntries = structured
        }
    }
}

/// Observes network path, audio session notifications, and app lifecycle to emit
/// privacy-safe diagnostic events and the launch session header.
public final class AppDiagnosticsMonitor: @unchecked Sendable {
    public static let shared = AppDiagnosticsMonitor()

    private let stateLock = NSLock()
    private let networkQueue = DispatchQueue(label: "com.rechord.applog.network", qos: .utility)
    private var pathMonitor: NWPathMonitor?
    private var started = false
    private var hasLoggedSessionHeader = false
    private var lastNetworkType: String?
    private var notificationObservers: [NSObjectProtocol] = []

    private init() {}

    public func start() {
        stateLock.lock()
        guard !started else {
            stateLock.unlock()
            return
        }
        started = true
        stateLock.unlock()

        startNetworkMonitor()
        startAudioSessionObservers()

        // Fallback in case NWPathMonitor hasn't fired within 0.5s on launch.
        networkQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.logSessionHeaderIfNeeded(networkType: "unknown")
        }
    }

    public func recordScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            AppLog.log("AudioSession", "Scene phase: active")
        case .background:
            AppLog.log("AudioSession", "Scene phase: background")
            AppLog.shared.flushAsync()
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let networkType = Self.describeNetworkType(path)

            self.logSessionHeaderIfNeeded(networkType: networkType)

            self.stateLock.lock()
            let previous = self.lastNetworkType
            self.lastNetworkType = networkType
            self.stateLock.unlock()

            if previous != networkType {
                AppLog.log(
                    "Network",
                    "Network changed: \(networkType) (constrained=\(path.isConstrained), expensive=\(path.isExpensive))"
                )
            }
        }
        stateLock.lock()
        pathMonitor = monitor
        stateLock.unlock()
        monitor.start(queue: networkQueue)
    }

    private func startAudioSessionObservers() {
        let center = NotificationCenter.default

        let interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { notification in
            guard let userInfo = notification.userInfo,
                  let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                AppLog.log("AudioSession", "Interruption notification (unknown type)")
                return
            }

            switch type {
            case .began:
                AppLog.log("AudioSession", "Interruption began")
            case .ended:
                let rawOptions = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                AppLog.log("AudioSession", "Interruption ended (shouldResume=\(options.contains(.shouldResume)))")
            @unknown default:
                AppLog.log("AudioSession", "Interruption (rawType=\(rawType))")
            }
        }

        let routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) ?? .unknown
            let reasonLabel = Self.describeRouteChangeReason(reason)
            let session = AVAudioSession.sharedInstance()
            let outputPortType = AudioSessionSnapshot.describePortType(session.currentRoute.outputs.first?.portType)
            let sampleRate = AudioSessionSnapshot.formatSampleRateHz(session.sampleRate)
            AppLog.log("AudioSession", "Route change: reason=\(reasonLabel) output=\(outputPortType) rate=\(sampleRate)")
        }

        stateLock.lock()
        notificationObservers = [interruptionObserver, routeObserver]
        stateLock.unlock()
    }

    private func logSessionHeaderIfNeeded(networkType: String) {
        stateLock.lock()
        guard !hasLoggedSessionHeader else {
            stateLock.unlock()
            return
        }
        hasLoggedSessionHeader = true
        lastNetworkType = networkType
        stateLock.unlock()

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let commit = Self.gitCommitIfAvailable(info: info)
        let osVersion = Self.iOSVersionString()
        let deviceModel = Self.hardwareModelIdentifier()
        let backend = YouTubeMusicClient.shared.isUsingBackend ? "on" : "off"

        var parts = [
            "app=\(version) (\(build))",
            "iOS=\(osVersion)",
            "device=\(deviceModel)",
            "backend=\(backend)",
            "network=\(networkType)"
        ]
        if let commit {
            parts.insert("commit=\(commit)", at: 1)
        }
        AppLog.log("Session", "Session start: " + parts.joined(separator: " "))
    }

    private static func gitCommitIfAvailable(info: [String: Any]?) -> String? {
        for key in ["GitCommit", "RECHORD_GIT_COMMIT", "CFBundleGitHash"] {
            if let value = info?[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !trimmed.hasPrefix("$(") {
                    return String(trimmed.prefix(12))
                }
            }
        }
        return nil
    }

    private static func iOSVersionString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    private static func hardwareModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce(into: "") { acc, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            acc.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "iOS" : identifier
    }

    private static func describeNetworkType(_ path: NWPath) -> String {
        guard path.status == .satisfied else { return "offline" }
        if path.usesInterfaceType(.wifi) { return "wifi" }
        if path.usesInterfaceType(.cellular) { return "cellular" }
        if path.usesInterfaceType(.wiredEthernet) { return "wired" }
        return "other"
    }

    private static func describeRouteChangeReason(_ reason: AVAudioSession.RouteChangeReason) -> String {
        switch reason {
        case .newDeviceAvailable: return "newDeviceAvailable"
        case .oldDeviceUnavailable: return "oldDeviceUnavailable"
        case .categoryChange: return "categoryChange"
        case .override: return "override"
        case .wakeFromSleep: return "wakeFromSleep"
        case .noSuitableRouteForCategory: return "noSuitableRouteForCategory"
        case .routeConfigurationChange: return "routeConfigurationChange"
        case .unknown: return "unknown"
        @unknown default: return "unknown(\(reason.rawValue))"
        }
    }
}
