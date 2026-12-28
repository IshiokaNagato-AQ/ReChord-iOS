// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

public enum AudioFileFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case flac
    case mp3
    case m4a
    case alac
    case wav
    case aiff
    case unknown

    public var displayBadge: String {
        switch self {
        case .flac: return "FLAC"
        case .mp3: return "MP3"
        case .m4a: return "AAC"
        case .alac: return "ALAC"
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .unknown: return "AUDIO"
        }
    }

    public var isLossless: Bool {
        switch self {
        case .flac, .alac, .wav, .aiff:
            return true
        case .mp3, .m4a, .unknown:
            return false
        }
    }

    public static func from(fileExtension ext: String) -> AudioFileFormat {
        switch ext.lowercased() {
        case "flac": return .flac
        case "mp3": return .mp3
        case "m4a", "mp4", "aac": return .m4a
        case "wav": return .wav
        case "aif", "aiff": return .aiff
        default: return .unknown
        }
    }

    public static let supportedExtensions: Set<String> = ["flac", "mp3", "m4a", "mp4", "aac", "wav", "aif", "aiff"]
}

public struct ReplayGainTags: Codable, Hashable, Sendable {
    public let trackGainDb: Float?
    public let albumGainDb: Float?
    public let trackPeak: Float?
    public let albumPeak: Float?

    public init(
        trackGainDb: Float? = nil,
        albumGainDb: Float? = nil,
        trackPeak: Float? = nil,
        albumPeak: Float? = nil
    ) {
        self.trackGainDb = trackGainDb
        self.albumGainDb = albumGainDb
        self.trackPeak = trackPeak
        self.albumPeak = albumPeak
    }

    public var hasAnyValue: Bool {
        trackGainDb != nil || albumGainDb != nil
    }
}

public struct GaplessMetadata: Codable, Hashable, Sendable {
    public let encoderDelayFrames: Int
    public let encoderPaddingFrames: Int
    public let originalSampleCount: Int64?

    public init(
        encoderDelayFrames: Int = 0,
        encoderPaddingFrames: Int = 0,
        originalSampleCount: Int64? = nil
    ) {
        self.encoderDelayFrames = max(0, encoderDelayFrames)
        self.encoderPaddingFrames = max(0, encoderPaddingFrames)
        self.originalSampleCount = originalSampleCount
    }

    public static let none = GaplessMetadata()
}

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var bookmarkData: Data
    public var folderBookmarkId: UUID?
    public var relativePath: String
    public var fileName: String
    public var format: AudioFileFormat

    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var genre: String?

    public var durationSeconds: Double
    public var sampleRateHz: Int?
    public var bitDepth: Int?
    public var channels: Int?
    public var bitrateKbps: Int?

    public var artworkFileName: String?
    public var artworkURLString: String?
    public var youtubeVideoId: String?
    public var isrc: String?
    public var replayGain: ReplayGainTags?
    public var gapless: GaplessMetadata
    public var embeddedLyrics: String?
    public var dateAdded: Date

    public init(
        id: UUID = UUID(),
        bookmarkData: Data = Data(),
        folderBookmarkId: UUID? = nil,
        relativePath: String,
        fileName: String,
        format: AudioFileFormat,
        title: String,
        artist: String,
        album: String,
        albumArtist: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        genre: String? = nil,
        durationSeconds: Double,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        channels: Int? = nil,
        bitrateKbps: Int? = nil,
        artworkFileName: String? = nil,
        artworkURLString: String? = nil,
        youtubeVideoId: String? = nil,
        isrc: String? = nil,
        replayGain: ReplayGainTags? = nil,
        gapless: GaplessMetadata = .none,
        embeddedLyrics: String? = nil,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.bookmarkData = bookmarkData
        self.folderBookmarkId = folderBookmarkId
        self.relativePath = relativePath
        self.fileName = fileName
        self.format = format
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.genre = genre
        self.durationSeconds = durationSeconds
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.channels = channels
        self.bitrateKbps = bitrateKbps
        self.artworkFileName = artworkFileName
        self.artworkURLString = artworkURLString
        self.youtubeVideoId = youtubeVideoId
        self.isrc = isrc
        self.replayGain = replayGain
        self.gapless = gapless
        self.embeddedLyrics = embeddedLyrics
        self.dateAdded = dateAdded
    }

    public var isOnline: Bool {
        youtubeVideoId != nil
    }

    public var remoteArtworkURL: URL? {
        artworkURLString.flatMap(URL.init(string:))
    }

    public var effectiveAlbumArtist: String {
        let candidate = albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return candidate.isEmpty ? artist : candidate
    }

    public var qualitySummary: String {
        if isOnline {
            var parts = ["YouTube Music", format.displayBadge]
            if let bitrateKbps, bitrateKbps > 0 {
                parts.append("\(bitrateKbps) kbps")
            }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = [format.displayBadge]
        if let bitDepth, bitDepth > 0, format.isLossless {
            parts.append("\(bitDepth)-bit")
        }
        if let sampleRateHz, sampleRateHz > 0 {
            parts.append(AudioSessionSnapshot.formatSampleRateHz(Double(sampleRateHz)))
        } else if let bitrateKbps, bitrateKbps > 0 {
            parts.append("\(bitrateKbps) kbps")
        }
        return parts.joined(separator: " · ")
    }

    public var isHiRes: Bool {
        guard !isOnline, format.isLossless else { return false }
        let highRate = (sampleRateHz ?? 0) > 48_000
        let highDepth = (bitDepth ?? 0) >= 24
        return highRate || highDepth
    }
}

public struct ImportedFolder: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public var bookmarkData: Data
    public var dateAdded: Date

    public init(id: UUID = UUID(), displayName: String, bookmarkData: Data, dateAdded: Date = Date()) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.dateAdded = dateAdded
    }
}

public struct AlbumGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let year: Int?
    public let artworkFileName: String?
    public let tracks: [Track]

    public var totalDurationSeconds: Double {
        tracks.reduce(0) { $0 + $1.durationSeconds }
    }
}

public struct ArtistGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let tracks: [Track]
    public let albumCount: Int
}
