// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

// MARK: - Test Doubles (No Live Network)

@MainActor
private final class MockSpotifyShelfDataSource: SpotifyShelfDataSource {
    var likedResult: Result<[SpotifyTrackReference], Error> = .success([])
    var playlistsResult: Result<[SpotifyPlaylistSummary], Error> = .success([])
    var topResult: Result<[SpotifyTrackReference], Error> = .success([])
    var historyResult: Result<[SpotifyTrackReference], Error> = .success([])

    var likedCallCount = 0
    var playlistsCallCount = 0
    var topCallCount = 0
    var historyCallCount = 0

    func fetchLikedTracks() async throws -> [SpotifyTrackReference] {
        likedCallCount += 1
        return try likedResult.get()
    }

    func fetchPlaylists() async throws -> [SpotifyPlaylistSummary] {
        playlistsCallCount += 1
        return try playlistsResult.get()
    }

    func fetchTopTracks() async throws -> [SpotifyTrackReference] {
        topCallCount += 1
        return try topResult.get()
    }

    func fetchRecentlyPlayed() async throws -> [SpotifyTrackReference] {
        historyCallCount += 1
        return try historyResult.get()
    }
}

private final class MockYouTubeSearchProvider: YouTubeSearchProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: [Track]]
    private var queriedList: [String] = []

    init(responses: [String: [Track]] = [:]) {
        self.responses = responses
    }

    var recordedQueries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return queriedList
    }

    func searchSongs(query: String) async throws -> [Track] {
        lock.lock()
        queriedList.append(query)
        let result = responses[query] ?? []
        lock.unlock()
        return result
    }
}

@MainActor
private final class MockPlaybackSink: SpotifyPlaybackSink {
    var queue = PlaybackQueue()
    var playCalls: [[Track]] = []
    var radioCalls: [Track] = []

    var activeTracks: [Track] { queue.activeTracks }
    var currentIndex: Int? { queue.currentIndex }
    var currentTrack: Track? { queue.currentTrack }

    func play(tracks: [Track], startingAt index: Int) {
        playCalls.append(tracks)
        queue.setQueue(tracks, startAt: index)
    }

    func enqueueNext(_ track: Track) {
        queue.enqueueNext(track)
    }

    func removeFromQueue(at index: Int) {
        queue.remove(at: index)
    }

    func playOnlineTrackWithRadio(_ track: Track) {
        radioCalls.append(track)
        queue.setQueue([track], startAt: 0)
    }

    func advanceToNextTrack() {
        if let next = queue.nextTrackIndex(forAutoAdvance: true) {
            queue.select(index: next)
        }
    }
}

private func makeYouTubeTrack(
    videoId: String,
    title: String,
    artist: String = "Artist",
    duration: Double = 200
) -> Track {
    Track(
        relativePath: "ytm://\(videoId)",
        fileName: "\(videoId).m4a",
        format: .m4a,
        title: title,
        artist: artist,
        album: "YouTube Music",
        durationSeconds: duration,
        youtubeVideoId: videoId
    )
}

// MARK: - Unit Tests

final class SpotifyFrontScreenTests: XCTestCase {

    // MARK: 1. Shelf Loading, Caching & Independence

