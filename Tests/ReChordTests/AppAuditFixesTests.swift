// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

private final class MockHomeShelvesURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (Int, Data))?

    static func install(_ block: @escaping (URLRequest) throws -> (Int, Data)) {
        lock.lock()
        handler = block
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (status, data) = try currentHandler(request)
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class AppAuditFixesTests: XCTestCase {

    // MARK: - NEW-03 / BUG-31: VoiceOver Seeking in ReChordThinSlider

    func testThinSliderAccessibilityAdjustmentFiresEditingLifecycleAndClamps() {
        var events: [String] = []
        var value = 50.0

        ReChordThinSlider.applyAccessibilityAdjustment(
            current: value,
            in: 0...200,
            increment: true,
            setValue: { newValue in
                value = newValue
                events.append("set:\(Int(newValue))")
            },
            onEditingChanged: { editing in
                events.append("edit:\(editing)")
            }
        )

        XCTAssertEqual(value, 60.0, accuracy: 0.001)
        XCTAssertEqual(events, ["edit:true", "set:60", "edit:false"])

        // Clamps cleanly at upper and lower bounds.
        XCTAssertEqual(ReChordThinSlider.adjustedValue(current: 198, in: 0...200, increment: true), 200.0, accuracy: 0.001)
        XCTAssertEqual(ReChordThinSlider.adjustedValue(current: 3, in: 0...200, increment: false), 0.0, accuracy: 0.001)
    }

    // MARK: - NEW-04: Tiered Artwork URL Resolution

    func testArtworkURLResolverRespectsThumbnailCardAndHeroTiers() throws {
        // Google / YouTube Music CDN
        let ytm = try XCTUnwrap(URL(string: "https://lh3.googleusercontent.com/cover123=w120-h120-l90-rj"))
        XCTAssertEqual(
            ArtworkURLResolver.resolvedURL(from: ytm, tier: .thumbnail).absoluteString,
            "https://lh3.googleusercontent.com/cover123=w256-h256-l90-rj"
        )
        XCTAssertEqual(
            ArtworkURLResolver.resolvedURL(from: ytm, tier: .card).absoluteString,
            "https://lh3.googleusercontent.com/cover123=w544-h544-l90-rj"
        )
        XCTAssertEqual(
            ArtworkURLResolver.resolvedURL(from: ytm, tier: .hero).absoluteString,
            "https://lh3.googleusercontent.com/cover123=s0"
        )
        XCTAssertEqual(
            ArtworkURLResolver.highResURL(from: ytm).absoluteString,
            "https://lh3.googleusercontent.com/cover123=s0"
        )

        // Spotify CDN
        let spotify = try XCTUnwrap(URL(string: "https://i.scdn.co/image/ab67616d00004851abcdef123456"))
        XCTAssertTrue(ArtworkURLResolver.resolvedURL(from: spotify, tier: .thumbnail).absoluteString.contains("ab67616d00001e02"))
        XCTAssertTrue(ArtworkURLResolver.resolvedURL(from: spotify, tier: .hero).absoluteString.contains("ab67616d0000b273"))

        let mosaic = try XCTUnwrap(URL(string: "https://mosaic.scdn.co/60/abc"))
        XCTAssertEqual(ArtworkURLResolver.resolvedURL(from: mosaic, tier: .thumbnail).absoluteString, "https://mosaic.scdn.co/300/abc")
        XCTAssertEqual(ArtworkURLResolver.resolvedURL(from: mosaic, tier: .card).absoluteString, "https://mosaic.scdn.co/640/abc")

        // YouTube thumbnails
        let ytImg = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/abc123/hqdefault.jpg?sqp=123"))
        XCTAssertEqual(ArtworkURLResolver.resolvedURL(from: ytImg, tier: .thumbnail).absoluteString, "https://i.ytimg.com/vi/abc123/mqdefault.jpg")
        XCTAssertEqual(ArtworkURLResolver.resolvedURL(from: ytImg, tier: .card).absoluteString, "https://i.ytimg.com/vi/abc123/hqdefault.jpg")
        XCTAssertEqual(ArtworkURLResolver.resolvedURL(from: ytImg, tier: .hero).absoluteString, "https://i.ytimg.com/vi/abc123/maxresdefault.jpg")
    }

    // MARK: - BUG-25: Coalesced & Cached Home Shelves Across Home / Explore / Radio

    func testFetchHomeShelvesCoalescesConcurrentCallsCachesWithinTTLAndHonorsForceRefresh() async throws {
        let counter = AtomicCounter()
        let shelfJSON: [String: Any] = [
            "contents": [
                "musicShelfRenderer": [
                    "title": ["runs": [["text": "Quick Picks"]]],
                    "contents": [
                        [
                            "musicResponsiveListItemRenderer": [
                                "playlistItemData": ["videoId": "shelfVid1"],
                                "flexColumns": [
                                    [
                                        "musicResponsiveListItemFlexColumnRenderer": [
                                            "text": ["runs": [["text": "Cached Track"]]]
                                        ]
                                    ],
                                    [
                                        "musicResponsiveListItemFlexColumnRenderer": [
                                            "text": ["runs": [["text": "Artist A"]]]
                                        ]
                                    ],
                                ],
                            ]
                        ]
                    ],
                ]
            ]
        ]
        let payload = try JSONSerialization.data(withJSONObject: shelfJSON)

        MockHomeShelvesURLProtocol.install { _ in
            _ = counter.increment()
            // Brief delay so concurrent cold-launch callers overlap in flight.
            Thread.sleep(forTimeInterval: 0.05)
            return (200, payload)
        }
        defer { MockHomeShelvesURLProtocol.reset() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockHomeShelvesURLProtocol.self]
        let client = YouTubeMusicClient(session: URLSession(configuration: cfg))

        // Simulate HomeFeedView + ExploreCatalogView calling fetchHomeShelves concurrently on cold launch.
        async let homeCall = client.fetchHomeShelves()
        async let exploreCall = client.fetchHomeShelves()
        let (homeShelves, exploreShelves) = try await (homeCall, exploreCall)

        XCTAssertEqual(homeShelves.count, 1)
        XCTAssertEqual(exploreShelves.count, 1)
        XCTAssertEqual(counter.value, 1, "Concurrent cold-launch callers must coalesce into one HTTP request")

        // Subsequent RadioMixesView call hits the 5-minute TTL memory cache.
        let radioShelves = try await client.fetchHomeShelves()
        XCTAssertEqual(radioShelves.count, 1)
        XCTAssertEqual(counter.value, 1, "Subsequent caller within TTL must use cached shelves")

        // Pull-to-refresh (`forceRefresh: true`) bypasses cache.
        let refreshed = try await client.fetchHomeShelves(forceRefresh: true)
        XCTAssertEqual(refreshed.count, 1)
        XCTAssertEqual(counter.value, 2)

        // Clearing cache invalidates stored shelves.
        client.clearHomeShelvesCache()
        _ = try await client.fetchHomeShelves()
        XCTAssertEqual(counter.value, 3)
    }

    // MARK: - BUG-29: Play In Order & True Random Shuffle (Never Pinning Index 0)

    func testPlayShuffledDoesNotAlwaysPinIndexZeroAndPlayInOrderDisablesShuffle() {
        let tracks = (0..<20).map { idx in
            Track(
                relativePath: "local/\(idx).flac",
                fileName: "\(idx).flac",
                format: .flac,
                title: "Track \(idx)",
                artist: "Artist",
                album: "Album",
                durationSeconds: 180
            )
        }

        var queue = PlaybackQueue()
        var distinctFirstIds: Set<UUID> = []
        for _ in 0..<12 {
            queue.setShuffledQueue(tracks)
            XCTAssertTrue(queue.isShuffled)
            XCTAssertEqual(queue.currentIndex, 0)
            if let firstId = queue.currentTrack?.id {
                distinctFirstIds.insert(firstId)
            }
        }
        // With 20 tracks across 12 shuffles, probability of picking index 0 every time is (1/20)^12 ≈ 2e-16.
        XCTAssertGreaterThan(distinctFirstIds.count, 1, "playShuffled must not pin index 0")

        // Play in order explicitly turns shuffle OFF and restores natural track order.
        queue.setOrderedQueue(tracks, startAt: 0)
        XCTAssertFalse(queue.isShuffled)
        XCTAssertEqual(queue.activeTracks.map(\.title), tracks.map(\.title))
        XCTAssertEqual(queue.currentTrack?.title, "Track 0")
    }
}
