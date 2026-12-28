// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import SwiftUI
import WebKit
import XCTest
@testable import ReChord

private final class SecurityMockURLProtocol: URLProtocol {
    struct MockResponse: Sendable {
        let response: HTTPURLResponse
        let data: Data
        let keepOpen: Bool

        init(response: HTTPURLResponse, data: Data, keepOpen: Bool = false) {
            self.response = response
            self.data = data
            self.keepOpen = keepOpen
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> MockResponse

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var onStopLoading: (@Sendable () -> Void)?
    private static var recordedRequests: [URLRequest] = []
    private static var stopCount = 0

    static func reset(handler: Handler?, onStopLoading: (@Sendable () -> Void)? = nil) {
        lock.lock()
        self.handler = handler
        self.onStopLoading = onStopLoading
        self.recordedRequests = []
        self.stopCount = 0
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    static var cancelledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stopCount
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let current = Self.handler
        Self.lock.unlock()

        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let result = try current(request)
            client?.urlProtocol(self, didReceive: result.response, cacheStoragePolicy: .notAllowed)
            if !result.data.isEmpty {
                client?.urlProtocol(self, didLoad: result.data)
            }
            if result.keepOpen {
                return
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        Self.lock.lock()
        Self.stopCount += 1
        let callback = Self.onStopLoading
        Self.onStopLoading = nil
        Self.lock.unlock()
        callback?()
    }
}

final class SecurityAuditHardeningTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        SecurityMockURLProtocol.reset(handler: nil)
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordSecAuditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.secaudit.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        SecurityMockURLProtocol.reset(handler: nil)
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
        cfg.protocolClasses = [SecurityMockURLProtocol.self]
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    private func makeFlacPayload(totalBytes: Int, bitsPerSample: Int = 16, sampleRateHz: Int = 44_100) -> Data {
        var bytes = [UInt8](repeating: 0x2A, count: max(42, totalBytes))
        bytes[0] = 0x66; bytes[1] = 0x4C; bytes[2] = 0x61; bytes[3] = 0x43 // "fLaC"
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

    // MARK: - Item 1: URL Scheme & Host Validation in BitChord HTTP Addons

    func testBitChordParseStreamAndDirectFallbackRejectNonHttpSchemesAndEmptyHosts() async {
        // Invalid schemes & empty hosts rejected in JSON parseStream
        let invalidJSONPayloads = [
            #"{"url":"file:///etc/passwd"}"#,
            #"{"streamUrl":"javascript:alert(1)"}"#,
            #"{"url":"rechord://open"}"#,
            #"{"url":"data:audio/flac;base64,ZkxhQw=="}"#,
            #"{"url":"https://"}"#,
            #"{"url":"http:///no-host.flac"}"#,
            #"{"track":{"url":"file:///private/var/mobile/secret"}}"#,
        ]
        for payload in invalidJSONPayloads {
            XCTAssertNil(
                BitChordHttpAddonClient.parseStream(data: Data(payload.utf8), origin: "UntrustedAddon"),
                "parseStream must reject unsafe URL payload: \(payload)"
            )
        }

        // Invalid plain-text URLs rejected
        XCTAssertNil(BitChordHttpAddonClient.parseStream(data: Data("https://".utf8), origin: "Addon"))
        XCTAssertNil(BitChordHttpAddonClient.parseStream(data: Data("file:///etc/passwd".utf8), origin: "Addon"))

        // Valid http and https URLs accepted
        let validHTTPS = BitChordHttpAddonClient.parseStream(
            data: Data(#"{"url":"https://cdn.example.com/song.flac","codec":"flac"}"#.utf8),
            origin: "Mirror"
        )
        XCTAssertEqual(validHTTPS?.url.absoluteString, "https://cdn.example.com/song.flac")

        let validPlainHTTP = BitChordHttpAddonClient.parseStream(
            data: Data("http://127.0.0.1:8080/song.flac".utf8),
            origin: "LocalMirror"
        )
        XCTAssertEqual(validPlainHTTP?.url.absoluteString, "http://127.0.0.1:8080/song.flac")

        // Direct matched.streamUrl fallback in resolveStream rejects file:// and custom schemes
        let addon = BitChordHttpAddon(id: "untrusted", name: "Untrusted", baseUrl: "https://addon.example.com")
        SecurityMockURLProtocol.reset { req in
            let url = req.url!
            if url.path == "/search" {
                let body = #"{"tracks":[{"id":"t1","title":"Direct Song","artist":"Artist","duration":180,"streamUrl":"file:///etc/passwd"}]}"#
                return .init(
                    response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    data: Data(body.utf8)
                )
            }
            return .init(
                response: HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                data: Data()
            )
        }
        let client = BitChordHttpAddonClient(urlSession: makeMockSession())
        let blocked = await client.resolveStream(
            addon: addon,
            query: TrackQuery(artist: "Artist", title: "Direct Song", durationMs: 180_000),
            requestedQuality: .cd
        )
        XCTAssertNil(blocked, "resolveStream direct streamUrl fallback must reject file:// URLs")

        // Direct matched.streamUrl fallback accepts valid https:// URL
        SecurityMockURLProtocol.reset { req in
            let url = req.url!
            if url.path == "/search" {
                let body = #"{"tracks":[{"id":"t2","title":"Direct Song","artist":"Artist","duration":180,"streamUrl":"https://cdn.example.com/direct.flac"}]}"#
                return .init(
                    response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    data: Data(body.utf8)
                )
            }
            return .init(
                response: HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                data: Data()
            )
        }
        let allowed = await client.resolveStream(
            addon: addon,
            query: TrackQuery(artist: "Artist", title: "Direct Song", durationMs: 180_000),
            requestedQuality: .cd
        )
        XCTAssertEqual(allowed?.url.absoluteString, "https://cdn.example.com/direct.flac")
    }

    // MARK: - Item 1: Path-Segment Injection Protection (BitChord & Monochrome)

    func testPathSegmentEncodingRejectsDotSegmentsAndEscapesSlashes() async {
        for encoder in [BitChordHttpAddonClient.encodePathSegment, MonochromeProvider.encodePathSegment] {
            XCTAssertNil(encoder(""))
            XCTAssertNil(encoder("   "))
            XCTAssertNil(encoder("."))
            XCTAssertNil(encoder(".."))
            XCTAssertNil(encoder(" .. "))
            XCTAssertNil(encoder("bad\nid"))
            XCTAssertNil(encoder("bad\0id"))

            let escapedTraversal = encoder("../admin")
            XCTAssertEqual(escapedTraversal, "..%2Fadmin")
            XCTAssertFalse(escapedTraversal?.contains("/") ?? true)

            let escapedQuery = encoder("a/b?evil=1#frag")
            XCTAssertNotNil(escapedQuery)
            XCTAssertFalse(escapedQuery?.contains("/") ?? true)
            XCTAssertFalse(escapedQuery?.contains("?") ?? true)
            XCTAssertFalse(escapedQuery?.contains("#") ?? true)

            let escapedMatrix = encoder("id;jsessionid=1")
            XCTAssertNotNil(escapedMatrix)
            XCTAssertFalse(escapedMatrix?.contains(";") ?? true)

            XCTAssertEqual(encoder("t42"), "t42")
            XCTAssertEqual(encoder("rel-77"), "rel-77")
            XCTAssertEqual(encoder("tidal:12345"), "tidal:12345")
        }

        // BitChordHttpAddonClient.stream rejects ".." without network request and escapes "../secret"
        let addon = BitChordHttpAddon(id: "sec", name: "SecAddon", baseUrl: "https://addon.example.com")
        SecurityMockURLProtocol.reset { req in
            let body = #"{"url":"https://cdn.addon.example.com/ok.flac","codec":"flac"}"#
            return .init(
                response: HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                data: Data(body.utf8)
            )
        }
        let client = BitChordHttpAddonClient(urlSession: makeMockSession())

        do {
            _ = try await client.stream(addon: addon, trackId: "..", quality: "LOSSLESS")
            XCTFail("Expected invalidURL for '..' trackId")
        } catch let err as BitChordAddonError {
            XCTAssertEqual(err, .invalidURL)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertTrue(SecurityMockURLProtocol.requests.isEmpty)

        _ = try? await client.stream(addon: addon, trackId: "../secret", quality: "LOSSLESS")
        XCTAssertEqual(SecurityMockURLProtocol.requests.count, 1)
        let reqURL = SecurityMockURLProtocol.requests.first?.url?.absoluteString ?? ""
        XCTAssertTrue(reqURL.contains("/stream/..%2Fsecret"), "Expected escaped path segment, got: \(reqURL)")
        XCTAssertFalse(reqURL.contains("addon.example.com/secret"))

        // MonochromeProvider streamer rejects ".." trackId from search without probing /track/..
        SecurityMockURLProtocol.reset { req in
            let url = req.url!
            if url.path.hasPrefix("/search/tracks") {
                let body = #"{"tracks":[{"trackId":"..","title":"Traversal","artistNames":["Artist"],"duration":180}]}"#
                return .init(
                    response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    data: Data(body.utf8)
                )
            }
            XCTFail("Should never request stream URL for '..' trackId: \(url.absoluteString)")
            throw URLError(.badURL)
        }
        let serverStore = MonochromeServerStore(defaults: defaults)
        let sessionStore = MonochromeSessionStore(useKeychain: false, urlSession: makeMockSession())
        let provider = MonochromeProvider(serverStore: serverStore, sessionStore: sessionStore, urlSession: makeMockSession())
        let dotResult = await provider.resolve(query: TrackQuery(artist: "Artist", title: "Traversal", durationMs: 180_000))
        if case .unavailable = dotResult {
            // Expected
        } else {
            XCTFail("Expected .unavailable when trackId is '..', got \(dotResult)")
        }
        XCTAssertEqual(SecurityMockURLProtocol.requests.count, 1) // search only, zero /track/ probes

        // MonochromeProvider relay escapes slashes in trackId as %2F
        let flacHead = makeFlacPayload(totalBytes: 42)
        SecurityMockURLProtocol.reset { req in
            let url = req.url!
            if url.path == "/search" {
                let body = #"{"data":[{"id":"../secret","title":"SlashSong","artist":"Artist","duration":180}]}"#
                return .init(
                    response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    data: Data(body.utf8)
                )
            }
            if url.absoluteString.contains("/s/..%2Fsecret") {
                return .init(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 206,
                        httpVersion: nil,
                        headerFields: ["X-Relay-Stream": "https://relay.example.com/cdn/safe.flac"]
                    )!,
                    data: flacHead
                )
            }
            XCTFail("Unexpected unescaped relay request: \(url.absoluteString)")
            throw URLError(.badURL)
        }
        let relayStore = MonochromeServerStore(defaults: defaults)
        XCTAssertTrue(relayStore.addServer(url: "https://relay.example.com", kind: .relay, name: "Relay"))
        let relayProvider = MonochromeProvider(serverStore: relayStore, sessionStore: sessionStore, urlSession: makeMockSession())
        let relayResult = await relayProvider.resolve(query: TrackQuery(artist: "Artist", title: "SlashSong", durationMs: 180_000))
        if case let .found(streamURL, _, _, _, _) = relayResult {
            XCTAssertEqual(streamURL.absoluteString, "https://relay.example.com/cdn/safe.flac")
        } else {
            XCTFail("Expected .found with escaped relay trackId, got \(relayResult)")
        }
    }

    // MARK: - Item 2: StreamPrefetcher Bounded Reads & Non-Range HTTP 200 OOM Protection

    func testStreamPrefetcherAbortsOversizedHTTP200BeforeBufferingAndCancelsTask() async {
        StreamPrefetcher.setEnabled(true, defaults: defaults)
        let diskCache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let urlCache = StreamUrlCache()

        let stopExp = expectation(description: "Oversized HTTP 200 prefetch task is cancelled immediately")
        SecurityMockURLProtocol.reset(handler: { req in
            // Server ignores Range and advertises a 50 MB HTTP 200 FLAC response on an open stream.
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "audio/flac",
                    "Content-Length": "52428800",
                ]
            )!
            return .init(response: resp, data: Data(), keepOpen: true)
        }, onStopLoading: {
            stopExp.fulfill()
        })

        let prefetcher = StreamPrefetcher(
            diskCache: diskCache,
            urlCache: urlCache,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            startupDelayNanoseconds: 0,
            chunkBytes: 256,
            maxPrefetchBytesPerTrack: 1024
        )

        let track = Track(
            relativePath: "ytm://oom200",
            fileName: "oom200.m4a",
            format: .m4a,
            title: "Huge FLAC",
            artist: "Artist",
            album: "Album",
            durationSeconds: 300,
            youtubeVideoId: "oom200"
        )
        let stream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/huge")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 96_000,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 300,
            bitDepth: 24,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.hiRes.rawValue
        )

        prefetcher.prefetchAround(currentTrack: track, currentStream: stream, nextTrack: nil)
        await prefetcher.awaitActivePrefetchForTesting()
        await fulfillment(of: [stopExp], timeout: 3.0)

        let cached = await diskCache.latestFullyCachedEntry(source: AudioDiskCache.flacSource, videoId: "oom200")
        XCTAssertNil(cached, "Oversized HTTP 200 must not be cached")
    }

