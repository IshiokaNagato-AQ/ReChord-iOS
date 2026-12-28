// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Lossless FLAC models, quality tiers, STREAMINFO parser & preferences adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/constants/PlaybackSource.kt
//   - app/src/main/kotlin/re/muwmix/yuma/constants/FlacQuality.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/model/TrackQuery.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/monochrome/FlacStreamInfo.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/streaming/FlacStreamUrl.kt

import Foundation
import Observation

/// Identifies the active playback source for an online track.
public enum PlaybackSource: String, Codable, Equatable, Sendable {
    case ytMusic = "yt_music"
    case flac = "flac"
}

/// Lossless FLAC quality tiers matching Qobuz `format_id` values.
public enum FlacQuality: Int, CaseIterable, Codable, Identifiable, Sendable {
    /// CD Quality — 16-bit / 44.1 kHz FLAC.
    case cd = 6
    /// Hi-Res — up to 24-bit / 96 kHz FLAC.
    case hiRes = 7
    /// Studio Master / Max — up to 24-bit / 192 kHz FLAC.
    case max = 27

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .cd: return "CD Quality"
        case .hiRes: return "Hi-Res"
        case .max: return "Max"
        }
    }

    public var subtitle: String {
        switch self {
        case .cd: return "16-bit / 44.1 kHz FLAC"
        case .hiRes: return "Up to 24-bit / 96 kHz FLAC"
        case .max: return "Up to 24-bit / 192 kHz FLAC"
        }
    }

    public var shortBadge: String {
        switch self {
        case .cd: return "16/44.1"
        case .hiRes: return "24/96"
        case .max: return "24/192"
        }
    }

    public func isCachedFlacEntryCompatible(_ entry: AudioDiskCacheEntryIndex) -> Bool {
        entry.itag == rawValue
    }
}

/// Identification fields for resolving a track across lossless providers.
public struct TrackQuery: Equatable, Hashable, Sendable {
    public let artist: String
    public let title: String
    public let album: String?
    public let isrc: String?
    public let durationMs: Int64?
    public let explicit: Bool?

    public init(
        artist: String,
        title: String,
        album: String? = nil,
        isrc: String? = nil,
        durationMs: Int64? = nil,
        explicit: Bool? = nil
    ) {
        self.artist = artist
        self.title = title
        self.album = album
        self.isrc = isrc
        self.durationMs = durationMs
        self.explicit = explicit
    }

    public init(track: Track) {
        let cleanedAlbum: String? = {
            let trimmed = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("YouTube Music") == .orderedSame {
                return nil
            }
            return trimmed
        }()
        self.init(
            artist: track.artist,
            title: track.title,
            album: cleanedAlbum,
            isrc: track.isrc,
            durationMs: track.durationSeconds > 0 ? Int64((track.durationSeconds * 1000.0).rounded()) : nil,
            explicit: nil
        )
    }

    /// Priority-ordered search terms: ISRC (when available) -> full `"artist title"` -> primary artist before comma + title.
    public func searchTerms() -> [String] {
        var terms: [String] = []
        if let isrc = isrc?.trimmingCharacters(in: .whitespacesAndNewlines), !isrc.isEmpty {
            terms.append(isrc)
        }
        let full = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        if !full.isEmpty {
            terms.append(full)
        }
        if let commaIndex = artist.firstIndex(of: ",") {
            let primary = artist[..<commaIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let fullArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !primary.isEmpty && primary.caseInsensitiveCompare(fullArtist) != .orderedSame {
                let primaryTerm = "\(primary) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
                if !primaryTerm.isEmpty {
                    terms.append(primaryTerm)
                }
            }
        }
        var seen = Set<String>()
        return terms.filter { seen.insert($0).inserted }
    }
}

/// Neutral catalog search hit returned by lossless providers prior to confidence scoring.
public struct CatalogTrack: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String?
    public let durationMs: Int64?
    public let isrc: String?

    public init(
        id: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationMs: Int64? = nil,
        isrc: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.isrc = isrc
    }
}

/// Bit depth and sample rate parsed from a FLAC STREAMINFO metadata block.
public struct FlacInfo: Equatable, Hashable, Sendable {
    public let bitsPerSample: Int
    public let sampleRateHz: Int

    public init(bitsPerSample: Int, sampleRateHz: Int) {
        self.bitsPerSample = bitsPerSample
        self.sampleRateHz = sampleRateHz
    }