    @MainActor
    func testShelvesLoadIndependentlyAndCacheAcrossSession() async {
        let suiteName = "rechord.test.shelves.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockSpotifyShelfDataSource()
        mock.likedResult = .success([
            SpotifyTrackReference(id: "lk-1", title: "Midnight City", artist: "M83", durationSeconds: 243),
            SpotifyTrackReference(id: "lk-2", title: "Nights", artist: "Frank Ocean", durationSeconds: 307),
        ])
        mock.playlistsResult = .success([
            SpotifyPlaylistSummary(id: "pl-1", name: "Daily Mix 2", trackCount: 50, owner: "Spotify"),
            SpotifyPlaylistSummary(id: "pl-2", name: "Gym", trackCount: 20, owner: "Me"),
        ])
        mock.topResult = .failure(SpotifyAccountError.http(status: 403, message: "Forbidden"))
        mock.historyResult = .success([
            SpotifyTrackReference(id: "hi-1", title: "Dreams", artist: "Fleetwood Mac", durationSeconds: 257),
        ])

        let store = SpotifyFrontScreenStore(dataSource: mock, defaults: defaults)
        await store.loadAllIfNeeded(isConnected: true)

        // Independent loading: topSongs failed while liked, playlists, and history succeeded.
        XCTAssertEqual(store.likedSongsState.value?.count, 2)
        XCTAssertEqual(store.playlistsState.value?.count, 2)
        XCTAssertEqual(store.listeningHistoryState.value?.count, 1)
        XCTAssertEqual(store.topSongsState.errorMessage, "Couldn't load, tap to retry")

        // In-memory session cache: second call does not re-fetch already-loaded shelves.
        await store.loadAllIfNeeded(isConnected: true)
        XCTAssertEqual(mock.likedCallCount, 1)
        XCTAssertEqual(mock.playlistsCallCount, 1)
        XCTAssertEqual(mock.historyCallCount, 1)
        // Failed shelf is allowed to retry on reload.
        XCTAssertEqual(mock.topCallCount, 2)

        // Retry after recovery succeeds cleanly.
        mock.topResult = .success([
            SpotifyTrackReference(id: "tp-1", title: "Digital Love", artist: "Daft Punk", durationSeconds: 301),
        ])
        await store.loadTopSongs(force: true)
        XCTAssertEqual(store.topSongsState.value?.count, 1)

        // Disconnect clears session cache.
        await store.loadAllIfNeeded(isConnected: false)
        XCTAssertEqual(store.likedSongsState, .idle)
        XCTAssertEqual(store.playlistsState, .idle)
    }

    // MARK: 2. Home Source Switch & Mixed Interleaving

    @MainActor
    func testHomeSourceDefaultsAndPersistence() {
        let suiteName = "rechord.test.source.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SpotifyFrontScreenStore(dataSource: MockSpotifyShelfDataSource(), defaults: defaults)

        // Default = Spotify when connected, YouTube Music when not connected.
        XCTAssertEqual(store.effectiveHomeSource(isConnected: false), .youtubeMusic)
        XCTAssertEqual(store.effectiveHomeSource(isConnected: true), .spotify)

        // Remember last choice in UserDefaults.
        store.setHomeSource(.mixed)
        XCTAssertEqual(store.effectiveHomeSource(isConnected: true), .mixed)
        XCTAssertEqual(store.effectiveHomeSource(isConnected: false), .youtubeMusic)

        // Reloading a new store reads persisted choice.
        let reloaded = SpotifyFrontScreenStore(dataSource: MockSpotifyShelfDataSource(), defaults: defaults)
        XCTAssertEqual(reloaded.effectiveHomeSource(isConnected: true), .mixed)
    }

    func testMixedInterleavingStartsWithSpotify() {
        let spotifyShelves: [SpotifyShelfKind] = [.likedSongs, .yourPlaylists, .yourTopSongs]
        let youtubeIds = ["yt-1", "yt-2"]

        let slots = SpotifyFrontScreenStore.interleave(
            spotifyShelves: spotifyShelves,
            youtubeShelfIds: youtubeIds
        )
        XCTAssertEqual(slots, [
            .spotify(.likedSongs),
            .youtube("yt-1"),
            .spotify(.yourPlaylists),
            .youtube("yt-2"),
            .spotify(.yourTopSongs),
        ])
    }

    // MARK: 3. "Made for you" Name Matching