    func testStreamPrefetcherAbortsUnknownLengthHTTP200ExceedingChunkCap() async {
        StreamPrefetcher.setEnabled(true, defaults: defaults)
        let diskCache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let urlCache = StreamUrlCache()
        let oversizedChunkPayload = makeFlacPayload(totalBytes: 600)

        let stopExp = expectation(description: "Unknown-length HTTP 200 exceeding chunk cap is cancelled")
        SecurityMockURLProtocol.reset(handler: { req in
            // HTTP 200 without Content-Length streaming more than chunkBytes (256).
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/flac"]
            )!
            return .init(response: resp, data: oversizedChunkPayload, keepOpen: true)
        }, onStopLoading: {
            stopExp.fulfill()
        })

        let prefetcher = StreamPrefetcher(
            diskCache: diskCache,
            urlCache: urlCache,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            startupDelayNanoseconds: 0,
            chunkBytes: 256,
            maxPrefetchBytesPerTrack: 2048
        )

        let track = Track(
            relativePath: "ytm://chunked200",
            fileName: "chunked200.m4a",
            format: .m4a,
            title: "Chunked FLAC",
            artist: "Artist",
            album: "Album",
            durationSeconds: 200,
            youtubeVideoId: "chunked200"
        )
        let stream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/chunked")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 44_100,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 200,
            bitDepth: 16,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.cd.rawValue
        )

