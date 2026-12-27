// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFoundation
import CoreMedia
import Foundation

/// Clean-room binary header & container metadata reader for FLAC, MP3 (ID3v2 + LAME),
/// and M4A/ALAC (AVAsset + ISO BMFF `iTunSMPB` gapless atom).
public struct ParsedAudioMetadata: Sendable {
    public var format: AudioFileFormat
    public var title: String?
    public var artist: String?
    public var album: String?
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
    public var artworkData: Data?
    public var replayGain: ReplayGainTags?
    public var gapless: GaplessMetadata
    public var embeddedLyrics: String?

    public init(
        format: AudioFileFormat = .unknown,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        genre: String? = nil,
        durationSeconds: Double = 0,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        channels: Int? = nil,
        bitrateKbps: Int? = nil,
        artworkData: Data? = nil,
        replayGain: ReplayGainTags? = nil,
        gapless: GaplessMetadata = .none,
        embeddedLyrics: String? = nil
    ) {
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
        self.artworkData = artworkData
        self.replayGain = replayGain
        self.gapless = gapless
        self.embeddedLyrics = embeddedLyrics
    }
}

public enum AudioTagReader {
    /// Reads metadata, audio specs, ReplayGain tags, artwork, and MP3/AAC gapless delay/padding from a file URL.
    public static func read(url: URL) async -> ParsedAudioMetadata {
        let initialFormat = AudioFileFormat.from(fileExtension: url.pathExtension)
        var result = ParsedAudioMetadata(format: initialFormat)

        if let headerData = readPrefixBytes(from: url, maxBytes: 4 * 1024 * 1024) {
            switch initialFormat {
            case .flac:
                if let flac = parseFLAC(data: headerData) {
                    result = flac
                }
            case .mp3:
                if let mp3 = parseMP3(data: headerData) {
                    result = mp3
                }
            case .m4a, .alac:
                if let gapless = parseMP4iTunSMPB(data: headerData) {
                    result.gapless = gapless
                }
                if let rg = parseMP4ReplayGain(data: headerData) {
                    result.replayGain = rg
                }
            default:
                break
            }
        }

        // Fill any missing duration, format, tags, or artwork via AVURLAsset (especially M4A/ALAC and MP3 duration).
        await mergeAVAssetMetadata(url: url, into: &result)
        return result
    }

    // MARK: - FLAC Parser (Xiph FLAC Specification)

