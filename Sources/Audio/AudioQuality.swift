// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Audio quality selection & metered-network policy adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/constants/PreferenceKeys.kt
//   - app/src/main/kotlin/re/muwmix/yuma/utils/resolver/PlaybackFormatSelector.kt

import Foundation
import Network
import Observation

/// Preferred YouTube Music streaming audio quality tier.
public enum AudioQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto = "auto"
    case low = "low"
    case high = "high"
    case highest = "highest"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .low: return "Low"
        case .high: return "High"
        case .highest: return "Highest"
        }
    }

    public var subtitle: String {
        switch self {
        case .auto: return "Highest on Wi-Fi, High on cellular or Low Data"
        case .low: return "~48 kbps · Saves mobile data"
        case .high: return "~128 kbps · Balanced quality"
        case .highest: return "~256 kbps · Best AAC available"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .low: return "Low (~48k)"
        case .high: return "High (~128k)"
        case .highest: return "Highest (~256k)"
        }
    }

    /// Resolves `.auto` against metered/constrained network conditions.
    public func effective(isMetered: Bool) -> AudioQuality {
        switch self {
        case .auto:
            return isMetered ? .high : .highest
        case .low, .high, .highest:
            return self
        }
    }

    /// Upper bitrate cap in bits per second for the effective quality tier, or `nil` for uncapped highest.
    public func targetBitrateBps(isMetered: Bool) -> Int? {
        switch effective(isMetered: isMetered) {
        case .low:
            return 70_000
        case .high:
            return 160_000
        case .highest, .auto:
            return nil
        }
    }

    /// Returns whether an existing cached YouTube Music entry matches the user's current
    /// online quality preference (preventing stale 48k entries from shadowing Highest/High,
    /// or 256k/128k entries from shadowing Low when online).
    public func isCachedYouTubeEntryCompatible(
        itag: Int,
        bitrateKbps: Int?,
        isMetered: Bool
    ) -> Bool {
        let tier = effective(isMetered: isMetered)
        switch tier {
        case .low:
            if itag == 139 { return true }
            if let kbps = bitrateKbps, kbps > 0 { return kbps <= 75 }
            return false
        case .high:
            if itag == 140 { return true }
            if itag == 139 || itag == 141 { return false }
            if let kbps = bitrateKbps, kbps > 0 { return (96...170).contains(kbps) }
            return true
        case .highest, .auto:
            // Non-Premium YT tracks often top out at itag 140 (~128k), so accept 140 and 141
            // while rejecting low-data 48k (itag 139) entries.
            if itag == 139 { return false }
            if let kbps = bitrateKbps, kbps > 0 { return kbps >= 96 }
            return true
        }
    }
}

/// Thread-safe snapshot of the current iOS network path.
public struct NetworkPathSnapshot: Equatable, Sendable {
    public let isExpensive: Bool
    public let isConstrained: Bool
    public let isOffline: Bool
    public let interfaceType: String

    /// True on cellular/personal hotspot (`isExpensive`) or iOS Low Data Mode (`isConstrained`).
    public var isMetered: Bool {
        isExpensive || isConstrained
    }

    public init(
        isExpensive: Bool = false,
        isConstrained: Bool = false,
        isOffline: Bool = false,
        interfaceType: String = "unknown"
    ) {
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.isOffline = isOffline
        self.interfaceType = interfaceType
    }
}

/// Observes `NWPathMonitor` so streaming quality selection and cellular FLAC bypass react
/// immediately to Wi-Fi vs. cellular and iOS Low Data Mode transitions.
public final class NetworkPathMonitor: @unchecked Sendable {
    public static let shared = NetworkPathMonitor()

    private let lock = NSLock()
    private let monitorQueue = DispatchQueue(label: "com.rechord.network.pathmonitor", qos: .utility)
    private var monitor: NWPathMonitor?
    private var started = false
    private var currentSnapshot = NetworkPathSnapshot()

    private init() {}

    public func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        let nwMonitor = NWPathMonitor()
        nwMonitor.pathUpdateHandler = { [weak self] path in
            let snap = Self.makeSnapshot(from: path)
            self?.updateSnapshot(snap)
        }
        monitor = nwMonitor
        lock.unlock()
        nwMonitor.start(queue: monitorQueue)
    }

    public var snapshot: NetworkPathSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return currentSnapshot
    }

    public var isMetered: Bool {
        snapshot.isMetered
    }

    public var isExpensive: Bool {
        snapshot.isExpensive
    }

    public var isConstrained: Bool {
        snapshot.isConstrained
    }

    public var isOffline: Bool {
        snapshot.isOffline
    }

    internal func updateSnapshot(_ snapshot: NetworkPathSnapshot) {
        lock.lock()
        currentSnapshot = snapshot
        lock.unlock()
    }

    private static func makeSnapshot(from path: NWPath) -> NetworkPathSnapshot {
        let offline = path.status != .satisfied
        let iface: String
        if offline {
            iface = "offline"
        } else if path.usesInterfaceType(.wifi) {
            iface = "wifi"
        } else if path.usesInterfaceType(.cellular) {
            iface = "cellular"
        } else if path.usesInterfaceType(.wiredEthernet) {
            iface = "wired"
        } else {
            iface = "other"
        }
        return NetworkPathSnapshot(
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained,
            isOffline: offline,
            interfaceType: iface
        )
    }
}

/// Persisted YouTube Music audio quality preference (`rechord.audio.quality`, default `.auto`).
@Observable
public final class AudioQualityPreferences: @unchecked Sendable {
    public static let shared = AudioQualityPreferences()
    public static let audioQualityKey = "rechord.audio.quality"

    private let defaults: UserDefaults

    public var audioQuality: AudioQuality {
        didSet {
            defaults.set(audioQuality.rawValue, forKey: Self.audioQualityKey)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.audioQualityKey),
           let parsed = AudioQuality(rawValue: raw) {
            self.audioQuality = parsed
        } else {
            self.audioQuality = .auto
        }
    }

    /// Thread-safe read for non-UI callers such as `YouTubeMusicClient`.
    public static func currentAudioQuality(defaults: UserDefaults = .standard) -> AudioQuality {
        guard let raw = defaults.string(forKey: audioQualityKey),
              let parsed = AudioQuality(rawValue: raw)
        else {
            return .auto
        }
        return parsed
    }
}
