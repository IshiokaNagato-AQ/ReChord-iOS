// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Independent audio quality selection for permanent offline downloads.
public enum DownloadQualityPreference: String, CaseIterable, Codable, Identifiable, Sendable {
    case matchStreaming = "matchStreaming"
    case losslessFLAC = "losslessFLAC"
    case highAAC = "highAAC"
    case standardAAC = "standardAAC"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matchStreaming: return "Match Streaming"
        case .losslessFLAC: return "Lossless FLAC"
        case .highAAC: return "High AAC (~256 kbps)"
        case .standardAAC: return "Standard AAC (~128 kbps)"
        }
    }

    public var shortName: String {
        switch self {
        case .matchStreaming: return "Match Streaming"
        case .losslessFLAC: return "Lossless FLAC"
        case .highAAC: return "High AAC"
        case .standardAAC: return "Standard AAC"
        }
    }

    public var storageHint: String {
        switch self {
        case .matchStreaming: return "Follows your Audio Quality & Sources settings"
        case .losslessFLAC: return "~25–50 MB/song · Falls back to High AAC if unavailable"
        case .highAAC: return "~5–7 MB/song · ~150 songs per GB"
        case .standardAAC: return "~3 MB/song · ~300 songs per GB"
        }
    }

    /// Resolves whether a download should try Lossless FLAC first.
    public func prefersLossless(streamingLossless: LosslessPreferencesSnapshot) -> Bool {
        switch self {
        case .matchStreaming:
            return streamingLossless.enableLossless
        case .losslessFLAC:
            return true
        case .highAAC, .standardAAC:
            return false
        }
    }

    /// Resolves the target YouTube Music `AudioQuality` tier for AAC downloads or FLAC fallback.
    public func effectiveYouTubeQuality(streamingQuality: AudioQuality) -> AudioQuality {
        switch self {
        case .matchStreaming:
            return streamingQuality.effective(isMetered: false)
        case .losslessFLAC, .highAAC:
            return .highest
        case .standardAAC:
            return .high
        }
    }
}

/// Sort order for the Library Downloads screen.
public enum DownloadSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recent = "recent"
    case largestFirst = "largestFirst"
    case title = "title"
    case artist = "artist"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .recent: return "Recently Downloaded"
        case .largestFirst: return "Largest First"
        case .title: return "Title (A–Z)"
        case .artist: return "Artist (A–Z)"
        }
    }
}

/// Persisted metadata for a permanently downloaded song in `Documents/Downloads/`.
public struct DownloadedTrackRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public let version: Int
    /// Canonical download key (YouTube `videoId` for online tracks).
    public let id: String
    public let videoId: String
    public var track: Track
    /// Filename relative to `Documents/Downloads/` (e.g. `Artist - Title.flac`).
    public var fileName: String
    public var mimeType: String
    public var fileSizeBytes: Int64
    public var downloadedAt: Date
    public var bitrateKbps: Int?
    public var sampleRateHz: Int?
    public var bitDepth: Int?
    public var losslessOrigin: String?
    /// Deduplicated compressed cover art filename stored inside `Application Support/ReChordDownloads/Artwork/`.
    public var artworkFileName: String?

    public init(
        version: Int = currentSchemaVersion,
        id: String,
        videoId: String,
        track: Track,
        fileName: String,
        mimeType: String,
        fileSizeBytes: Int64,
        downloadedAt: Date = Date(),
        bitrateKbps: Int? = nil,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        losslessOrigin: String? = nil,
        artworkFileName: String? = nil
    ) {
        self.version = version
        self.id = id
        self.videoId = videoId
        self.track = track
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.downloadedAt = downloadedAt
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.losslessOrigin = losslessOrigin
        self.artworkFileName = artworkFileName
    }

    public var isFLAC: Bool {
        mimeType.lowercased().contains("flac") || fileName.lowercased().hasSuffix(".flac")
    }

    public var isLossless: Bool {
        let lower = mimeType.lowercased()
        let ext = (fileName as NSString).pathExtension.lowercased()
        return isFLAC
            || lower.contains("alac")
            || lower.contains("wav")
            || lower.contains("aiff")
            || ext == "wav"
            || ext == "aif"
            || ext == "aiff"
    }

    public var isHiRes: Bool {
        isLossless && ((bitDepth ?? 0) > 16 || (sampleRateHz ?? 0) > 48_000)
    }

    public var formatBadge: String {
        if isFLAC {
            return isHiRes ? "Hi-Res FLAC" : "FLAC"
        }
        let lower = mimeType.lowercased()
        if lower.contains("alac") { return isHiRes ? "Hi-Res ALAC" : "ALAC" }
        if lower.contains("wav") { return "WAV" }
        if lower.contains("aiff") { return "AIFF" }
        if lower.contains("mpeg") || lower.contains("mp3") { return "MP3" }
        return "AAC"
    }

    /// Builds a `ResolvedAudioStream` pointing directly at the local `file://` URL so `PlaybackController`
    /// and `AudioOutputIndicatorModel` display accurate bit-depth, sample rate, and offline provenance.
    public func toResolvedAudioStream(localFileURL: URL) -> ResolvedAudioStream {
        let originText: String = {
            if let losslessOrigin, !losslessOrigin.isEmpty {
                return "Downloaded · \(losslessOrigin)"
            }
            return "Downloaded"
        }()
        return ResolvedAudioStream(
            url: localFileURL,
            headers: [:],
            mimeType: mimeType,
            bitrateKbps: bitrateKbps,
            sampleRateHz: sampleRateHz,
            clientName: "DOWNLOADED",
            isHLS: false,
            durationSeconds: track.durationSeconds > 0 ? track.durationSeconds : nil,
            bitDepth: bitDepth,
            losslessOrigin: originText,
            cacheSource: isLossless ? AudioDiskCache.flacSource : AudioDiskCache.defaultSource,
            cacheFormatId: isLossless ? 1 : 140
        )
    }
}