    public var isHiRes: Bool {
        bitsPerSample > 16 || sampleRateHz > 48_000
    }

    public var shortLabel: String {
        isHiRes ? "Hi-Res FLAC" : "FLAC"
    }

    public var label: String {
        let rateString: String
        if sampleRateHz % 1000 == 0 {
            rateString = "\(sampleRateHz / 1000)"
        } else {
            rateString = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(sampleRateHz) / 1000.0)
        }
        return "\(shortLabel) · \(bitsPerSample)-bit / \(rateString) kHz"
    }
}

/// Parses FLAC magic bytes (`fLaC`) and the 18-byte STREAMINFO payload (`bytes[8..<26]`).
public enum FlacStreamInfo {
    private static let magic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"

    public static func parse(_ data: Data) -> FlacInfo? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, Array(bytes[0..<4]) == magic else {
            return nil
        }
        guard bytes.count >= 26 else {
            return FlacInfo(bitsPerSample: 16, sampleRateHz: 44_100)
        }
        let b = Array(bytes[8..<26])
        let sampleRate = (Int(b[10]) << 12) | (Int(b[11]) << 4) | (Int(b[12]) >> 4)
        let bits = (((Int(b[12]) & 0x01) << 4) | (Int(b[13]) >> 4)) + 1
        if (8_000...768_000).contains(sampleRate), (8...32).contains(bits) {
            return FlacInfo(bitsPerSample: bits, sampleRateHz: sampleRate)
        }
        return FlacInfo(bitsPerSample: 16, sampleRateHz: 44_100)
    }
}

/// Resolved lossless FLAC stream URL returned by a lossless provider.
public struct FlacStreamUrl: Equatable, Sendable {
    public let url: URL
    public let headers: [String: String]
    public let expiresAtMs: Int64
    public let codec: String?
    public let bitsPerSample: Int?
    public let sampleRateHz: Int?
    public let bitrateKbps: Int?
    public let coverArtUrl: String?
    public let origin: String
    public let formatId: Int?

    public init(
        url: URL,
        headers: [String: String] = [:],
        expiresAtMs: Int64,
        codec: String? = "flac",
        bitsPerSample: Int? = nil,
        sampleRateHz: Int? = nil,
        bitrateKbps: Int? = nil,
        coverArtUrl: String? = nil,
        origin: String,
        formatId: Int? = nil
    ) {
        self.url = url
        self.headers = headers
        self.expiresAtMs = expiresAtMs
        self.codec = codec
        self.bitsPerSample = bitsPerSample
        self.sampleRateHz = sampleRateHz
        self.bitrateKbps = bitrateKbps
        self.coverArtUrl = coverArtUrl
        self.origin = origin
        self.formatId = formatId
    }

    public var isHiRes: Bool {
        (bitsPerSample ?? 16) > 16 || (sampleRateHz ?? 44_100) > 48_000
    }

    /// Converts this resolved lossless/addon stream into a `ResolvedAudioStream` ready for
    /// `OnlineStreamResourceLoader` and `AudioDiskCache`.
    public func toResolvedAudioStream(
        fallbackDuration: Double? = nil,
        requestedQuality: FlacQuality = .hiRes
    ) -> ResolvedAudioStream {
        let lowerCodec = (codec ?? "flac").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mime: String
        let isLosslessCodec: Bool
        if lowerCodec.contains("alac") {
            mime = "audio/mp4; codecs=\"alac\""
            isLosslessCodec = true
        } else if lowerCodec.contains("mp3") || lowerCodec.contains("mpeg") {
            mime = "audio/mpeg"
            isLosslessCodec = false
        } else if lowerCodec.contains("aac") || lowerCodec.contains("m4a") || lowerCodec.contains("mp4") {
            mime = "audio/mp4"
            isLosslessCodec = false
        } else if lowerCodec.contains("wav") {
            mime = "audio/wav"
            isLosslessCodec = true
        } else if lowerCodec.contains("aiff") || lowerCodec.contains("aif") {
            mime = "audio/aiff"
            isLosslessCodec = true
        } else {
            mime = "audio/flac"
            isLosslessCodec = true
        }

        let effectiveFormatId = formatId ?? {
            guard isLosslessCodec else { return max(0, bitrateKbps ?? 0) }
            if (sampleRateHz ?? 0) > 96_000 { return FlacQuality.max.rawValue }
            if (bitsPerSample ?? 0) >= 24 || (sampleRateHz ?? 0) > 48_000 { return FlacQuality.hiRes.rawValue }
            return requestedQuality.rawValue
        }()

        return ResolvedAudioStream(
            url: url,
            headers: headers,
            mimeType: mime,
            bitrateKbps: bitrateKbps,
            sampleRateHz: sampleRateHz ?? (isLosslessCodec ? 44_100 : nil),
            clientName: origin,
            isHLS: false,
            durationSeconds: fallbackDuration,
            bitDepth: isLosslessCodec ? (bitsPerSample ?? 16) : nil,
            losslessOrigin: origin,
            cacheSource: isLosslessCodec ? AudioDiskCache.flacSource : AudioDiskCache.addonSource,
            cacheFormatId: effectiveFormatId
        )
    }
}