    /// Parses FLAC `STREAMINFO`, `VORBIS_COMMENT`, and `PICTURE` metadata blocks directly from binary bytes.
    public static func parseFLAC(data: Data) -> ParsedAudioMetadata? {
        let bytes = [UInt8](data)
        guard bytes.count >= 42,
              bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 // "fLaC"
        else {
            return nil
        }

        var meta = ParsedAudioMetadata(format: .flac)
        var rgTrackGain: Float?
        var rgAlbumGain: Float?
        var rgTrackPeak: Float?
        var rgAlbumPeak: Float?

        var offset = 4
        var isLast = false

        while !isLast, offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLength = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4

            guard blockLength >= 0, offset + blockLength <= bytes.count else { break }
            let blockEnd = offset + blockLength

            switch blockType {
            case 0: // STREAMINFO (34 bytes)
                if blockLength >= 34 {
                    let b10 = UInt64(bytes[offset + 10])
                    let b11 = UInt64(bytes[offset + 11])
                    let b12 = UInt64(bytes[offset + 12])
                    let b13 = UInt64(bytes[offset + 13])
                    let b14 = UInt64(bytes[offset + 14])
                    let b15 = UInt64(bytes[offset + 15])
                    let b16 = UInt64(bytes[offset + 16])
                    let b17 = UInt64(bytes[offset + 17])

                    let sampleRate = Int((b10 << 12) | (b11 << 4) | (b12 >> 4))
                    let channels = Int(((b12 >> 1) & 0x07) + 1)
                    let bitsPerSample = Int((((b12 & 0x01) << 4) | (b13 >> 4)) + 1)
                    let totalSamples = ((b13 & 0x0F) << 32) | (b14 << 24) | (b15 << 16) | (b16 << 8) | b17

                    if sampleRate > 0 {
                        meta.sampleRateHz = sampleRate
                        if totalSamples > 0 {
                            meta.durationSeconds = Double(totalSamples) / Double(sampleRate)
                        }
                    }
                    meta.channels = channels
                    meta.bitDepth = bitsPerSample
                }

            case 4: // VORBIS_COMMENT (little-endian lengths)
                var pos = offset
                guard pos + 4 <= blockEnd else { break }
                let vendorLen = readUInt32LE(bytes, at: pos)
                pos += 4 + vendorLen
                guard pos + 4 <= blockEnd else { break }
                let commentCount = readUInt32LE(bytes, at: pos)
                pos += 4

                for _ in 0..<commentCount {
                    guard pos + 4 <= blockEnd else { break }
                    let commentLen = readUInt32LE(bytes, at: pos)
                    pos += 4
                    guard commentLen >= 0, pos + commentLen <= blockEnd else { break }
                    if let entry = String(bytes: bytes[pos..<(pos + commentLen)], encoding: .utf8),
                       let eqIdx = entry.firstIndex(of: "=") {
                        let key = String(entry[..<eqIdx]).uppercased()
                        let value = String(entry[entry.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !value.isEmpty else {
                            pos += commentLen
                            continue
                        }
                        switch key {
                        case "TITLE": meta.title = meta.title ?? value
                        case "ARTIST": meta.artist = meta.artist ?? value
                        case "ALBUM": meta.album = meta.album ?? value
                        case "ALBUMARTIST", "ALBUM ARTIST": meta.albumArtist = meta.albumArtist ?? value
                        case "TRACKNUMBER": meta.trackNumber = meta.trackNumber ?? parseSlashInteger(value)
                        case "DISCNUMBER": meta.discNumber = meta.discNumber ?? parseSlashInteger(value)
                        case "DATE", "YEAR", "ORIGINALDATE": meta.year = meta.year ?? parseYear(value)
                        case "GENRE": meta.genre = meta.genre ?? value
                        case "LYRICS", "UNSYNCEDLYRICS": meta.embeddedLyrics = meta.embeddedLyrics ?? value
                        case "REPLAYGAIN_TRACK_GAIN": rgTrackGain = parseReplayGainDb(value)
                        case "REPLAYGAIN_ALBUM_GAIN": rgAlbumGain = parseReplayGainDb(value)
                        case "REPLAYGAIN_TRACK_PEAK": rgTrackPeak = Float(value)
                        case "REPLAYGAIN_ALBUM_PEAK": rgAlbumPeak = Float(value)
                        default: break
                        }
                    }
                    pos += commentLen
                }

            case 6: // PICTURE
                if meta.artworkData == nil {
                    var pos = offset
                    if pos + 8 <= blockEnd {
                        pos += 4 // picture type
                        let mimeLen = readUInt32BE(bytes, at: pos)
                        pos += 4 + mimeLen
                        if pos + 4 <= blockEnd {
                            let descLen = readUInt32BE(bytes, at: pos)
                            pos += 4 + descLen + 16 // width, height, depth, indexed colors
                            if pos + 4 <= blockEnd {
                                let imgLen = readUInt32BE(bytes, at: pos)
                                pos += 4
                                if imgLen > 0, pos + imgLen <= blockEnd {
                                    meta.artworkData = Data(bytes[pos..<(pos + imgLen)])
                                }
                            }
                        }
                    }
                }

            default:
                break
            }

            offset = blockEnd
        }

        if rgTrackGain != nil || rgAlbumGain != nil || rgTrackPeak != nil || rgAlbumPeak != nil {
            meta.replayGain = ReplayGainTags(
                trackGainDb: rgTrackGain,
                albumGainDb: rgAlbumGain,
                trackPeak: rgTrackPeak,
                albumPeak: rgAlbumPeak
            )
        }

        return meta
    }

    // MARK: - MP3 Parser (ID3v2.3/v2.4 + Xing/LAME Encoder Delay & Padding)

    /// Parses ID3v2 tags, ReplayGain `TXXX` frames, `USLT` lyrics, `APIC` artwork,
    /// and Xing/Info/LAME encoder delay & padding from an MP3 byte prefix.
    public static func parseMP3(data: Data) -> ParsedAudioMetadata? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }

        var meta = ParsedAudioMetadata(format: .mp3)
        var audioStart = 0

        var rgTrackGain: Float?
        var rgAlbumGain: Float?
        var rgTrackPeak: Float?
        var rgAlbumPeak: Float?

