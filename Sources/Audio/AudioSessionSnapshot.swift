// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import Foundation
import Observation

/// Immutable snapshot of the active iOS audio output path.
/// Reflects actual values reported by `AVAudioSession` rather than requested preferences.
public struct AudioSessionSnapshot: Equatable, Sendable {
    public let actualSampleRateHz: Double
    public let outputChannels: Int
    public let portName: String
    public let portTypeDescription: String
    public let ioBufferDurationMs: Double

    public init(
        actualSampleRateHz: Double,
        outputChannels: Int,
        portName: String,
        portTypeDescription: String,
        ioBufferDurationMs: Double
    ) {
        self.actualSampleRateHz = actualSampleRateHz
        self.outputChannels = outputChannels
        self.portName = portName
        self.portTypeDescription = portTypeDescription
        self.ioBufferDurationMs = ioBufferDurationMs
    }

    /// Formats a sample rate in Hz as a clean kHz label (e.g., `44.1 kHz`, `48 kHz`, `192 kHz`).
    public static func formatSampleRateHz(_ sampleRateHz: Double) -> String {
        guard sampleRateHz.isFinite, sampleRateHz > 0 else {
            return "Unavailable"
        }
        let khz = sampleRateHz / 1000.0
        if abs(khz.rounded() - khz) < 0.005 {
            return String(format: "%.0f kHz", khz)
        }
        return String(format: "%.1f kHz", khz)
    }

    /// Formats the active channel count into a human-readable layout label.
    public static func formatChannels(_ channels: Int) -> String {
        switch channels {
        case ...0:
            return "Unavailable"
        case 1:
            return "Mono (1 ch)"
        case 2:
            return "Stereo (2 ch)"
        default:
            return "\(channels) ch"
        }
    }

    public var formattedSampleRate: String {
        Self.formatSampleRateHz(actualSampleRateHz)
    }

    public var formattedChannels: String {
        Self.formatChannels(outputChannels)
    }

    public var formattedBufferDuration: String {
        guard ioBufferDurationMs.isFinite, ioBufferDurationMs > 0 else {
            return "Unavailable"
        }
        return String(format: "%.1f ms", ioBufferDurationMs)
    }

    public var routeSummary: String {
        let trimmedName = portName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            return portTypeDescription
        }
        return "\(trimmedName) (\(portTypeDescription))"
    }

    /// Concise output device label suitable for compact player pills (prefers port name over verbose type).
    public var compactPortName: String {
        let trimmedName = portName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        return portTypeDescription
    }

    /// True when the active output route uses a Bluetooth wireless profile (lossy wireless transport).
    public var isBluetoothOutput: Bool {
        portTypeDescription.localizedCaseInsensitiveContains("Bluetooth")
    }

    /// True when the active output route is wired / high-bandwidth (USB DAC, wired headphones, Line Out, HDMI).
    public var isWiredOrHighBandwidthOutput: Bool {
        switch portTypeDescription {
        case "USB Audio DAC", "Wired Headphones", "Line Out", "HDMI":
            return true
        default:
            return false
        }
    }

    /// SF Symbol name representing the active hardware output port.
    public var outputSymbolName: String {
        switch portTypeDescription {
        case "USB Audio DAC":
            return "cable.connector"
        case "Wired Headphones":
            return "headphones"
        case "Bluetooth A2DP", "Bluetooth LE Audio", "Bluetooth HFP":
            return "wave.3.right"
        case "AirPlay":
            return "airplayaudio"
        case "Car Audio":
            return "car.fill"
        case "HDMI":
            return "tv"
        case "Line Out":
            return "hifispeaker.fill"
        case "Built-in Receiver":
            return "iphone"
        default:
            return "speaker.wave.2.fill"
        }
    }

    /// Reads the live hardware output state from `AVAudioSession.sharedInstance()`.
    public static func captureCurrent(session: AVAudioSession = .sharedInstance()) -> AudioSessionSnapshot {
        let output = session.currentRoute.outputs.first
        let portName = output?.portName ?? "Default Output"
        let portType = describePortType(output?.portType)
        return AudioSessionSnapshot(
            actualSampleRateHz: session.sampleRate,
            outputChannels: session.outputNumberOfChannels,
            portName: portName,
            portTypeDescription: portType,
            ioBufferDurationMs: session.ioBufferDuration * 1000.0
        )
    }

    public static func describePortType(_ portType: AVAudioSession.Port?) -> String {
        guard let portType else { return "Unknown Route" }
        switch portType {
        case .builtInSpeaker:
            return "Built-in Speaker"
        case .builtInReceiver:
            return "Built-in Receiver"
        case .headphones:
            return "Wired Headphones"
        case .usbAudio:
            return "USB Audio DAC"
        case .bluetoothA2DP:
            return "Bluetooth A2DP"
        case .bluetoothLE:
            return "Bluetooth LE Audio"
        case .bluetoothHFP:
            return "Bluetooth HFP"
        case .airPlay:
            return "AirPlay"
        case .carAudio:
            return "Car Audio"
        case .HDMI:
            return "HDMI"
        case .lineOut:
            return "Line Out"
        default:
            return portType.rawValue
        }
    }
}

@MainActor
@Observable
final class AudioSessionMonitor {
    private(set) var snapshot: AudioSessionSnapshot
    @ObservationIgnored private nonisolated(unsafe) var routeChangeObserver: NSObjectProtocol?

    init() {
        self.snapshot = AudioSessionSnapshot.captureCurrent()
    }

    deinit {
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start() {
        guard routeChangeObserver == nil else { return }
        configurePlaybackSession()
        refresh()
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func stop() {
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            routeChangeObserver = nil
        }
    }

    func refresh() {
        snapshot = AudioSessionSnapshot.captureCurrent()
    }

    private func configurePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // Non-fatal in M0 diagnostic view; refresh still reads reported hardware values.
        }
    }
}
