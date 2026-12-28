// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import XCTest
@testable import ReChord

final class AudioOutputIndicatorTests: XCTestCase {
    private func makeOnlineTrack(
        title: String = "Around the World",
        artist: String = "Daft Punk",
        videoId: String = "abc123def45"
    ) -> Track {
        Track(
            relativePath: "ytm://\(videoId)",
            fileName: "\(videoId).m4a",
            format: .m4a,
            title: title,
            artist: artist,
            album: "Homework",
            durationSeconds: 429,
            youtubeVideoId: videoId
        )
    }

    func testHiResFlacOnMatchingUsbDacShowsNativeMatch() {
        let track = makeOnlineTrack()
        let stream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/96k")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 96_000,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 429,
            bitDepth: 24,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.hiRes.rawValue
        )
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 96_000,
            outputChannels: 2,
            portName: "USB-C DAC",
            portTypeDescription: "USB Audio DAC",
            ioBufferDurationMs: 5.3
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: stream,
            snapshot: snapshot,
            isLoadingStream: false
        )

        XCTAssertEqual(model.tier, .hiResLossless)
        XCTAssertEqual(model.miniBadgeText, "HI-RES 24/96")
        XCTAssertEqual(model.sourcePillText, "Hi-Res FLAC · 24-bit / 96 kHz · Monochrome")
        XCTAssertEqual(model.rateStatus, .nativeMatch)
        XCTAssertEqual(model.outputSymbolName, "cable.connector")
        XCTAssertEqual(model.outputPillText, "USB-C DAC · 96 kHz · Native")
        XCTAssertFalse(model.isFromDiskCache)
        XCTAssertEqual(model.sourceOriginLabel, "Monochrome")
    }

    func testHiResFlacOnBuiltInSpeakerShowsResampledOutput() {
        let track = makeOnlineTrack()
        let stream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/123")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 96_000,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 429,
            bitDepth: 24,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.hiRes.rawValue
        )
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "Speaker",
            portTypeDescription: "Built-in Speaker",
            ioBufferDurationMs: 10.7
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: stream,
            snapshot: snapshot
        )

        XCTAssertEqual(model.tier, .hiResLossless)
        XCTAssertEqual(model.rateStatus, .resampled(sourceHz: 96_000, outputHz: 48_000))
        XCTAssertEqual(model.rateStatus.detailDescription, "CoreAudio resampled (96 kHz → 48 kHz)")
        XCTAssertEqual(model.outputPillText, "Speaker · 48 kHz · Resampled")
        XCTAssertEqual(model.outputSymbolName, "speaker.wave.2.fill")
    }

    func testCdFlacOverBluetoothFlagsWirelessOutput() {
        let track = makeOnlineTrack()
        let stream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/456")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 44_100,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 210,
            bitDepth: 16,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.cd.rawValue
        )
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "AirPods Pro",
            portTypeDescription: "Bluetooth A2DP",
            ioBufferDurationMs: 21.3
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: stream,
            snapshot: snapshot
        )

        XCTAssertEqual(model.tier, .lossless)
        XCTAssertEqual(model.miniBadgeText, "FLAC 16/44.1")
        XCTAssertEqual(model.rateStatus, .bluetoothWireless)
        XCTAssertEqual(model.outputSymbolName, "wave.3.right")
        XCTAssertEqual(model.outputPillText, "AirPods Pro · 48 kHz · Bluetooth")
    }

    func testYouTubeAacStreamOnWiredHeadphonesShowsStandardTierAndBitrate() {
        let track = makeOnlineTrack()
        let stream = ResolvedAudioStream(
            url: URL(string: "https://rr1---sn.googlevideo.com/videoplayback?itag=140")!,
            headers: [:],
            mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            clientName: "VISIONOS",
            isHLS: false
        )
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 44_100,
            outputChannels: 2,
            portName: "Headphones",
            portTypeDescription: "Wired Headphones",
            ioBufferDurationMs: 5.8
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: stream,
            snapshot: snapshot
        )

        XCTAssertEqual(model.tier, .standard)
        XCTAssertEqual(model.miniBadgeText, "AAC 128k")
        XCTAssertEqual(model.sourceFormatLabel, "AAC")
        XCTAssertEqual(model.sourceOriginLabel, "YouTube Music")
        XCTAssertEqual(model.rateStatus, .nativeMatch)
        XCTAssertEqual(model.outputSymbolName, "headphones")
        XCTAssertEqual(model.outputPillText, "Headphones · 44.1 kHz · Native")
    }

    func testDiskCachedFlacStreamSetsCachedIndicator() throws {
        let track = makeOnlineTrack()
        let now = Date()
        let fullRange = try XCTUnwrap(CachedByteRange(start: 0, end: 24_000_000))
        let entry = AudioDiskCacheEntryIndex(
            key: "flac_abc123def45_6_24000000",
            source: AudioDiskCache.flacSource,
            videoId: "abc123def45",
            itag: FlacQuality.cd.rawValue,
            totalLength: 24_000_000,
            mimeType: "audio/flac",
            ranges: [fullRange],
            createdAt: now,
            lastAccessedAt: now,
            bitrateKbps: nil,
            sampleRateHz: 44_100,
            durationSeconds: 210,
            clientName: "Monochrome",
            bitDepth: 16,
            losslessOrigin: "Monochrome"
        )
        let stream = OnlineStreamResourceLoader.makeCachedStream(for: entry)
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 44_100,
            outputChannels: 2,
            portName: "Line Out",
            portTypeDescription: "Line Out",
            ioBufferDurationMs: 5.0
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: stream,
            snapshot: snapshot
        )

        XCTAssertTrue(stream.isFromDiskCache)
        XCTAssertTrue(model.isFromDiskCache)
        XCTAssertEqual(model.sourceOriginLabel, "Monochrome · Cached")
        XCTAssertEqual(model.outputSymbolName, "hifispeaker.fill")
        XCTAssertEqual(model.rateStatus, .nativeMatch)
    }

    func testLoadingOnlineStreamShowsLoadingState() {
        let track = makeOnlineTrack()
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "Speaker",
            portTypeDescription: "Built-in Speaker",
            ioBufferDurationMs: 10.0
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: nil,
            snapshot: snapshot,
            isLoadingStream: true
        )

        XCTAssertEqual(model.tier, .loading)
        XCTAssertEqual(model.sourcePillText, "Resolving audio stream…")
        XCTAssertEqual(model.rateStatus, .unavailable)
        XCTAssertEqual(model.outputPillText, "Speaker · 48 kHz")
    }

    func testLocalFlacFileWithoutStreamInfoUsesTrackMetadata() {
        let track = Track(
            relativePath: "local/song.flac",
            fileName: "song.flac",
            format: .flac,
            title: "Psycho",
            artist: "Red Velvet",
            album: "Finale",
            durationSeconds: 210,
            sampleRateHz: 48_000,
            bitDepth: 24
        )
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "Living Room",
            portTypeDescription: "AirPlay",
            ioBufferDurationMs: 10.0
        )

        let model = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: nil,
            snapshot: snapshot
        )

        XCTAssertEqual(model.tier, .hiResLossless)
        XCTAssertEqual(model.miniBadgeText, "HI-RES 24/48")
        XCTAssertEqual(model.sourceOriginLabel, "Local File")
        XCTAssertEqual(model.outputSymbolName, "airplayaudio")
        XCTAssertEqual(model.rateStatus, .nativeMatch)
        XCTAssertEqual(model.outputPillText, "Living Room · 48 kHz · Native")
    }

    func testAudioSessionSnapshotPortHelpersAndFallbackName() {
        let blankName = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "   ",
            portTypeDescription: "USB Audio DAC",
            ioBufferDurationMs: 5.0
        )
        XCTAssertEqual(blankName.compactPortName, "USB Audio DAC")
        XCTAssertTrue(blankName.isWiredOrHighBandwidthOutput)
        XCTAssertFalse(blankName.isBluetoothOutput)
        XCTAssertEqual(blankName.outputSymbolName, "cable.connector")

        let car = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "CarPlay",
            portTypeDescription: "Car Audio",
            ioBufferDurationMs: 10.0
        )
        XCTAssertEqual(car.outputSymbolName, "car.fill")

        let hdmi = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "AV Receiver",
            portTypeDescription: "HDMI",
            ioBufferDurationMs: 10.0
        )
        XCTAssertEqual(hdmi.outputSymbolName, "tv")
        XCTAssertTrue(hdmi.isWiredOrHighBandwidthOutput)
    }
}