/// Live state for an in-flight, paused, or failed download task.
public enum DownloadTaskState: Equatable, Sendable {
    case queued
    case resolving
    case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64?)
    case paused
    case failed(message: String)

    public var isWorking: Bool {
        switch self {
        case .queued, .resolving, .downloading:
            return true
        case .paused, .failed:
            return false
        }
    }

    public var progressFraction: Double {
        switch self {
        case .queued, .resolving:
            return 0
        case .downloading(let progress, _, _):
            return min(max(progress, 0), 1)
        case .paused, .failed:
            return 0
        }
    }
}

/// Active item displayed in the Downloads queue section.
public struct ActiveDownloadItem: Identifiable, Equatable, Sendable {
    public let id: String // videoId
    public let track: Track
    public var state: DownloadTaskState
    public let addedAt: Date

    public init(
        id: String,
        track: Track,
        state: DownloadTaskState,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.track = track
        self.state = state
        self.addedAt = addedAt
    }
}

/// Unified download status for any track row or button.
public enum DownloadTrackStatus: Equatable, Sendable {
    case notDownloaded
    case queued
    case resolving
    case downloading(progress: Double)
    case paused
    case failed(String)
    case downloaded(DownloadedTrackRecord)

    public var isDownloaded: Bool {
        if case .downloaded = self { return true }
        return false
    }

    public var isInProgress: Bool {
        switch self {
        case .queued, .resolving, .downloading:
            return true
        default:
            return false
        }
    }
}

/// Storage breakdown across permanent downloaded songs and deduplicated cover art.
public struct DownloadStorageSummary: Equatable, Sendable {
    public let totalBytes: Int64
    public let trackCount: Int
    public let flacCount: Int
    public let flacBytes: Int64
    public let aacCount: Int
    public let aacBytes: Int64
    public let otherCount: Int
    public let otherBytes: Int64
    public let artworkBytes: Int64
    public let artworkFileCount: Int

    public init(
        totalBytes: Int64 = 0,
        trackCount: Int = 0,
        flacCount: Int = 0,
        flacBytes: Int64 = 0,
        aacCount: Int = 0,
        aacBytes: Int64 = 0,
        otherCount: Int = 0,
        otherBytes: Int64 = 0,
        artworkBytes: Int64 = 0,
        artworkFileCount: Int = 0
    ) {
        self.totalBytes = totalBytes
        self.trackCount = trackCount
        self.flacCount = flacCount
        self.flacBytes = flacBytes
        self.aacCount = aacCount
        self.aacBytes = aacBytes
        self.otherCount = otherCount
        self.otherBytes = otherBytes
        self.artworkBytes = artworkBytes
        self.artworkFileCount = artworkFileCount
    }