        // Parse ID3v2 header if present.
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { // "ID3"
            let versionMajor = bytes[3]
            let flags = bytes[5]
            let tagSize = readSyncSafeUInt32(bytes, at: 6)
            audioStart = min(bytes.count, 10 + tagSize)

            if versionMajor == 3 || versionMajor == 4 {
                var pos = 10
                if (flags & 0x40) != 0, pos + 4 <= audioStart {
                    // ID3v2.3 extended header size excludes the 4-byte size field itself; ID3v2.4 includes it (`BUG-15`).
                    let extSize = versionMajor == 4 ? readSyncSafeUInt32(bytes, at: pos) : readUInt32BE(bytes, at: pos)
                    pos += (versionMajor == 3) ? (4 + extSize) : max(4, extSize)
                }

                while pos + 10 <= audioStart {
                    if bytes[pos] == 0 { break }
                    guard let frameID = String(bytes: bytes[pos..<(pos + 4)], encoding: .isoLatin1) else { break }
                    let frameSize = versionMajor == 4
                        ? readSyncSafeUInt32(bytes, at: pos + 4)
                        : readUInt32BE(bytes, at: pos + 4)
                    pos += 10
                    guard frameSize > 0, pos + frameSize <= audioStart else { break }

                    let payload = Array(bytes[pos..<(pos + frameSize)])
                    switch frameID {
                    case "TIT2": meta.title = meta.title ?? decodeID3Text(payload)
                    case "TPE1": meta.artist = meta.artist ?? decodeID3Text(payload)
                    case "TALB": meta.album = meta.album ?? decodeID3Text(payload)
                    case "TPE2": meta.albumArtist = meta.albumArtist ?? decodeID3Text(payload)
                    case "TRCK": meta.trackNumber = meta.trackNumber ?? decodeID3Text(payload).flatMap(parseSlashInteger)
                    case "TPOS": meta.discNumber = meta.discNumber ?? decodeID3Text(payload).flatMap(parseSlashInteger)
                    case "TDRC", "TYER": meta.year = meta.year ?? decodeID3Text(payload).flatMap(parseYear)
                    case "TCON": meta.genre = meta.genre ?? decodeID3Text(payload)
                    case "TXXX":
                        if let (desc, val) = decodeID3TXXX(payload) {
                            switch desc.uppercased() {
                            case "REPLAYGAIN_TRACK_GAIN": rgTrackGain = parseReplayGainDb(val)
                            case "REPLAYGAIN_ALBUM_GAIN": rgAlbumGain = parseReplayGainDb(val)
                            case "REPLAYGAIN_TRACK_PEAK": rgTrackPeak = Float(val)
                            case "REPLAYGAIN_ALBUM_PEAK": rgAlbumPeak = Float(val)
                            default: break
                            }
                        }
                    case "USLT":
                        if meta.embeddedLyrics == nil {
                            meta.embeddedLyrics = decodeID3USLT(payload)
                        }
                    case "APIC":
                        if meta.artworkData == nil {
                            meta.artworkData = decodeID3APIC(payload)
                        }
                    default:
                        break
                    }
                    pos += frameSize
                }
            }
        }

        if rgTrackGain != nil || rgAlbumGain != nil || rgTrackPeak != nil || rgAlbumPeak != nil {
            meta.replayGain = ReplayGainTags(
                trackGainDb: rgTrackGain,
                albumGainDb: rgAlbumGain,
                trackPeak: rgTrackPeak,
                albumPeak: rgAlbumPeak
            )
        }

        // Locate first valid MPEG Layer III frame and inspect Xing/Info + LAME gapless header.
        if let mpeg = parseFirstMPEGFrameAndLAME(bytes: bytes, startingAt: audioStart) {
            meta.sampleRateHz = mpeg.sampleRateHz
            meta.channels = mpeg.channels
            if let gapless = mpeg.gapless {
                meta.gapless = gapless
            }
        }

