// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import ReChord

private final class AuditMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var onStopLoading: (@Sendable () -> Void)?
    private static var stopLoadingCount = 0
    private static var requestedURLs: [URL] = []

    static func reset(handler: Handler?, onStopLoading: (@Sendable () -> Void)? = nil) {
        lock.lock()
        self.handler = handler
        self.onStopLoading = onStopLoading
        self.stopLoadingCount = 0
        self.requestedURLs = []
        lock.unlock()
    }

    static var cancelledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stopLoadingCount
    }

    static var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requestedURLs
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        if let u = request.url { Self.requestedURLs.append(u) }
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
            // If expectedContentLength > data.count (simulating an open HTTP 200 multi-MB body),
            // do NOT finishLoading yet so we can verify OnlineStreamResourceLoader cancels the task early.
            if resp.statusCode == 200 && resp.expectedContentLength > Int64(data.count) {
                return
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        Self.lock.lock()
        Self.stopLoadingCount += 1
        let callback = Self.onStopLoading
        Self.onStopLoading = nil
        Self.lock.unlock()
        callback?()
    }
}

private final class AuditMockLoadingRequest: StreamLoadingRequest, @unchecked Sendable {
    var identity: ObjectIdentifier { ObjectIdentifier(self) }
    let url: URL?
    private(set) var isFinished = false
    private(set) var isCancelled = false
    let hasContentInformationRequest: Bool
    let hasDataRequest: Bool
    let requestedOffset: Int64
    let currentOffset: Int64
    let requestedLength: Int
    let requestsAllDataToEndOfResource: Bool

    private(set) var contentType: String?
    private(set) var contentLength: Int64 = 0
    private(set) var receivedData = Data()
    private(set) var finishError: Error?

    private let onFinish: () -> Void

    init(
        url: URL,
        requestedOffset: Int64,
        requestedLength: Int,
        requestsAllDataToEndOfResource: Bool = false,
        onFinish: @escaping () -> Void
    ) {
        self.url = url
        self.requestedOffset = requestedOffset
        self.currentOffset = requestedOffset
        self.requestedLength = requestedLength
        self.requestsAllDataToEndOfResource = requestsAllDataToEndOfResource
        self.hasContentInformationRequest = true
        self.hasDataRequest = true
        self.onFinish = onFinish
    }

    func populateContentInformation(contentType: String, contentLength: Int64, byteRangeSupported: Bool) {
        self.contentType = contentType
        self.contentLength = contentLength
    }

    func respond(with data: Data) {
        receivedData.append(data)
    }

    func finishLoading() {
        isFinished = true
        onFinish()
    }

    func finishLoading(with error: Error?) {
        finishError = error
        isFinished = true
        onFinish()
    }
}

private final class AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int = 0
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return _value }
    }
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value += 1
        return _value
    }
    func decrement() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value -= 1
        return _value
    }
}