    public var formattedSummary: String {
        if trackCount == 0 && totalBytes <= 0 {
            return "Empty"
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        let songLabel = trackCount == 1 ? "1 song" : "\(trackCount) songs"
        return "\(sizeText) · \(songLabel)"
    }

    public var formatBreakdownText: String? {
        var parts: [String] = []
        if flacCount > 0 {
            let sz = ByteCountFormatter.string(fromByteCount: flacBytes, countStyle: .file)
            parts.append("\(flacCount) FLAC (\(sz))")
        }
        if aacCount > 0 {
            let sz = ByteCountFormatter.string(fromByteCount: aacBytes, countStyle: .file)
            parts.append("\(aacCount) AAC (\(sz))")
        }
        if otherCount > 0 {
            let sz = ByteCountFormatter.string(fromByteCount: otherBytes, countStyle: .file)
            parts.append("\(otherCount) Other (\(sz))")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }
}

/// Pure, filesystem-safe filename builder for `Documents/Downloads/`.
public enum DownloadFilenameSanitizer {
    public static func fileExtension(forMimeType mimeType: String) -> String {
        let base = mimeType
            .split(separator: ";", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        if base.contains("flac") { return "flac" }
        if base.contains("mpeg") || base.contains("mp3") { return "mp3" }
        if base.contains("wav") { return "wav" }
        if base.contains("aiff") || base.contains("aif") { return "aiff" }
        if base.contains("ogg") || base.contains("opus") { return "ogg" }
        if base.contains("webm") { return "webm" }
        return "m4a"
    }

    public static func sanitizeComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?*\"<>|\0\r\n\t")
        let replaced = raw.unicodeScalars.map { scalar -> String in
            if forbidden.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return " "
            }
            return String(scalar)
        }.joined()

        let collapsed = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        if collapsed.count > 80 {
            return String(collapsed.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }
        return collapsed
    }

    /// Generates a unique, human-readable filename (e.g. `Artist - Title.flac`) that does not collide with `existingNames`.
    public static func makeFileName(
        artist: String,
        title: String,
        mimeType: String,
        existingNames: Set<String>
    ) -> String {
        let ext = fileExtension(forMimeType: mimeType)
        let cleanArtist = sanitizeComponent(artist)
        let cleanTitle = sanitizeComponent(title)

        let baseName: String = {
            if !cleanArtist.isEmpty && !cleanTitle.isEmpty {
                return "\(cleanArtist) - \(cleanTitle)"
            }
            if !cleanTitle.isEmpty { return cleanTitle }
            if !cleanArtist.isEmpty { return cleanArtist }
            return "Downloaded Track"
        }()

        let existingLower = Set(existingNames.map { $0.lowercased() })
        let initial = "\(baseName).\(ext)"
        if !existingLower.contains(initial.lowercased()) {
            return initial
        }

        var counter = 2
        while counter < 10_000 {
            let candidate = "\(baseName) (\(counter)).\(ext)"
            if !existingLower.contains(candidate.lowercased()) {
                return candidate
            }
            counter += 1
        }
        return "\(baseName) (\(UUID().uuidString.prefix(8))).\(ext)"
    }
}

/// Persisted user preferences for manual offline downloads.
@MainActor
@Observable
public final class DownloadPreferencesStore {
    public static let shared = DownloadPreferencesStore()

    public static let qualityKey = "rechord.downloads.quality"
    public static let wifiOnlyKey = "rechord.downloads.wifiOnly"

    @ObservationIgnored private let defaults: UserDefaults

    public var quality: DownloadQualityPreference {
        didSet {
            defaults.set(quality.rawValue, forKey: Self.qualityKey)
        }
    }

    public var wifiOnly: Bool {
        didSet {
            defaults.set(wifiOnly, forKey: Self.wifiOnlyKey)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.qualityKey),
           let parsed = DownloadQualityPreference(rawValue: raw) {
            self.quality = parsed
        } else {
            self.quality = .matchStreaming
        }
        self.wifiOnly = defaults.bool(forKey: Self.wifiOnlyKey)
    }
}