    @MainActor
    func testMadeForYouMixNameMatchingAndVisibility() async {
        let suiteName = "rechord.test.mixes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(SpotifyMixMatcher.isMadeForYouMixName("Daily Mix 1"))
        XCTAssertTrue(SpotifyMixMatcher.isMadeForYouMixName("daily mix 6"))
        XCTAssertTrue(SpotifyMixMatcher.isMadeForYouMixName("  DISCOVER WEEKLY "))
        XCTAssertTrue(SpotifyMixMatcher.isMadeForYouMixName("Release Radar"))
        XCTAssertTrue(SpotifyMixMatcher.isMadeForYouMixName("on repeat"))
        XCTAssertTrue(SpotifyMixMatcher.isMadeForYouMixName("Repeat Rewind"))
        XCTAssertFalse(SpotifyMixMatcher.isMadeForYouMixName("Daily Mix 7"))
        XCTAssertFalse(SpotifyMixMatcher.isMadeForYouMixName("My Daily Mixtape"))
        XCTAssertFalse(SpotifyMixMatcher.isMadeForYouMixName("Discover Weekly Archive"))

        // Shelf hidden when no playlists match
        let mock = MockSpotifyShelfDataSource()
        mock.playlistsResult = .success([
            SpotifyPlaylistSummary(id: "p1", name: "Road Trip", trackCount: 25),
        ])
        let store = SpotifyFrontScreenStore(dataSource: mock, defaults: defaults)
        await store.loadPlaylists(force: true)
        XCTAssertTrue(store.madeForYouPlaylists.isEmpty)
        XCTAssertEqual(
            store.visibleSpotifyShelves,
            [.likedSongs, .yourPlaylists, .yourTopSongs, .listeningHistory]
        )

        // Shelf appears right after Your Playlists when a mix matches
        mock.playlistsResult = .success([
            SpotifyPlaylistSummary(id: "p1", name: "Road Trip", trackCount: 25),
            SpotifyPlaylistSummary(id: "p2", name: "discover weekly", trackCount: 30),
            SpotifyPlaylistSummary(id: "p3", name: "On Repeat", trackCount: 30),
        ])
        await store.loadPlaylists(force: true)
        XCTAssertEqual(store.madeForYouPlaylists.map(\.id), ["p2", "p3"])
        XCTAssertEqual(
            store.visibleSpotifyShelves,
            [.likedSongs, .yourPlaylists, .madeForYou, .yourTopSongs, .listeningHistory]
        )
    }

    // MARK: 4. SpotifyMatchCache (Memory + Disk + Size Cap)

    func testMatchCachePersistsAndEnforcesCaps() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("cache.json")

