// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import SwiftUI

/// Visual quality tier for the active audio stream or local file.
public enum AudioOutputTier: String, Equatable, Sendable {
    case hiResLossless
    case lossless
    case standard
    case loading
}

/// Comparison between the decoded track/stream sample rate and live CoreAudio hardware output.
public enum AudioOutputRateStatus: Equatable, Sendable {
    case nativeMatch
    case resampled(sourceHz: Int, outputHz: Int)
    case bluetoothWireless
    case unavailable

    public var shortTag: String? {
        switch self {
        case .nativeMatch:
            return "Native"
        case .resampled:
            return "Resampled"
        case .bluetoothWireless:
            return "Bluetooth"
        case .unavailable:
            return nil
        }
    }

    public var detailDescription: String {
        switch self {
        case .nativeMatch:
            return "Native sample rate match"
        case .resampled(let sourceHz, let outputHz):
            let src = AudioSessionSnapshot.formatSampleRateHz(Double(sourceHz))
            let dst = AudioSessionSnapshot.formatSampleRateHz(Double(outputHz))
            return "CoreAudio resampled (\(src) → \(dst))"
        case .bluetoothWireless:
            return "Bluetooth wireless output (lossy wireless transport)"
        case .unavailable:
            return "Active hardware output"
        }
    }
}

/// Pure, unit-testable presentation model for the live audio source & hardware output indicators
/// shown across MiniPlayer, Now Playing, Queue, Audio Pipeline, and Settings.
public struct AudioOutputIndicatorModel: Equatable, Sendable {
    public let tier: AudioOutputTier
    public let miniBadgeText: String
    public let sourcePillText: String
    public let outputPillText: String
    public let outputSymbolName: String
    public let rateStatus: AudioOutputRateStatus
    public let isFromDiskCache: Bool
    public let sourceFormatLabel: String
    public let sourceOriginLabel: String
    public let sourceSpecLabel: String
    public let outputRouteLabel: String
    public let outputSpecLabel: String

    public static func resolve(
        track: Track,
        streamInfo: ResolvedAudioStream?,
        snapshot: AudioSessionSnapshot,
        isLoadingStream: Bool = false
    ) -> AudioOutputIndicatorModel {
        let outputSymbol = snapshot.outputSymbolName
        let outputPort = snapshot.compactPortName
        let outputRateValid = snapshot.actualSampleRateHz.isFinite && snapshot.actualSampleRateHz > 0
        let outputRateLabel = outputRateValid ? snapshot.formattedSampleRate : nil
        let outputSpec: String = {
            if let rate = outputRateLabel {
                return "\(rate) · \(snapshot.formattedChannels)"
            }
            return snapshot.formattedChannels
        }()

        // Online track still resolving before stream metadata arrives.
        if track.isOnline && streamInfo == nil && isLoadingStream {
            let outputPill = Self.buildOutputPill(port: outputPort, rateLabel: outputRateLabel, status: .unavailable)
            return AudioOutputIndicatorModel(
                tier: .loading,
                miniBadgeText: "LOADING",
                sourcePillText: "Resolving audio stream…",
                outputPillText: outputPill,
                outputSymbolName: outputSymbol,
                rateStatus: .unavailable,
                isFromDiskCache: false,
                sourceFormatLabel: "Resolving…",
                sourceOriginLabel: "Online Stream",
                sourceSpecLabel: "Connecting",
                outputRouteLabel: snapshot.routeSummary,
                outputSpecLabel: outputSpec
            )
        }

        let isLossless: Bool
        let isHiRes: Bool
        let isCached: Bool
        let sourceSampleRateHz: Int?
        let sourceBitDepth: Int?
        let sourceBitrateKbps: Int?
        let formatTag: String
        let originLabel: String
        let sourcePill: String
        let miniBadge: String

        if let stream = streamInfo {
            isLossless = stream.isLosslessStream
            isHiRes = stream.isHiResStream
            isCached = stream.isFromDiskCache
            sourceSampleRateHz = stream.sampleRateHz
            sourceBitDepth = stream.bitDepth
            sourceBitrateKbps = stream.bitrateKbps

            let lowerMime = stream.mimeType.lowercased()
            if stream.isFLAC {
                formatTag = isHiRes ? "Hi-Res FLAC" : "FLAC"
            } else if lowerMime.contains("alac") {
                formatTag = isHiRes ? "Hi-Res ALAC" : "ALAC"
            } else if lowerMime.contains("wav") {
                formatTag = "WAV"
            } else if lowerMime.contains("aiff") {
                formatTag = "AIFF"
            } else if stream.isHLS {
                formatTag = "HLS"
            } else if lowerMime.contains("mpeg") || lowerMime.contains("mp3") {
                formatTag = "MP3"
            } else {
                formatTag = "AAC"
            }

            let baseOrigin: String = {
                if let origin = stream.losslessOrigin, !origin.isEmpty {
                    return origin
                }
                if stream.isLosslessStream {
                    return stream.clientName
                }
                return "YouTube Music"
            }()
            originLabel = isCached ? "\(baseOrigin) · Cached" : baseOrigin
            sourcePill = stream.displayQualityLine
            miniBadge = Self.buildMiniBadge(
                formatTag: formatTag,
                isLossless: isLossless,
                isHiRes: isHiRes,
                bitDepth: sourceBitDepth,
                sampleRateHz: sourceSampleRateHz,
                bitrateKbps: sourceBitrateKbps
            )
        } else {
            isLossless = track.format.isLossless
            isHiRes = track.isHiRes
            isCached = false
            sourceSampleRateHz = track.sampleRateHz
            sourceBitDepth = track.bitDepth
            sourceBitrateKbps = track.bitrateKbps

            if isHiRes && track.format == .flac {
                formatTag = "Hi-Res FLAC"
            } else if isHiRes && track.format == .alac {
                formatTag = "Hi-Res ALAC"
            } else {
                formatTag = track.format.displayBadge
            }
            originLabel = track.isOnline ? "YouTube Music" : "Local File"
            sourcePill = track.isOnline ? track.qualitySummary : "\(track.qualitySummary) · Local File"
            miniBadge = Self.buildMiniBadge(
                formatTag: formatTag,
                isLossless: isLossless,
                isHiRes: isHiRes,
                bitDepth: sourceBitDepth,
                sampleRateHz: sourceSampleRateHz,
                bitrateKbps: sourceBitrateKbps
            )
        }

        let tier: AudioOutputTier = {
            if isHiRes { return .hiResLossless }
            if isLossless { return .lossless }
            return .standard
        }()

        let rateStatus = Self.computeRateStatus(
            sourceSampleRateHz: sourceSampleRateHz,
            snapshot: snapshot
        )

        let sourceSpec: String = {
            var parts: [String] = []
            if let depth = sourceBitDepth, depth > 0 {
                parts.append("\(depth)-bit")
            }
            if let sr = sourceSampleRateHz, sr > 0 {
                parts.append(AudioSessionSnapshot.formatSampleRateHz(Double(sr)))
            }
            if parts.isEmpty, let kbps = sourceBitrateKbps, kbps > 0 {
                parts.append("\(kbps) kbps")
            } else if !isLossless, let kbps = sourceBitrateKbps, kbps > 0 {
                parts.insert("\(kbps) kbps", at: 0)
            }
            return parts.isEmpty ? formatTag : parts.joined(separator: " / ")
        }()

        let outputPill = Self.buildOutputPill(
            port: outputPort,
            rateLabel: outputRateLabel,
            status: rateStatus
        )

        return AudioOutputIndicatorModel(
            tier: tier,
            miniBadgeText: miniBadge,
            sourcePillText: sourcePill,
            outputPillText: outputPill,
            outputSymbolName: outputSymbol,
            rateStatus: rateStatus,
            isFromDiskCache: isCached,
            sourceFormatLabel: formatTag,
            sourceOriginLabel: originLabel,
            sourceSpecLabel: sourceSpec,
            outputRouteLabel: snapshot.routeSummary,
            outputSpecLabel: outputSpec
        )
    }