final class LosslessAuditFixesTests: XCTestCase {
    private var tempCacheDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        AuditMockURLProtocol.reset(handler: nil)
        tempCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordLosslessAuditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCacheDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.losslessaudit.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        AuditMockURLProtocol.reset(handler: nil)
        if let tempCacheDir {
            try? FileManager.default.removeItem(at: tempCacheDir)
        }
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    private func makeMockConfig() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [AuditMockURLProtocol.self]
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return cfg
    }

    private func makeMockSession() -> URLSession {
        URLSession(configuration: makeMockConfig())
    }

    private func makeFlacHeader(bitsPerSample: Int, sampleRateHz: Int, totalLength: Int = 128) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(42, totalLength))
        bytes[0] = 0x66; bytes[1] = 0x4C; bytes[2] = 0x61; bytes[3] = 0x43
        bytes[4] = 0x80; bytes[7] = 0x22
        let sr = sampleRateHz & 0xFFFFF
        let ch = 1
        let bps = (bitsPerSample - 1) & 0x1F
        bytes[18] = UInt8((sr >> 12) & 0xFF)
        bytes[19] = UInt8((sr >> 4) & 0xFF)
        bytes[20] = UInt8(((sr & 0x0F) << 4) | ((ch & 0x07) << 1) | ((bps >> 4) & 0x01))
        bytes[21] = UInt8((bps & 0x0F) << 4)
        return Data(bytes)
    }

    // MARK: - Finding #2a: HTTP 200 full-body response on 2-byte probe finishes & cancels early

    func testOnlineStreamResourceLoaderCancelsOversizedHTTP200ProbeImmediately() {
        let streamURL = URL(string: "https://tracks.monochrome.st/track/42")!
        let flacChunk = makeFlacHeader(bitsPerSample: 16, sampleRateHz: 44_100, totalLength: 256)

        let stopExp = expectation(description: "URLSession cancels oversized HTTP 200 task immediately")
        AuditMockURLProtocol.reset(handler: { req in
            // Server ignores Range: bytes=0-1 and sends HTTP 200 claiming 10 MB Content-Length
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "audio/flac",
                    "Content-Length": "10485760",
                ]
            )!
            return (resp, flacChunk)
        }, onStopLoading: {
            stopExp.fulfill()
        })

        let stream = FlacStreamUrl(
            url: streamURL,
            expiresAtMs: 0,
            bitsPerSample: 16,
            sampleRateHz: 44_100,
            origin: "Monochrome"
        ).toResolvedAudioStream()

        let loader = OnlineStreamResourceLoader(
            stream: stream,
            videoId: "vid200",
            diskCache: nil,
            sessionConfiguration: makeMockConfig()
        )
        defer { loader.invalidate() }

        let exp = expectation(description: "2-byte probe completes without waiting for 10MB body")
        let req = AuditMockLoadingRequest(
            url: OnlineStreamResourceLoader.proxiedURL(for: streamURL),
            requestedOffset: 0,
            requestedLength: 2
        ) {
            exp.fulfill()
        }

        loader.submitLoadingRequestForTesting(req)
        wait(for: [exp, stopExp], timeout: 2.0)

        XCTAssertNil(req.finishError)
        XCTAssertEqual(req.receivedData.count, 2)
        XCTAssertEqual(req.receivedData, Data([0x66, 0x4C])) // "fL"
        XCTAssertEqual(req.contentLength, 10_485_760)
        XCTAssertEqual(req.contentType, UTType("org.xiph.flac")?.identifier ?? "org.xiph.flac")
        XCTAssertGreaterThanOrEqual(AuditMockURLProtocol.cancelledCount, 1)
    }

    // MARK: - Finding #2b: Mid-song re-resolve covers 401, 403, and 410

    func testMidSongReResolveClassifies401And410AsRetryable() {
        XCTAssertTrue(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 401, error: nil))
        XCTAssertTrue(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 403, error: nil))
        XCTAssertTrue(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 410, error: nil))
        XCTAssertFalse(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 404, error: nil))
        XCTAssertFalse(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 500, error: nil))
    }

    // MARK: - Finding #2c: Accurate codec/MIME/UTType/container-header mapping for MP3/ALAC/WAV/AIFF/FLAC

    func testCodecMimeUtTypeAndContainerHeaderValidation() {
        let mp3 = FlacStreamUrl(
            url: URL(string: "https://addon.example.com/song.mp3")!,
            expiresAtMs: 0,
            codec: "mp3",
            bitrateKbps: 320,
            origin: "Mirror"
        ).toResolvedAudioStream()

        XCTAssertEqual(mp3.mimeType, "audio/mpeg")
        XCTAssertFalse(mp3.isFLAC)
        XCTAssertFalse(mp3.isLosslessStream)
        XCTAssertNil(mp3.bitDepth)
        XCTAssertEqual(mp3.cacheSource, AudioDiskCache.addonSource)
        XCTAssertEqual(mp3.displayQualityLine, "MP3 · 320 kbps · Mirror")
        XCTAssertEqual(OnlineStreamResourceLoader.resolvedUTType(for: mp3.mimeType), UTType.mp3.identifier)

        let alac = FlacStreamUrl(
            url: URL(string: "https://addon.example.com/song.m4a")!,
            expiresAtMs: 0,
            codec: "alac",
            bitsPerSample: 24,
            sampleRateHz: 48_000,
            origin: "Mirror"
        ).toResolvedAudioStream()
        XCTAssertTrue(alac.isLosslessStream)
        XCTAssertFalse(alac.isFLAC)
        XCTAssertEqual(alac.cacheSource, AudioDiskCache.flacSource)
        XCTAssertEqual(alac.displayQualityLine, "Hi-Res ALAC · 24-bit / 48 kHz · Mirror")

        XCTAssertEqual(OnlineStreamResourceLoader.resolvedUTType(for: "audio/wav"), UTType.wav.identifier)
        XCTAssertEqual(OnlineStreamResourceLoader.resolvedUTType(for: "audio/aiff"), UTType.aiff.identifier)

        // Container magic-byte validation
        XCTAssertTrue(AudioDiskCache.validateContainerHeader(Data([0x49, 0x44, 0x33, 0x03]), mimeType: "audio/mpeg")) // ID3
        XCTAssertTrue(AudioDiskCache.validateContainerHeader(Data([0xFF, 0xFB, 0x90, 0x00]), mimeType: "audio/mpeg")) // MPEG sync
        XCTAssertFalse(AudioDiskCache.validateContainerHeader(Data("<html>".utf8), mimeType: "audio/mpeg"))
        XCTAssertTrue(AudioDiskCache.validateContainerHeader(Data("RIFF0000WAVE".utf8), mimeType: "audio/wav"))
        XCTAssertTrue(AudioDiskCache.validateContainerHeader(Data("FORM0000AIFF".utf8), mimeType: "audio/aiff"))
    }

    // MARK: - Finding #3: Quality-aware disk cache lookup (online vs. offline)

    @MainActor
    func testPlaybackControllerSkipsStaleFlacCacheTierOnlineAndUsesItOffline() async {
        let store = LibraryStore()
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)
        let cdData = makeFlacHeader(bitsPerSample: 16, sampleRateHz: 44_100, totalLength: 128)
        let cdKey = AudioDiskCache.makeKey(source: AudioDiskCache.flacSource, videoId: "vidQ", itag: FlacQuality.cd.rawValue, totalLength: 128)!
        XCTAssertTrue(cache.writeSync(
            key: cdKey,
            source: AudioDiskCache.flacSource,
            videoId: "vidQ",
            itag: FlacQuality.cd.rawValue,
            totalLength: 128,
            range: 0..<128,
            data: cdData,
            metadata: AudioCacheStreamMetadata(mimeType: "audio/flac", sampleRateHz: 44_100, durationSeconds: 180, clientName: "Qobuz", bitDepth: 16, losslessOrigin: "Qobuz")
        ))

        let prefs = LosslessPreferencesStore(defaults: defaults)
        prefs.enableLossless = true
        prefs.flacQuality = .max // User upgraded from CD (6) to Max (27)
        prefs.bypassOnMetered = false

        let track = Track(
            relativePath: "ytm://vidQ",
            fileName: "vidQ.m4a",
            format: .m4a,
            title: "Quality Track",
            artist: "Artist",
            album: "Album",
            durationSeconds: 180,
            youtubeVideoId: "vidQ"
        )

        // 1. Online: must NOT serve stale CD (6) cache when Max (27) is requested.
        let resolverCalls = AtomicInt()
        let onlineController = PlaybackController(
            libraryStore: store,
            userDefaults: defaults,
            audioDiskCache: cache,
            losslessResolver: { _, _ in
                _ = resolverCalls.increment()
                return FlacStreamUrl(
                    url: URL(string: "https://cdn.example.com/max.flac")!,
                    expiresAtMs: 0,
                    bitsPerSample: 24,
                    sampleRateHz: 192_000,
                    origin: "Qobuz",
                    formatId: FlacQuality.max.rawValue
                )
            },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false, interfaceType: "wifi") }
        )
        onlineController.play(tracks: [track], startingAt: 0)
        await onlineController.awaitPendingResolveTaskForTesting()
        XCTAssertEqual(resolverCalls.value, 1)
        XCTAssertEqual(onlineController.activeStreamInfo?.sampleRateHz, 192_000)
        onlineController.stop()

        // 2. Offline: MUST reuse cached CD (6) FLAC entry with zero network calls.
        let offlineCalls = AtomicInt()
        let offlineController = PlaybackController(
            libraryStore: store,
            userDefaults: defaults,
            audioDiskCache: cache,
            losslessResolver: { _, _ in
                _ = offlineCalls.increment()
                return nil
            },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: true, interfaceType: "offline") }
        )
        offlineController.play(tracks: [track], startingAt: 0)
        await offlineController.awaitPendingResolveTaskForTesting()
        XCTAssertEqual(offlineCalls.value, 0)
        XCTAssertEqual(offlineController.activeStreamInfo?.cacheFormatId, FlacQuality.cd.rawValue)
        offlineController.stop()
    }

    func testYouTubeCacheCompatibilityPredicate() {
        XCTAssertTrue(AudioQuality.low.isCachedYouTubeEntryCompatible(itag: 139, bitrateKbps: 48, isMetered: false))
        XCTAssertFalse(AudioQuality.low.isCachedYouTubeEntryCompatible(itag: 140, bitrateKbps: 128, isMetered: false))
        XCTAssertFalse(AudioQuality.highest.isCachedYouTubeEntryCompatible(itag: 139, bitrateKbps: 48, isMetered: false))
        XCTAssertTrue(AudioQuality.highest.isCachedYouTubeEntryCompatible(itag: 140, bitrateKbps: 128, isMetered: false))
        XCTAssertTrue(AudioQuality.highest.isCachedYouTubeEntryCompatible(itag: 141, bitrateKbps: 256, isMetered: false))
        XCTAssertFalse(AudioQuality.high.isCachedYouTubeEntryCompatible(itag: 141, bitrateKbps: 256, isMetered: false))
        XCTAssertTrue(AudioQuality.auto.isCachedYouTubeEntryCompatible(itag: 140, bitrateKbps: 128, isMetered: true))
        XCTAssertFalse(AudioQuality.auto.isCachedYouTubeEntryCompatible(itag: 141, bitrateKbps: 256, isMetered: true))
    }

    // MARK: - Finding #1: Automatic interactive Monochrome verification, backoff, and navigation policy

    func testMonochromeInteractiveVerificationRetriesOn401AndAppliesCancelBackoff() async {
        let flacHead = makeFlacHeader(bitsPerSample: 16, sampleRateHz: 44_100, totalLength: 42)
        let trackAttempts = AtomicInt()
        AuditMockURLProtocol.reset { req in
            let url = req.url!
            if url.path.hasPrefix("/search/tracks") {
                let body = #"{"tracks":[{"trackId":"77","title":"Psycho","artistNames":["Red Velvet"],"duration":210}]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            if url.path == "/track/77" {
                let attempt = trackAttempts.increment()
                if attempt == 1 {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                XCTAssertTrue(url.query?.contains("s=fresh_session_tok") == true)
                return (HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: nil)!, flacHead)
            }
            throw URLError(.fileDoesNotExist)
        }

        let nowSec: Int64 = 1_800_000_000
        let sessionStore = MonochromeSessionStore(
            useKeychain: false,
            allowInteractivePrompt: true,
            urlSession: makeMockSession(),
            nowSec: { nowSec },
            isAppActive: { true }
        )
        let serverStore = MonochromeServerStore(defaults: defaults)
        let provider = MonochromeProvider(
            serverStore: serverStore,
            sessionStore: sessionStore,
            urlSession: makeMockSession(),
            rateLimitDelayOverrideNs: 0
        )

        let resolveTask = Task {
            await provider.resolveStream(
                query: TrackQuery(artist: "Red Velvet", title: "Psycho", durationMs: 210_000),
                requestedQuality: .cd
            )
        }

        // Wait briefly for pendingVerificationRequest to appear, then simulate user completing verification.
        for _ in 0..<40 {
            if sessionStore.pendingVerificationRequest != nil { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(sessionStore.pendingVerificationRequest)
        sessionStore.saveSession(value: "fresh_session_tok", expiresAtSec: nowSec + 3600)
        sessionStore.completeInteractiveVerification(succeeded: true)

        let stream = await resolveTask.value
        XCTAssertNotNil(stream)
        XCTAssertEqual(trackAttempts.value, 2)

        // Backoff check: cancelling a verification blocks immediate re-prompt until reset.
        let cancelTask = Task { await sessionStore.requestInteractiveVerificationIfEligible() }
        for _ in 0..<40 {
            if sessionStore.pendingVerificationRequest != nil { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        sessionStore.completeInteractiveVerification(succeeded: false)
        let cancelledResult = await cancelTask.value
        XCTAssertFalse(cancelledResult)

        // Immediate retry within 60s cooldown returns false without presenting a sheet.
        let blocked = await sessionStore.requestInteractiveVerificationIfEligible()
        XCTAssertFalse(blocked)
        XCTAssertNil(sessionStore.pendingVerificationRequest)

        // Navigation policy checks
        XCTAssertTrue(MonochromeChallengeNavigationPolicy.shouldAllowMainFrameNavigation(to: URL(string: "https://monochrome.st/challenge")))
        XCTAssertTrue(MonochromeChallengeNavigationPolicy.shouldAllowMainFrameNavigation(to: URL(string: "https://apiv2.monochrome.st/test")))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAllowMainFrameNavigation(to: URL(string: "https://evil.example.com/")))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAllowMainFrameNavigation(to: URL(string: "http://monochrome.st/challenge")))
    }

    // MARK: - Finding #5: Monochrome Server Probe

    func testMonochromeServerProbeReportsReachableAndUnreachable() async {
        AuditMockURLProtocol.reset { req in
            let url = req.url!
            if url.host == "tracks.monochrome.st" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"tracks":[]}"#.utf8))
            }
            if url.host == "down.example.com" {
                return (HTTPURLResponse(url: url, statusCode: 502, httpVersion: nil, headerFields: nil)!, Data())
            }
            throw URLError(.cannotFindHost)
        }

        let okResult = await MonochromeServerStore.probeServer(.defaultServer, urlSession: makeMockSession())
        if case let .reachable(latency) = okResult {
            XCTAssertGreaterThanOrEqual(latency, 1)
        } else {
            XCTFail("Expected .reachable, got \(okResult)")
        }

        let downServer = MonochromeServer(url: "https://down.example.com", kind: .relay, name: "DownRelay")
        let downResult = await MonochromeServerStore.probeServer(downServer, urlSession: makeMockSession())
        XCTAssertEqual(downResult, .unreachable("HTTP 502"))
    }

    // MARK: - Finding #4: BitChord HTTP Addon multi-term search, LOSSLESS default, and live testConnection

    func testBitChordHttpAddonMultiTermFallbackDefaultQualityAndLiveTest() async {
        let addon = BitChordHttpAddon(id: "mirror", name: "Mirror", baseUrl: "https://addon.example.com")
        XCTAssertEqual(BitChordHttpAddonClient.resolveQualityParam(addon: addon, requestedQuality: .max), "LOSSLESS")

        AuditMockURLProtocol.reset { req in
            let url = req.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            if url.path == "/search" {
                if q == "Daft Punk" {
                    let body = #"{"tracks":[{"id":"dp1","title":"Get Lucky","artist":"Daft Punk"}]}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                }
                if q.contains("Kanye West") {
                    // First multi-artist comma term returns empty; fallback primary artist term should match!
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"tracks":[]}"#.utf8))
                }
                let body = #"{"tracks":[{"id":"c1","title":"CARNIVAL","artist":"¥$","duration":264}]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            if url.path == "/stream/c1" {
                let body = #"{"url":"https://cdn.addon.example.com/c1.flac","codec":"flac","bitDepth":24,"sampleRate":96000}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            throw URLError(.fileDoesNotExist)
        }

        let client = BitChordHttpAddonClient(urlSession: makeMockSession())
        let resolved = await client.resolveStream(
            addon: addon,
            query: TrackQuery(artist: "¥$, Kanye West", title: "CARNIVAL", durationMs: 264_000),
            requestedQuality: .hiRes
        )
        XCTAssertEqual(resolved?.url.absoluteString, "https://cdn.addon.example.com/c1.flac")

        let probe = await client.testConnection(addon: addon)
        XCTAssertTrue(probe.ok)
        XCTAssertEqual(probe.tracksFound, 1)
    }

    // MARK: - Finding #6: Qobuz manual credentials login

    func testQobuzManualCredentialsLoginValidatesWithoutWebScraping() async {
        let webFetchCalls = AtomicInt()
        AuditMockURLProtocol.reset { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-App-Id"), "950096963")
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-User-Auth-Token"), "manual_tok_123")
            let body = """
            {
              "email": "manual@example.com",
              "credential": { "parameters": { "lossless_streaming": true, "hires_streaming": true } }
            }
            """
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        let client = QobuzLoginClient(
            urlSession: makeMockSession(),
            webCredentialsFetcher: {
                _ = webFetchCalls.increment()
                return nil
            }
        )

        let badId = await client.loginWithManualCredentials(appId: "abc", appSecret: "0123456789abcdef0123456789abcdef", token: "manual_tok_123")
        XCTAssertEqual(badId, .invalidCredentials)

        let ok = await client.loginWithManualCredentials(
            appId: "950096963",
            appSecret: "0123456789abcdef0123456789abcdef",
            token: "manual_tok_123"
        )
        if case let .success(creds) = ok {
            XCTAssertEqual(creds.appId, "950096963")
            XCTAssertEqual(creds.appSecret, "0123456789abcdef0123456789abcdef")
            XCTAssertEqual(creds.token, "manual_tok_123")
            XCTAssertEqual(creds.email, "manual@example.com")
        } else {
            XCTFail("Expected .success for manual Qobuz credentials, got \(ok)")
        }
        XCTAssertEqual(webFetchCalls.value, 0)
    }

    // MARK: - Deep FLAC Playback Audit Fixes (BUG-F1..BUG-F5)

    func testMonochromeCancellationDoesNotTripServerCircuitBreaker() async {
        let serverStore = MonochromeServerStore(defaults: defaults)
        let sessionStore = MonochromeSessionStore(useKeychain: false, allowInteractivePrompt: false)

        AuditMockURLProtocol.reset { _ in
            throw URLError(.cancelled)
        }

        let provider = MonochromeProvider(
            serverStore: serverStore,
            sessionStore: sessionStore,
            urlSession: makeMockSession()
        )
        let result = await provider.resolve(
            query: TrackQuery(artist: "Daft Punk", title: "Around the World")
        )
        if case .unavailable = result {
            // Expected cancellation result
        } else {
            XCTFail("Expected .unavailable on cancelled request, got \(result)")
        }
        XCTAssertNil(
            serverStore.downReason(for: MonochromeServer.defaultServer.url),
            "Task cancellation during parallel provider race must not mark Monochrome server down"
        )
    }

    func testMonochromeProbeStopsAt42BytesOnOversizedHTTP200AndFallsBackToSecondCandidate() async {
        let serverStore = MonochromeServerStore(defaults: defaults)
        let sessionStore = MonochromeSessionStore(useKeychain: false, allowInteractivePrompt: false)
        let flacHead = makeFlacHeader(bitsPerSample: 24, sampleRateHz: 96_000, totalLength: 128)
        let trackProbes = AtomicInt()

        AuditMockURLProtocol.reset { req in
            let url = req.url!
            if url.path.contains("/search/tracks") {
                let body = """
                {
                  "tracks": [
                    { "trackId": "dead1", "title": "Get Lucky", "artistNames": ["Daft Punk"], "duration": 248 },
                    { "trackId": "good2", "title": "Get Lucky", "artistNames": ["Daft Punk"], "duration": 248 }
                  ]
                }
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            if url.path.contains("/track/dead1") {
                _ = trackProbes.increment()
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            if url.path.contains("/track/good2") {
                _ = trackProbes.increment()
                // Simulate a server that ignores Range: bytes=0-41 and returns an open 30 MB HTTP 200 body.
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "audio/flac",
                        "Content-Length": "31457280",
                    ]
                )!
                return (resp, flacHead)
            }
            throw URLError(.fileDoesNotExist)
        }

        let provider = MonochromeProvider(
            serverStore: serverStore,
            sessionStore: sessionStore,
            urlSession: makeMockSession()
        )
        let result = await provider.resolve(
            query: TrackQuery(artist: "Daft Punk", title: "Get Lucky", durationMs: 248_000)
        )
        if case let .found(_, _, info, matched, _) = result {
            XCTAssertEqual(matched.id, "good2")
            XCTAssertEqual(info.bitsPerSample, 24)
            XCTAssertEqual(info.sampleRateHz, 96_000)
        } else {
            XCTFail("Expected fallback to second candidate with bounded 42-byte probe, got \(result)")
        }
        XCTAssertEqual(trackProbes.value, 2)
    }

    func testFlacStreamRegistryExtendsTimeoutDuringInteractiveVerification() async {
        let verifyingFlag = AtomicInt()
        _ = verifyingFlag.increment() // 1 = verification sheet open

        let expectedStream = FlacStreamUrl(
            url: URL(string: "https://tracks.monochrome.st/track/99?s=ok")!,
            expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 60_000,
            bitsPerSample: 16,
            sampleRateHz: 44_100,
            origin: "Monochrome"
        )

        let registry = FlacStreamRegistry(
            monochrome: { _, _ in
                // Simulate user taking 250ms (> 80ms base timeout) to complete Turnstile sheet.
                try? await Task.sleep(nanoseconds: 220_000_000)
                _ = verifyingFlag.decrement() // user finished verifying
                try? await Task.sleep(nanoseconds: 40_000_000) // follow-up /track request
                return Task.isCancelled ? nil : expectedStream
            },
            providerOrder: { [LosslessProviderID.monochrome] },
            timeoutNanoseconds: 80_000_000,
            isInteractiveVerificationActive: { verifyingFlag.value > 0 },
            maxInteractiveTimeoutNanoseconds: 2_000_000_000,
            postInteractionGraceNanoseconds: 300_000_000
        )

        let resolved = await registry.resolve(
            query: TrackQuery(artist: "Daft Punk", title: "Instant Crush"),
            requestedQuality: .cd
        )
        XCTAssertEqual(resolved?.url, expectedStream.url)
    }

    func testOnlineStreamResourceLoaderSupportsByteRangesClassification() {
        let url = URL(string: "https://cdn.example.com/track.flac")!
        let resp206 = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: nil)!
        let resp200WithAcceptRanges = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Accept-Ranges": "bytes"]
        )!
        let resp200NoRanges = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "audio/flac"]
        )!
        let resp200NoneRanges = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Accept-Ranges": "none"]
        )!

        XCTAssertTrue(OnlineStreamResourceLoader.supportsByteRanges(for: resp206))
        XCTAssertTrue(OnlineStreamResourceLoader.supportsByteRanges(for: resp200WithAcceptRanges))
        XCTAssertFalse(OnlineStreamResourceLoader.supportsByteRanges(for: resp200NoRanges))
        XCTAssertFalse(OnlineStreamResourceLoader.supportsByteRanges(for: resp200NoneRanges))
    }

    @MainActor
    func testPlaybackControllerFallsBackToYouTubeWhenFlacPlaybackFails() async {
        defaults.set(true, forKey: LosslessPreferencesStore.enableLosslessKey)
        defaults.set(false, forKey: LosslessPreferencesStore.losslessOnlyModeKey)
        defaults.set(false, forKey: LosslessPreferencesStore.bypassOnMeteredKey)

        let ytCalls = AtomicInt()
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)
        let store = LibraryStore()
        let playback = PlaybackController(
            libraryStore: store,
            userDefaults: defaults,
            audioDiskCache: cache,
            streamResolver: { videoId in
                _ = ytCalls.increment()
                return ResolvedAudioStream(
                    url: URL(string: "https://rr1---sn.googlevideo.com/videoplayback?itag=140&id=\(videoId)")!,
                    headers: [:],
                    mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                    bitrateKbps: 128,
                    sampleRateHz: 44_100,
                    clientName: "VISIONOS",
                    isHLS: false,
                    durationSeconds: 200
                )
            },
            losslessResolver: { _, _ in
                FlacStreamUrl(
                    url: URL(string: "https://tracks.monochrome.st/track/broken")!,
                    expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 60_000,
                    bitsPerSample: 24,
                    sampleRateHz: 96_000,
                    origin: "Monochrome",
                    formatId: FlacQuality.hiRes.rawValue
                )
            },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) }
        )

        let track = Track(
            relativePath: "ytm://fallbackVid1",
            fileName: "fallbackVid1.m4a",
            format: .m4a,
            title: "Fallback Song",
            artist: "Test Artist",
            album: "Test Album",
            durationSeconds: 200,
            youtubeVideoId: "fallbackVid1"
        )
        playback.play(tracks: [track], startingAt: 0)
        await playback.awaitPendingResolveTaskForTesting()

        XCTAssertEqual(playback.activeStreamInfo?.isFLAC, true)
        XCTAssertEqual(ytCalls.value, 0)

        // Simulate AVPlayer failing on the FLAC stream -> must seamlessly fall back to YouTube AAC!
        playback.triggerOnlineFailureForTesting("Simulated FLAC decode error")
        await playback.awaitPendingResolveTaskForTesting()

        XCTAssertEqual(ytCalls.value, 1)
        XCTAssertEqual(playback.activeStreamInfo?.isFLAC, false)
        XCTAssertEqual(playback.activeStreamInfo?.clientName, "VISIONOS")
        XCTAssertNil(playback.playbackError)

        // A second failure after fallback must NOT loop infinitely — it surfaces the error cleanly.
        playback.triggerOnlineFailureForTesting("Simulated YT failure")
        XCTAssertEqual(ytCalls.value, 1)
        XCTAssertEqual(playback.playbackError, "Simulated YT failure")
        playback.stop()
    }

    @MainActor
    func testPlaybackControllerDoesNotFallBackToYouTubeInFlacOnlyMode() async {
        defaults.set(true, forKey: LosslessPreferencesStore.enableLosslessKey)
        defaults.set(true, forKey: LosslessPreferencesStore.losslessOnlyModeKey)
        defaults.set(false, forKey: LosslessPreferencesStore.bypassOnMeteredKey)

        let ytCalls = AtomicInt()
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)
        let store = LibraryStore()
        let playback = PlaybackController(
            libraryStore: store,
            userDefaults: defaults,
            audioDiskCache: cache,
            streamResolver: { videoId in
                _ = ytCalls.increment()
                return ResolvedAudioStream(
                    url: URL(string: "https://rr1---sn.googlevideo.com/videoplayback?itag=140&id=\(videoId)")!,
                    headers: [:],
                    mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                    bitrateKbps: 128,
                    sampleRateHz: 44_100,
                    clientName: "VISIONOS",
                    isHLS: false,
                    durationSeconds: 200
                )
            },
            losslessResolver: { _, _ in
                FlacStreamUrl(
                    url: URL(string: "https://tracks.monochrome.st/track/broken2")!,
                    expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 60_000,
                    bitsPerSample: 16,
                    sampleRateHz: 44_100,
                    origin: "Monochrome",
                    formatId: FlacQuality.cd.rawValue
                )
            },
            networkPathSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) }
        )

        let track = Track(
            relativePath: "ytm://flacOnlyVid1",
            fileName: "flacOnlyVid1.m4a",
            format: .m4a,
            title: "FLAC Only Song",
            artist: "Test Artist",
            album: "Test Album",
            durationSeconds: 200,
            youtubeVideoId: "flacOnlyVid1"
        )
        playback.play(tracks: [track], startingAt: 0)
        await playback.awaitPendingResolveTaskForTesting()

        XCTAssertEqual(playback.activeStreamInfo?.isFLAC, true)
        playback.triggerOnlineFailureForTesting("Simulated FLAC error")
        await playback.awaitPendingResolveTaskForTesting()

        XCTAssertEqual(ytCalls.value, 0)
        XCTAssertEqual(playback.playbackError, "Simulated FLAC error")
        playback.stop()
    }
}
