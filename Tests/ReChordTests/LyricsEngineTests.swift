// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

// MARK: - Offline Mocks (Zero Live Network)

private final class MockLyricsHTTPClient: LyricsHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (URLRequest) async throws -> (Data, Int)
    private var capturedRequests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
        self.handler = handler
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequests
    }

    func data(for request: URLRequest) async throws -> (Data, Int) {
        lock.lock()
        capturedRequests.append(request)
        lock.unlock()
        return try await handler(request)
    }
}

private final class MockLyricsProvider: LyricsProvider, @unchecked Sendable {
    let name: String
    let supportsWordSync: Bool
    private let delayNanoseconds: UInt64
    private let result: LyricsDocument?
    private let lock = NSLock()
    private var calls = 0

    init(
        name: String,
        result: LyricsDocument?,
        delayNanoseconds: UInt64 = 0,
        supportsWordSync: Bool = false
    ) {
        self.name = name
        self.result = result
        self.delayNanoseconds = delayNanoseconds
        self.supportsWordSync = supportsWordSync
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        lock.lock()
        calls += 1
        lock.unlock()
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return result
    }
}

// MARK: - Unit Tests

final class LyricsEngineTests: XCTestCase {

    // MARK: 1. Standard LRC, Multi-Timestamp, Offset & Enhanced Word Tags

    func testLRCParserHandlesMultiTimestampsOffsetAndEnhancedWords() {
        let lrc = """
        [ti:Sample Song]
        [ar:Test Artist]
        [offset:+500]
        [00:10.00][01:02.50]Repeated chorus line
        [00:15.25]<00:15.25>Hello <00:15.80>world <00:16.40>tonight
        """

        let doc = LRCParser.parseLRC(lrc, provider: "LRCLIB")
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.provider, "LRCLIB")
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.offsetSeconds ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(doc?.lines.count, 3)

        // Sorted chronologically: 10.0, 15.25, 62.5
        XCTAssertEqual(doc?.lines[0].startTime ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[0].text, "Repeated chorus line")

        XCTAssertEqual(doc?.lines[1].startTime ?? -1, 15.25, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[1].text, "Hello world tonight")
        XCTAssertEqual(doc?.lines[1].words.count, 3)
        XCTAssertEqual(doc?.lines[1].words[0].text, "Hello ")
        XCTAssertEqual(doc?.lines[1].words[1].startTime ?? -1, 15.80, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[1].words[2].text, "tonight")

        XCTAssertEqual(doc?.lines[2].startTime ?? -1, 62.5, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[2].text, "Repeated chorus line")