        let cache = SpotifyMatchCache(cacheFileURL: fileURL, maxEntries: 2, maxBytes: 4_096)
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 2_000)
        let t2 = Date(timeIntervalSince1970: 3_000)

        cache.store(SpotifyMatchedTrackEntry(spotifyTrackId: "sp-1", videoId: "vid1", title: "One", artist: "A", cachedAt: t0))
        cache.store(SpotifyMatchedTrackEntry(spotifyTrackId: "sp-2", videoId: "vid2", title: "Two", artist: "B", cachedAt: t1))
        cache.store(SpotifyMatchedTrackEntry(spotifyTrackId: "sp-3", videoId: "vid3", title: "Three", artist: "C", cachedAt: t2))

        // Oldest entry ("sp-1") evicted by maxEntries == 2
        XCTAssertEqual(cache.count, 2)
        XCTAssertNil(cache.videoId(for: "sp-1"))
        XCTAssertEqual(cache.videoId(for: "sp-2"), "vid2")
        XCTAssertEqual(cache.videoId(for: "sp-3"), "vid3")

        // Reloading from disk recovers the cached entries
        let reloaded = SpotifyMatchCache(cacheFileURL: fileURL, maxEntries: 10, maxBytes: 4_096)
        XCTAssertEqual(reloaded.videoId(for: "sp-2"), "vid2")
        XCTAssertEqual(reloaded.videoId(for: "sp-3"), "vid3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: 5. Duration-Based & Variant-Avoiding Result Picking

    func testMatcherPrefersDurationWithinThreeSecondsAndAvoidsVariants() async {
        let ref = SpotifyTrackReference(
            id: "sp-track-1",
            title: "Blinding Lights",
            artist: "The Weeknd",
            durationSeconds: 200
        )

        let candidates = [
            makeYouTubeTrack(videoId: "vid-live", title: "Blinding Lights (Live)", artist: "The Weeknd", duration: 201),
            makeYouTubeTrack(videoId: "vid-sped", title: "Blinding Lights (Sped Up)", artist: "The Weeknd", duration: 170),
            makeYouTubeTrack(videoId: "vid-remix", title: "Blinding Lights Remix", artist: "The Weeknd", duration: 200),
            makeYouTubeTrack(videoId: "vid-long", title: "Blinding Lights", artist: "The Weeknd", duration: 260),
            makeYouTubeTrack(videoId: "vid-exact", title: "Blinding Lights", artist: "The Weeknd", duration: 202),
        ]

        let picked = SpotifyTrackMatcher.pickBestCandidate(for: ref, from: candidates)
        XCTAssertEqual(picked?.youtubeVideoId, "vid-exact")

        // Allows "Live" when the Spotify title itself asks for Live
        let liveRef = SpotifyTrackReference(
            id: "sp-live-1",
            title: "Hotel California (Live)",
            artist: "Eagles",
            durationSeconds: 432
        )
        let liveCandidates = [
            makeYouTubeTrack(videoId: "vid-studio", title: "Hotel California", artist: "Eagles", duration: 391),
            makeYouTubeTrack(videoId: "vid-live-ok", title: "Hotel California (Live)", artist: "Eagles", duration: 431),
        ]
        let pickedLive = SpotifyTrackMatcher.pickBestCandidate(for: liveRef, from: liveCandidates)
        XCTAssertEqual(pickedLive?.youtubeVideoId, "vid-live-ok")

        // Word-boundary check: "live" does not falsely match "Alive"
        XCTAssertFalse(SpotifyTrackMatcher.containsVariantKeyword("live", in: "Stayin' Alive"))
        XCTAssertTrue(SpotifyTrackMatcher.containsVariantKeyword("live", in: "Stayin' Alive (Live)"))

        // Cache hit avoids redundant YouTube search
        let cache = SpotifyMatchCache(cacheFileURL: nil)
        let provider = MockYouTubeSearchProvider(responses: [ref.searchQuery: candidates])
        let matcher = SpotifyTrackMatcher(cache: cache, searchProvider: provider)

        let first = await matcher.match(ref)
        let second = await matcher.match(ref)
        XCTAssertEqual(first?.youtubeVideoId, "vid-exact")
        XCTAssertEqual(second?.youtubeVideoId, "vid-exact")
        XCTAssertEqual(provider.recordedQueries.count, 1)
    }

    // MARK: 6. Queue Pre-Matching Order, Skipping Unavailable & Explicit Radio

    @MainActor
    func testQueueCoordinatorOrdersPrematchingAndSkipsUnavailable() async {
        let tA = SpotifyTrackReference(id: "id-A", title: "Track A", artist: "Band", durationSeconds: 180)
        let tB = SpotifyTrackReference(id: "id-B", title: "Track B", artist: "Band", durationSeconds: 190)
        let tC = SpotifyTrackReference(id: "id-C", title: "Track C", artist: "Band", durationSeconds: 200)
        let tD = SpotifyTrackReference(id: "id-D", title: "Track D", artist: "Band", durationSeconds: 210)
        let tE = SpotifyTrackReference(id: "id-E", title: "Track E", artist: "Band", durationSeconds: 220)

        // Track B has NO YouTube match (unavailable).
        let provider = MockYouTubeSearchProvider(responses: [
            tA.searchQuery: [makeYouTubeTrack(videoId: "vidA", title: "Track A", artist: "Band", duration: 180)],
            tB.searchQuery: [],
            tC.searchQuery: [makeYouTubeTrack(videoId: "vidC", title: "Track C", artist: "Band", duration: 200)],
            tD.searchQuery: [makeYouTubeTrack(videoId: "vidD", title: "Track D", artist: "Band", duration: 210)],
            tE.searchQuery: [makeYouTubeTrack(videoId: "vidE", title: "Track E", artist: "Band", duration: 220)],
        ])
        let matcher = SpotifyTrackMatcher(cache: SpotifyMatchCache(cacheFileURL: nil), searchProvider: provider)
        let coordinator = SpotifyQueueCoordinator(matcher: matcher, prematchLookahead: 2)
        let sink = MockPlaybackSink()

        await coordinator.playList([tA, tB, tC, tD, tE], startingAt: 0, shuffle: false, sink: sink)

        // 1. Never falls back to YouTube radio automatically
        XCTAssertTrue(sink.radioCalls.isEmpty)
        // 2. Track B is marked unavailable and skipped; queue has [A, C, D] in exact order (lookahead = 2)
        XCTAssertTrue(coordinator.isUnavailable("id-B"))
        XCTAssertEqual(sink.activeTracks.compactMap(\.youtubeVideoId), ["vidA", "vidC", "vidD"])
        // 3. Track E was NOT matched yet (only next 2 pre-matched)
        XCTAssertFalse(provider.recordedQueries.contains(tE.searchQuery))

        // 4. Advancing playback to Track C triggers pre-matching Track E in exact order -> [A, C, D, E]
        sink.advanceToNextTrack()
        XCTAssertEqual(sink.currentTrack?.youtubeVideoId, "vidC")
        await coordinator.prematchAheadIfNeeded(sink: sink)
        XCTAssertEqual(sink.activeTracks.compactMap(\.youtubeVideoId), ["vidA", "vidC", "vidD", "vidE"])

        // 5. Explicit "Start radio" uses playOnlineTrackWithRadio
        await coordinator.startRadio(for: tA, sink: sink)
        XCTAssertEqual(sink.radioCalls.map(\.youtubeVideoId), ["vidA"])
    }

    @MainActor
    func testSpotifyCoordinatorPrematchDoesNotRaceWithHandleCurrentTrackChanged() async {
        let t1 = SpotifyTrackReference(id: "race-1", title: "Alpha", artist: "Artist", durationSeconds: 180)
        let t2 = SpotifyTrackReference(id: "race-2", title: "Beta", artist: "Artist", durationSeconds: 185)
        let t3 = SpotifyTrackReference(id: "race-3", title: "Gamma", artist: "Artist", durationSeconds: 190)

        let provider = MockYouTubeSearchProvider(responses: [
            t1.searchQuery: [makeYouTubeTrack(videoId: "v1", title: "Alpha", artist: "Artist", duration: 180)],
            t2.searchQuery: [makeYouTubeTrack(videoId: "v2", title: "Beta", artist: "Artist", duration: 185)],
            t3.searchQuery: [makeYouTubeTrack(videoId: "v3", title: "Gamma", artist: "Artist", duration: 190)],
        ])
        let matcher = SpotifyTrackMatcher(cache: SpotifyMatchCache(cacheFileURL: nil), searchProvider: provider)
        let coordinator = SpotifyQueueCoordinator(matcher: matcher, prematchLookahead: 2)
        let sink = MockPlaybackSink()

        // Fire handleCurrentTrackChanged concurrently while playList runs (simulating SwiftUI .onChange).
        async let playTask: Void = coordinator.playList([t1, t2, t3], startingAt: 0, shuffle: false, sink: sink)
        await Task.yield()
        coordinator.handleCurrentTrackChanged(sink.currentTrack, sink: sink)
        await playTask

        // Queue must contain all 3 tracks in exact order with no duplicates or dropped tracks.
        XCTAssertEqual(sink.activeTracks.compactMap(\.youtubeVideoId), ["v1", "v2", "v3"])
    }

    // MARK: 7. HTTP 429 Cooldown & YouTube SAPISID1P/3P Auth Headers

    @MainActor
    func testSpotify429EnforcesCooldownAndRecoversAfterExpiry() async {
        let suiteName = "rechord.test.429.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockSpotifyShelfDataSource()
        mock.topResult = .failure(SpotifyAccountError.http(status: 429, message: "retry-after=30"))

        let store = SpotifyFrontScreenStore(dataSource: mock, defaults: defaults, rateLimitCooldownSeconds: 60)
        let t0 = Date(timeIntervalSince1970: 1_000)

        await store.loadTopSongs(force: false, now: t0)
        XCTAssertEqual(mock.topCallCount, 1)
        XCTAssertTrue(store.isRateLimited(.yourTopSongs, now: t0.addingTimeInterval(10)))
        XCTAssertEqual(store.topSongsState.errorMessage, "Spotify Web API rate-limited (429)")

        // Retry within 30s Retry-After window is suppressed (prevents hammering 429)
        await store.loadTopSongs(force: true, now: t0.addingTimeInterval(15))
        XCTAssertEqual(mock.topCallCount, 1)

        // After 30s Retry-After expires, retry proceeds and recovers
        mock.topResult = .success([
            SpotifyTrackReference(id: "tp-1", title: "Recovered", artist: "Artist", durationSeconds: 180),
        ])
        await store.loadTopSongs(force: true, now: t0.addingTimeInterval(35))
        XCTAssertEqual(mock.topCallCount, 2)
        XCTAssertFalse(store.isRateLimited(.yourTopSongs, now: t0.addingTimeInterval(35)))
        XCTAssertEqual(store.topSongsState.value?.count, 1)
    }

    func testYouTubeAuthGeneratesCombinedSAPISID1PAnd3PHeaders() {
        // Simulates legacy Keychain credentials where `sapisid` held __Secure-3PAPISID
        // while `cookieHeader` holds distinct SAPISID, __Secure-1PAPISID, and __Secure-3PAPISID values.
        let creds = YouTubeAuthCredentials(
            cookieHeader: "SAPISID=base_val; __Secure-1PAPISID=onep_val; __Secure-3PAPISID=threep_val",
            sapisid: "threep_val"
        )
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let header = creds.authorizationHeader(origin: "https://www.youtube.com", now: fixedNow)

        XCTAssertEqual(creds.authSchemeSummary, "SAPISIDHASH+1P+3P")
        XCTAssertTrue(header.contains("SAPISIDHASH 1700000000_"))
        XCTAssertTrue(header.contains("SAPISID1PHASH 1700000000_"))
        XCTAssertTrue(header.contains("SAPISID3PHASH 1700000000_"))

        // Verify SAPISIDHASH used `base_val` (SAPISID), NOT `threep_val` (__Secure-3PAPISID)
        let parts = header.split(separator: " ").map(String.init)
        XCTAssertEqual(parts.count, 6)
        XCTAssertNotEqual(parts[1], parts[5], "SAPISIDHASH must hash SAPISID, distinct from SAPISID3PHASH")
    }

    // MARK: 8. B4 Second-Chance Video Matcher & 24h Negative Match Cache

    func testSecondChanceMatcherAcceptsStrictRemixAndRejectsUnwantedVariants() {
        let ref = SpotifyTrackReference(id: "sp-remix", title: "Midnight Drive (Fan Remix)", artist: "Nova", durationSeconds: 200)
        let reaction = makeYouTubeTrack(videoId: "bad1", title: "Midnight Drive (Fan Remix) Reaction", artist: "Reactor", duration: 200)
        let loopVid = makeYouTubeTrack(videoId: "bad2", title: "Midnight Drive 1 Hour Loop", artist: "Nova", duration: 200)
        let wrongDur = makeYouTubeTrack(videoId: "bad3", title: "Midnight Drive (Fan Remix)", artist: "Nova", duration: 215)
        let valid = makeYouTubeTrack(videoId: "good1", title: "Nova - Midnight Drive (Fan Remix)", artist: "Nova", duration: 202)

        let picked = SpotifyTrackMatcher.pickStrictSecondChanceCandidate(
            for: ref,
            from: [reaction, loopVid, wrongDur, valid]
        )
        XCTAssertEqual(picked?.youtubeVideoId, "good1")

        // When Spotify title itself asks for "Slowed", a slowed video is allowed.
        let slowedRef = SpotifyTrackReference(id: "sp-slowed", title: "Midnight Drive (Slowed)", artist: "Nova", durationSeconds: 230)
        let slowedCandidate = makeYouTubeTrack(videoId: "slow1", title: "Midnight Drive (Slowed)", artist: "Nova", duration: 231)
        let pickedSlowed = SpotifyTrackMatcher.pickStrictSecondChanceCandidate(for: slowedRef, from: [slowedCandidate])
        XCTAssertEqual(pickedSlowed?.youtubeVideoId, "slow1")

        // When Spotify title does NOT ask for "Slowed", slowed candidate is rejected.
        let cleanRef = SpotifyTrackReference(id: "sp-clean", title: "Midnight Drive", artist: "Nova", durationSeconds: 230)
        XCTAssertNil(SpotifyTrackMatcher.pickStrictSecondChanceCandidate(for: cleanRef, from: [slowedCandidate]))
    }

    func testNegativeMatchCacheExpiresAfter24Hours() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-neg-match-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("match-cache.json")

        let cache = SpotifyMatchCache(cacheFileURL: fileURL, negativeTTLSeconds: 24 * 3600)
        let t0 = Date(timeIntervalSince1970: 50_000)

        cache.storeNegative(spotifyTrackId: "missing-1", now: t0)
        XCTAssertEqual(cache.lookup(for: "missing-1", now: t0.addingTimeInterval(3600)), .negativeHit)

        // Reloaded from disk still remembers negative entry within 24h
        let reloaded = SpotifyMatchCache(cacheFileURL: fileURL, negativeTTLSeconds: 24 * 3600)
        XCTAssertEqual(reloaded.lookup(for: "missing-1", now: t0.addingTimeInterval(1000)), .negativeHit)

        // Expires after 24h
        XCTAssertEqual(reloaded.lookup(for: "missing-1", now: t0.addingTimeInterval(24 * 3600 + 5)), .miss)
    }
}