        return meta
    }

    public struct MPEGFrameInfo: Sendable {
        public let sampleRateHz: Int
        public let channels: Int
        public let samplesPerFrame: Int
        public let gapless: GaplessMetadata?
    }

    /// Parses the first MPEG Layer III frame header and extracts Xing/Info + LAME encoder delay/padding.
    public static func parseFirstMPEGFrameAndLAME(bytes: [UInt8], startingAt start: Int = 0) -> MPEGFrameInfo? {
        let searchLimit = min(bytes.count - 4, start + 16_384)
        guard searchLimit >= start else { return nil }

        let sampleRateTableMPEG1 = [44_100, 48_000, 32_000]
        let sampleRateTableMPEG2 = [22_050, 24_000, 16_000]
        let sampleRateTableMPEG25 = [11_025, 12_000, 8_000]

        var i = start
        while i <= searchLimit {
            if bytes[i] == 0xFF, (bytes[i + 1] & 0xE0) == 0xE0 {
                let versionBits = (bytes[i + 1] >> 3) & 0x03
                let layerBits = (bytes[i + 1] >> 1) & 0x03
                let bitrateIdx = Int((bytes[i + 2] >> 4) & 0x0F)
                let sampleRateIdx = Int((bytes[i + 2] >> 2) & 0x03)
                let channelMode = (bytes[i + 3] >> 6) & 0x03

                if versionBits != 1, layerBits == 1, bitrateIdx != 0, bitrateIdx != 15, sampleRateIdx < 3 {
                    let isMPEG1 = (versionBits == 3)
                    let sampleRate: Int
                    switch versionBits {
                    case 3: sampleRate = sampleRateTableMPEG1[sampleRateIdx]
                    case 2: sampleRate = sampleRateTableMPEG2[sampleRateIdx]
                    default: sampleRate = sampleRateTableMPEG25[sampleRateIdx]
                    }
                    let channels = (channelMode == 3) ? 1 : 2
                    let samplesPerFrame = isMPEG1 ? 1152 : 576

                    // Side info size after the 4-byte MPEG frame header.
                    let sideInfoSize: Int
                    if isMPEG1 {
                        sideInfoSize = (channels == 1) ? 17 : 32
                    } else {
                        sideInfoSize = (channels == 1) ? 9 : 17
                    }

                    let xingOffset = i + 4 + sideInfoSize
                    var gapless: GaplessMetadata?

                    if xingOffset + 8 <= bytes.count {
                        let tag = String(bytes: bytes[xingOffset..<(xingOffset + 4)], encoding: .isoLatin1)
                        if tag == "Xing" || tag == "Info" {
                            let xingFlags = readUInt32BE(bytes, at: xingOffset + 4)
                            var cursor = xingOffset + 8
                            var totalFrames: Int64?
                            if (xingFlags & 0x01) != 0, cursor + 4 <= bytes.count {
                                totalFrames = Int64(readUInt32BE(bytes, at: cursor))
                                cursor += 4
                            }
                            if (xingFlags & 0x02) != 0 { cursor += 4 } // bytes
                            if (xingFlags & 0x04) != 0 { cursor += 100 } // TOC
                            if (xingFlags & 0x08) != 0 { cursor += 4 } // VBR scale

                            // LAME / Lavf / Lavc info tag starts here (36 bytes total; delay/padding at +21..+23).
                            if cursor + 24 <= bytes.count {
                                let encoderPrefix = String(bytes: bytes[cursor..<(cursor + 4)], encoding: .isoLatin1) ?? ""
                                if encoderPrefix == "LAME" || encoderPrefix == "Lavf" || encoderPrefix == "Lavc" || encoderPrefix == "GOGO" {
                                    let b0 = Int(bytes[cursor + 21])
                                    let b1 = Int(bytes[cursor + 22])
                                    let b2 = Int(bytes[cursor + 23])
                                    let encoderDelay = (b0 << 4) | (b1 >> 4)
                                    let encoderPadding = ((b1 & 0x0F) << 8) | b2
                                    let originalSamples: Int64?
                                    if let totalFrames, totalFrames > 0 {
                                        let raw = totalFrames * Int64(samplesPerFrame)
                                        let trimmed = raw - Int64(encoderDelay + encoderPadding)
                                        originalSamples = trimmed > 0 ? trimmed : nil
                                    } else {
                                        originalSamples = nil
                                    }
                                    gapless = GaplessMetadata(
                                        encoderDelayFrames: encoderDelay,
                                        encoderPaddingFrames: encoderPadding,
                                        originalSampleCount: originalSamples
                                    )
                                }
                            }
                        }
                    }

                    return MPEGFrameInfo(
                        sampleRateHz: sampleRate,
                        channels: channels,
                        samplesPerFrame: samplesPerFrame,
                        gapless: gapless
                    )
                }
            }
            i += 1
        }
        return nil
    }

    // MARK: - MP4 / M4A `iTunSMPB` & ReplayGain Freeform Atom Parsers

    /// Parses Apple's `iTunSMPB` hex string:
    /// `" 00000000 00000840 000001C0 00000000000A5B40 ..."`
    /// Field 1 = encoder delay (frames), Field 2 = encoder padding (frames), Field 3 = original sample count.
    public static func parseITunSMPBString(_ value: String) -> GaplessMetadata? {
        let tokens = value
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard tokens.count >= 4,
              let delay = Int(tokens[1], radix: 16),
              let padding = Int(tokens[2], radix: 16),
              let sampleCount = Int64(tokens[3], radix: 16)
        else {
            return nil
        }
        return GaplessMetadata(
            encoderDelayFrames: delay,
            encoderPaddingFrames: padding,
            originalSampleCount: sampleCount > 0 ? sampleCount : nil
        )
    }

    /// Scans MP4 freeform `----` atoms for `iTunSMPB` without loading the entire audio payload.
    public static func parseMP4iTunSMPB(data: Data) -> GaplessMetadata? {
        guard let value = findMP4FreeformValue(named: "iTunSMPB", in: data) else { return nil }
        return parseITunSMPBString(value)
    }

    public static func parseMP4ReplayGain(data: Data) -> ReplayGainTags? {
        let trackGain = findMP4FreeformValue(named: "REPLAYGAIN_TRACK_GAIN", in: data)
            .orIfNil(findMP4FreeformValue(named: "replaygain_track_gain", in: data))
            .flatMap(parseReplayGainDb)
        let albumGain = findMP4FreeformValue(named: "REPLAYGAIN_ALBUM_GAIN", in: data)
            .orIfNil(findMP4FreeformValue(named: "replaygain_album_gain", in: data))
            .flatMap(parseReplayGainDb)
        let trackPeak = findMP4FreeformValue(named: "REPLAYGAIN_TRACK_PEAK", in: data)
            .orIfNil(findMP4FreeformValue(named: "replaygain_track_peak", in: data))
            .flatMap(Float.init)
        let albumPeak = findMP4FreeformValue(named: "REPLAYGAIN_ALBUM_PEAK", in: data)
            .orIfNil(findMP4FreeformValue(named: "replaygain_album_peak", in: data))
            .flatMap(Float.init)

        guard trackGain != nil || albumGain != nil || trackPeak != nil || albumPeak != nil else {
            return nil
        }
        return ReplayGainTags(
            trackGainDb: trackGain,
            albumGainDb: albumGain,
            trackPeak: trackPeak,
            albumPeak: albumPeak
        )
    }

    private static func findMP4FreeformValue(named atomName: String, in data: Data) -> String? {
        guard let nameBytes = atomName.data(using: .utf8),
              let range = data.range(of: nameBytes)
        else {
            return nil
        }
        // Look for the following "data" box within 64 bytes after the name string (`BUG-15`: slice-safe endIndex).
        let searchStart = range.upperBound
        let searchEnd = min(data.endIndex, searchStart + 64)
        guard searchStart < searchEnd else { return nil }
        let dataMarker = Data("data".utf8)
        guard let dataTagRange = data.range(of: dataMarker, in: searchStart..<searchEnd),
              dataTagRange.lowerBound >= data.startIndex + 4
        else {
            return nil
        }
        let boxStart = dataTagRange.lowerBound - 4
        let bytes = [UInt8](data[boxStart..<min(data.endIndex, boxStart + 256)])
        guard bytes.count >= 16 else { return nil }
        let boxSize = readUInt32BE(bytes, at: 0)
        // Standard "data" atom header is 16 bytes (size:4, 'data':4, type:4, locale:4).
        guard boxSize > 16, boxStart + boxSize <= data.endIndex else { return nil }
        let payloadStart = boxStart + 16
        let payloadEnd = boxStart + boxSize
        return String(data: data[payloadStart..<payloadEnd], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - AVURLAsset Fallback / Enrichment

    private static func mergeAVAssetMetadata(url: URL, into result: inout ParsedAudioMetadata) async {
        let asset = AVURLAsset(url: url)

        if result.durationSeconds <= 0,
           let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite, seconds > 0 {
                result.durationSeconds = seconds
            }
        }

        if let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
           let track = audioTracks.first {
            if let descriptions = try? await track.load(.formatDescriptions),
               let desc = descriptions.first {
                let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc)
                if let asbd = asbdPtr?.pointee {
                    if asbd.mFormatID == kAudioFormatAppleLossless {
                        result.format = .alac
                    } else if asbd.mFormatID == kAudioFormatFLAC {
                        result.format = .flac
                    }
                    if result.sampleRateHz == nil, asbd.mSampleRate > 0 {
                        result.sampleRateHz = Int(asbd.mSampleRate.rounded())
                    }
                    if result.channels == nil, asbd.mChannelsPerFrame > 0 {
                        result.channels = Int(asbd.mChannelsPerFrame)
                    }
                    if result.bitDepth == nil, asbd.mBitsPerChannel > 0 {
                        result.bitDepth = Int(asbd.mBitsPerChannel)
                    } else if result.bitDepth == nil, asbd.mFormatID == kAudioFormatAppleLossless {
                        // ALAC encodes bit depth in mFormatFlags (1=16-bit, 2=20-bit, 3=24-bit, 4=32-bit).
                        switch asbd.mFormatFlags {
                        case 1: result.bitDepth = 16
                        case 2: result.bitDepth = 20
                        case 3: result.bitDepth = 24
                        case 4: result.bitDepth = 32
                        default: break
                        }
                    }
                }
            }
            if result.bitrateKbps == nil,
               let rate = try? await track.load(.estimatedDataRate),
               rate > 0 {
                result.bitrateKbps = Int((rate / 1000.0).rounded())
            }
        }

        if let commonItems = try? await asset.load(.commonMetadata) {
            for item in commonItems {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle where result.title == nil:
                    result.title = await loadString(item)
                case .commonKeyArtist where result.artist == nil:
                    result.artist = await loadString(item)
                case .commonKeyAlbumName where result.album == nil:
                    result.album = await loadString(item)
                case .commonKeyArtwork where result.artworkData == nil:
                    result.artworkData = await loadData(item)
                case .commonKeyType where result.genre == nil:
                    result.genre = await loadString(item)
                default:
                    break
                }
            }
        }

        // Check iTunes metadata items for album artist, track/disc numbers, year, lyrics, and iTunSMPB.
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                guard let items = try? await asset.loadMetadata(for: format) else { continue }
                for item in items {
                    let keyString = (item.key as? String) ?? ""
                    let identifier = item.identifier?.rawValue ?? ""

                    if result.albumArtist == nil,
                       identifier.contains("albumArtist") || keyString == "aART" {
                        result.albumArtist = await loadString(item)
                    } else if result.embeddedLyrics == nil,
                              identifier.contains("lyrics") || keyString == "©lyr" {
                        result.embeddedLyrics = await loadString(item)
                    } else if result.year == nil,
                              identifier.contains("releaseDate") || keyString == "©day" {
                        if let str = await loadString(item) {
                            result.year = parseYear(str)
                        }
                    } else if result.gapless == .none,
                              identifier.localizedCaseInsensitiveContains("iTunSMPB") || keyString == "iTunSMPB" {
                        if let str = await loadString(item),
                           let parsed = parseITunSMPBString(str) {
                            result.gapless = parsed
                        }
                    } else if result.trackNumber == nil,
                              identifier.contains("trackNumber") || keyString == "trkn" {
                        if let data = await loadData(item), data.count >= 4 {
                            let bytes = [UInt8](data)
                            let trackNum = (Int(bytes[2]) << 8) | Int(bytes[3])
                            if trackNum > 0 { result.trackNumber = trackNum }
                        } else if let str = await loadString(item) {
                            result.trackNumber = parseSlashInteger(str)
                        }
                    } else if result.discNumber == nil,
                              identifier.contains("discNumber") || keyString == "disk" {
                        if let data = await loadData(item), data.count >= 4 {
                            let bytes = [UInt8](data)
                            let discNum = (Int(bytes[2]) << 8) | Int(bytes[3])
                            if discNum > 0 { result.discNumber = discNum }
                        } else if let str = await loadString(item) {
                            result.discNumber = parseSlashInteger(str)
                        }
                    }
                }
            }
        }
    }

    private static func loadString(_ item: AVMetadataItem) async -> String? {
        guard let value = try? await item.load(.stringValue) else { return nil }
        return value
    }

    private static func loadData(_ item: AVMetadataItem) async -> Data? {
        guard let value = try? await item.load(.dataValue) else { return nil }
        return value
    }

    // MARK: - Low-Level Binary Helpers

    private static func readPrefixBytes(from url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at i: Int) -> Int {
        Int(bytes[i]) | (Int(bytes[i + 1]) << 8) | (Int(bytes[i + 2]) << 16) | (Int(bytes[i + 3]) << 24)
    }

    private static func readUInt32BE(_ bytes: [UInt8], at i: Int) -> Int {
        (Int(bytes[i]) << 24) | (Int(bytes[i + 1]) << 16) | (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
    }

    private static func readSyncSafeUInt32(_ bytes: [UInt8], at i: Int) -> Int {
        ((Int(bytes[i]) & 0x7F) << 21)
            | ((Int(bytes[i + 1]) & 0x7F) << 14)
            | ((Int(bytes[i + 2]) & 0x7F) << 7)
            | (Int(bytes[i + 3]) & 0x7F)
    }

    private static func decodeID3Text(_ payload: [UInt8]) -> String? {
        guard payload.count >= 2 else { return nil }
        let encodingByte = payload[0]
        let slice = Array(payload[1...])
        return decodeEncodedString(slice, encodingByte: encodingByte)?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
            .nilIfEmpty
    }

    private static func decodeID3TXXX(_ payload: [UInt8]) -> (String, String)? {
        guard payload.count >= 3 else { return nil }
        let encodingByte = payload[0]
        let rest = Array(payload[1...])
        let (first, remainder) = splitNullTerminated(rest, encodingByte: encodingByte)
        guard let desc = decodeEncodedString(first, encodingByte: encodingByte)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !desc.isEmpty,
              let val = decodeEncodedString(remainder, encodingByte: encodingByte)?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)),
              !val.isEmpty
        else {
            return nil
        }
        return (desc, val)
    }

    private static func decodeID3USLT(_ payload: [UInt8]) -> String? {
        guard payload.count >= 5 else { return nil }
        let encodingByte = payload[0]
        let rest = Array(payload[4...]) // skip 3-byte language code
        let (_, lyricsBytes) = splitNullTerminated(rest, encodingByte: encodingByte)
        return decodeEncodedString(lyricsBytes, encodingByte: encodingByte)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    private static func decodeID3APIC(_ payload: [UInt8]) -> Data? {
        guard payload.count >= 5 else { return nil }
        let encodingByte = payload[0]
        var idx = 1
        while idx < payload.count, payload[idx] != 0 { idx += 1 }
        idx += 2 // skip null terminator + picture type byte
        guard idx < payload.count else { return nil }
        let (_, imageBytes) = splitNullTerminated(Array(payload[idx...]), encodingByte: encodingByte)
        return imageBytes.isEmpty ? nil : Data(imageBytes)
    }

    private static func splitNullTerminated(_ bytes: [UInt8], encodingByte: UInt8) -> ([UInt8], [UInt8]) {
        if encodingByte == 1 || encodingByte == 2 {
            var i = 0
            while i + 1 < bytes.count {
                if bytes[i] == 0, bytes[i + 1] == 0 {
                    return (Array(bytes[..<i]), Array(bytes[(i + 2)...]))
                }
                i += 2
            }
            return (bytes, [])
        } else {
            if let zero = bytes.firstIndex(of: 0) {
                return (Array(bytes[..<zero]), Array(bytes[(zero + 1)...]))
            }
            return (bytes, [])
        }
    }

    private static func decodeEncodedString(_ bytes: [UInt8], encodingByte: UInt8) -> String? {
        guard !bytes.isEmpty else { return nil }
        switch encodingByte {
        case 0:
            return String(bytes: bytes, encoding: .isoLatin1)
        case 1:
            return String(data: Data(bytes), encoding: .utf16)
        case 2:
            return String(data: Data(bytes), encoding: .utf16BigEndian)
        case 3:
            return String(bytes: bytes, encoding: .utf8)
        default:
            return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1)
        }
    }

    public static func parseSlashInteger(_ value: String) -> Int? {
        let firstPart = value.split(separator: "/").first.map(String.init) ?? value
        let digits = firstPart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let num = Int(digits), num > 0 else { return nil }
        return num
    }

    public static func parseYear(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, let year = Int(trimmed.prefix(4)), (1900...2100).contains(year) else {
            return nil
        }
        return year
    }

    public static func parseReplayGainDb(_ value: String) -> Float? {
        let cleaned = value
            .replacingOccurrences(of: "dB", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Float(cleaned)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension Optional {
    func orIfNil(_ fallback: @autoclosure () -> Wrapped?) -> Wrapped? {
        self ?? fallback()
    }
}
