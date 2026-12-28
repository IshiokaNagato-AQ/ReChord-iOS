// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CryptoKit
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

    // MARK: - Qobuz Signing, Web Creds, Login, Classification & Stream Resolve

    func testQobuzSignerMatchesKnownMD5Vector() {
        let signer = QobuzSigner(clock: { 1_700_000_000 })
        let sig = signer.signGetFileUrl(
            ts: 1_700_000_000,
            trackId: 123_456_789,
            formatId: 27,
            appSecret: "0123456789abcdef0123456789abcdef"
        )
        let expectedInput = "trackgetFileUrlformat_id27intentstreamtrack_id12345678917000000000123456789abcdef0123456789abcdef"
        let expected = Insecure.MD5.hash(data: Data(expectedInput.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(sig, expected)
        XCTAssertEqual(sig.count, 32)
    }

    func testQobuzWebCredentialsExtractsAppIdAndSecretFromBundleJS() async {
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.path == "/" {
                let html = #"<html><script src="/resources/1.2.3/bundle.js"></script></html>"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
            }
            if url.path == "/resources/1.2.3/bundle.js" {
                let js = #"var cfg={app_id:"950096963",app_secret:"a1b2c3d4e5f60718293a4b5c6d7e8f90"};"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(js.utf8))
            }
            throw URLError(.fileDoesNotExist)
        }

        let client = QobuzWebCredentialsClient(baseURL: "https://open.qobuz.com", urlSession: makeMockSession())
        let creds = await client.fetch()
        XCTAssertEqual(creds, QobuzWebCreds(appId: "950096963", appSecret: "a1b2c3d4e5f60718293a4b5c6d7e8f90"))
    }

    func testQobuzLoginClientRejectsFreeAccountsAndAcceptsPaidAccounts() async {
        let webCreds = QobuzWebCreds(appId: "123456789", appSecret: "0123456789abcdef0123456789abcdef")

        // 1. Free account rejected via email/password login
        MockLosslessURLProtocol.reset { req in
            let body = """
            {
              "user_auth_token": "tok_free",
              "user": {
                "email": "free@example.com",
                "credential": { "parameters": { "lossless_streaming": false, "hires_streaming": false } }
              }
            }
            """
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let loginClient = QobuzLoginClient(urlSession: makeMockSession(), webCredentialsFetcher: { webCreds })
        let freeRes = await loginClient.login(email: "free@example.com", password: "secret")
        XCTAssertEqual(freeRes, .freeAccount)

        // 2. Paid account succeeds via token login
        MockLosslessURLProtocol.reset { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-User-Auth-Token"), "tok_paid_123")
            let body = """
            {
              "email": "paid@example.com",
              "credential": { "parameters": { "lossless_streaming": true, "hires_streaming": true } }
            }
            """
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let paidRes = await loginClient.loginWithToken("tok_paid_123")
        if case let .success(creds) = paidRes {
            XCTAssertEqual(creds.token, "tok_paid_123")
            XCTAssertEqual(creds.email, "paid@example.com")
            XCTAssertEqual(creds.appId, "123456789")
        } else {
            XCTFail("Expected .success for paid token, got \(paidRes)")
        }

        // 3. Whitespace in token rejected locally
        let badToken = await loginClient.loginWithToken("bad token with spaces")
        XCTAssertEqual(badToken, .invalidCredentials)
    }

    func testQobuzClassificationTokenDeadVsRegionLockedAndEtspParsing() async {
        // Direct payload classification tests
        let samplePayload = Data(#"{"url":"https://cdn.example.com/preview.mp3","format_id":5,"sample":true}"#.utf8)
        XCTAssertEqual(QobuzProvider.classifyFileUrlPayload(data: samplePayload), .tokenDead)

        let unauthPayload = Data(#"{"url":"","format_id":27,"sample":false,"restrictions":[{"code":"UserUnauthenticated"}]}"#.utf8)
        XCTAssertEqual(QobuzProvider.classifyFileUrlPayload(data: unauthPayload), .tokenDead)

        let regionPayload = Data(#"{"url":"","format_id":27,"sample":false,"restrictions":[{"code":"TrackRestrictedByRightHolders"}]}"#.utf8)
        XCTAssertEqual(QobuzProvider.classifyFileUrlPayload(data: regionPayload), .regionLocked)

        let okPayload = Data(#"{"url":"https://streaming-qobuz-std.akamaized.net/file.flac?etsp=1893456000&hmac=abc","format_id":27,"bit_depth":24,"sampling_rate":96.0,"sample":false}"#.utf8)
        if case let .ok(url, codec, bitDepth, sr) = QobuzProvider.classifyFileUrlPayload(data: okPayload) {
            XCTAssertEqual(codec, "flac")
            XCTAssertEqual(bitDepth, 24)
            XCTAssertEqual(sr, 96_000)
            XCTAssertEqual(QobuzProvider.parseEtspMs(from: url.absoluteString), 1_893_456_000_000)
        } else {
            XCTFail("Expected .ok classification")
        }

        // End-to-end TokenDead marks user credentials dead
        MockLosslessURLProtocol.reset { req in
            let url = req.url!
            if url.path.contains("catalog/search") {
                let body = """
                {
                  "tracks": {
                    "items": [
                      {
                        "id": 555,
                        "title": "Psycho",
                        "performer": { "name": "Red Velvet" },
                        "duration": 210,
                        "streamable": true
                      }
                    ]
                  }
                }
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, samplePayload)
        }

        let credStore = QobuzCredentialStore(
            useKeychain: false,
            initialCredentials: QobuzUserCredentials(
                token: "live_tok",
                appId: "123456789",
                appSecret: "0123456789abcdef0123456789abcdef",
                email: "user@example.com"
            )
        )
        let provider = QobuzProvider(
            credentialStore: credStore,
            signer: QobuzSigner(clock: { 1_700_000_000 }),
            urlSession: makeMockSession()
        )
        let result = await provider.resolveStream(
            query: TrackQuery(artist: "Red Velvet", title: "Psycho", durationMs: 210_000),
            requestedQuality: .max
        )
        XCTAssertNil(result)
        XCTAssertNil(credStore.activeLiveCredentials())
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
