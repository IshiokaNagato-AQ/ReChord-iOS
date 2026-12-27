// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class AudioTagReaderTests: XCTestCase {

    func testParseFLACStreamInfoVorbisCommentAndPicture() {
        let flac = makeSyntheticFLAC(
            sampleRate: 96_000,
            channels: 2,
            bitsPerSample: 24,
            totalSamples: 96_000 * 185,
            comments: [
                "TITLE=Midnight Vinyl",
                "ARTIST=ReChord Quartet",
                "ALBUM=Analog Sessions",
                "ALBUMARTIST=ReChord Ensemble",
                "TRACKNUMBER=3/10",
                "DISCNUMBER=2/2",
                "DATE=2025-05-01",
                "GENRE=Jazz",
                "REPLAYGAIN_TRACK_GAIN=-7.45 dB",
                "REPLAYGAIN_ALBUM_GAIN=-6.20 dB",
                "REPLAYGAIN_TRACK_PEAK=0.981234",
                "LYRICS=[00:01.00]Hello analog world",
            ],
            artworkBytes: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03])
        )

        let parsed = AudioTagReader.parseFLAC(data: flac)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.format, .flac)
        XCTAssertEqual(parsed?.sampleRateHz, 96_000)
        XCTAssertEqual(parsed?.channels, 2)
        XCTAssertEqual(parsed?.bitDepth, 24)
        XCTAssertEqual(parsed?.durationSeconds ?? 0, 185.0, accuracy: 0.001)
        XCTAssertEqual(parsed?.title, "Midnight Vinyl")
        XCTAssertEqual(parsed?.artist, "ReChord Quartet")
        XCTAssertEqual(parsed?.album, "Analog Sessions")
        XCTAssertEqual(parsed?.albumArtist, "ReChord Ensemble")
        XCTAssertEqual(parsed?.trackNumber, 3)
        XCTAssertEqual(parsed?.discNumber, 2)
        XCTAssertEqual(parsed?.year, 2025)
        XCTAssertEqual(parsed?.genre, "Jazz")
        XCTAssertEqual(parsed?.embeddedLyrics, "[00:01.00]Hello analog world")
        XCTAssertEqual(parsed?.artworkData, Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03]))
        XCTAssertEqual(parsed?.replayGain?.trackGainDb ?? 0, -7.45, accuracy: 0.001)
        XCTAssertEqual(parsed?.replayGain?.albumGainDb ?? 0, -6.20, accuracy: 0.001)
        XCTAssertEqual(parsed?.replayGain?.trackPeak ?? 0, 0.981234, accuracy: 0.0001)
    }

    func testParseMP3ID3v2AndLAMEGaplessHeader() {
        let mp3 = makeSyntheticMP3(
            title: "Gapless Track",
            artist: "Test Artist",
            album: "Continuous Mix",
            trackNumber: "4/12",
            replayGainTrackDb: "-5.12 dB",
            totalFrames: 200,
            encoderDelay: 576,
            encoderPadding: 1128
        )

        let parsed = AudioTagReader.parseMP3(data: mp3)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.format, .mp3)
        XCTAssertEqual(parsed?.title, "Gapless Track")
        XCTAssertEqual(parsed?.artist, "Test Artist")
        XCTAssertEqual(parsed?.album, "Continuous Mix")
        XCTAssertEqual(parsed?.trackNumber, 4)
        XCTAssertEqual(parsed?.sampleRateHz, 44_100)
        XCTAssertEqual(parsed?.channels, 2)
        XCTAssertEqual(parsed?.replayGain?.trackGainDb ?? 0, -5.12, accuracy: 0.001)
        XCTAssertEqual(parsed?.gapless.encoderDelayFrames, 576)
        XCTAssertEqual(parsed?.gapless.encoderPaddingFrames, 1128)
        XCTAssertEqual(parsed?.gapless.originalSampleCount, Int64(200 * 1152 - 576 - 1128))
    }

    func testParseITunSMPBHexStringAndMP4Atom() {
        // 0x0840 = 2112 frames delay, 0x01C0 = 448 frames padding, 0xA5B40 = 678720 original samples.
        let smpValue = " 00000000 00000840 000001C0 00000000000A5B40 00000000 00000000 00000000 00000000"
        let parsed = AudioTagReader.parseITunSMPBString(smpValue)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.encoderDelayFrames, 2112)
        XCTAssertEqual(parsed?.encoderPaddingFrames, 448)
        XCTAssertEqual(parsed?.originalSampleCount, 678_720)

        // Wrap inside a synthetic MP4 freeform atom ("----" -> "name" + "data").
        var atom = Data()
        atom.append(contentsOf: "----".utf8)
        atom.append(contentsOf: "iTunSMPB".utf8)
        let payload = Data(smpValue.utf8)
        let dataBoxSize = UInt32(16 + payload.count)
        atom.append(contentsOf: bigEndianUInt32(dataBoxSize))
        atom.append(contentsOf: "data".utf8)
        atom.append(contentsOf: [0, 0, 0, 1, 0, 0, 0, 0]) // UTF-8 type + locale
        atom.append(payload)

        let fromAtom = AudioTagReader.parseMP4iTunSMPB(data: atom)
        XCTAssertEqual(fromAtom, parsed)
    }

    // MARK: - Binary Fixture Builders

    private func makeSyntheticFLAC(
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int,
        totalSamples: UInt64,
        comments: [String],
        artworkBytes: Data
    ) -> Data {
        var data = Data("fLaC".utf8)

        // STREAMINFO (34 bytes)
        var streamInfo = [UInt8](repeating: 0, count: 34)
        let sr = UInt64(sampleRate)
        let ch = UInt64(channels - 1)
        let bps = UInt64(bitsPerSample - 1)
        streamInfo[10] = UInt8((sr >> 12) & 0xFF)
        streamInfo[11] = UInt8((sr >> 4) & 0xFF)
        streamInfo[12] = UInt8(((sr & 0x0F) << 4) | ((ch & 0x07) << 1) | ((bps >> 4) & 0x01))
        streamInfo[13] = UInt8(((bps & 0x0F) << 4) | ((totalSamples >> 32) & 0x0F))
        streamInfo[14] = UInt8((totalSamples >> 24) & 0xFF)
        streamInfo[15] = UInt8((totalSamples >> 16) & 0xFF)
        streamInfo[16] = UInt8((totalSamples >> 8) & 0xFF)
        streamInfo[17] = UInt8(totalSamples & 0xFF)
        appendFLACBlock(&data, type: 0, isLast: false, payload: Data(streamInfo))

        // VORBIS_COMMENT
        var vorbis = Data()
        let vendor = Data("ReChordTest".utf8)
        vorbis.append(contentsOf: littleEndianUInt32(UInt32(vendor.count)))
        vorbis.append(vendor)
        vorbis.append(contentsOf: littleEndianUInt32(UInt32(comments.count)))
        for comment in comments {
            let bytes = Data(comment.utf8)
            vorbis.append(contentsOf: littleEndianUInt32(UInt32(bytes.count)))
            vorbis.append(bytes)
        }
        appendFLACBlock(&data, type: 4, isLast: false, payload: vorbis)

        // PICTURE
        var pic = Data()
        pic.append(contentsOf: bigEndianUInt32(3)) // front cover
        let mime = Data("image/jpeg".utf8)
        pic.append(contentsOf: bigEndianUInt32(UInt32(mime.count)))
        pic.append(mime)
        pic.append(contentsOf: bigEndianUInt32(0)) // empty description
        pic.append(contentsOf: [UInt8](repeating: 0, count: 16)) // w, h, depth, colors
        pic.append(contentsOf: bigEndianUInt32(UInt32(artworkBytes.count)))
        pic.append(artworkBytes)
        appendFLACBlock(&data, type: 6, isLast: true, payload: pic)

        return data
    }

    private func appendFLACBlock(_ data: inout Data, type: UInt8, isLast: Bool, payload: Data) {
        let headerByte = (isLast ? 0x80 : 0x00) | (type & 0x7F)
        let len = payload.count
        data.append(headerByte)
        data.append(UInt8((len >> 16) & 0xFF))
        data.append(UInt8((len >> 8) & 0xFF))
        data.append(UInt8(len & 0xFF))
        data.append(payload)
    }

    private func makeSyntheticMP3(
        title: String,
        artist: String,
        album: String,
        trackNumber: String,
        replayGainTrackDb: String,
        totalFrames: UInt32,
        encoderDelay: Int,
        encoderPadding: Int
    ) -> Data {
        var frames = Data()
        appendID3TextFrame(&frames, id: "TIT2", text: title)
        appendID3TextFrame(&frames, id: "TPE1", text: artist)
        appendID3TextFrame(&frames, id: "TALB", text: album)
        appendID3TextFrame(&frames, id: "TRCK", text: trackNumber)

        // TXXX ReplayGain frame (UTF-8 encoding byte = 3)
        var txxx = Data([3])
        txxx.append(contentsOf: "REPLAYGAIN_TRACK_GAIN".utf8)
        txxx.append(0)
        txxx.append(contentsOf: replayGainTrackDb.utf8)
        appendID3Frame(&frames, id: "TXXX", payload: txxx)

        var mp3 = Data("ID3".utf8)
        mp3.append(contentsOf: [3, 0, 0]) // v2.3, no flags
        mp3.append(contentsOf: syncSafeUInt32(UInt32(frames.count)))
        mp3.append(frames)

        // MPEG-1 Layer III, 128 kbps (idx 9), 44.1 kHz (idx 0), Stereo (mode 0)
        mp3.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        mp3.append(contentsOf: [UInt8](repeating: 0, count: 32)) // MPEG-1 stereo side info

        // Xing header with frames flag (0x01)
        mp3.append(contentsOf: "Xing".utf8)
        mp3.append(contentsOf: bigEndianUInt32(0x0000_0001))
        mp3.append(contentsOf: bigEndianUInt32(totalFrames))

        // LAME info tag (36 bytes; delay/padding packed in bytes 21..23)
        var lame = [UInt8](repeating: 0, count: 36)
        let prefix = Array("LAME3.100".utf8)
        for (idx, b) in prefix.enumerated() { lame[idx] = b }
        lame[21] = UInt8((encoderDelay >> 4) & 0xFF)
        lame[22] = UInt8(((encoderDelay & 0x0F) << 4) | ((encoderPadding >> 8) & 0x0F))
        lame[23] = UInt8(encoderPadding & 0xFF)
        mp3.append(contentsOf: lame)

        return mp3
    }

    private func appendID3TextFrame(_ data: inout Data, id: String, text: String) {
        var payload = Data([3]) // UTF-8
        payload.append(contentsOf: text.utf8)
        appendID3Frame(&data, id: id, payload: payload)
    }

    private func appendID3Frame(_ data: inout Data, id: String, payload: Data) {
        data.append(contentsOf: id.utf8)
        data.append(contentsOf: bigEndianUInt32(UInt32(payload.count)))
        data.append(contentsOf: [0, 0]) // flags
        data.append(payload)
    }

    private func littleEndianUInt32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    private func bigEndianUInt32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private func syncSafeUInt32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 21) & 0x7F), UInt8((v >> 14) & 0x7F), UInt8((v >> 7) & 0x7F), UInt8(v & 0x7F)]
    }

    // MARK: - BUG-15: ID3v2.3 Extended Header Off-by-4 & MP4 Data Slice Safety

    func testID3v23ExtendedHeaderSkipsFourSizeBytesPlusPayload() {
        var frames = Data()
        appendID3TextFrame(&frames, id: "TIT2", text: "Extended Header Title")

        // ID3v2.3 extended header: 4-byte size (6) + 6-byte body (total 10 bytes)
        var extHeader = Data()
        extHeader.append(contentsOf: bigEndianUInt32(6))
        extHeader.append(contentsOf: [UInt8](repeating: 0, count: 6))

        let tagBody = extHeader + frames
        var mp3 = Data("ID3".utf8)
        mp3.append(contentsOf: [3, 0, 0x40]) // v2.3 with extended header flag 0x40
        mp3.append(contentsOf: syncSafeUInt32(UInt32(tagBody.count)))
        mp3.append(tagBody)

        let parsed = AudioTagReader.parseMP3(data: mp3)
        XCTAssertEqual(parsed?.title, "Extended Header Title")
    }

    func testMP4ReplayGainParserHandlesNonZeroStartIndexSlice() {
        var box = Data([0, 0, 0, 0]) // prefix padding so slice has startIndex > 0
        box.append(contentsOf: "replaygain_track_gain".utf8)
        let value = Data("-5.25 dB".utf8)
        let dataBoxSize = UInt32(16 + value.count)
        box.append(contentsOf: bigEndianUInt32(dataBoxSize))
        box.append(contentsOf: "data".utf8)
        box.append(contentsOf: [UInt8](repeating: 0, count: 8))
        box.append(value)

        let slice = box.dropFirst(4)
        XCTAssertGreaterThan(slice.startIndex, 0)
        let rg = AudioTagReader.parseMP4ReplayGain(data: slice)
        XCTAssertNotNil(rg)
        XCTAssertEqual(rg?.trackGainDb ?? 0, -5.25, accuracy: 0.01)
    }
}
