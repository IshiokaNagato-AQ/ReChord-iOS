// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import ReChord

final class LosslessCoreTests: XCTestCase {
    private var tempCacheDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordLosslessCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCacheDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.losslesscore.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        if let tempCacheDir {
            try? FileManager.default.removeItem(at: tempCacheDir)
        }
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    /// Builds a valid 42-byte FLAC header ("fLaC" + STREAMINFO block) for the given bit depth & sample rate.
    private func makeFlacHeader(bitsPerSample: Int, sampleRateHz: Int, totalLength: Int = 42) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(42, totalLength))
        bytes[0] = 0x66 // 'f'
        bytes[1] = 0x4C // 'L'
        bytes[2] = 0x61 // 'a'
        bytes[3] = 0x43 // 'C'
        bytes[4] = 0x80 // last-metadata-block + STREAMINFO (0)
        bytes[7] = 0x22 // 34 bytes STREAMINFO payload

        // STREAMINFO starts at index 8; sampleRate (20 bits) + channels-1 (3 bits) + bps-1 (5 bits)
        // occupy bytes[8+10 .. 8+13] -> bytes[18..21].
        let sr = sampleRateHz & 0xFFFFF
        let ch = 1 // stereo -> 2 - 1 = 1
        let bps = (bitsPerSample - 1) & 0x1F
        bytes[18] = UInt8((sr >> 12) & 0xFF)
        bytes[19] = UInt8((sr >> 4) & 0xFF)
        bytes[20] = UInt8(((sr & 0x0F) << 4) | ((ch & 0x07) << 1) | ((bps >> 4) & 0x01))
        bytes[21] = UInt8((bps & 0x0F) << 4)
        return Data(bytes)
    }

    // MARK: - FlacStreamInfo

    func testFlacStreamInfoParsesCDAndHiResHeaders() {
        let cd = FlacStreamInfo.parse(makeFlacHeader(bitsPerSample: 16, sampleRateHz: 44_100))
        XCTAssertEqual(cd, FlacInfo(bitsPerSample: 16, sampleRateHz: 44_100))
        XCTAssertFalse(cd?.isHiRes ?? true)
        XCTAssertEqual(cd?.label, "FLAC · 16-bit / 44.1 kHz")

        let hiRes = FlacStreamInfo.parse(makeFlacHeader(bitsPerSample: 24, sampleRateHz: 96_000))
        XCTAssertEqual(hiRes, FlacInfo(bitsPerSample: 24, sampleRateHz: 96_000))
        XCTAssertTrue(hiRes?.isHiRes ?? false)
        XCTAssertEqual(hiRes?.label, "Hi-Res FLAC · 24-bit / 96 kHz")

        let maxRes = FlacStreamInfo.parse(makeFlacHeader(bitsPerSample: 24, sampleRateHz: 192_000))
        XCTAssertEqual(maxRes, FlacInfo(bitsPerSample: 24, sampleRateHz: 192_000))
        XCTAssertEqual(maxRes?.label, "Hi-Res FLAC · 24-bit / 192 kHz")
    }

    func testFlacStreamInfoRejectsNonFlacData() {
        XCTAssertNil(FlacStreamInfo.parse(Data("<html>Error</html>".utf8)))
        XCTAssertNil(FlacStreamInfo.parse(Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])))
        XCTAssertNil(FlacStreamInfo.parse(Data([0x66, 0x4C])))
    }

    // MARK: - TrackQuery & Matchers

    func testTrackQuerySearchTermsOrderAndCommaFallback() {
        let q = TrackQuery(
            artist: "¥$, Kanye West, Ty Dolla $ign",
            title: "CARNIVAL",
            isrc: "US1234567890"
        )
        XCTAssertEqual(
            q.searchTerms(),
            [
                "US1234567890",
                "¥$, Kanye West, Ty Dolla $ign CARNIVAL",
                "¥$ CARNIVAL",
            ]
        )
    }

    func testFlacTrackMatcherScoresExactISRCAndRejectsLiveVersionMismatch() {
        let query = TrackQuery(
            artist: "Red Velvet",
            title: "Psycho",
            album: "The ReVe Festival: Finale",
            isrc: "KRA301900516",
            durationMs: 210_000
        )

        let isrcCandidate = CatalogTrack(
            id: "1",
            title: "Completely Different Name",
            artist: "Other",
            isrc: "kra301900516"
        )
        XCTAssertEqual(FlacTrackMatcher.best(query: query, candidates: [isrcCandidate])?.score, 1.0)

        let queryNoIsrc = TrackQuery(
            artist: "Red Velvet",
            title: "Psycho",
            album: "The ReVe Festival: Finale",
            durationMs: 210_000
        )
        let studio = CatalogTrack(id: "studio", title: "Psycho", artist: "Red Velvet", album: "The ReVe Festival: Finale", durationMs: 210_500)
        let live = CatalogTrack(id: "live", title: "Psycho (Live)", artist: "Red Velvet", album: "Live Tour", durationMs: 220_000)
        let wrongArtist = CatalogTrack(id: "wrong", title: "Psycho", artist: "Post Malone", durationMs: 221_000)

        let ranked = FlacTrackMatcher.ranked(query: queryNoIsrc, candidates: [live, wrongArtist, studio])
        XCTAssertEqual(ranked.first?.track.id, "studio")
        XCTAssertTrue(ranked.allSatisfy { $0.track.id != "wrong" })
        // Live version mismatch incurs -0.24 penalty vs studio match
        let studioScore = FlacTrackMatcher.score(query: queryNoIsrc, song: studio)
        let liveScore = FlacTrackMatcher.score(query: queryNoIsrc, song: live)
        XCTAssertGreaterThan(studioScore - liveScore, 0.20)
    }

    func testQobuzCandidateMatcherSupportsDistinctiveSubsetAndSymbols() {
        let query = TrackQuery(
            artist: "¥$, Kanye West, Ty Dolla $ign",
            title: "CARNIVAL (feat. Rich The Kid)",
            durationMs: 264_000
        )
        let score = QobuzCandidateMatcher.confidence(
            query: query,
            candTitle: "CARNIVAL",
            candArtist: "¥$",
            candIsrc: nil,
            candDurationSec: 264,
            candStreamable: true
        )
        XCTAssertGreaterThanOrEqual(score, 0.99)

        let unstreamable = QobuzCandidateMatcher.confidence(
            query: query,
            candTitle: "CARNIVAL",
            candArtist: "¥$",
            candIsrc: nil,
            candDurationSec: 264,
            candStreamable: false
        )
        XCTAssertEqual(unstreamable, 0)
    }

    // MARK: - FlacStreamRegistry (Priority, Cancellation, Timeout Fallback)

    func testFlacStreamRegistryRespectsPriorityAndCancelsLowerPriorityTasks() async {
        let lock = NSLock()
        var lowerCancelled = false

        let monoStream = FlacStreamUrl(
            url: URL(string: "https://tracks.monochrome.st/track/1")!,
            expiresAtMs: 0,
            bitsPerSample: 16,
            sampleRateHz: 44_100,
            origin: "Monochrome"
        )
        let qobuzStream = FlacStreamUrl(
            url: URL(string: "https://streaming-qobuz-std.akamaized.net/file.flac")!,
            expiresAtMs: 0,
            bitsPerSample: 24,
            sampleRateHz: 96_000,
            origin: "Qobuz"
        )

        let registry = FlacStreamRegistry(
            monochrome: { _, _ in
                try? await Task.sleep(nanoseconds: 20_000_000)
                return monoStream
            },
            qobuz: { _, _ in
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    return qobuzStream
                } catch {
                    lock.lock()
                    lowerCancelled = true
                    lock.unlock()
                    return nil
                }
            },
            providerOrder: { [LosslessProviderID.monochrome, LosslessProviderID.qobuz] },
            timeoutNanoseconds: 2_000_000_000
        )

        let winner = await registry.resolve(query: TrackQuery(artist: "Artist", title: "Song"), requestedQuality: .hiRes)
        XCTAssertEqual(winner?.origin, "Monochrome")

        // Give cancellation a moment to propagate.
        try? await Task.sleep(nanoseconds: 30_000_000)
        lock.lock()
        let wasCancelled = lowerCancelled
        lock.unlock()
        XCTAssertTrue(wasCancelled)
    }

    func testFlacStreamRegistryFallsBackToCompletedLowerPriorityAfterSharedTimeout() async {
        let qobuzStream = FlacStreamUrl(
            url: URL(string: "https://streaming-qobuz-std.akamaized.net/file.flac")!,
            expiresAtMs: 0,
            bitsPerSample: 24,
            sampleRateHz: 96_000,
            origin: "Qobuz"
        )

        let registry = FlacStreamRegistry(
            monochrome: { _, _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return nil
            },
            qobuz: { _, _ in
                return qobuzStream
            },
            providerOrder: { [LosslessProviderID.monochrome, LosslessProviderID.qobuz] },
            timeoutNanoseconds: 120_000_000
        )

        let winner = await registry.resolve(query: TrackQuery(artist: "Artist", title: "Song"), requestedQuality: .hiRes)
        XCTAssertEqual(winner?.origin, "Qobuz")
    }

    // MARK: - UTType, Cache Isolation ("flac" vs "yt") & PlaybackController Lossless Routing

    func testOnlineStreamResourceLoaderResolvesFlacUTType() {
        let expected = UTType("org.xiph.flac")?.identifier ?? "org.xiph.flac"
        XCTAssertEqual(OnlineStreamResourceLoader.resolvedUTType(for: "audio/flac"), expected)
        XCTAssertEqual(OnlineStreamResourceLoader.resolvedUTType(for: "audio/x-flac"), expected)
        XCTAssertEqual(OnlineStreamResourceLoader.resolvedUTType(for: "audio/mp4; codecs=\"mp4a.40.2\""), UTType.mpeg4Audio.identifier)
    }

    func testAudioDiskCacheIsolatesFlacAndYouTubeEntriesForSameVideoId() {
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)
        let flacData = makeFlacHeader(bitsPerSample: 24, sampleRateHz: 96_000, totalLength: 128)
        var mp4Data = Data(repeating: 0xAA, count: 128)
        mp4Data.replaceSubrange(0..<8, with: [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])

        let flacKey = AudioDiskCache.makeKey(source: AudioDiskCache.flacSource, videoId: "vid123", itag: FlacQuality.hiRes.rawValue, totalLength: 128)!
        let ytKey = AudioDiskCache.makeKey(source: AudioDiskCache.defaultSource, videoId: "vid123", itag: 140, totalLength: 128)!
        XCTAssertNotEqual(flacKey, ytKey)

        let flacWritten = cache.writeSync(
            key: flacKey,
            source: AudioDiskCache.flacSource,
            videoId: "vid123",
            itag: FlacQuality.hiRes.rawValue,
            totalLength: 128,
            range: 0..<128,
            data: flacData,
            metadata: AudioCacheStreamMetadata(
                mimeType: "audio/flac",
                sampleRateHz: 96_000,
                durationSeconds: 180,
                clientName: "Qobuz",
                bitDepth: 24,
                losslessOrigin: "Qobuz"
            )
        )
        let ytWritten = cache.writeSync(
            key: ytKey,
            source: AudioDiskCache.defaultSource,
            videoId: "vid123",
            itag: 140,
            totalLength: 128,
            range: 0..<128,
            data: mp4Data,
            metadata: AudioCacheStreamMetadata(
                mimeType: "audio/mp4",
                bitrateKbps: 128,
                sampleRateHz: 44_100,
                durationSeconds: 180,
                clientName: "VISIONOS"
            )
        )
        XCTAssertTrue(flacWritten)
        XCTAssertTrue(ytWritten)

        let latestFlac = cache.latestFullyCachedEntrySync(source: AudioDiskCache.flacSource, videoId: "vid123")
        let latestYT = cache.latestFullyCachedEntrySync(source: AudioDiskCache.defaultSource, videoId: "vid123")
        XCTAssertEqual(latestFlac?.source, "flac")
        XCTAssertEqual(latestFlac?.bitDepth, 24)
        XCTAssertEqual(latestFlac?.losslessOrigin, "Qobuz")
        XCTAssertEqual(latestYT?.source, "yt")
        XCTAssertEqual(latestYT?.itag, 140)
    }

    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = false
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _value }
            set { lock.lock(); _value = newValue; lock.unlock() }
        }
    }

    @MainActor
    func testPlaybackControllerFlacOnlyModeSkipsLossyFallback() async {
        let store = LibraryStore()
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)
        let prefs = LosslessPreferencesStore(defaults: defaults)
        prefs.enableLossless = true
        prefs.losslessOnlyMode = true
        prefs.bypassOnMetered = false

        let ytCalled = AtomicFlag()
        let controller = PlaybackController(
            libraryStore: store,
            userDefaults: defaults,
            audioDiskCache: cache,
            streamResolver: { _ in
                ytCalled.value = true
                return ResolvedAudioStream(
                    url: URL(string: "https://example.googlevideo.com/videoplayback?itag=140")!,
                    headers: [:],
                    mimeType: "audio/mp4",
                    bitrateKbps: 128,
                    sampleRateHz: 44_100,
                    clientName: "TEST",
                    isHLS: false
                )
            },
            losslessResolver: { _, _ in nil },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false, interfaceType: "wifi") }
        )

        let track = Track(
            relativePath: "ytm://test1",
            fileName: "test1.m4a",
            format: .m4a,
            title: "Test Song",
            artist: "Test Artist",
            album: "Test Album",
            durationSeconds: 180,
            youtubeVideoId: "test1"
        )
        controller.play(tracks: [track], startingAt: 0)
        await controller.awaitPendingResolveTaskForTesting()

        XCTAssertFalse(ytCalled.value)
        XCTAssertEqual(controller.playbackError, LosslessPlaybackError.noLosslessStreamAvailable.localizedDescription)
        controller.stop()
    }

    @MainActor
    func testPlaybackControllerBypassesLosslessOnMeteredNetworkWhenEnabled() async {
        let store = LibraryStore()
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)
        let prefs = LosslessPreferencesStore(defaults: defaults)
        prefs.enableLossless = true
        prefs.losslessOnlyMode = true
        prefs.bypassOnMetered = true

        let losslessCalled = AtomicFlag()
        let ytCalled = AtomicFlag()
        let controller = PlaybackController(
            libraryStore: store,
            userDefaults: defaults,
            audioDiskCache: cache,
            streamResolver: { _ in
                ytCalled.value = true
                return ResolvedAudioStream(
                    url: URL(string: "https://example.googlevideo.com/videoplayback?itag=140")!,
                    headers: [:],
                    mimeType: "audio/mp4",
                    bitrateKbps: 128,
                    sampleRateHz: 44_100,
                    clientName: "TEST",
                    isHLS: false
                )
            },
            losslessResolver: { _, _ in
                losslessCalled.value = true
                return nil
            },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: true, isConstrained: false, isOffline: false, interfaceType: "cellular") }
        )

        let track = Track(
            relativePath: "ytm://test2",
            fileName: "test2.m4a",
            format: .m4a,
            title: "Cellular Song",
            artist: "Test Artist",
            album: "Test Album",
            durationSeconds: 180,
            youtubeVideoId: "test2"
        )
        controller.play(tracks: [track], startingAt: 0)
        await controller.awaitPendingResolveTaskForTesting()

        XCTAssertFalse(losslessCalled.value)
        XCTAssertTrue(ytCalled.value)
        XCTAssertEqual(controller.activeStreamInfo?.cacheSource, AudioDiskCache.defaultSource)
        controller.stop()
    }

    func testResolvedAudioStreamDisplayQualityLineFormatsHiResAndStandardFlac() {
        let hiRes = FlacStreamUrl(
            url: URL(string: "https://cdn.example.com/track.flac")!,
            expiresAtMs: 0,
            bitsPerSample: 24,
            sampleRateHz: 96_000,
            origin: "Qobuz"
        ).toResolvedAudioStream()

        XCTAssertTrue(hiRes.isFLAC)
        XCTAssertTrue(hiRes.isLosslessStream)
        XCTAssertTrue(hiRes.isHiResStream)
        XCTAssertEqual(hiRes.cacheSource, "flac")
        XCTAssertEqual(hiRes.displayQualityLine, "Hi-Res FLAC · 24-bit / 96 kHz · Qobuz")

        let cd = FlacStreamUrl(
            url: URL(string: "https://tracks.monochrome.st/track/42")!,
            expiresAtMs: 0,
            bitsPerSample: 16,
            sampleRateHz: 44_100,
            origin: "Monochrome"
        ).toResolvedAudioStream(requestedQuality: .cd)

        XCTAssertTrue(cd.isFLAC)
        XCTAssertFalse(cd.isHiResStream)
        XCTAssertEqual(cd.displayQualityLine, "FLAC · 16-bit / 44.1 kHz · Monochrome")
    }
}