/// Built-in lossless provider identifiers matching YumaPlayer (`monochrome`, `qbdlx`).
public enum LosslessProviderID {
    public static let monochrome = "monochrome"
    public static let qobuz = "qbdlx"
    public static let defaultOrder: [String] = [monochrome, qobuz]

    public static func displayName(for id: String, addonNameLookup: ((String) -> String?)? = nil) -> String {
        switch id {
        case monochrome: return "Monochrome"
        case qobuz: return "Qobuz"
        default:
            if let name = addonNameLookup?(id), !name.isEmpty {
                return name
            }
            return id
        }
    }
}

public enum LosslessPlaybackError: Error, LocalizedError, Equatable {
    case noLosslessStreamAvailable

    public var errorDescription: String? {
        switch self {
        case .noLosslessStreamAvailable:
            return "No lossless FLAC stream found for this track (FLAC-only mode is enabled)."
        }
    }
}

/// Immutable, thread-safe snapshot of lossless playback preferences.
public struct LosslessPreferencesSnapshot: Equatable, Sendable {
    public let enableLossless: Bool
    public let losslessOnlyMode: Bool
    public let bypassOnMetered: Bool
    public let flacQuality: FlacQuality
    public let providerOrder: [String]
    public let monochromeEnabled: Bool
    public let qobuzEnabled: Bool

    public init(
        enableLossless: Bool = false,
        losslessOnlyMode: Bool = false,
        bypassOnMetered: Bool = true,
        flacQuality: FlacQuality = .hiRes,
        providerOrder: [String] = LosslessProviderID.defaultOrder,
        monochromeEnabled: Bool = true,
        qobuzEnabled: Bool = true
    ) {
        self.enableLossless = enableLossless
        self.losslessOnlyMode = losslessOnlyMode
        self.bypassOnMetered = bypassOnMetered
        self.flacQuality = flacQuality
        self.providerOrder = providerOrder
        self.monochromeEnabled = monochromeEnabled
        self.qobuzEnabled = qobuzEnabled
    }

    public func shouldAttemptLossless(isMetered: Bool) -> Bool {
        guard enableLossless else { return false }
        if bypassOnMetered && isMetered { return false }
        return true
    }

    public func shouldSkipLossyFallback(isMetered: Bool) -> Bool {
        shouldAttemptLossless(isMetered: isMetered) && losslessOnlyMode
    }

    public static func current(defaults: UserDefaults = .standard) -> LosslessPreferencesSnapshot {
        let enableLossless = defaults.bool(forKey: LosslessPreferencesStore.enableLosslessKey)
        let losslessOnlyMode = defaults.bool(forKey: LosslessPreferencesStore.losslessOnlyModeKey)
        let bypassOnMetered: Bool = {
            if defaults.object(forKey: LosslessPreferencesStore.bypassOnMeteredKey) == nil {
                return true
            }
            return defaults.bool(forKey: LosslessPreferencesStore.bypassOnMeteredKey)
        }()
        let flacQuality = FlacQuality(rawValue: defaults.integer(forKey: LosslessPreferencesStore.flacQualityKey)) ?? .hiRes
        let orderRaw = defaults.string(forKey: LosslessPreferencesStore.providerOrderKey) ?? ""
        let parsedOrder = orderRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let order = parsedOrder.isEmpty ? LosslessProviderID.defaultOrder : parsedOrder

        let monochromeEnabled: Bool = {
            if defaults.object(forKey: LosslessPreferencesStore.monochromeEnabledKey) == nil {
                return true
            }
            return defaults.bool(forKey: LosslessPreferencesStore.monochromeEnabledKey)
        }()
        let qobuzEnabled: Bool = {
            if defaults.object(forKey: LosslessPreferencesStore.qobuzEnabledKey) == nil {
                return true
            }
            return defaults.bool(forKey: LosslessPreferencesStore.qobuzEnabledKey)
        }()

        return LosslessPreferencesSnapshot(
            enableLossless: enableLossless,
            losslessOnlyMode: losslessOnlyMode,
            bypassOnMetered: bypassOnMetered,
            flacQuality: flacQuality,
            providerOrder: order,
            monochromeEnabled: monochromeEnabled,
            qobuzEnabled: qobuzEnabled
        )
    }
}