    private static func computeRateStatus(
        sourceSampleRateHz: Int?,
        snapshot: AudioSessionSnapshot
    ) -> AudioOutputRateStatus {
        if snapshot.isBluetoothOutput {
            return .bluetoothWireless
        }
        guard let srcHz = sourceSampleRateHz, srcHz > 0,
              snapshot.actualSampleRateHz.isFinite, snapshot.actualSampleRateHz > 0
        else {
            return .unavailable
        }
        let actualHz = Int(snapshot.actualSampleRateHz.rounded())
        if abs(srcHz - actualHz) < 100 {
            return .nativeMatch
        }
        return .resampled(sourceHz: srcHz, outputHz: actualHz)
    }

    private static func buildOutputPill(
        port: String,
        rateLabel: String?,
        status: AudioOutputRateStatus
    ) -> String {
        var parts = [port]
        if let rateLabel {
            parts.append(rateLabel)
        }
        if let tag = status.shortTag {
            parts.append(tag)
        }
        return parts.joined(separator: " · ")
    }

    private static func buildMiniBadge(
        formatTag: String,
        isLossless: Bool,
        isHiRes: Bool,
        bitDepth: Int?,
        sampleRateHz: Int?,
        bitrateKbps: Int?
    ) -> String {
        if isLossless {
            let shortRate: String? = sampleRateHz.flatMap { sr -> String? in
                guard sr > 0 else { return nil }
                if sr % 1000 == 0 {
                    return "\(sr / 1000)"
                }
                return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(sr) / 1000.0)
            }
            let prefix = isHiRes ? "HI-RES" : (formatTag.replacingOccurrences(of: "Hi-Res ", with: "").uppercased())
            if let depth = bitDepth, depth > 0, let shortRate {
                return "\(prefix) \(depth)/\(shortRate)"
            }
            return prefix
        }
        let upper = formatTag.uppercased()
        if let kbps = bitrateKbps, kbps > 0 {
            return "\(upper) \(kbps)k"
        }
        return upper
    }
}

// MARK: - Tier Palette Helpers