        // Active line & word lookup accounts for [offset:+500] (+0.5s)
        XCTAssertEqual(doc?.activeLineIndex(at: 9.6), 0) // 9.6 + 0.5 = 10.1 >= 10.0
        XCTAssertEqual(doc?.activeLineIndex(at: 15.4), 1) // 15.4 + 0.5 = 15.9 >= 15.25
        if let line1 = doc?.lines[1] {
            XCTAssertEqual(doc?.activeWordIndex(in: line1, at: 15.4), 1) // 15.9 >= 15.80
        }
    }

    // MARK: 2. NetEase YRC & BetterLyrics TTML Parsers

    func testNetEaseYRCParserProducesWordSyncedLines() {
        let yrc = """
        {"t":0,"c":[{"tx":"Composer"}]}
        [12000,3000](12000,500,0)Star(12500,700,0)light (13200,1800,0)fades
        [15500,2500](15500,1000,0)Into (16500,1500,0)dawn
        """

        let doc = LRCParser.parseYRC(yrc, provider: "NetEase")
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.count, 2)
        XCTAssertEqual(doc?.lines[0].text, "Starlight fades")
        XCTAssertEqual(doc?.lines[0].words.count, 3)
        XCTAssertEqual(doc?.lines[0].words[0].startTime ?? -1, 12.0, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[0].words[2].endTime ?? -1, 15.0, accuracy: 0.001)
    }

    func testBetterLyricsTTMLParserExtractsWordsAndBackingVocals() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="00:00:08.500" end="00:00:11.000">
                <span begin="00:00:08.500" end="00:00:09.400">Hold </span>
                <span begin="00:00:09.400" end="00:00:11.000">on</span>
              </p>
              <p begin="11.5s" end="13.0s" ttm:role="x-bg">(stay right here)</p>
            </div>
          </body>
        </tt>
        """

        let doc = LRCParser.parseTTML(ttml, provider: "BetterLyrics")
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.count, 2)
        XCTAssertEqual(doc?.lines[0].words.count, 2)
        XCTAssertEqual(doc?.lines[0].words.map(\.text), ["Hold ", "on"])
        XCTAssertEqual(doc?.lines[0].startTime ?? -1, 8.5, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[1].isBackingVocal, true)
        XCTAssertEqual(doc?.lines[1].startTime ?? -1, 11.5, accuracy: 0.001)
    }

    func testTTMLParserPreservesInterSpanSpacesSyllablesAndSkipsTranslations() {
        let appleTTML = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="1.000" end="3.500" ttm:agent="v1"><span begin="1.000" end="1.400">You</span> <span begin="1.400" end="1.900">know</span> <span begin="1.900" end="2.100">I</span> <span begin="2.100" end="2.800">want</span> <span begin="2.800" end="3.500">you</span></p>
              <p begin="4.000" end="7.000" ttm:agent="v1"><span begin="4.000" end="4.400">It&apos;s</span> <span begin="4.400" end="4.800">not</span> <span begin="4.800" end="5.000">a</span> <span begin="5.000" end="5.400">se</span><span begin="5.400" end="5.900">cret</span> <span begin="5.900" end="6.100">I</span> <span begin="6.100" end="6.500">try</span> <span begin="6.500" end="6.700">to</span> <span begin="6.700" end="7.000">hide</span></p>
              <p begin="7.500" end="11.000" ttm:agent="v1"><span begin="7.500" end="8.000">A</span> <span begin="8.000" end="8.700">chemical</span> <span begin="8.700" end="9.500">reaction</span> <span ttm:role="x-bg">(<span begin="8.500" end="9.000">You</span> <span begin="9.000" end="9.500">know</span> <span begin="9.500" end="10.200">where</span> <span begin="10.200" end="10.600">you</span> <span begin="10.600" end="11.000">are</span>)</span><span ttm:role="x-translation">Una reacción química</span><span ttm:role="x-roman">A kemikaru</span></p>
            </div>
          </body>
        </tt>
        """

        let doc = LRCParser.parseTTML(appleTTML, provider: "BiniLyrics")
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.count, 4)

        // Line 0: spaces between <span> elements become trailing spaces on preceding LyricsWords
        XCTAssertEqual(doc?.lines[0].text, "You know I want you")
        XCTAssertEqual(doc?.lines[0].words.map(\.text), ["You ", "know ", "I ", "want ", "you"])
        XCTAssertEqual(doc?.lines[0].words.map(\.text).joined(), "You know I want you")

        // Line 1: adjacent syllable spans ("se" + "cret") stay joined without space, XML entity intact
        XCTAssertEqual(doc?.lines[1].text, "It's not a secret I try to hide")
        XCTAssertEqual(
            doc?.lines[1].words.map(\.text),
            ["It's ", "not ", "a ", "se", "cret ", "I ", "try ", "to ", "hide"]
        )
        XCTAssertEqual(doc?.lines[1].words.map(\.text).joined(), "It's not a secret I try to hide")

        // Line 2 + 3: x-translation/x-roman skipped, x-bg split with parens stripped and spaces preserved
        XCTAssertEqual(doc?.lines[2].text, "A chemical reaction")
        XCTAssertEqual(doc?.lines[2].words.map(\.text), ["A ", "chemical ", "reaction"])
        XCTAssertEqual(doc?.lines[2].isBackground, false)

        XCTAssertEqual(doc?.lines[3].text, "You know where you are")
        XCTAssertEqual(doc?.lines[3].words.map(\.text), ["You ", "know ", "where ", "you ", "are"])
        XCTAssertEqual(doc?.lines[3].isBackground, true)
    }

    // MARK: 3. Romanization & Match Validation (±3s Duration Tolerance)

    func testRomanizerTransformsNonLatinOnly() {
        XCTAssertNil(LyricsRomanizer.romanizeIfNonLatin("Midnight city lights"))
        let jp = LyricsRomanizer.romanizeIfNonLatin("ありがとう")
        XCTAssertNotNil(jp)
        XCTAssertTrue(jp?.lowercased().contains("arigat") == true)
    }

    func testMatchValidatorEnforcesThreeSecondDurationAndTitleArtist() {
        let query = LyricsQuery(title: "Blinding Lights", artist: "The Weeknd", durationSeconds: 200)

        XCTAssertTrue(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "Blinding Lights (Remastered)",
            candidateArtist: "The Weeknd",
            candidateDuration: 202.5
        ))

        // Rejects > 3 s duration drift
        XCTAssertFalse(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "Blinding Lights",
            candidateArtist: "The Weeknd",
            candidateDuration: 206.0
        ))

        // Rejects wrong artist
        XCTAssertFalse(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "Blinding Lights",
            candidateArtist: "Tribute Cover Band",
            candidateDuration: 200.0
        ))
    }

    // MARK: 4. Disk Cache (Positive, ~24h Negative TTL & Eviction)

    func testLyricsCacheHandlesPositiveNegativeTTLAndSizeCap() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-lyrics-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("lyrics.json")

        let cache = LyricsCache(
            cacheFileURL: fileURL,
            maxEntries: 2,
            maxBytes: 64 * 1024,
            negativeTTLSeconds: 24 * 3600
        )

        let t0 = Date(timeIntervalSince1970: 10_000)
        let doc = LyricsDocument(
            provider: "LRCLIB",
            syncMode: .lineSynced,
            lines: [LyricsLine(id: 0, startTime: 1.0, endTime: 4.0, text: "Line one")]
        )
        cache.storePositive(doc, for: "song1|artist1|200", now: t0)
        cache.storeNegative(for: "missing|artist|180", now: t0)

        // Positive hit & negative hit within 24h
        XCTAssertEqual(cache.lookup(for: "song1|artist1|200", now: t0.addingTimeInterval(3600)), .hit(doc))
        XCTAssertEqual(cache.lookup(for: "missing|artist|180", now: t0.addingTimeInterval(3600)), .negativeHit)

        // Disk reload preserves entries
        let reloaded = LyricsCache(cacheFileURL: fileURL, maxEntries: 10, negativeTTLSeconds: 24 * 3600)
        XCTAssertEqual(reloaded.lookup(for: "song1|artist1|200", now: t0.addingTimeInterval(10)), .hit(doc))
        XCTAssertEqual(reloaded.lookup(for: "missing|artist|180", now: t0.addingTimeInterval(10)), .negativeHit)

        // Negative cache expires after 24h
        XCTAssertEqual(reloaded.lookup(for: "missing|artist|180", now: t0.addingTimeInterval(24 * 3600 + 10)), .miss)
    }

    // MARK: 5. Provider Fixtures (All 4 Providers Offline)

    func testAllFourProvidersParseOfflineFixtures() async throws {
        let query = LyricsQuery(
            title: "Starlight",
            artist: "Muse",
            album: "Black Holes",
            durationSeconds: 240,
            youtubeVideoId: "abc123XYZ00"
        )

        // 1) BetterLyrics
        let betterHTTP = MockLyricsHTTPClient { _ in
            let payload = #"{"ttml":"<tt><body><div><p begin=\"1.0s\" end=\"3.0s\"><span begin=\"1.0s\" end=\"2.0s\">Far </span><span begin=\"2.0s\" end=\"3.0s\">away</span></p></div></body></tt>"}"#
            return (Data(payload.utf8), 200)
        }
        let betterDoc = try await BetterLyricsProvider(http: betterHTTP).fetchLyrics(for: query)
        XCTAssertEqual(betterDoc?.provider, "BetterLyrics")
        XCTAssertEqual(betterDoc?.syncMode, .wordSynced)

        // 2) LRCLIB (/get 404 -> /search fallback with ±3s validation)
        let lrclibHTTP = MockLyricsHTTPClient { req in
            if req.url?.path.contains("/api/get") == true {
                return (Data("{}".utf8), 404)
            }
            let searchJSON = """
            [
              {"trackName":"Starlight","artistName":"Muse","duration":280,"syncedLyrics":"[00:01.00]Wrong duration"},
              {"trackName":"Starlight","artistName":"Muse","duration":241,"syncedLyrics":"[00:05.00]Far away"}
            ]
            """
            return (Data(searchJSON.utf8), 200)
        }
        let lrclibDoc = try await LRCLIBProvider(http: lrclibHTTP).fetchLyrics(for: query)
        XCTAssertEqual(lrclibDoc?.provider, "LRCLIB")
        XCTAssertEqual(lrclibDoc?.syncMode, .lineSynced)
        XCTAssertEqual(lrclibDoc?.lines.first?.text, "Far away")

        // 3) NetEase (/api/search/get -> /api/song/lyric yrc)
        let neteaseHTTP = MockLyricsHTTPClient { req in
            if req.url?.path.contains("/api/search/get") == true {
                let search = #"{"result":{"songs":[{"id":999,"name":"Starlight","artists":[{"name":"Muse"}],"duration":240500}]}}"#
                return (Data(search.utf8), 200)
            }
            let lyric = #"{"yrc":{"lyric":"[5000,2000](5000,900,0)Far (5900,1100,0)away"}}"#
            return (Data(lyric.utf8), 200)
        }
        let neteaseDoc = try await NetEaseLyricsProvider(http: neteaseHTTP).fetchLyrics(for: query)
        XCTAssertEqual(neteaseDoc?.provider, "NetEase")
        XCTAssertEqual(neteaseDoc?.syncMode, .wordSynced)

        // 4) YouTube Music Lyrics (/next -> MPLYt -> /browse)
        let ytHTTP = MockLyricsHTTPClient { req in
            if req.url?.path.contains("/youtubei/v1/next") == true {
                let nextJSON = #"{"contents":{"tabs":[{"tabRenderer":{"endpoint":{"browseEndpoint":{"browseId":"MPLYt_test123"}}}}]}}"#
                return (Data(nextJSON.utf8), 200)
            }
            let browseJSON = #"{"contents":{"musicDescriptionShelfRenderer":{"description":{"runs":[{"text":"Far away\nThis ship is taking me far away"}]}}}}"#
            return (Data(browseJSON.utf8), 200)
        }
        let ytDoc = try await YouTubeMusicLyricsProvider(http: ytHTTP).fetchLyrics(for: query)
        XCTAssertEqual(ytDoc?.provider, "YouTube Music")
        XCTAssertEqual(ytDoc?.syncMode, .plain)
        XCTAssertEqual(ytDoc?.lines.count, 2)
    }

    // MARK: 6. LyricsService Priority, Synced-Over-Plain, Offsets & Negative Cache

    @MainActor
    func testLyricsServicePrefersSyncedOverPlainAndPersistsOffsets() async {
        let suiteName = "rechord.test.lyrics.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let plainDoc = LyricsDocument(
            provider: "ProviderPlain",
            syncMode: .plain,
            lines: [LyricsLine(id: 0, text: "Plain line")]
        )
        let syncedDoc = LyricsDocument(
            provider: "ProviderSynced",
            syncMode: .lineSynced,
            lines: [LyricsLine(id: 0, startTime: 4.0, endTime: 8.0, text: "Synced line")]
        )

        let p1 = MockLyricsProvider(name: "ProviderPlain", result: plainDoc)
        let p2 = MockLyricsProvider(name: "ProviderSynced", result: syncedDoc)
        let p3 = MockLyricsProvider(name: "ProviderUnused", result: plainDoc)

        let cache = LyricsCache(cacheFileURL: nil)
        let prefs = LyricsPreferencesStore(defaults: defaults)
        let service = LyricsService(providers: [p1, p2, p3], cache: cache, preferences: prefs)

        let query = LyricsQuery(title: "Test Song", artist: "Test Artist", durationSeconds: 180)
        await service.load(query: query)

        // Prefers synced (p2) over plain (p1), stops before calling p3
        XCTAssertEqual(service.currentDocument?.provider, "ProviderSynced")
        XCTAssertEqual(p1.callCount, 1)
        XCTAssertEqual(p2.callCount, 1)
        XCTAssertEqual(p3.callCount, 0)

        // Second load hits cache (0 new provider calls)
        await service.load(query: query)
        XCTAssertEqual(p2.callCount, 1)

        // Per-song 0.1s offset & reset
        service.adjustOffset(by: 0.1)
        service.adjustOffset(by: 0.1)
        XCTAssertEqual(service.currentOffsetSeconds, 0.2, accuracy: 0.001)
        XCTAssertEqual(prefs.offsetSeconds(for: query.offsetKey), 0.2, accuracy: 0.001)
        service.resetOffset()
        XCTAssertEqual(service.currentOffsetSeconds, 0.0, accuracy: 0.001)
    }

    @MainActor
    func testLyricsServiceEnforcesProviderTimeoutAndNegativeCachesMisses() async {
        let suiteName = "rechord.test.lyrics.timeout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let slowProvider = MockLyricsProvider(
            name: "Slow",
            result: LyricsDocument(provider: "Slow", syncMode: .plain, lines: [LyricsLine(id: 0, text: "Too late")]),
            delayNanoseconds: 2_000_000_000 // 2s > 0.25s timeout
        )
        let fastMiss = MockLyricsProvider(name: "FastMiss", result: nil)

        let cache = LyricsCache(cacheFileURL: nil)
        let prefs = LyricsPreferencesStore(defaults: defaults)
        let service = LyricsService(
            providers: [slowProvider, fastMiss],
            cache: cache,
            preferences: prefs,
            providerTimeoutSeconds: 0.25
        )

        let query = LyricsQuery(title: "Instrumental", artist: "Nobody", durationSeconds: 120)
        await service.load(query: query)

        XCTAssertEqual(service.state, .notFound)
        XCTAssertEqual(fastMiss.callCount, 1)

        // Negative cache prevents re-querying on second load
        await service.load(query: query)
        XCTAssertEqual(fastMiss.callCount, 1)
    }

    // MARK: 7. Duet / Multi-Voice Lyrics Alignment & High-Res Artwork Resolver

    func testTTMLParserDetectsDuetVocalistsAndAlignsSecondaryTrailing() {
        let duetTTML = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="00:01.00" end="00:03.00" ttm:agent="v1">It's always you</p>
              <p begin="00:03.50" end="00:06.00" ttm:agent="v2">I lost my way all the time</p>
              <p begin="00:06.50" end="00:09.00" ttm:agent="v1000">Together we shine</p>
              <p begin="00:09.50" end="00:12.00" ttm:agent="v1">Could you give me a hand?</p>
            </div>
          </body>
        </tt>
        """
        let doc = LRCParser.parseTTML(duetTTML)
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.lines.count, 4)
        XCTAssertEqual(doc?.lines[0].agent, "v1")
        XCTAssertEqual(doc?.lines[0].isOppositeAligned, false)
        XCTAssertEqual(doc?.lines[1].agent, "v2")
        XCTAssertEqual(doc?.lines[1].isOppositeAligned, true)
        XCTAssertEqual(doc?.lines[2].agent, "v1000")
        XCTAssertEqual(doc?.lines[2].isOppositeAligned, false)
        XCTAssertEqual(doc?.lines[3].agent, "v1")
        XCTAssertEqual(doc?.lines[3].isOppositeAligned, false)

        // Nested x-bg span splits into a separate isBackground line without wrapping parentheses
        let duetWithBG = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="1.0s" end="4.0s" ttm:agent="v1">
                <span begin="1.0s" end="2.5s">It's always you</span>
                <span ttm:role="x-bg">
                  <span begin="2.6s" end="3.2s">(always </span>
                  <span begin="3.2s" end="4.0s">you)</span>
                </span>
              </p>
              <p begin="4.5s" end="8.0s" ttm:agent="v2">
                <span begin="4.5s" end="6.5s">I lost my way all the time</span>
                <span ttm:role="x-bg">
                  <span begin="6.6s" end="7.2s">(all the </span>
                  <span begin="7.2s" end="8.0s">time)</span>
                </span>
              </p>
            </div>
          </body>
        </tt>
        """
        let bgDoc = LRCParser.parseTTML(duetWithBG)
        XCTAssertEqual(bgDoc?.lines.count, 4)
        XCTAssertEqual(bgDoc?.lines[0].text, "It's always you")
        XCTAssertEqual(bgDoc?.lines[0].isBackground, false)
        XCTAssertEqual(bgDoc?.lines[0].isOppositeAligned, false)

        XCTAssertEqual(bgDoc?.lines[1].text, "always you")
        XCTAssertEqual(bgDoc?.lines[1].isBackground, true)
        XCTAssertEqual(bgDoc?.lines[1].isOppositeAligned, false)
        XCTAssertEqual(bgDoc?.lines[1].words.map(\.text), ["always ", "you"])

        XCTAssertEqual(bgDoc?.lines[2].text, "I lost my way all the time")
        XCTAssertEqual(bgDoc?.lines[2].isBackground, false)
        XCTAssertEqual(bgDoc?.lines[2].isOppositeAligned, true)

        XCTAssertEqual(bgDoc?.lines[3].text, "all the time")
        XCTAssertEqual(bgDoc?.lines[3].isBackground, true)
        XCTAssertEqual(bgDoc?.lines[3].isOppositeAligned, true)
        XCTAssertEqual(bgDoc?.lines[3].words.map(\.text), ["all the ", "time"])

        // Solo track with only v1 should never right-align
        let soloTTML = """
        <tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body><div><p begin="1.0s" end="3.0s" ttm:agent="v1">Solo line</p></div></body>
        </tt>
        """
        let soloDoc = LRCParser.parseTTML(soloTTML)
        XCTAssertEqual(soloDoc?.lines.first?.isOppositeAligned, false)
    }

    func testLRCParserDetectsV1V2DuetPrefixes() {
        let raw = """
        [00:01.00]v1: Always you
        [00:04.00]v2: Standing in front of me
        [00:08.00]v1: Take me away
        """
        let doc = LRCParser.parseLRC(raw, provider: "LRCLIB")
        XCTAssertEqual(doc?.lines.map(\.text), ["Always you", "Standing in front of me", "Take me away"])
        XCTAssertEqual(doc?.lines.map(\.isOppositeAligned), [false, true, false])
    }

    func testLyricsLineDecodesLegacyJSONWithoutDuetFields() throws {
        let legacyJSON = #"{"id":0,"startTime":1.5,"endTime":4.0,"text":"Hello","words":[],"isBackingVocal":false}"#
        let decoded = try JSONDecoder().decode(LyricsLine.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.text, "Hello")
        XCTAssertNil(decoded.agent)
        XCTAssertFalse(decoded.isOppositeAligned)
        XCTAssertFalse(decoded.isBackground)
    }

    func testBiniLyricsProviderFetchesTTMLWithDuetAlignment() async throws {
        let query = LyricsQuery(
            title: "Stars Align (feat. Astra Yao)",
            artist: "Sān-Z",
            durationSeconds: 231
        )
        let http = MockLyricsHTTPClient { req in
            if req.url?.host == "lyrics-api.binimum.org" {
                let searchJSON = #"{"results":[{"track_name":"Stars Align (feat. Astra Yao)","artist_name":"Sān-Z, HOYO-MiX","duration":231,"timing_type":"line","lyricsUrl":"https://lrc.red/s/FR2X42551676.ttml"}],"total":1}"#
                return (Data(searchJSON.utf8), 200)
            }
            let ttml = """
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
              <body>
                <div>
                  <p begin="1:09.444" end="1:13.275" ttm:agent="v1">It's always you</p>
                  <p begin="1:13.322" end="1:16.405" ttm:agent="v1">Always you</p>
                  <p begin="1:18.820" end="1:25.360" ttm:agent="v2">I lost my way all the time</p>
                  <p begin="1:27.397" end="1:33.565" ttm:agent="v2">You lifted the shadows and gave me light</p>
                </div>
              </body>
            </tt>
            """
            return (Data(ttml.utf8), 200)
        }

        let doc = try await BiniLyricsProvider(http: http).fetchLyrics(for: query)
        XCTAssertEqual(doc?.provider, "BiniLyrics")
        XCTAssertEqual(doc?.syncMode, .lineSynced)
        XCTAssertEqual(doc?.lines.count, 4)
        XCTAssertEqual(doc?.lines.map(\.isOppositeAligned), [false, false, true, true])
        XCTAssertEqual(doc?.lines.map(\.isBackground), [false, false, false, false])
    }

    func testArtworkURLResolverUpgradesGoogleSpotifyAndYouTubeURLs() {
        let ytm544 = URL(string: "https://lh3.googleusercontent.com/abc123=w544-h544-l90-rj")!
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: ytm544).absoluteString,
            "https://lh3.googleusercontent.com/abc123=s0"
        )

        let ggpht120 = URL(string: "https://yt3.ggpht.com/xyz789=w120-h120-l90-rj")!
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: ggpht120).absoluteString,
            "https://yt3.ggpht.com/xyz789=s0"
        )

        let spotify64 = URL(string: "https://i.scdn.co/image/ab67616d00004851abcdef123456")!
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: spotify64).absoluteString,
            "https://i.scdn.co/image/ab67616d0000b273abcdef123456"
        )

        let spotify300 = URL(string: "https://i.scdn.co/image/ab67616d00001e02abcdef123456")!
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: spotify300).absoluteString,
            "https://i.scdn.co/image/ab67616d0000b273abcdef123456"
        )

        let ytThumb = URL(string: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg?sqp=-oaymwEWCJADEOEBIAQqCghqEJQEGHgg6AJIWg&rs=abc")!
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: ytThumb).absoluteString,
            "https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg"
        )

        let spotifyMosaic = URL(string: "https://mosaic.scdn.co/60/ab67616d00001e02aaaa")!
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: spotifyMosaic).absoluteString,
            "https://mosaic.scdn.co/640/ab67616d00001e02aaaa"
        )

        let custom = URL(string: "https://example.com/cover.png")!
        XCTAssertEqual(ArtworkURLResolver.highResURL(from: custom), custom)
    }

    // MARK: - Cinematic Lyrics Motion Engine Tests

    func testPlayheadClockInterpolatesPausedSeekAndDriftClamp() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let playingClock = LyricsPlayheadClock(
            anchorPlaybackTime: 10.0,
            anchorDate: t0,
            isPlaying: true,
            durationSeconds: 200.0
        )

        XCTAssertEqual(playingClock.interpolatedTime(at: t0.addingTimeInterval(0.2)), 10.2, accuracy: 0.001)
        // Clamps forward extrapolation at 0.6 s to guard against audio buffer stalls
        XCTAssertEqual(
            playingClock.interpolatedTime(at: t0.addingTimeInterval(2.0)),
            10.0 + LyricsPlayheadClock.maxForwardExtrapolationSeconds,
            accuracy: 0.001
        )

        // Paused clock freezes at anchor
        let pausedClock = LyricsPlayheadClock(
            anchorPlaybackTime: 10.0,
            anchorDate: t0,
            isPlaying: false,
            durationSeconds: 200.0
        )
        XCTAssertEqual(pausedClock.interpolatedTime(at: t0.addingTimeInterval(1.0)), 10.0, accuracy: 0.001)

        // Unknown duration (0) must not clamp playhead to 0
        let unknownDurationClock = LyricsPlayheadClock(
            anchorPlaybackTime: 10.0,
            anchorDate: t0,
            isPlaying: true,
            durationSeconds: 0
        )
        XCTAssertEqual(unknownDurationClock.interpolatedTime(at: t0.addingTimeInterval(0.2)), 10.2, accuracy: 0.001)

        // Backward and forward seek discontinuities snap immediately
        let seekBack = playingClock.synced(
            playbackTime: 5.0,
            isPlaying: true,
            durationSeconds: 200.0,
            now: t0.addingTimeInterval(0.2)
        )
        XCTAssertEqual(seekBack.interpolatedTime(at: t0.addingTimeInterval(0.2)), 5.0, accuracy: 0.001)

        let seekForward = playingClock.synced(
            playbackTime: 180.0,
            isPlaying: true,
            durationSeconds: 200.0,
            now: t0.addingTimeInterval(0.2)
        )
        XCTAssertEqual(seekForward.interpolatedTime(at: t0.addingTimeInterval(0.2)), 180.0, accuracy: 0.001)
    }

    func testOverlappingActiveLinesAndPreScrollLookahead() {
        let doc = LyricsDocument(
            provider: "BiniLyrics",
            syncMode: .wordSynced,
            lines: [
                LyricsLine(id: 0, startTime: 7.5, endTime: 11.0, text: "Main verse lead", isBackground: false),
                LyricsLine(id: 1, startTime: 8.5, endTime: 11.0, text: "echo backing", isBackground: true),
                LyricsLine(id: 2, startTime: 11.2, endTime: 14.0, text: "Next lead vocal", isBackground: false, agent: "v1", isOppositeAligned: false),
                LyricsLine(id: 3, startTime: 12.0, endTime: 14.0, text: "Duet harmony", isBackground: false, agent: "v2", isOppositeAligned: true),
            ]
        )

        // Overlapping x-bg stays simultaneously active while lead keeps scroll focus
        XCTAssertEqual(doc.activeLineIndices(at: 9.0), Set([0, 1]))
        XCTAssertEqual(doc.focalLineIndex(at: 9.0), 0)

        // ~180ms pre-scroll lookahead advances focal line before line 2 begins
        XCTAssertEqual(doc.focalLineIndex(at: 11.05), 2)

        // Overlapping duet leads both active; newest active lead takes scroll focus
        XCTAssertEqual(doc.activeLineIndices(at: 12.5), Set([2, 3]))
        XCTAssertEqual(doc.focalLineIndex(at: 12.5), 3)

        // Standalone intro backing vocal takes focus when no lead is active
        let introBGDoc = LyricsDocument(
            provider: "BiniLyrics",
            syncMode: .wordSynced,
            lines: [
                LyricsLine(id: 0, startTime: 1.0, endTime: 4.0, text: "Oh, oh-oh-oh", isBackground: true, isOppositeAligned: true),
                LyricsLine(id: 1, startTime: 5.0, endTime: 8.0, text: "Oh, her eyes", isBackground: false),
            ]
        )
        XCTAssertEqual(introBGDoc.activeLineIndices(at: 2.0), Set([0]))
        XCTAssertEqual(introBGDoc.focalLineIndex(at: 2.0), 0)

        // Line with nil endTime must not stay stuck once the next line starts
        let openEndedDoc = LyricsDocument(
            provider: "LRCLIB",
            syncMode: .lineSynced,
            lines: [
                LyricsLine(id: 0, startTime: 1.0, endTime: nil, text: "First"),
                LyricsLine(id: 1, startTime: 5.0, endTime: nil, text: "Second"),
            ]
        )
        XCTAssertEqual(openEndedDoc.activeLineIndices(at: 5.5), Set([1]))
    }

    func testWordSweepProgressAndDurationScaledBloomAndLift() {
        let fastWord = LyricsWord(id: 0, startTime: 10.0, endTime: 10.15, text: "execute")
        let fastMid = LyricsMotionEngine.wordVisualState(for: fastWord, at: 10.075)
        XCTAssertEqual(fastMid.progress, 0.5, accuracy: 0.01)
        XCTAssertTrue(fastMid.isActive)
        XCTAssertLessThanOrEqual(fastMid.liftPoints, 0.7)
        XCTAssertLessThanOrEqual(fastMid.glowIntensity, 0.25)

        let sustainedWord = LyricsWord(id: 1, startTime: 10.0, endTime: 11.2, text: "shinin'")
        let sustainedMid = LyricsMotionEngine.wordVisualState(for: sustainedWord, at: 10.6)
        XCTAssertEqual(sustainedMid.progress, 0.5, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(sustainedMid.liftPoints, 2.2)
        XCTAssertGreaterThanOrEqual(sustainedMid.glowIntensity, 0.65)

        let sustainedDone = LyricsMotionEngine.wordVisualState(for: sustainedWord, at: 11.3)
        XCTAssertEqual(sustainedDone.progress, 1.0, accuracy: 0.001)
        XCTAssertEqual(sustainedDone.liftPoints, 0, accuracy: 0.001)
        XCTAssertEqual(sustainedDone.glowIntensity, 0, accuracy: 0.001)
        XCTAssertFalse(sustainedDone.isActive)

        // Zero-duration word never yields NaN or invalid bounds
        let zeroWord = LyricsWord(id: 2, startTime: 5.0, endTime: 5.0, text: "!")
        let zeroState = LyricsMotionEngine.wordVisualState(for: zeroWord, at: 5.01)
        XCTAssertFalse(zeroState.progress.isNaN)
        XCTAssertGreaterThanOrEqual(zeroState.progress, 0)
        XCTAssertLessThanOrEqual(zeroState.progress, 1)

        // Inverted-duration word decoded from malformed JSON never yields NaN or invalid bounds
        let invertedJSON = #"{"id":3,"startTime":10.0,"endTime":8.0,"text":"oops"}"#
        if let invertedWord = try? JSONDecoder().decode(LyricsWord.self, from: Data(invertedJSON.utf8)) {
            let invertedState = LyricsMotionEngine.wordVisualState(for: invertedWord, at: 10.02)
            XCTAssertFalse(invertedState.progress.isNaN)
            XCTAssertGreaterThanOrEqual(invertedState.progress, 0)
            XCTAssertLessThanOrEqual(invertedState.progress, 1)
        } else {
            XCTFail("Expected malformed inverted-duration LyricsWord JSON to decode")
        }

        // Reduce Animation disables lift & glow while keeping progress accurate
        let reduced = LyricsMotionEngine.wordVisualState(for: sustainedWord, at: 10.6, reduceAnimation: true)
        XCTAssertEqual(reduced.progress, 0.5, accuracy: 0.01)
        XCTAssertEqual(reduced.liftPoints, 0, accuracy: 0.001)
        XCTAssertEqual(reduced.glowIntensity, 0, accuracy: 0.001)
    }

    func testPlayheadClockStallUnchangedTickDoesNotSawtoothAndAbsorbsJitter() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        let clock = LyricsPlayheadClock(
            anchorPlaybackTime: 10.0,
            anchorDate: t0,
            isPlaying: true,
            durationSeconds: 200.0
        )

        // Unchanged playbackTime after a >0.35 s stall must NOT reset anchorDate into a sawtooth loop
        let stalledSync = clock.synced(
            playbackTime: 10.0,
            isPlaying: true,
            durationSeconds: 210.0,
            now: t0.addingTimeInterval(0.5)
        )
        XCTAssertEqual(stalledSync.anchorDate, t0)
        XCTAssertEqual(
            stalledSync.interpolatedTime(at: t0.addingTimeInterval(1.0)),
            10.0 + LyricsPlayheadClock.maxForwardExtrapolationSeconds,
            accuracy: 0.001
        )

        // Minor negative timer jitter (25 ms behind extrapolated position) stays monotonic
        let jitterSync = clock.synced(
            playbackTime: 10.225,
            isPlaying: true,
            durationSeconds: 200.0,
            now: t0.addingTimeInterval(0.25)
        )
        XCTAssertEqual(jitterSync.interpolatedTime(at: t0.addingTimeInterval(0.25)), 10.25, accuracy: 0.001)
    }

    func testFeatheredGradientStopsSweepSmoothlyThrough100Percent() {
        let mid = LyricsMotionEngine.featheredWipeStops(progress: 0.5, feather: 0.18)
        XCTAssertEqual(mid.litStart, 0.41, accuracy: 0.001)
        XCTAssertEqual(mid.litEnd, 0.59, accuracy: 0.001)

        // Past 0.85, litStart must keep advancing toward 1.0 instead of stalling at 0.82
        let late = LyricsMotionEngine.featheredWipeStops(progress: 0.90, feather: 0.18)
        XCTAssertEqual(late.litEnd, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(late.litStart, 0.88)

        let nearlyDone = LyricsMotionEngine.featheredWipeStops(progress: 0.98, feather: 0.18)
        XCTAssertGreaterThan(nearlyDone.litStart, 0.97)
        XCTAssertEqual(nearlyDone.litEnd, 1.0, accuracy: 0.001)

        let done = LyricsMotionEngine.featheredWipeStops(progress: 1.0, feather: 0.18)
        XCTAssertEqual(done.litStart, 1.0, accuracy: 0.001)
        XCTAssertEqual(done.litEnd, 1.0, accuracy: 0.001)
    }

    func testInstrumentalInterludeDetectionAndThreeDotProgress() {
        let doc = LyricsDocument(
            provider: "BiniLyrics",
            syncMode: .wordSynced,
            lines: [
                LyricsLine(id: 0, startTime: 6.0, endTime: 10.0, text: "First verse"),
                LyricsLine(id: 1, startTime: 16.0, endTime: 18.0, text: "After interlude"),
                LyricsLine(id: 2, startTime: 20.5, endTime: 24.0, text: "Short breath only"),
            ]
        )

        // Intro interlude (>= 4s before line 0)
        let intro = LyricsMotionEngine.interludeState(in: doc, at: 3.0)
        XCTAssertNotNil(intro)
        XCTAssertNil(intro?.anchorAfterLineIndex)
        XCTAssertEqual(intro?.progress ?? -1, 3.0 / 5.75, accuracy: 0.05)
        XCTAssertEqual(intro?.dotActivations.count, 3)
        XCTAssertGreaterThan(intro?.dotActivations[0] ?? 0, intro?.dotActivations[2] ?? 1)

        // Collapses right before vocals enter (< 0.25s remaining)
        XCTAssertNil(LyricsMotionEngine.interludeState(in: doc, at: 5.9))

        // Mid-song interlude (6s gap: 10.0 -> 16.0)
        let mid = LyricsMotionEngine.interludeState(in: doc, at: 13.0)
        XCTAssertNotNil(mid)
        XCTAssertEqual(mid?.anchorAfterLineIndex, 0)
        XCTAssertGreaterThan(mid?.progress ?? 0, 0.4)
        XCTAssertLessThan(mid?.progress ?? 1, 0.6)

        // Short gap (2.5s: 18.0 -> 20.5) does not trigger interlude dots
        XCTAssertNil(LyricsMotionEngine.interludeState(in: doc, at: 19.2))

        // Standard LRC without explicit empty end markers: intro works, mid-song never fakes end times
        let lrcDoc = LyricsDocument(
            provider: "LRCLIB",
            syncMode: .lineSynced,
            lines: [
                LyricsLine(id: 0, startTime: 8.0, endTime: 20.0, text: "Line one"),
                LyricsLine(id: 1, startTime: 20.0, endTime: 25.0, text: "Line two"),
            ]
        )
        XCTAssertNotNil(LyricsMotionEngine.interludeState(in: lrcDoc, at: 4.0))
        XCTAssertNil(LyricsMotionEngine.interludeState(in: lrcDoc, at: 15.0))
    }

    func testLineVisualStateBlurCascadeAndDragToUnblur() {
        let idle = LyricsMotionEngine.lineVisualState(
            style: .motion,
            lineIndex: 5,
            focalIndex: 2,
            isActive: false,
            isBackground: false,
            isManualScrolling: false,
            isSynced: true,
            reduceAnimation: false,
            reduceBlur: false
        )
        XCTAssertEqual(idle.blurRadius, 3.45, accuracy: 0.05)
        XCTAssertEqual(idle.cascadeDelaySeconds, 0.084, accuracy: 0.005)
        XCTAssertGreaterThan(idle.waveOffsetPoints, 0)

        let dragging = LyricsMotionEngine.lineVisualState(
            style: .motion,
            lineIndex: 5,
            focalIndex: 2,
            isActive: false,
            isBackground: false,
            isManualScrolling: true,
            isSynced: true,
            reduceAnimation: false,
            reduceBlur: false
        )
        XCTAssertEqual(dragging.blurRadius, 0, accuracy: 0.001)
        XCTAssertEqual(dragging.cascadeDelaySeconds, 0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(dragging.opacity, 0.55)

        let noBlur = LyricsMotionEngine.lineVisualState(
            style: .motion,
            lineIndex: 5,
            focalIndex: 2,
            isActive: false,
            isBackground: false,
            isManualScrolling: false,
            isSynced: true,
            reduceAnimation: false,
            reduceBlur: true
        )
        XCTAssertEqual(noBlur.blurRadius, 0, accuracy: 0.001)

        // Lead vs background fixed typography (no mid-song reflow)
        let activeLead = LyricsMotionEngine.lineVisualState(
            style: .motion,
            lineIndex: 2,
            focalIndex: 2,
            isActive: true,
            isBackground: false,
            isManualScrolling: false,
            isSynced: true,
            reduceAnimation: false,
            reduceBlur: false
        )
        let activeBG = LyricsMotionEngine.lineVisualState(
            style: .motion,
            lineIndex: 3,
            focalIndex: 2,
            isActive: true,
            isBackground: true,
            isManualScrolling: false,
            isSynced: true,
            reduceAnimation: false,
            reduceBlur: false
        )
        XCTAssertEqual(activeLead.baseFontSize, 30, accuracy: 0.001)
        XCTAssertEqual(activeLead.opacity, 1.0, accuracy: 0.001)
        XCTAssertEqual(activeBG.baseFontSize, 21, accuracy: 0.001)
        XCTAssertEqual(activeBG.opacity, 0.82, accuracy: 0.001)
    }

    func testWordClusterGroupingKeepsMultiSyllableWordsTogetherAndWrapsCJK() {
        let latinWords = [
            LyricsWord(id: 0, startTime: 1.0, endTime: 1.3, text: "shi"),
            LyricsWord(id: 1, startTime: 1.3, endTime: 1.8, text: "nin' "),
            LyricsWord(id: 2, startTime: 1.8, endTime: 2.2, text: "bright"),
        ]
        let latinClusters = LyricsMotionEngine.groupWordClusters(latinWords)
        XCTAssertEqual(latinClusters.count, 2)
        XCTAssertEqual(latinClusters[0].words.map(\.text), ["shi", "nin' "])
        XCTAssertTrue(latinClusters[0].hasTrailingSpace)
        XCTAssertEqual(latinClusters[1].words.map(\.text), ["bright"])

        let cjkWords = [
            LyricsWord(id: 0, startTime: 1.0, endTime: 1.2, text: "夢"),
            LyricsWord(id: 1, startTime: 1.2, endTime: 1.4, text: "な"),
            LyricsWord(id: 2, startTime: 1.4, endTime: 1.6, text: "ら"),
            LyricsWord(id: 3, startTime: 1.6, endTime: 1.8, text: "ば"),
            LyricsWord(id: 4, startTime: 1.8, endTime: 2.0, text: "。"),
        ]
        let cjkClusters = LyricsMotionEngine.groupWordClusters(cjkWords)
        XCTAssertEqual(cjkClusters.count, 4)
        XCTAssertEqual(cjkClusters.map { $0.words.map(\.text) }, [["夢"], ["な"], ["ら"], ["ば", "。"]])

        // Mixed Latin + punctuation + empty token + CJK
        let mixedWords = [
            LyricsWord(id: 0, startTime: 0.0, endTime: 0.2, text: "world."),
            LyricsWord(id: 1, startTime: 0.2, endTime: 0.4, text: "exe"),
            LyricsWord(id: 2, startTime: 0.4, endTime: 0.6, text: "cute"),
            LyricsWord(id: 3, startTime: 0.6, endTime: 0.9, text: "(me); "),
            LyricsWord(id: 4, startTime: 0.9, endTime: 0.9, text: ""),
            LyricsWord(id: 5, startTime: 1.0, endTime: 1.2, text: "夢"),
            LyricsWord(id: 6, startTime: 1.2, endTime: 1.3, text: "。"),
        ]
        let mixedClusters = LyricsMotionEngine.groupWordClusters(mixedWords)
        XCTAssertEqual(mixedClusters.count, 2)
        XCTAssertEqual(mixedClusters[0].words.map(\.text), ["world.", "exe", "cute", "(me); "])
        XCTAssertEqual(mixedClusters[1].words.map(\.text), ["夢", "。"])
    }

    func testLRCEmptyTimestampCapsEndTimeForMidSongInterludes() {
        let raw = """
        [00:02.00]
        [00:05.00]First line
        [00:09.00]
        [00:11.00]
        [00:16.00]Second line
        """
        let doc = LRCParser.parseLRC(raw, provider: "LRCLIB")
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.lines.count, 2)
        XCTAssertEqual(doc?.lines[0].id, 0)
        XCTAssertEqual(doc?.lines[0].startTime ?? -1, 5.0, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[0].endTime ?? -1, 9.0, accuracy: 0.001)
        XCTAssertEqual(doc?.lines[1].id, 1)
        XCTAssertEqual(doc?.lines[1].startTime ?? -1, 16.0, accuracy: 0.001)

        if let doc {
            let interlude = LyricsMotionEngine.interludeState(in: doc, at: 12.5)
            XCTAssertNotNil(interlude)
            XCTAssertEqual(interlude?.anchorAfterLineIndex, 0)
        }
    }

    func testLyricsMatchValidatorHandlesPunctuatedTitlesLikeWorldExecuteMe() {
        let query = LyricsQuery(
            title: "world.execute(me);",
            artist: "Mili",
            durationSeconds: 211
        )
        XCTAssertTrue(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "world.execute(me);",
            candidateArtist: "Mili",
            candidateDuration: 211
        ))
        XCTAssertTrue(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "world.execute (me)",
            candidateArtist: "Project Mili",
            candidateDuration: 212
        ))
        XCTAssertTrue(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "world execute me",
            candidateArtist: "Mili",
            candidateDuration: 210
        ))
        XCTAssertFalse(LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: "world.execute(me);",
            candidateArtist: "Mili",
            candidateDuration: 250
        ))
    }

    // MARK: - Universal Line-Synced Paced Sweep & Multi-Provider Word-Sync Tests

    func testEstimatedSweepWordsDistributesExplicitTTMLAndCapsImplicitLRCGaps() {
        // 1. Explicit Apple TTML line timing (e.g. Stars Align: 2.927 -> 8.908, next at 11.247)
        let ttmlLine = LyricsLine(
            id: 0,
            startTime: 2.927,
            endTime: 8.908,
            text: "I lost my name, yesterday"
        )
        let ttmlWords = LyricsMotionEngine.estimatedSweepWords(for: ttmlLine, nextLineStartTime: 11.247)
        XCTAssertEqual(ttmlWords.map(\.text), ["I ", "lost ", "my ", "name, ", "yesterday"])
        XCTAssertEqual(ttmlWords.first?.startTime ?? -1, 2.927, accuracy: 0.001)
        XCTAssertEqual(ttmlWords.last?.endTime ?? -1, 8.908, accuracy: 0.001)
        // Longer word ("yesterday") gets more sweep duration than short word ("I ")
        let firstDur = (ttmlWords[0].endTime - ttmlWords[0].startTime)
        let lastDur = (ttmlWords[4].endTime - ttmlWords[4].startTime)
        XCTAssertGreaterThan(lastDur, firstDur * 2.0)

        // 2. Implicit LRCLIB gap (endTime == nextStart = 25.0 -> 19s guitar solo after 3 words)
        let lrcLine = LyricsLine(
            id: 1,
            startTime: 6.0,
            endTime: 25.0,
            text: "Take me away"
        )
        let lrcWords = LyricsMotionEngine.estimatedSweepWords(for: lrcLine, nextLineStartTime: 25.0)
        XCTAssertEqual(lrcWords.count, 3)
        let lrcSpan = (lrcWords.last?.endTime ?? 0) - (lrcWords.first?.startTime ?? 0)
        // Must cap naturally instead of crawling across the full 19-second instrumental gap
        XCTAssertGreaterThan(lrcSpan, 2.0)
        XCTAssertLessThan(lrcSpan, 6.0)

        // 3. CJK line splits into individual characters with closing punctuation attached
        let cjkLine = LyricsLine(id: 2, startTime: 5.0, endTime: 9.0, text: "夢ならば。")
        let cjkWords = LyricsMotionEngine.estimatedSweepWords(for: cjkLine, nextLineStartTime: 10.0)
        XCTAssertEqual(cjkWords.map(\.text), ["夢", "な", "ら", "ば。"])
        XCTAssertEqual(cjkWords.first?.startTime ?? -1, 5.0, accuracy: 0.001)
        XCTAssertEqual(cjkWords.last?.endTime ?? -1, 9.0, accuracy: 0.001)

        // 4. Plain unsynced line returns empty; real word-synced line passes through untouched
        let plainLine = LyricsLine(id: 3, startTime: nil, endTime: nil, text: "Unsynced text")
        XCTAssertTrue(LyricsMotionEngine.estimatedSweepWords(for: plainLine).isEmpty)

        let existingWords = [LyricsWord(id: 0, startTime: 1.0, endTime: 2.0, text: "Exact")]
        let realWordLine = LyricsLine(id: 4, startTime: 1.0, endTime: 2.0, text: "Exact", words: existingWords)
        XCTAssertEqual(LyricsMotionEngine.estimatedSweepWords(for: realWordLine), existingWords)

        // 5. Overlapping explicit TTML endTime (end > nextStart) & ultra-short 0.2s ad-lib do not overshoot
        let overlappingLine = LyricsLine(id: 5, startTime: 10.0, endTime: 16.0, text: "Hold it")
        let overlappingWords = LyricsMotionEngine.estimatedSweepWords(for: overlappingLine, nextLineStartTime: 12.0)
        XCTAssertEqual(overlappingWords.last?.endTime ?? 0, 16.0, accuracy: 0.01)

        let shortAdLib = LyricsLine(id: 6, startTime: 20.0, endTime: 20.2, text: "Hey")
        let shortWords = LyricsMotionEngine.estimatedSweepWords(for: shortAdLib, nextLineStartTime: 22.0)
        XCTAssertEqual(shortWords.last?.endTime ?? 0, 20.2, accuracy: 0.001)

        // 6. Estimated visual state keeps identical wipe progress with softer lift & bloom
        let exactVisual = LyricsMotionEngine.wordVisualState(for: ttmlWords[4], at: (ttmlWords[4].startTime + ttmlWords[4].endTime) * 0.5, isEstimated: false)
        let estVisual = LyricsMotionEngine.wordVisualState(for: ttmlWords[4], at: (ttmlWords[4].startTime + ttmlWords[4].endTime) * 0.5, isEstimated: true)
        XCTAssertEqual(exactVisual.progress, estVisual.progress, accuracy: 0.001)
        XCTAssertLessThan(estVisual.liftPoints, exactVisual.liftPoints)
        XCTAssertLessThan(estVisual.glowIntensity, exactVisual.glowIntensity)
    }

    func testLyricsPlusProviderParsesSyllableTimingsAndDuetAlignment() async throws {
        let query = LyricsQuery(title: "Stars Align", artist: "HOYO-MiX", durationSeconds: 231)
        let http = MockLyricsHTTPClient { _ in
            let json = """
            {
              "type": "Word",
              "metadata": {"title": "Stars Align", "artist": "Sān-Z, HOYO-MiX"},
              "lyrics": [
                {
                  "time": 1000,
                  "duration": 2500,
                  "element": {"singer": "v1", "isBackground": false},
                  "syllabus": [
                    {"time": 1000, "duration": 600, "text": "Al"},
                    {"time": 1600, "duration": 700, "text": "ways "},
                    {"time": 2300, "duration": 1200, "text": "you"}
                  ]
                },
                {
                  "time": 4000,
                  "duration": 2000,
                  "element": {"singer": "v2", "isBackground": true},
                  "syllabus": [
                    {"time": 4000, "duration": 1000, "text": "shin"},
                    {"time": 5000, "duration": 1000, "text": "ing"}
                  ]
                }
              ]
            }
            """
            return (Data(json.utf8), 200)
        }

        let doc = try await LyricsPlusProvider(http: http).fetchLyrics(for: query)
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.provider, "LyricsPlus")
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.count, 2)
        XCTAssertEqual(doc?.lines[0].text, "Always you")
        XCTAssertEqual(doc?.lines[0].words.map(\.text), ["Al", "ways ", "you"])
        XCTAssertEqual(doc?.lines[0].isOppositeAligned, false)
        XCTAssertEqual(doc?.lines[1].isBackground, true)
        XCTAssertEqual(doc?.lines[1].isOppositeAligned, true)
    }

    func testDeezerLyricsProviderParsesWordByWordLinesWithProperSpacing() async throws {
        let query = LyricsQuery(title: "24/7", artist: "Kehlani", durationSeconds: 182)
        let http = MockLyricsHTTPClient { req in
            let host = req.url?.host ?? ""
            if host == "api.deezer.com" {
                let search = #"{"data":[{"id":12345,"title":"24/7","duration":182,"artist":{"name":"Kehlani"}}]}"#
                return (Data(search.utf8), 200)
            }
            if host == "auth.deezer.com" {
                return (Data(#"{"jwt":"test-anon-jwt"}"#.utf8), 200)
            }
            let gql = """
            {
              "data": {
                "track": {
                  "lyrics": {
                    "synchronizedWordByWordLines": [
                      {
                        "start": 5000,
                        "words": [
                          {"start": 5000, "end": 5400, "word": "It's"},
                          {"start": 5400, "end": 5900, "word": "okay"},
                          {"start": 5900, "end": 6500, "word": "now"}
                        ]
                      }
                    ]
                  }
                }
              }
            }
            """
            return (Data(gql.utf8), 200)
        }

        let doc = try await DeezerLyricsProvider(http: http).fetchLyrics(for: query)
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.provider, "Deezer")
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.first?.text, "It's okay now")
        XCTAssertEqual(doc?.lines.first?.words.map(\.text), ["It's ", "okay ", "now"])
    }

    func testUnisonLyricsProviderParsesTTMLAndValidatesMetadata() async throws {
        let query = LyricsQuery(title: "24/7", artist: "Kehlani", durationSeconds: 182)
        let http = MockLyricsHTTPClient { _ in
            let json = #"{"success":true,"data":{"song":"24/7","artist":"Kehlani","format":"ttml","syncType":"wordsync","lyrics":"<tt><body><div><p begin=\"2.0s\" end=\"4.0s\"><span begin=\"2.0s\" end=\"3.0s\">All </span><span begin=\"3.0s\" end=\"4.0s\">day</span></p></div></body></tt>"}}"#
            return (Data(json.utf8), 200)
        }

        let doc = try await UnisonLyricsProvider(http: http).fetchLyrics(for: query)
        XCTAssertEqual(doc?.provider, "Unison")
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.first?.words.map(\.text), ["All ", "day"])

        // Mismatched song title must be rejected
        let wrongQuery = LyricsQuery(title: "Completely Different", artist: "Other", durationSeconds: 200)
        let rejected = try await UnisonLyricsProvider(http: http).fetchLyrics(for: wrongQuery)
        XCTAssertNil(rejected)
    }

    @MainActor
    func testLyricsServiceUpgradesLineSyncedPrimaryHitToWordSyncedFromConcurrentProvider() async {
        let suiteName = "rechord.test.lyrics.upgrade.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let lineDoc = LyricsDocument(
            provider: "BiniLyrics",
            syncMode: .lineSynced,
            lines: [LyricsLine(id: 0, startTime: 2.0, endTime: 6.0, text: "Line only")]
        )
        let wordDoc = LyricsDocument(
            provider: "Deezer",
            syncMode: .wordSynced,
            lines: [LyricsLine(
                id: 0,
                startTime: 2.0,
                endTime: 6.0,
                text: "Line only",
                words: [
                    LyricsWord(id: 0, startTime: 2.0, endTime: 4.0, text: "Line "),
                    LyricsWord(id: 1, startTime: 4.0, endTime: 6.0, text: "only"),
                ]
            )]
        )
        let plainFallback = LyricsDocument(
            provider: "LRCLIB",
            syncMode: .plain,
            lines: [LyricsLine(id: 0, text: "Plain")]
        )

        let pPrimary = MockLyricsProvider(name: "BiniLyrics", result: lineDoc, supportsWordSync: true)
        let pUpgrade = MockLyricsProvider(name: "Deezer", result: wordDoc, supportsWordSync: true)
        let pFallback = MockLyricsProvider(name: "LRCLIB", result: plainFallback, supportsWordSync: false)

        let service = LyricsService(
            providers: [pPrimary, pUpgrade, pFallback],
            cache: LyricsCache(cacheFileURL: nil),
            preferences: LyricsPreferencesStore(defaults: defaults)
        )

        let query = LyricsQuery(title: "24/7", artist: "Kehlani", durationSeconds: 182)
        await service.load(query: query)

        XCTAssertEqual(service.currentDocument?.provider, "Deezer")
        XCTAssertEqual(service.currentDocument?.syncMode, .wordSynced)
        XCTAssertEqual(pPrimary.callCount, 1)
        XCTAssertEqual(pUpgrade.callCount, 1)
        XCTAssertEqual(pFallback.callCount, 0)

        // When primary already returns wordSynced, secondary word-capable providers are skipped
        let pPrimaryWord = MockLyricsProvider(name: "BiniLyrics", result: wordDoc, supportsWordSync: true)
        let pSecondaryUnused = MockLyricsProvider(name: "LyricsPlus", result: wordDoc, supportsWordSync: true)
        let fastService = LyricsService(
            providers: [pPrimaryWord, pSecondaryUnused],
            cache: LyricsCache(cacheFileURL: nil),
            preferences: LyricsPreferencesStore(defaults: defaults)
        )
        await fastService.load(query: query)
        XCTAssertEqual(fastService.currentDocument?.syncMode, .wordSynced)
        XCTAssertEqual(pPrimaryWord.callCount, 1)
        XCTAssertEqual(pSecondaryUnused.callCount, 0)
    }

    func testLyricsPlusPrefersWordSyncedSyllabusOverLineSyncedAndRejectsErrorBooleans() {
        let query = LyricsQuery(title: "Stars Align", artist: "HOYO-MiX", durationSeconds: 231)

        // When both line-synced LRC and syllable-timed `lyrics` exist, word timings must win
        let combinedJSON = """
        {
          "syncedLyrics": "[00:01.00]Always you",
          "lyrics": [
            {
              "time": 1000,
              "duration": 2000,
              "syllabus": [
                {"time": 1000, "duration": 1000, "text": "Always "},
                {"time": 2000, "duration": 1000, "text": "you"}
              ]
            }
          ]
        }
        """
        let doc = LyricsPlusProvider.parseResponse(data: Data(combinedJSON.utf8), query: query)
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.first?.words.map(\.text), ["Always ", "you"])

        // Boolean `error: true` must be rejected
        let errorJSON = #"{"error":true,"lyrics":[]}"#
        XCTAssertNil(LyricsPlusProvider.parseResponse(data: Data(errorJSON.utf8), query: query))
    }

    func testDeezerRetriesOnceOnGraphQLTokenErrorAndInvalidatesCachedJWT() async throws {
        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() -> Int {
                lock.lock(); defer { lock.unlock() }
                value += 1
                return value
            }
            var current: Int {
                lock.lock(); defer { lock.unlock() }
                return value
            }
        }

        let query = LyricsQuery(title: "24/7", artist: "Kehlani", durationSeconds: 182)
        let authCalls = AtomicCounter()
        let pipeCalls = AtomicCounter()

        let http = MockLyricsHTTPClient { req in
            let host = req.url?.host ?? ""
            if host == "api.deezer.com" {
                return (Data(#"{"data":[{"id":12345,"title":"24/7","duration":182,"artist":{"name":"Kehlani"}}]}"#.utf8), 200)
            }
            if host == "auth.deezer.com" {
                let n = authCalls.increment()
                return (Data(#"{"jwt":"jwt-\#(n)"}"#.utf8), 200)
            }
            let p = pipeCalls.increment()
            if p == 1 {
                // Simulate expired JWT returned as HTTP 200 GraphQL error
                return (Data(#"{"errors":[{"message":"Unauthorized"}],"data":null}"#.utf8), 200)
            }
            let ok = #"{"data":{"track":{"lyrics":{"synchronizedWordByWordLines":[{"start":1000,"words":[{"start":1000,"end":1800,"word":"Hello"}]}]}}}}"#
            return (Data(ok.utf8), 200)
        }

        let doc = try await DeezerLyricsProvider(http: http).fetchLyrics(for: query)
        XCTAssertEqual(doc?.syncMode, .wordSynced)
        XCTAssertEqual(doc?.lines.first?.text, "Hello")
        XCTAssertEqual(authCalls.current, 2)
        XCTAssertEqual(pipeCalls.current, 2)
    }
}
