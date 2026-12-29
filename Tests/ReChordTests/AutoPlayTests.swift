// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

// MARK: - Offline Mock URLProtocol for InnerTube /next Tests

private final class MockRadioURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest, Data?) throws -> (Int, Data))?

    static func install(_ block: @escaping (URLRequest, Data?) throws -> (Int, Data)) {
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
        let bodyData: Data? = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        do {
            let (status, data) = try currentHandler(request, bodyData)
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

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class MockSpotifySearchForAutoPlay: YouTubeSearchProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let responses: [String: [Track]]
    private var queries: [String] = []

    init(responses: [String: [Track]]) {
        self.responses = responses
    }

    var recordedQueries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return queries
    }

    func searchSongs(query: String) async throws -> [Track] {
        lock.lock()
        queries.append(query)
        let result = responses[query] ?? []
        lock.unlock()
        return result
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

// MARK: - AutoPlay Unit Tests

final class AutoPlayTests: XCTestCase {

    private func makeOnlineTrack(
        videoId: String,
        title: String,
        artist: String = "Artist",
        album: String = "Album"
    ) -> Track {
        Track(
            relativePath: "ytm://\(videoId)",
            fileName: "\(videoId).m4a",
            format: .m4a,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: 180,
            youtubeVideoId: videoId
        )
    }

    @MainActor
    private func makeIsolatedController(
        defaults: UserDefaults,
        tempDir: URL,
        radioFetcher: (@Sendable (_ videoId: String, _ mode: String, _ seedArtist: String?) async throws -> [Track])? = nil
    ) -> PlaybackController {
        let store = LibraryStore(storageRoot: tempDir.appendingPathComponent("lib", isDirectory: true))
        let cache = AudioDiskCache(
            directory: tempDir.appendingPathComponent("cache", isDirectory: true),
            userDefaults: defaults
        )
        return PlaybackController(
            libraryStore: store,
            youtubeClient: YouTubeMusicClient(),
            userDefaults: defaults,
            audioDiskCache: cache,
            radioFetcher: radioFetcher,
            streamResolver: { _ in throw CancellationError() },
            radioRetryDelayNanoseconds: 0
        )
    }

    // MARK: - Bug 1: Direct onCurrentTrackChanged Callback Without SwiftUI

    @MainActor
    func testOnCurrentTrackChangedFiresWithoutSwiftUIAndDrivesSpotifyLookahead() async throws {
        let suite = "rechord.test.autoplay.callback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-autoplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let controller = makeIsolatedController(defaults: defaults, tempDir: tempDir)
        defer { controller.stop() }

        let refs = (1...5).map { idx in
            SpotifyTrackReference(id: "sp-\(idx)", title: "Song \(idx)", artist: "Band", durationSeconds: 180)
        }
        var searchMap: [String: [Track]] = [:]
        for (idx, ref) in refs.enumerated() {
            searchMap[ref.searchQuery] = [
                makeOnlineTrack(videoId: "vid\(idx + 1)", title: ref.title, artist: ref.artist)
            ]
        }

        let searchProvider = MockSpotifySearchForAutoPlay(responses: searchMap)
        let matcher = SpotifyTrackMatcher(cache: SpotifyMatchCache(cacheFileURL: nil), searchProvider: searchProvider)
        let coordinator = SpotifyQueueCoordinator(matcher: matcher, prematchLookahead: 2)

        var notifiedIds: [String?] = []
        controller.onCurrentTrackChanged = { [weak controller] track in
            notifiedIds.append(track?.youtubeVideoId)
            if let controller {
                coordinator.handleCurrentTrackChanged(track, sink: PlaybackControllerSink(playback: controller))
            }
        }

        await coordinator.playList(refs, startingAt: 0, shuffle: false, sink: PlaybackControllerSink(playback: controller))
        // Initially queued: [vid1, vid2, vid3]
        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["vid1", "vid2", "vid3"])
        XCTAssertEqual(notifiedIds, ["vid1"])

        // Advance directly via PlaybackController (simulating lock-screen / background EOF)
        controller.handleOnlineTrackEnded()
        XCTAssertEqual(controller.currentTrack?.youtubeVideoId, "vid2")
        XCTAssertEqual(notifiedIds, ["vid1", "vid2"])

        // Wait briefly for the lookahead Task launched by onCurrentTrackChanged to match vid4.
        for _ in 0..<20 where controller.queue.activeTracks.count < 4 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["vid1", "vid2", "vid3", "vid4"])

        // Stop fires nil notification once.
        controller.stop()
        XCTAssertEqual(notifiedIds, ["vid1", "vid2", nil])
    }

    // MARK: - Bug 3: Live AutoPlay Toggle OFF/ON & Mode Refresh + Section Plan

    @MainActor
    func testAutoplayToggleOffRemovesAutoAddedAndToggleOnAndModeRefreshReseed() async throws {
        let suite = "rechord.test.autoplay.toggle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-autoplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
        }

        defaults.set(true, forKey: "rechord.queue.autoplayEnabled")
        defaults.set("familiar", forKey: "rechord.queue.autoplayMode")

        let calls = LockedBox<[(videoId: String, mode: String, seedArtist: String?)]>([])
        let controller = makeIsolatedController(defaults: defaults, tempDir: tempDir) { videoId, mode, seedArtist in
            calls.withLock { $0.append((videoId, mode, seedArtist)) }
            if mode == "discovery" {
                return [
                    Track(relativePath: "ytm://d1", fileName: "d1.m4a", format: .m4a, title: "Disc 1", artist: "New Artist", album: "A", durationSeconds: 180, youtubeVideoId: "d1"),
                    Track(relativePath: "ytm://d2", fileName: "d2.m4a", format: .m4a, title: "Disc 2", artist: "Other Artist", album: "B", durationSeconds: 180, youtubeVideoId: "d2"),
                ]
            }
            return [
                Track(relativePath: "ytm://f1", fileName: "f1.m4a", format: .m4a, title: "Fam 1", artist: "Seed Artist", album: "Same Album", durationSeconds: 180, youtubeVideoId: "f1"),
                Track(relativePath: "ytm://f2", fileName: "f2.m4a", format: .m4a, title: "Fam 2", artist: "Artist B", album: "Other Album", durationSeconds: 180, youtubeVideoId: "f2"),
            ]
        }
        defer { controller.stop() }

        let seed = makeOnlineTrack(videoId: "seed1", title: "Seed", artist: "Seed Artist", album: "Same Album")
        controller.playOnlineTrackWithRadio(seed)
        await controller.awaitPendingRadioTaskForTesting()

        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["seed1", "f1", "f2"])
        XCTAssertEqual(controller.autoAddedTrackIds.count, 2)

        // QueueSectionPlan with explicit autoAddedTrackIds classifies even same-album radio tracks as AutoPlay.
        let userPick = makeOnlineTrack(videoId: "user1", title: "User Pick", artist: "User Artist", album: "Diff Album")
        controller.enqueueNext(userPick)
        let plan = QueueSectionPlan.build(
            queue: controller.queue,
            userQueuedIds: [userPick.id],
            autoplayEnabled: true,
            contextTitle: "Radio",
            autoAddedTrackIds: controller.autoAddedTrackIds
        )
        XCTAssertEqual(plan.nextInQueue.map(\.track.youtubeVideoId), ["user1"])
        XCTAssertEqual(plan.autoPlay.map(\.track.youtubeVideoId), ["f1", "f2"])
        XCTAssertTrue(plan.nextFromContext.isEmpty)

        // Switch mode Familiar -> Discovery: replaces auto-added tracks, preserves user pick, forwards seedArtist.
        defaults.set("discovery", forKey: "rechord.queue.autoplayMode")
        controller.handleAutoplayModeChanged("discovery")
        await controller.awaitPendingRadioTaskForTesting()

        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["seed1", "user1", "d1", "d2"])
        let lastCall = calls.withLock { $0.last }
        XCTAssertEqual(lastCall?.mode, "discovery")
        XCTAssertEqual(lastCall?.seedArtist, "Seed Artist")

        // Toggle AutoPlay OFF: removes only auto-added tracks; user pick remains!
        defaults.set(false, forKey: "rechord.queue.autoplayEnabled")
        controller.handleAutoplayEnabledChanged(false)
        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["seed1", "user1"])
        XCTAssertTrue(controller.autoAddedTrackIds.isEmpty)

        // Remove user pick so Up Next is empty, then toggle AutoPlay ON: immediately reseeds!
        controller.removeFromQueue(at: 1)
        defaults.set(true, forKey: "rechord.queue.autoplayEnabled")
        controller.handleAutoplayEnabledChanged(true)
        await controller.awaitPendingRadioTaskForTesting()
        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["seed1", "d1", "d2"])
    }

    // MARK: - Bug 4 & Bug 5: nextTrack AutoPlay, Retry Once & Full-Queue Deduplication

    @MainActor
    func testNextTrackAutoPlaysWithRetryOnceAndFullQueueDeduplication() async throws {
        let suite = "rechord.test.autoplay.next.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-autoplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
        }

        defaults.set(true, forKey: "rechord.queue.autoplayEnabled")

        let attempts = LockedBox<Int>(0)
        let controller = makeIsolatedController(defaults: defaults, tempDir: tempDir) { _, _, _ in
            let attempt = attempts.withLock { val -> Int in
                val += 1
                return val
            }
            if attempt == 1 {
                throw URLError(.timedOut)
            }
            // Returns already-played v1, current v2, duplicate v3, and fresh v4.
            return [
                Track(relativePath: "ytm://v1", fileName: "v1.m4a", format: .m4a, title: "Old 1", artist: "A", album: "X", durationSeconds: 180, youtubeVideoId: "v1"),
                Track(relativePath: "ytm://v2", fileName: "v2.m4a", format: .m4a, title: "Current 2", artist: "B", album: "X", durationSeconds: 180, youtubeVideoId: "v2"),
                Track(relativePath: "ytm://v3", fileName: "v3.m4a", format: .m4a, title: "Fresh 3", artist: "C", album: "X", durationSeconds: 180, youtubeVideoId: "v3"),
                Track(relativePath: "ytm://v3", fileName: "v3.m4a", format: .m4a, title: "Fresh 3 Dup", artist: "C", album: "X", durationSeconds: 180, youtubeVideoId: "v3"),
                Track(relativePath: "ytm://v4", fileName: "v4.m4a", format: .m4a, title: "Fresh 4", artist: "D", album: "X", durationSeconds: 180, youtubeVideoId: "v4"),
            ]
        }
        defer { controller.stop() }

        let t1 = makeOnlineTrack(videoId: "v1", title: "Old 1", artist: "A")
        let t2 = makeOnlineTrack(videoId: "v2", title: "Current 2", artist: "B")
        controller.play(tracks: [t1, t2], startingAt: 1)
        XCTAssertEqual(controller.currentTrack?.youtubeVideoId, "v2")

        // Pressing Next at the end of the queue retries once after transient failure,
        // deduplicates against ALL tracks in queue (v1 + v2), and advances to v3!
        controller.nextTrack()
        await controller.awaitPendingResolveTaskForTesting()

        XCTAssertEqual(attempts.withLock { $0 }, 2)
        XCTAssertEqual(controller.queue.activeTracks.compactMap(\.youtubeVideoId), ["v1", "v2", "v3", "v4"])
        XCTAssertEqual(controller.currentTrack?.youtubeVideoId, "v3")

        // With AutoPlay disabled, nextTrack at end of queue stops cleanly instead of fetching.
        defaults.set(false, forKey: "rechord.queue.autoplayEnabled")
        controller.handleAutoplayEnabledChanged(false)
        controller.nextTrack()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(attempts.withLock { $0 }, 2)
    }

    func testDiscoveryModeUsesSeedArtistToPushSameArtistDown() {
        let candidates = [
            makeOnlineTrack(videoId: "a1", title: "Seed Artist Song 2", artist: "Seed Artist"),
            makeOnlineTrack(videoId: "b1", title: "Fresh Artist B", artist: "Artist B"),
            makeOnlineTrack(videoId: "c1", title: "Fresh Artist C", artist: "Artist C"),
        ]
        let discovery = YouTubeMusicClient.applyRadioMode(candidates, mode: "discovery", seedArtist: "Seed Artist")
        XCTAssertEqual(discovery.map(\.youtubeVideoId), ["b1", "c1", "a1"])
    }

    // MARK: - Bug 6: RDAMVM -> RD Fallback & Wrapper Primary-Only Parsing

    func testParseUpNextResponseUnwrapsWrapperPrimaryOnlyAndSkipsCounterpart() throws {
        let json: [String: Any] = [
            "contents": [
                "playlistPanelRenderer": [
                    "contents": [
                        [
                            "playlistPanelVideoWrapperRenderer": [
                                "primaryRenderer": [
                                    "playlistPanelVideoRenderer": [
                                        "videoId": "audio123",
                                        "title": ["runs": [["text": "Song Audio"]]],
                                        "longBylineText": ["runs": [["text": "Artist A"]]],
                                        "lengthText": ["runs": [["text": "3:10"]]],
                                    ]
                                ],
                                "counterpart": [
                                    [
                                        "counterpartRenderer": [
                                            "playlistPanelVideoRenderer": [
                                                "videoId": "videoMV123",
                                                "title": ["runs": [["text": "Song Music Video"]]],
                                                "longBylineText": ["runs": [["text": "Artist A"]]],
                                                "lengthText": ["runs": [["text": "3:15"]]],
                                            ]
                                        ]
                                    ]
                                ],
                            ]
                        ],
                        [
                            "playlistPanelVideoRenderer": [
                                "videoId": "direct456",
                                "title": ["runs": [["text": "Direct Song"]]],
                                "longBylineText": ["runs": [["text": "Artist B"]]],
                                "lengthText": ["runs": [["text": "2:45"]]],
                            ]
                        ],
                    ]
                ]
            ]
        ]

        let data = try JSONSerialization.data(withJSONObject: json)
        let parsed = YouTubeMusicClient.parseUpNextResponse(data: data, excludingVideoId: "seed000")
        XCTAssertEqual(parsed.compactMap(\.youtubeVideoId), ["audio123", "direct456"])
        XCTAssertFalse(parsed.contains(where: { $0.youtubeVideoId == "videoMV123" }))
    }

    func testFetchUpNextRadioFallsBackFromRDAMVMToRDWhenEmpty() async throws {
        let requestedPlaylists = LockedBox<[String]>([])
        MockRadioURLProtocol.install { _, bodyData in
            var playlistId = ""
            if let bodyData,
               let obj = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let pid = obj["playlistId"] as? String {
                playlistId = pid
            }
            requestedPlaylists.withLock { $0.append(playlistId) }

            if playlistId.hasPrefix("RDAMVM") {
                return (200, Data("{\"contents\":{}}".utf8))
            }
            let fallbackJSON: [String: Any] = [
                "contents": [
                    "playlistPanelRenderer": [
                        "contents": [
                            [
                                "playlistPanelVideoRenderer": [
                                    "videoId": "recFromRD",
                                    "title": ["runs": [["text": "Fallback Mix Track"]]],
                                    "longBylineText": ["runs": [["text": "Indie Artist"]]],
                                    "lengthText": ["runs": [["text": "3:20"]]],
                                ]
                            ]
                        ]
                    ]
                ]
            ]
            let payload = try JSONSerialization.data(withJSONObject: fallbackJSON)
            return (200, payload)
        }
        defer { MockRadioURLProtocol.reset() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockRadioURLProtocol.self]
        let client = YouTubeMusicClient(session: URLSession(configuration: cfg))

        let tracks = try await client.fetchUpNextRadio(videoId: "vidSeed99", mode: "familiar")
        XCTAssertEqual(requestedPlaylists.withLock { $0 }, ["RDAMVMvidSeed99", "RDvidSeed99"])
        XCTAssertEqual(tracks.compactMap(\.youtubeVideoId), ["recFromRD"])
    }

    // MARK: - CoreMedia 2x DASH fMP4 Duration Clamp & EOF Auto-Advance

    func testCorrectedForwardEndTimeClampsInflatedDashFMP4DurationOnly() throws {
        // Real-world YouTube VISIONOS itag=140 DASH fMP4 2x duration bug (e.g. 3:28 reported as 6:56).
        let clamped = try XCTUnwrap(
            PlaybackController.correctedForwardEndTimeSeconds(
                knownDurationSeconds: 208.0,
                itemDurationSeconds: 416.0,
                isHLS: false,
                isLossless: false
            )
        )
        XCTAssertEqual(clamped, 208.5, accuracy: 0.001)

        // Short song with 2x inflation (> 5s excess) also clamps cleanly.
        let clampedShort = try XCTUnwrap(
            PlaybackController.correctedForwardEndTimeSeconds(
                knownDurationSeconds: 15.0,
                itemDurationSeconds: 30.0,
                isHLS: false,
                isLossless: false
            )
        )
        XCTAssertEqual(clampedShort, 15.5, accuracy: 0.001)

        // Normal slight container/metadata drift must NEVER clamp or cut off audio.
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 208.0,
            itemDurationSeconds: 208.8,
            isHLS: false,
            isLossless: false
        ))
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 208.0,
            itemDurationSeconds: 240.0,
            isHLS: false,
            isLossless: false
        ))

        // Tiny excess <= 5s does not clamp.
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 2.0,
            itemDurationSeconds: 4.0,
            isHLS: false,
            isLossless: false
        ))

        // Lossless FLAC masters are not clamped for moderate metadata mismatch, and HLS is never clamped.
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 200.0,
            itemDurationSeconds: 300.0,
            isHLS: false,
            isLossless: true
        ))
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 208.0,
            itemDurationSeconds: 416.0,
            isHLS: true,
            isLossless: false
        ))
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 0,
            itemDurationSeconds: 416.0,
            isHLS: false,
            isLossless: false
        ))
        XCTAssertNil(PlaybackController.correctedForwardEndTimeSeconds(
            knownDurationSeconds: 208.0,
            itemDurationSeconds: .nan,
            isHLS: false,
            isLossless: false
        ))
    }

    func testClampedOnlineEOFFallbackTriggerConditions() {
        XCTAssertTrue(PlaybackController.shouldTriggerClampedOnlineEOF(
            elapsedSeconds: 209.3,
            clampedEndSeconds: 208.5,
            isPlaying: true,
            hasPendingSeek: false,
            isWaitingForBuffer: false
        ))
        // Before grace threshold (+0.75s) -> wait for native AVPlayerItemDidPlayToEndTime first.
        XCTAssertFalse(PlaybackController.shouldTriggerClampedOnlineEOF(
            elapsedSeconds: 209.0,
            clampedEndSeconds: 208.5,
            isPlaying: true,
            hasPendingSeek: false,
            isWaitingForBuffer: false
        ))
        // Never fire when not clamped, paused, seeking, or buffering.
        XCTAssertFalse(PlaybackController.shouldTriggerClampedOnlineEOF(
            elapsedSeconds: 220.0,
            clampedEndSeconds: nil,
            isPlaying: true,
            hasPendingSeek: false,
            isWaitingForBuffer: false
        ))
        XCTAssertFalse(PlaybackController.shouldTriggerClampedOnlineEOF(
            elapsedSeconds: 220.0,
            clampedEndSeconds: 208.5,
            isPlaying: false,
            hasPendingSeek: false,
            isWaitingForBuffer: false
        ))
        XCTAssertFalse(PlaybackController.shouldTriggerClampedOnlineEOF(
            elapsedSeconds: 220.0,
            clampedEndSeconds: 208.5,
            isPlaying: true,
            hasPendingSeek: true,
            isWaitingForBuffer: false
        ))
        XCTAssertFalse(PlaybackController.shouldTriggerClampedOnlineEOF(
            elapsedSeconds: 220.0,
            clampedEndSeconds: 208.5,
            isPlaying: true,
            hasPendingSeek: false,
            isWaitingForBuffer: true
        ))
    }
}
