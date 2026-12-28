// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

private final class PrefetchMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var requestedRanges: [String] = []

    static func reset(handler: Handler?) {
        lock.lock()
        self.handler = handler
        self.requestedRanges = []
        lock.unlock()
    }

    static var ranges: [String] {
        lock.lock()
        defer { lock.unlock() }
        return requestedRanges
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        if let r = request.value(forHTTPHeaderField: "Range") {
            Self.requestedRanges.append(r)
        }
        let current = Self.handler
        Self.lock.unlock()

        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try current(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class TestClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _nowMs: Int64

    init(startMs: Int64) {
        self._nowMs = startMs
    }

    var nowMs: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _nowMs
    }

    func advance(byMs delta: Int64) {
        lock.lock()
        _nowMs += delta
        lock.unlock()
    }
}

private final class TestCounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _count += 1
        return _count
    }
}

final class FlacOptimizationTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        PrefetchMockURLProtocol.reset(handler: nil)
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordFlacOptTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.flacopt.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        PrefetchMockURLProtocol.reset(handler: nil)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PrefetchMockURLProtocol.self]
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    private func makeFlacPayload(totalBytes: Int) -> Data {
        var bytes = [UInt8](repeating: 0x2A, count: max(42, totalBytes))
        bytes[0] = 0x66; bytes[1] = 0x4C; bytes[2] = 0x61; bytes[3] = 0x43 // "fLaC"
        bytes[4] = 0x80; bytes[7] = 0x22
        return Data(bytes)
    }

    private func makeMp4Payload(totalBytes: Int) -> Data {
        var bytes = [UInt8](repeating: 0x11, count: max(32, totalBytes))
        bytes[0] = 0x00; bytes[1] = 0x00; bytes[2] = 0x00; bytes[3] = 0x18
        bytes[4] = 0x66; bytes[5] = 0x74; bytes[6] = 0x79; bytes[7] = 0x70 // "ftyp"
        return Data(bytes)
    }

    // MARK: - 1. Spotify ISRC Enrichment -> Track.isrc -> TrackQuery.isrc -> FlacTrackMatcher

    func testSpotifyIsrcFlowsThroughMatchCacheIntoTrackQueryAndExactFlacMatch() throws {
        let json = """
        {
          "items": [
            {
              "track": {
                "id": "spTrack99",
                "name": "Nightglow (Honkai Impact 3rd)",
                "duration_ms": 212000,
                "external_ids": { "isrc": "CNZ011800123" },
                "artists": [{ "name": "Tanya Chua" }],
                "album": { "name": "Honkai Impact 3rd OST", "images": [{ "url": "https://i.scdn.co/image/abc" }] }
              }
            }
          ]
        }
        """
        let refs = SpotifyAPIParsers.tracks(from: Data(json.utf8))
        XCTAssertEqual(refs.count, 1)
        let ref = try XCTUnwrap(refs.first)
        XCTAssertEqual(ref.isrc, "CNZ011800123")

        let cacheURL = tempDir.appendingPathComponent("spotify_match_cache.json")
        let matchCache = SpotifyMatchCache(cacheFileURL: cacheURL)
        let matchedTrack = Track(
            relativePath: "ytm://ytVid99",
            fileName: "ytVid99.m4a",
            format: .m4a,
            title: ref.title,
            artist: ref.artist,
            album: ref.album ?? "YouTube Music",
            durationSeconds: ref.durationSeconds,
            artworkURLString: ref.imageURLString,
            youtubeVideoId: "ytVid99",
            isrc: ref.isrc
        )
        matchCache.store(spotifyTrackId: ref.id, track: matchedTrack)

        let entry = try XCTUnwrap(matchCache.entry(for: ref.id))
        XCTAssertEqual(entry.isrc, "CNZ011800123")

        let rebuilt = entry.makeTrack()
        XCTAssertEqual(rebuilt.isrc, "CNZ011800123")

        let query = TrackQuery(track: rebuilt)
        XCTAssertEqual(query.isrc, "CNZ011800123")
        XCTAssertEqual(query.searchTerms().first, "CNZ011800123")

        // Exact ISRC short-circuits to 1.0 even when catalog title uses Chinese localization.
        let localizedCandidate = CatalogTrack(
            id: "mono-77",
            title: "崩坏3印象曲",
            artist: "蔡健雅",
            durationMs: 212_000,
            isrc: "cnz011800123"
        )
        let best = FlacTrackMatcher.best(query: query, candidates: [localizedCandidate])
        XCTAssertEqual(best?.track.id, "mono-77")
        XCTAssertEqual(best?.score, 1.0)
    }

    // MARK: - 2. StreamUrlCache (RAM URL Cache with 60s expiry safety margin & LRU cap)

    func testStreamUrlCacheEnforcesExpirySafetyMarginScopingAndEviction() {
        let clock = TestClockBox(startMs: 1_700_000_000_000)
        let cache = StreamUrlCache(maxSize: 2, nowMs: { clock.nowMs })

        let streamA = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/1")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 96_000,
            clientName: "Monochrome",
            isHLS: false,
            bitDepth: 24,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.hiRes.rawValue
        )
        let keyAHiRes = StreamUrlCacheKey(videoId: "vidA", source: "flac", qualityTag: "flac:7")
        let keyACd = StreamUrlCacheKey(videoId: "vidA", source: "flac", qualityTag: "flac:6")

        // Expires in 120s -> valid now, invalid once within 60s safety window.
        cache.put(key: keyAHiRes, stream: streamA, explicitExpiresAtMs: clock.nowMs + 120_000)
        XCTAssertEqual(cache.get(key: keyAHiRes), streamA)
        XCTAssertNil(cache.get(key: keyACd), "Different quality tier must not collide")

        // Advance 65s (55s left < 60s safety margin) -> must expire and evict.
        clock.advance(byMs: 65_000)
        XCTAssertNil(cache.get(key: keyAHiRes))
        XCTAssertEqual(cache.count, 0)

        // LRU eviction at maxSize = 2.
        let key1 = StreamUrlCacheKey(videoId: "v1", source: "yt", qualityTag: "yt:highest")
        let key2 = StreamUrlCacheKey(videoId: "v2", source: "yt", qualityTag: "yt:highest")
        let key3 = StreamUrlCacheKey(videoId: "v3", source: "yt", qualityTag: "yt:highest")
        let ytStream = ResolvedAudioStream(
            url: URL(string: "https://rr1---sn.googlevideo.com/videoplayback?itag=140&expire=1700003600")!,
            headers: [:],
            mimeType: "audio/mp4",
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            clientName: "VISIONOS",
            isHLS: false
        )
        cache.put(key: key1, stream: ytStream)
        cache.put(key: key2, stream: ytStream)
        // Touch key1 so key2 becomes LRU.
        XCTAssertNotNil(cache.get(key: key1))
        cache.put(key: key3, stream: ytStream)
        XCTAssertEqual(cache.count, 2)
        XCTAssertNotNil(cache.get(key: key1))
        XCTAssertNil(cache.get(key: key2))
        XCTAssertNotNil(cache.get(key: key3))

        cache.removeAll(forVideoId: "v1")
        XCTAssertNil(cache.get(key: key1))
        XCTAssertEqual(cache.count, 1)
    }

    func testStreamUrlCacheParsesExpireQueryParameterAndFallbackTTL() {
        let nowMs: Int64 = 1_700_000_000_000
        let ytURL = URL(string: "https://rr1---sn.googlevideo.com/videoplayback?expire=1700009999&itag=140")!
        XCTAssertEqual(StreamUrlCache.computeExpiresAtMs(url: ytURL, nowMs: nowMs), 1_700_009_999_000)

        let plainURL = URL(string: "https://tracks.monochrome.st/track/42")!
        XCTAssertEqual(
            StreamUrlCache.computeExpiresAtMs(url: plainURL, nowMs: nowMs),
            nowMs + StreamUrlCache.defaultFallbackTTLMs
        )
    }

    // MARK: - 3. AggregatorRateLimiter (Token Bucket, 429 Auto-Backoff, Circuit Breaker)

    func testAggregatorRateLimiterTokenBucketBackoffAndBreaker() async {
        let clock = TestClockBox(startMs: 100_000)
        let limiter = AggregatorRateLimiter(
            nowMs: { clock.nowMs },
            sleepNs: { ns in
                clock.advance(byMs: Int64(ns / 1_000_000))
            }
        )
        await limiter.configure(
            sourceId: "test_src",
            config: AggregatorRateLimitConfig(
                tokensPerSecond: 1.0,
                burstCapacity: 2.0,
                backoff429Ms: 30_000,
                circuitBreakAfter: 3,
                circuitBreakDurationMs: 60_000,
                rateLimitTripsBreaker: false
            )
        )

        // Burst of 2 succeeds immediately without advancing clock.
        let ok1 = await limiter.acquire(sourceId: "test_src")
        let ok2 = await limiter.acquire(sourceId: "test_src")
        XCTAssertTrue(ok1)
        XCTAssertTrue(ok2)
        XCTAssertEqual(clock.nowMs, 100_000)

        // 3rd acquire waits 1s for token refill via virtual sleep.
        let ok3 = await limiter.acquire(sourceId: "test_src")
        XCTAssertTrue(ok3)
        XCTAssertEqual(clock.nowMs, 101_000)

        // HTTP 429 pauses source for 30s without tripping permanent failure counter.
        await limiter.reportRateLimited(sourceId: "test_src")
        let blockedAfter429 = await limiter.acquire(sourceId: "test_src")
        XCTAssertFalse(blockedAfter429)

        clock.advance(byMs: 30_000)
        let unblocked = await limiter.acquire(sourceId: "test_src")
        XCTAssertTrue(unblocked)

        // 3 consecutive failures trip the circuit breaker; reset clears it immediately.
        await limiter.reportFailure(sourceId: "test_src")
        await limiter.reportFailure(sourceId: "test_src")
        await limiter.reportFailure(sourceId: "test_src")
        let state = await limiter.stateOf(sourceId: "test_src")
        XCTAssertTrue(state.isCircuitBroken)
        XCTAssertEqual(state.recentFailures, 3)

        await limiter.reset(sourceId: "test_src")
        let resetState = await limiter.stateOf(sourceId: "test_src")
        XCTAssertFalse(resetState.isCircuitBroken)
        XCTAssertEqual(resetState.recentFailures, 0)
        XCTAssertEqual(resetState.tokensAvailable, 2.0, accuracy: 0.01)
    }

    // MARK: - 4. StreamPrefetcher (Current + Next Track Disk & URL Warming)

    func testStreamPrefetcherWarmsCurrentAndNextFlacTracksIntoUrlAndDiskCaches() async throws {
        defaults.set(true, forKey: LosslessPreferencesStore.enableLosslessKey)
        defaults.set(false, forKey: LosslessPreferencesStore.losslessOnlyModeKey)
        defaults.set(false, forKey: LosslessPreferencesStore.bypassOnMeteredKey)
        defaults.set(FlacQuality.hiRes.rawValue, forKey: LosslessPreferencesStore.flacQualityKey)
        StreamPrefetcher.setEnabled(true, defaults: defaults)

        let diskCache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let urlCache = StreamUrlCache()

        let currentPayload = makeFlacPayload(totalBytes: 256)
        let nextPayload = makeFlacPayload(totalBytes: 512)

        PrefetchMockURLProtocol.reset { req in
            let url = req.url!
            let payload = url.path.contains("next") ? nextPayload : currentPayload
            let total = payload.count
            let rangeHeader = req.value(forHTTPHeaderField: "Range") ?? "bytes=0-\(total - 1)"
            let trimmed = rangeHeader.replacingOccurrences(of: "bytes=", with: "")
            let parts = trimmed.split(separator: "-")
            let start = Int(parts.first ?? "0") ?? 0
            let rawEnd = parts.count > 1 ? (Int(parts[1]) ?? (total - 1)) : (total - 1)
            let clampedEnd = min(rawEnd, total - 1)
            let slice = payload.subdata(in: start..<(clampedEnd + 1))
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "audio/flac",
                    "Content-Range": "bytes \(start)-\(clampedEnd)/\(total)",
                    "Content-Length": "\(slice.count)",
                ]
            )!
            return (resp, slice)
        }

        let currentTrack = Track(
            relativePath: "ytm://currVid",
            fileName: "currVid.m4a",
            format: .m4a,
            title: "Current Song",
            artist: "Artist A",
            album: "Album A",
            durationSeconds: 180,
            youtubeVideoId: "currVid"
        )
        let nextTrack = Track(
            relativePath: "ytm://nextVid",
            fileName: "nextVid.m4a",
            format: .m4a,
            title: "Next Song",
            artist: "Artist B",
            album: "Album B",
            durationSeconds: 210,
            youtubeVideoId: "nextVid"
        )
        let currentStream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/current")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 96_000,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 180,
            bitDepth: 24,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.hiRes.rawValue
        )

        let losslessCalls = TestCounterBox()
        let prefetcher = StreamPrefetcher(
            diskCache: diskCache,
            urlCache: urlCache,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { track, prefs in
                losslessCalls.increment()
                XCTAssertEqual(track.youtubeVideoId, "nextVid")
                return FlacStreamUrl(
                    url: URL(string: "https://tracks.monochrome.st/track/next")!,
                    expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 600_000,
                    bitsPerSample: 24,
                    sampleRateHz: 96_000,
                    origin: "Monochrome",
                    formatId: prefs.flacQuality.rawValue
                )
            },
            youtubeResolver: { _ in
                XCTFail("YouTube fallback should not run when lossless prefetch succeeds")
                throw URLError(.cancelled)
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            startupDelayNanoseconds: 0
        )

        prefetcher.prefetchAround(
            currentTrack: currentTrack,
            currentStream: currentStream,
            nextTrack: nextTrack
        )
        await prefetcher.awaitActivePrefetchForTesting()

        XCTAssertEqual(losslessCalls.count, 1)

        // Both current and next FLAC tracks should now be 100% cached on disk!
        let cachedCurr = await diskCache.latestFullyCachedEntry(source: AudioDiskCache.flacSource, videoId: "currVid")
        let cachedNext = await diskCache.latestFullyCachedEntry(source: AudioDiskCache.flacSource, videoId: "nextVid")
        XCTAssertEqual(cachedCurr?.totalLength, Int64(currentPayload.count))
        XCTAssertEqual(cachedNext?.totalLength, Int64(nextPayload.count))

        // Next track URL should also be present in StreamUrlCache.
        let nextKey = StreamUrlCacheKey(videoId: "nextVid", source: AudioDiskCache.flacSource, qualityTag: "flac:7")
        XCTAssertEqual(urlCache.get(key: nextKey)?.url.absoluteString, "https://tracks.monochrome.st/track/next")
    }

    func testStreamPrefetcherSkipsWhenMeteredLowDataOrDisabled() async {
        let diskCache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let urlCache = StreamUrlCache()
        let resolveCalls = TestCounterBox()

        let nextTrack = Track(
            relativePath: "ytm://skipVid",
            fileName: "skipVid.m4a",
            format: .m4a,
            title: "Skip Song",
            artist: "Artist",
            album: "Album",
            durationSeconds: 180,
            youtubeVideoId: "skipVid"
        )

        // Case 1: Metered + Low Data Mode -> must not prefetch.
        StreamPrefetcher.setEnabled(true, defaults: defaults)
        let lowDataPrefetcher = StreamPrefetcher(
            diskCache: diskCache,
            urlCache: urlCache,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in
                resolveCalls.increment()
                return nil
            },
            youtubeResolver: { _ in
                resolveCalls.increment()
                throw URLError(.cancelled)
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: true, isConstrained: true, isOffline: false) },
            startupDelayNanoseconds: 0
        )
        lowDataPrefetcher.prefetchAround(currentTrack: nil, currentStream: nil, nextTrack: nextTrack)
        await lowDataPrefetcher.awaitActivePrefetchForTesting()
        XCTAssertEqual(resolveCalls.count, 0)

        // Case 2: User toggled Prefetch Next Track OFF -> must not prefetch.
        StreamPrefetcher.setEnabled(false, defaults: defaults)
        let disabledPrefetcher = StreamPrefetcher(
            diskCache: diskCache,
            urlCache: urlCache,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in
                resolveCalls.increment()
                return nil
            },
            youtubeResolver: { _ in
                resolveCalls.increment()
                throw URLError(.cancelled)
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            startupDelayNanoseconds: 0
        )
        disabledPrefetcher.prefetchAround(currentTrack: nil, currentStream: nil, nextTrack: nextTrack)
        await disabledPrefetcher.awaitActivePrefetchForTesting()
        XCTAssertEqual(resolveCalls.count, 0)
    }

    // MARK: - 5. PlaybackController Hits StreamUrlCache Without Re-Resolving

    @MainActor
    func testPlaybackControllerUsesStreamUrlCacheBeforeCallingNetworkResolvers() async {
        defaults.set(true, forKey: LosslessPreferencesStore.enableLosslessKey)
        defaults.set(false, forKey: LosslessPreferencesStore.losslessOnlyModeKey)
        defaults.set(false, forKey: LosslessPreferencesStore.bypassOnMeteredKey)
        defaults.set(FlacQuality.hiRes.rawValue, forKey: LosslessPreferencesStore.flacQualityKey)

        let diskCache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let urlCache = StreamUrlCache()
        let losslessCalls = TestCounterBox()
        let ytCalls = TestCounterBox()

        let prefetchedStream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/prefetched77")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 96_000,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 200,
            bitDepth: 24,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.hiRes.rawValue
        )
        let key = StreamUrlCacheKey(videoId: "ramHitVid", source: AudioDiskCache.flacSource, qualityTag: "flac:7")
        urlCache.put(key: key, stream: prefetchedStream, explicitExpiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 600_000)

        let playback = PlaybackController(
            libraryStore: LibraryStore(),
            userDefaults: defaults,
            audioDiskCache: diskCache,
            streamUrlCache: urlCache,
            streamResolver: { _ in
                ytCalls.increment()
                throw URLError(.cannotLoadFromNetwork)
            },
            losslessResolver: { _, _ in
                losslessCalls.increment()
                return nil
            },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) }
        )

        let track = Track(
            relativePath: "ytm://ramHitVid",
            fileName: "ramHitVid.m4a",
            format: .m4a,
            title: "Prefetched Song",
            artist: "Artist",
            album: "Album",
            durationSeconds: 200,
            youtubeVideoId: "ramHitVid"
        )
        playback.play(tracks: [track], startingAt: 0)
        await playback.awaitPendingResolveTaskForTesting()

        XCTAssertEqual(losslessCalls.count, 0, "Should hit StreamUrlCache without calling losslessResolver")
        XCTAssertEqual(ytCalls.count, 0, "Should hit StreamUrlCache without calling YouTube resolver")
        XCTAssertEqual(playback.activeStreamInfo?.url.absoluteString, "https://tracks.monochrome.st/track/prefetched77")
        XCTAssertEqual(playback.activeStreamInfo?.isHiResStream, true)
        playback.stop()
    }
}