/// Observable UserDefaults-backed store for lossless streaming preferences and provider priority.
@Observable
public final class LosslessPreferencesStore: @unchecked Sendable {
    public static let shared = LosslessPreferencesStore()

    public static let enableLosslessKey = "rechord.lossless.enabled"
    public static let losslessOnlyModeKey = "rechord.lossless.onlyMode"
    public static let bypassOnMeteredKey = "rechord.lossless.bypassOnMetered"
    public static let flacQualityKey = "rechord.lossless.quality"
    public static let providerOrderKey = "rechord.lossless.providerOrder"
    public static let monochromeEnabledKey = "rechord.lossless.monochrome.enabled"
    public static let qobuzEnabledKey = "rechord.lossless.qobuz.enabled"

    private let defaults: UserDefaults

    public var enableLossless: Bool {
        didSet { defaults.set(enableLossless, forKey: Self.enableLosslessKey) }
    }

    public var losslessOnlyMode: Bool {
        didSet { defaults.set(losslessOnlyMode, forKey: Self.losslessOnlyModeKey) }
    }

    public var bypassOnMetered: Bool {
        didSet { defaults.set(bypassOnMetered, forKey: Self.bypassOnMeteredKey) }
    }

    public var flacQuality: FlacQuality {
        didSet { defaults.set(flacQuality.rawValue, forKey: Self.flacQualityKey) }
    }

    public var providerOrder: [String] {
        didSet {
            let serialized = providerOrder
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ",")
            defaults.set(serialized, forKey: Self.providerOrderKey)
        }
    }

    public var monochromeEnabled: Bool {
        didSet { defaults.set(monochromeEnabled, forKey: Self.monochromeEnabledKey) }
    }

    public var qobuzEnabled: Bool {
        didSet { defaults.set(qobuzEnabled, forKey: Self.qobuzEnabledKey) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let snap = LosslessPreferencesSnapshot.current(defaults: defaults)
        self.enableLossless = snap.enableLossless
        self.losslessOnlyMode = snap.losslessOnlyMode
        self.bypassOnMetered = snap.bypassOnMetered
        self.flacQuality = snap.flacQuality
        self.providerOrder = snap.providerOrder
        self.monochromeEnabled = snap.monochromeEnabled
        self.qobuzEnabled = snap.qobuzEnabled
    }

    public var snapshot: LosslessPreferencesSnapshot {
        LosslessPreferencesSnapshot(
            enableLossless: enableLossless,
            losslessOnlyMode: losslessOnlyMode,
            bypassOnMetered: bypassOnMetered,
            flacQuality: flacQuality,
            providerOrder: providerOrder,
            monochromeEnabled: monochromeEnabled,
            qobuzEnabled: qobuzEnabled
        )
    }

    /// Ensures every ID in `availableIDs` appears in `providerOrder`, preserving user order.
    public func syncProviderOrder(with availableIDs: [String]) {
        let validSet = Set(availableIDs)
        var merged = providerOrder.filter { validSet.contains($0) }
        for id in availableIDs where !merged.contains(id) {
            merged.append(id)
        }
        if merged != providerOrder {
            providerOrder = merged
        }
    }

    public func moveProviders(from source: IndexSet, to destination: Int) {
        var copy = providerOrder
        let moving = source.sorted().map { copy[$0] }
        for idx in source.sorted(by: >) {
            copy.remove(at: idx)
        }
        let adjustedDest = destination - source.filter { $0 < destination }.count
        let clamped = max(0, min(copy.count, adjustedDest))
        copy.insert(contentsOf: moving, at: clamped)
        providerOrder = copy
    }
}