enum AudioOutputAccentPalette {
    static func color(for tier: AudioOutputTier, isLightMode: Bool, fallback: Color) -> Color {
        switch tier {
        case .hiResLossless:
            return isLightMode
                ? Color(red: 0.72, green: 0.47, blue: 0.04)
                : Color(red: 0.98, green: 0.78, blue: 0.28)
        case .lossless:
            return isLightMode
                ? Color(red: 0.05, green: 0.50, blue: 0.52)
                : Color(red: 0.34, green: 0.88, blue: 0.84)
        case .standard, .loading:
            return fallback
        }
    }

    static func statusDotColor(for status: AudioOutputRateStatus, isLightMode: Bool, fallback: Color) -> Color {
        switch status {
        case .nativeMatch:
            return isLightMode
                ? Color(red: 0.11, green: 0.56, blue: 0.28)
                : Color(red: 0.32, green: 0.86, blue: 0.50)
        case .resampled, .bluetoothWireless:
            return isLightMode
                ? Color(red: 0.76, green: 0.45, blue: 0.05)
                : Color(red: 0.98, green: 0.72, blue: 0.26)
        case .unavailable:
            return fallback.opacity(0.6)
        }
    }
}

// MARK: - MiniPlayer Inline Format Badge

/// Compact inline format/quality badge inside `MiniPlayerBar` so active FLAC / Hi-Res / AAC output
/// is visible without leaving Home, Explore, Library, or Search.
struct MiniPlayerAudioBadge: View {
    let model: AudioOutputIndicatorModel
    @Environment(\.rechordPalette) private var palette

    var body: some View {
        let isLight = !palette.isDark
        let accent = AudioOutputAccentPalette.color(
            for: model.tier,
            isLightMode: isLight,
            fallback: palette.onSurfaceVariant
        )
        let isProminent = model.tier == .hiResLossless || model.tier == .lossless

        HStack(spacing: 3) {
            if isProminent {
                Image(systemName: "waveform")
                    .font(.system(size: 8.5, weight: .bold))
            }
            Text(model.miniBadgeText)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(
            accent.opacity(isProminent ? (isLight ? 0.14 : 0.18) : (isLight ? 0.10 : 0.12)),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(accent.opacity(isProminent ? 0.42 : 0.18), lineWidth: 0.5)
        )
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Audio format \(model.miniBadgeText)")
        .accessibilityIdentifier("mini_player_audio_badge")
    }
}

// MARK: - Now Playing / Queue Top Source Spec Pill

/// Interactive frosted pill displaying active source format, bit depth, sample rate, and provider.
struct AudioSourceSpecPill: View {
    let model: AudioOutputIndicatorModel
    let isLightMode: Bool
    let secondaryForeground: Color
    let onTap: () -> Void

    var body: some View {
        let accent = AudioOutputAccentPalette.color(
            for: model.tier,
            isLightMode: isLightMode,
            fallback: secondaryForeground
        )
        let isProminent = model.tier == .hiResLossless || model.tier == .lossless
        let fillOpacity: Double = isProminent ? (isLightMode ? 0.13 : 0.16) : (isLightMode ? 0.08 : 0.10)
        let strokeOpacity: Double = isProminent ? 0.40 : 0.18

        Button(action: onTap) {
            HStack(spacing: 5) {
                if model.tier == .loading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(secondaryForeground)
                } else {
                    Image(systemName: isProminent ? "waveform" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(accent)
                }

                Text(model.sourcePillText)
                    .font(.caption.weight(isProminent ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(isProminent ? accent : secondaryForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if model.isFromDiskCache {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(accent.opacity(0.85))
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle((isProminent ? accent : secondaryForeground).opacity(0.72))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                (isProminent ? accent : secondaryForeground).opacity(fillOpacity),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder((isProminent ? accent : secondaryForeground).opacity(strokeOpacity), lineWidth: 0.6)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Audio source: \(model.sourcePillText)")
        .accessibilityHint("Opens full audio signal path and hardware output details")
        .accessibilityIdentifier("now_playing_audio_spec")
    }
}

// MARK: - Live Hardware Output Route Indicator Pill

/// Compact interactive pill showing the live CoreAudio hardware output route, sample rate, and
/// native/resampled/Bluetooth status directly on Now Playing and Queue.
struct AudioOutputRoutePill: View {
    let model: AudioOutputIndicatorModel
    let isLightMode: Bool
    let secondaryForeground: Color
    let onTap: () -> Void

    var body: some View {
        let dotColor = AudioOutputAccentPalette.statusDotColor(
            for: model.rateStatus,
            isLightMode: isLightMode,
            fallback: secondaryForeground
        )

        Button(action: onTap) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)

                Image(systemName: model.outputSymbolName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(secondaryForeground)

                Text(model.outputPillText)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(secondaryForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                secondaryForeground.opacity(isLightMode ? 0.10 : 0.12),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(secondaryForeground.opacity(0.18), lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Audio output: \(model.outputPillText)")
        .accessibilityHint("Opens audio pipeline and CoreAudio hardware details")
        .accessibilityIdentifier("now_playing_audio_output")
    }
}