        prefetcher.prefetchAround(currentTrack: track, currentStream: stream, nextTrack: nil)
        await prefetcher.awaitActivePrefetchForTesting()
        await fulfillment(of: [stopExp], timeout: 3.0)

        let cached = await diskCache.latestFullyCachedEntry(source: AudioDiskCache.flacSource, videoId: "chunked200")
        XCTAssertNil(cached, "Unknown-length HTTP 200 exceeding chunk cap must abort without caching")
    }

    func testStreamPrefetcherStreamsBoundedMultiChunkHTTP200WithinCap() async {
        StreamPrefetcher.setEnabled(true, defaults: defaults)
        let diskCache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let urlCache = StreamUrlCache()
        let payload = makeFlacPayload(totalBytes: 700)

        SecurityMockURLProtocol.reset { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "audio/flac",
                    "Content-Length": "\(payload.count)",
                ]
            )!
            return .init(response: resp, data: payload, keepOpen: false)
        }

        let prefetcher = StreamPrefetcher(
            diskCache: diskCache,
            urlCache: urlCache,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            startupDelayNanoseconds: 0,
            chunkBytes: 256,
            maxPrefetchBytesPerTrack: 2048
        )

        let track = Track(
            relativePath: "ytm://bounded200",
            fileName: "bounded200.m4a",
            format: .m4a,
            title: "Bounded FLAC",
            artist: "Artist",
            album: "Album",
            durationSeconds: 180,
            youtubeVideoId: "bounded200"
        )
        let stream = ResolvedAudioStream(
            url: URL(string: "https://tracks.monochrome.st/track/bounded")!,
            headers: [:],
            mimeType: "audio/flac",
            bitrateKbps: nil,
            sampleRateHz: 44_100,
            clientName: "Monochrome",
            isHLS: false,
            durationSeconds: 180,
            bitDepth: 16,
            losslessOrigin: "Monochrome",
            cacheSource: AudioDiskCache.flacSource,
            cacheFormatId: FlacQuality.cd.rawValue
        )

        prefetcher.prefetchAround(currentTrack: track, currentStream: stream, nextTrack: nil)
        await prefetcher.awaitActivePrefetchForTesting()

        let cached = await diskCache.latestFullyCachedEntry(source: AudioDiskCache.flacSource, videoId: "bounded200")
        XCTAssertEqual(cached?.totalLength, Int64(payload.count))
        XCTAssertEqual(SecurityMockURLProtocol.requests.count, 1)
    }

    // MARK: - Item 4: Shared BitChordHttpAddonClient & Owned URLSession Deinit Hygiene

    func testBitChordClientSharedAndOwnedSessionTeardownAreSafe() {
        XCTAssertTrue(BitChordHttpAddonClient.shared === BitChordHttpAddonClient.shared)

        // Short-lived instances with owned ephemeral URLSessions should invalidate cleanly on deinit.
        do {
            let ephemeralClient = BitChordHttpAddonClient()
            let ephemeralPrefetcher = StreamPrefetcher(
                diskCache: AudioDiskCache(directory: tempDir, userDefaults: defaults),
                urlCache: StreamUrlCache(),
                userDefaults: defaults,
                startupDelayNanoseconds: 0
            )
            XCTAssertNotNil(ephemeralClient)
            XCTAssertNotNil(ephemeralPrefetcher)
        }
    }

    // MARK: - Item 5: MainActor @Observable Mutations in BitChordAddonStore & MonochromeSessionStore

    func testBitChordAddonStoreMutationsPublishSafelyToMainActor() async throws {
        SecurityMockURLProtocol.reset { req in
            let body = #"{"id":"sec-addon","name":"Sec Mirror","version":"1.0","resources":["search","stream"]}"#
            return .init(
                response: HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                data: Data(body.utf8)
            )
        }

        let store = BitChordAddonStore(defaults: defaults, client: BitChordHttpAddonClient(urlSession: makeMockSession()))

        // Call addAddon from a detached background task.
        let added = try await Task.detached {
            try await store.addAddon(from: "https://addon.example.com")
        }.value

        XCTAssertEqual(added.id, "sec-addon")
        XCTAssertEqual(store.currentAddons().count, 1)

        await MainActor.run {
            XCTAssertEqual(store.addons.count, 1)
            XCTAssertEqual(store.addons.first?.id, "sec-addon")
            XCTAssertEqual(store.addons.first?.isEnabled, true)
        }

        // Background mutations propagate cleanly to MainActor-observed `addons`.
        await Task.detached {
            store.setEnabled(false, forAddonID: "sec-addon")
        }.value

        for _ in 0..<40 {
            let disabled = await MainActor.run { store.addons.first?.isEnabled == false }
            if disabled { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await MainActor.run {
            XCTAssertEqual(store.addons.first?.isEnabled, false)
        }
    }

    func testMonochromeSessionStoreSaveAndClearBumpSessionRevisionOnMainActor() async {
        let store = MonochromeSessionStore(
            useKeychain: false,
            urlSession: makeMockSession(),
            nowSec: { 1_800_000_000 }
        )

        let initialRev = await MainActor.run { store.sessionRevision }

        // Save from background thread -> cachedSession updates immediately, sessionRevision bumps on MainActor.
        await Task.detached {
            store.saveSession(value: "1900000000.abcdefgh1234.zyxwvuts9876", expiresAtSec: 1_800_003_600)
        }.value
        XCTAssertEqual(store.currentValidToken(), "1900000000.abcdefgh1234.zyxwvuts9876")

        for _ in 0..<40 {
            let bumped = await MainActor.run { store.sessionRevision != initialRev }
            if bumped { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let revAfterSave = await MainActor.run { store.sessionRevision }
        XCTAssertGreaterThan(revAfterSave, initialRev)
        XCTAssertTrue(store.hasVerifiedSession)

        // Clear from MainActor -> clears session immediately and synchronously increments sessionRevision.
        await MainActor.run {
            store.clearSession()
            XCTAssertNil(store.activeSessionExpiryDate)
            XCTAssertFalse(store.hasVerifiedSession)
            XCTAssertGreaterThan(store.sessionRevision, revAfterSave)
        }
    }

    // MARK: - Item 6: MonochromeWebCheckSheet Script Message Origin & Main-Frame Guard

    func testMonochromeChallengeScriptMessageRequiresMainFrameAndMonochromeOrigin() {
        let challengeURL = URL(string: "https://monochrome.st/challenge")
        let subURL = URL(string: "https://apiv2.monochrome.st/challenge")
        let evilURL = URL(string: "https://evil.example.com/challenge")
        let spoofedURL = URL(string: "https://monochrome.st.evil.com/challenge")
        let insecureURL = URL(string: "http://monochrome.st/challenge")

        XCTAssertTrue(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: challengeURL,
            securityOriginProtocol: "https",
            securityOriginHost: "monochrome.st"
        ))
        XCTAssertTrue(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: subURL,
            securityOriginProtocol: "https",
            securityOriginHost: "apiv2.monochrome.st"
        ))

        // Reject subframes even if URL/origin looks like monochrome.st
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: false,
            frameURL: challengeURL,
            securityOriginProtocol: "https",
            securityOriginHost: "monochrome.st"
        ))
        // Reject untrusted or insecure frame URLs
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: evilURL,
            securityOriginProtocol: "https",
            securityOriginHost: "evil.example.com"
        ))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: spoofedURL,
            securityOriginProtocol: "https",
            securityOriginHost: "monochrome.st.evil.com"
        ))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: insecureURL,
            securityOriginProtocol: "http",
            securityOriginHost: "monochrome.st"
        ))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: nil,
            securityOriginProtocol: "https",
            securityOriginHost: "monochrome.st"
        ))
        // Reject mismatched or opaque securityOrigin even if request.url looks valid
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: challengeURL,
            securityOriginProtocol: "http",
            securityOriginHost: "monochrome.st"
        ))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: challengeURL,
            securityOriginProtocol: "",
            securityOriginHost: ""
        ))
        XCTAssertFalse(MonochromeChallengeNavigationPolicy.shouldAcceptScriptMessage(
            isMainFrame: true,
            frameURL: challengeURL,
            securityOriginProtocol: "https",
            securityOriginHost: "evil.example.com"
        ))
    }

    // MARK: - Item 8: WebView Teardown Hygiene (YouTube & Spotify Login Views)

    @MainActor
    func testLoginWebViewDismantleClearsDelegates() {
        let ytView = YouTubeWebLoginView(
            isLoading: .constant(false),
            errorMessage: .constant(nil),
            onConnected: { _ in }
        )
        let ytCoord = ytView.makeCoordinator()
        let ytCfg = WKWebViewConfiguration()
        ytCfg.websiteDataStore = .nonPersistent()
        let ytWebView = WKWebView(frame: .zero, configuration: ytCfg)
        ytWebView.navigationDelegate = ytCoord
        YouTubeWebLoginView.dismantleUIView(ytWebView, coordinator: ytCoord)
        XCTAssertNil(ytWebView.navigationDelegate)
        XCTAssertNil(ytWebView.uiDelegate)

        let spView = SpotifyWebLoginView(
            isLoading: .constant(false),
            errorMessage: .constant(nil),
            onConnected: { _ in }
        )
        let spCoord = spView.makeCoordinator()
        let spCfg = WKWebViewConfiguration()
        spCfg.websiteDataStore = .nonPersistent()
        let spWebView = WKWebView(frame: .zero, configuration: spCfg)
        spWebView.navigationDelegate = spCoord
        spWebView.uiDelegate = spCoord
        SpotifyWebLoginView.dismantleUIView(spWebView, coordinator: spCoord)
        XCTAssertNil(spWebView.navigationDelegate)
        XCTAssertNil(spWebView.uiDelegate)
    }

    // MARK: - Item 9: Strict Relay Origin Check

    func testMonochromeRelayOriginComparisonRejectsSpoofedAndMismatchedOrigins() async {
        XCTAssertTrue(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "https://relay.example.com/cdn/1.flac",
            serverURLString: "https://relay.example.com"
        ))
        XCTAssertTrue(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "HTTPS://RELAY.EXAMPLE.COM/cdn/1.flac",
            serverURLString: "https://relay.example.com"
        ))
        XCTAssertTrue(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "https://relay.example.com:443/cdn/1.flac",
            serverURLString: "https://relay.example.com"
        ))

        XCTAssertFalse(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "https://relay.example.com.evil.com/cdn/1.flac",
            serverURLString: "https://relay.example.com"
        ))
        XCTAssertFalse(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "https://relay.example.com@evil.com/cdn/1.flac",
            serverURLString: "https://relay.example.com"
        ))
        XCTAssertFalse(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "http://relay.example.com/cdn/1.flac",
            serverURLString: "https://relay.example.com"
        ))
        XCTAssertFalse(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "https://relay.example.com:9443/cdn/1.flac",
            serverURLString: "https://relay.example.com:8443"
        ))
        XCTAssertFalse(MonochromeProvider.isSameRelayOrigin(
            streamURLString: "file:///etc/passwd",
            serverURLString: "https://relay.example.com"
        ))

        // End-to-end: spoofed X-Relay-Stream with userinfo is rejected, uppercase same-origin is accepted.
        let flacHead = makeFlacPayload(totalBytes: 42)
        SecurityMockURLProtocol.reset { req in
            let url = req.url!
            guard url.host == "relay.example.com" else {
                throw URLError(.cannotFindHost)
            }
            if url.path == "/search" {
                let body = #"{"data":[{"id":"r1","title":"Origin Test","artist":"Artist","duration":180}]}"#
                return .init(
                    response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    data: Data(body.utf8)
                )
            }
            return .init(
                response: HTTPURLResponse(
                    url: url,
                    statusCode: 206,
                    httpVersion: nil,
                    headerFields: ["X-Relay-Stream": "https://relay.example.com@evil.com/cdn/r1.flac"]
                )!,
                data: flacHead
            )
        }
        let relayStore = MonochromeServerStore(defaults: defaults)
        XCTAssertTrue(relayStore.addServer(url: "https://relay.example.com", kind: .relay, name: "Relay"))
        relayStore.markDown(url: MonochromeServer.defaultServer.url, reason: "test-isolated")
        let sessionStore = MonochromeSessionStore(useKeychain: false, urlSession: makeMockSession())
        let provider = MonochromeProvider(serverStore: relayStore, sessionStore: sessionStore, urlSession: makeMockSession())
        let spoofedRes = await provider.resolve(query: TrackQuery(artist: "Artist", title: "Origin Test", durationMs: 180_000))
        if case .unavailable = spoofedRes {
            // Expected
        } else {
            XCTFail("Expected .unavailable for spoofed X-Relay-Stream origin, got \(spoofedRes)")
        }
        XCTAssertTrue(
            SecurityMockURLProtocol.requests.contains { $0.url?.host == "relay.example.com" && $0.url?.path == "/s/r1" },
            "Expected relay stream endpoint to be probed before rejecting spoofed X-Relay-Stream"
        )

        SecurityMockURLProtocol.reset { req in
            let url = req.url!
            guard url.host == "relay.example.com" else {
                throw URLError(.cannotFindHost)
            }
            if url.path == "/search" {
                let body = #"{"data":[{"id":"r2","title":"Origin Case","artist":"Artist","duration":180}]}"#
                return .init(
                    response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    data: Data(body.utf8)
                )
            }
            return .init(
                response: HTTPURLResponse(
                    url: url,
                    statusCode: 206,
                    httpVersion: nil,
                    headerFields: ["X-Relay-Stream": "HTTPS://RELAY.EXAMPLE.COM:443/cdn/r2.flac"]
                )!,
                data: flacHead
            )
        }
        let validRes = await provider.resolve(query: TrackQuery(artist: "Artist", title: "Origin Case", durationMs: 180_000))
        if case let .found(streamURL, _, _, _, _) = validRes {
            XCTAssertEqual(streamURL.absoluteString, "HTTPS://RELAY.EXAMPLE.COM:443/cdn/r2.flac")
        } else {
            XCTFail("Expected .found for case-normalized same-origin relay link, got \(validRes)")
        }
    }
}
