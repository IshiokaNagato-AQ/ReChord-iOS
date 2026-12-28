// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

private final class MockLosslessURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var recorded: [URLRequest] = []

    static func reset(handler: Handler?) {
        lock.lock()
        self.handler = handler
        self.recorded = []
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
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

final class LosslessProvidersTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        MockLosslessURLProtocol.reset(handler: nil)
        suiteName = "rechord.tests.losslessproviders.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        MockLosslessURLProtocol.reset(handler: nil)
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockLosslessURLProtocol.self]
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    private func makeFlacHeader(bitsPerSample: Int, sampleRateHz: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: 42)
        bytes[0] = 0x66 // f
        bytes[1] = 0x4C // L
        bytes[2] = 0x61 // a
        bytes[3] = 0x43 // C
        bytes[4] = 0x80
        bytes[7] = 0x22
        let sr = sampleRateHz & 0xFFFFF
        let ch = 1
        let bps = (bitsPerSample - 1) & 0x1F
        bytes[18] = UInt8((sr >> 12) & 0xFF)
        bytes[19] = UInt8((sr >> 4) & 0xFF)
        bytes[20] = UInt8(((sr & 0x0F) << 4) | ((ch & 0x07) << 1) | ((bps >> 4) & 0x01))
        bytes[21] = UInt8((bps & 0x0F) << 4)
        return Data(bytes)
    }

    // MARK: - Monochrome Streamer & Relay

    func testMonochromeStreamerSearchAndProbeParsesHiResFlac() async throws {
        let flacHead = makeFlacHeader(bitsPerSample: 24, sampleRateHz: 96_000)
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.path.hasPrefix("/search/tracks") {
                let body = """
                {
                  "tracks": [
                    {
                      "trackId": "9001",
                      "title": "Psycho",
                      "artistNames": ["Red Velvet"],
                      "albumTitle": "The ReVe Festival: Finale",
                      "duration": 210,
                      "playable": true
                    }
                  ]
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(body.utf8))
            }
            if url.path == "/track/9001" {
                XCTAssertEqual(req.value(forHTTPHeaderField: "Range"), "bytes=0-41")
                let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: ["Content-Type": "audio/flac"])!
                return (resp, flacHead)
            }
            throw URLError(.fileDoesNotExist)
        }

        let serverStore = MonochromeServerStore(defaults: defaults)
        let sessionStore = MonochromeSessionStore(useKeychain: false, urlSession: makeMockSession())
        let provider = MonochromeProvider(serverStore: serverStore, sessionStore: sessionStore, urlSession: makeMockSession())

        let stream = await provider.resolveStream(
            query: TrackQuery(artist: "Red Velvet", title: "Psycho", durationMs: 210_000),
            requestedQuality: .hiRes
        )
        XCTAssertNotNil(stream)
        XCTAssertEqual(stream?.bitsPerSample, 24)
        XCTAssertEqual(stream?.sampleRateHz, 96_000)
        XCTAssertEqual(stream?.origin, "Monochrome")
        XCTAssertEqual(stream?.url.absoluteString, "https://tracks.monochrome.st/track/9001")
    }

    func testMonochromeCustomRelayServerResolvesViaRelayHeader() async {
        let flacHead = makeFlacHeader(bitsPerSample: 16, sampleRateHz: 44_100)
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.host == "relay.example.com" && url.path == "/search" {
                XCTAssertEqual(req.value(forHTTPHeaderField: "X-Relay-Client"), "relay/2")
                let body = """
                {
                  "data": [
                    {
                      "id": "rel-77",
                      "title": "Supernova",
                      "artist": "aespa",
                      "album": "Armageddon",
                      "duration": 179
                    }
                  ]
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(body.utf8))
            }
            if url.host == "relay.example.com" && url.path == "/s/rel-77" {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 206,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "audio/flac",
                        "X-Relay-Stream": "https://relay.example.com/cdn/rel-77.flac",
                    ]
                )!
                return (resp, flacHead)
            }
            throw URLError(.cannotFindHost)
        }

        let serverStore = MonochromeServerStore(defaults: defaults)
        XCTAssertTrue(serverStore.addServer(url: "https://relay.example.com", kind: .relay, name: "MyRelay"))
        let sessionStore = MonochromeSessionStore(useKeychain: false, urlSession: makeMockSession())
        let provider = MonochromeProvider(serverStore: serverStore, sessionStore: sessionStore, urlSession: makeMockSession())

        let stream = await provider.resolveStream(
            query: TrackQuery(artist: "aespa", title: "Supernova", durationMs: 179_000),
            requestedQuality: .cd
        )
        XCTAssertNotNil(stream)
        XCTAssertEqual(stream?.url.absoluteString, "https://relay.example.com/cdn/rel-77.flac")
        XCTAssertEqual(stream?.bitsPerSample, 16)
        XCTAssertEqual(stream?.sampleRateHz, 44_100)
        XCTAssertEqual(stream?.origin, "Relay (MyRelay)")
    }

    func testMonochromeRejects416AndNonFlacAndTripsCircuitBreakerOn500() async {
        // 1. Non-FLAC HTML response on probe must be rejected.
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.path.hasPrefix("/search/tracks") {
                let body = #"{"tracks":[{"trackId":"11","title":"Song","artistNames":["Artist"],"duration":180}]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("<html>Not FLAC</html>".utf8))
        }
        let serverStore = MonochromeServerStore(defaults: defaults)
        let sessionStore = MonochromeSessionStore(useKeychain: false, urlSession: makeMockSession())
        let provider = MonochromeProvider(serverStore: serverStore, sessionStore: sessionStore, urlSession: makeMockSession())

        let nonFlacResult = await provider.resolve(query: TrackQuery(artist: "Artist", title: "Song", durationMs: 180_000))
        if case .unavailable = nonFlacResult {
            // Expected
        } else {
            XCTFail("Expected .unavailable for non-FLAC body, got \(nonFlacResult)")
        }

        // 2. HTTP 416 must be rejected.
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.path.hasPrefix("/search/tracks") {
                let body = #"{"tracks":[{"trackId":"12","title":"Song2","artistNames":["Artist"],"duration":180}]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 416, httpVersion: nil, headerFields: nil)!, Data())
        }
        let res416 = await provider.resolve(query: TrackQuery(artist: "Artist", title: "Song2", durationMs: 180_000))
        if case .unavailable = res416 {
            // Expected
        } else {
            XCTFail("Expected .unavailable for HTTP 416, got \(res416)")
        }

        // 3. HTTP 500 marks server down in 10-min circuit breaker.
        MockLosslessURLProtocol.reset { req in
            (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        _ = await provider.resolve(query: TrackQuery(artist: "Artist", title: "Song3", durationMs: 180_000))
        XCTAssertNotNil(serverStore.downReason(for: MonochromeServer.defaultServer.url))
    }

    func testMonochromeSessionParserAndExchange() async {
        let token = "1900000000.abcdefgh1234.zyxwvuts9876"
        let parsed = MonochromeSessionParser.parseAndValidate(
            rawToken: token,
            rawExpires: "1900000000000", // milliseconds
            nowSec: 1800000000
        )
        XCTAssertEqual(parsed?.expiresSec, 1_900_000_000)

        MockLosslessURLProtocol.reset { req in
            let body = #"{"session":"1900000000.abcdefgh1234.zyxwvuts9876","expires":1900000000}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let store = MonochromeSessionStore(useKeychain: false, urlSession: makeMockSession(), nowSec: { 1_800_000_000 })
        let ok = await store.exchangeVerificationToken("test-turnstile-token")
        XCTAssertTrue(ok)
        XCTAssertEqual(store.currentValidToken(), token)
        XCTAssertTrue(store.hasVerifiedSession)
    }

    // MARK: - BitChord HTTP Addons

    func testBitChordHttpAddonDiscoveryAndStreamParsing() async throws {
        // 1. Rejects bitchordAuth & JS category index
        let authManifest = Data(#"{"id":"a1","name":"Locked","resources":["search"],"bitchordAuth":true}"#.utf8)
        XCTAssertThrowsError(try BitChordHttpAddonClient.parseManifest(data: authManifest, sourceURL: "https://addon.example.com/manifest.json")) { err in
            XCTAssertEqual(err as? BitChordAddonError, .requiresAppAttestation)
        }

        let jsIndex = Data(#"{"category:music":[{"id":"mod1"}]}"#.utf8)
        XCTAssertThrowsError(try BitChordHttpAddonClient.parseManifest(data: jsIndex, sourceURL: "https://addon.example.com/index.json")) { err in
            XCTAssertEqual(err as? BitChordAddonError, .unsupportedJSIndex)
        }

        // 2. End-to-end identify + search + stream
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.path == "/manifest.json" {
                let body = """
                {
                  "id": "flac-mirror",
                  "name": "FLAC Mirror",
                  "version": "1.0.0",
                  "resources": ["search", "stream"],
                  "settings": [
                    {
                      "key": "quality",
                      "default": "HI_RES",
                      "options": [
                        { "value": "HI_RES", "label": "Hi-Res FLAC" },
                        { "value": "LOSSLESS", "label": "CD FLAC" }
                      ]
                    }
                  ]
                }
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            if url.path == "/search" {
                let body = """
                {
                  "tracks": [
                    { "id": "t42", "title": "Magnetic", "artist": "ILLIT", "duration": 160 }
                  ]
                }
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            if url.path == "/stream/t42" {
                let body = """
                {
                  "url": "https://cdn.addon.example.com/t42.flac",
                  "codec": "flac",
                  "bitDepth": 24,
                  "sampleRate": 96,
                  "bitrate": 2800000
                }
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            throw URLError(.fileDoesNotExist)
        }

        let client = BitChordHttpAddonClient(urlSession: makeMockSession())
        let addon = try await client.identify(rawURL: "https://addon.example.com")
        XCTAssertEqual(addon.id, "flac-mirror")
        XCTAssertEqual(addon.name, "FLAC Mirror")
        XCTAssertEqual(addon.qualityOptions.count, 2)

        let stream = await client.resolveStream(
            addon: addon,
            query: TrackQuery(artist: "ILLIT", title: "Magnetic", durationMs: 160_000),
            requestedQuality: .hiRes
        )
        XCTAssertNotNil(stream)
        XCTAssertEqual(stream?.url.absoluteString, "https://cdn.addon.example.com/t42.flac")
        XCTAssertEqual(stream?.bitsPerSample, 24)
        XCTAssertEqual(stream?.sampleRateHz, 96_000)
        XCTAssertEqual(stream?.bitrateKbps, 2800)

        // 3. Rejects encrypted DRM streams
        let drm = Data(#"{"url":"https://cdn.addon.example.com/drm.flac","encrypted":true}"#.utf8)
        XCTAssertNil(BitChordHttpAddonClient.parseStream(data: drm, origin: "FLAC Mirror"))
    }
}
