// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import UIKit
import XCTest
@testable import ReChord

private final class DownloadMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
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

@MainActor
private final class Always429SpotifySource: SpotifyShelfDataSource {
    var topCalls = 0
    func fetchLikedTracks() async throws -> [SpotifyTrackReference] { [] }
    func fetchPlaylists() async throws -> [SpotifyPlaylistSummary] { [] }
    func fetchTopTracks() async throws -> [SpotifyTrackReference] {
        topCalls += 1
        throw SpotifyAccountError.http(status: 429, message: "retry-after=1")
    }
    func fetchRecentlyPlayed() async throws -> [SpotifyTrackReference] { [] }
}

private final class MockCoalesceLoadingRequest: StreamLoadingRequest {
    let url: URL?
    var isFinished = false
    var isCancelled = false
    var hasContentInformationRequest = false
    var hasDataRequest = true
    let requestedOffset: Int64
    var currentOffset: Int64
    let requestedLength: Int
    let requestsAllDataToEndOfResource = false
    var receivedData = Data()
    var onFinish: (() -> Void)?

    var identity: ObjectIdentifier { ObjectIdentifier(self) }

    init(url: URL, offset: Int64, length: Int) {
        self.url = url
        self.requestedOffset = offset
        self.currentOffset = offset
        self.requestedLength = length
    }

    func populateContentInformation(contentType: String, contentLength: Int64, byteRangeSupported: Bool) {}
    func respond(with data: Data) {
        receivedData.append(data)
        currentOffset += Int64(data.count)
    }
    func finishLoading() {
        isFinished = true
        onFinish?()
    }
    func finishLoading(with error: Error?) {
        isFinished = true
        onFinish?()
    }
}

final class DownloadsAndBrandingTests: XCTestCase {
    private var rootDir: URL!
    private var downloadsDir: URL!
    private var metadataDir: URL!
    private var cacheDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordDownloadsTests-\(UUID().uuidString)", isDirectory: true)
        downloadsDir = rootDir.appendingPathComponent("Downloads", isDirectory: true)
        metadataDir = rootDir.appendingPathComponent("Meta", isDirectory: true)
        cacheDir = rootDir.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.downloads.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        DownloadMockURLProtocol.handler = nil
    }

    override func tearDownWithError() throws {
        DownloadMockURLProtocol.handler = nil
        if let rootDir {
            try? FileManager.default.removeItem(at: rootDir)
        }
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    private func makeValidMP4Payload(length: Int = 512, fillByte: UInt8 = 0x55) -> Data {
        var data = Data(repeating: fillByte, count: max(16, length))
        let header: [UInt8] = [
            0x00, 0x00, 0x00, 0x18,
            0x66, 0x74, 0x79, 0x70, // "ftyp"
            0x4D, 0x34, 0x41, 0x20, // "M4A "
            0x00, 0x00, 0x00, 0x00,
        ]
        data.replaceSubrange(0..<header.count, with: header)
        return data
    }

    private func makeValidFLACPayload(length: Int = 512, fillByte: UInt8 = 0x77) -> Data {
        var data = Data(repeating: fillByte, count: max(16, length))
        let header: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"
        data.replaceSubrange(0..<header.count, with: header)
        return data
    }

    private func makeTrack(
        videoId: String,
        title: String = "Nightcall",
        artist: String = "Kavinsky",
        album: String = "OutRun",
        artworkURL: String? = "https://example.com/art/outrun.jpg"
    ) -> Track {
        Track(
            relativePath: "yt/\(videoId)",
            fileName: "\(videoId).m4a",
            format: .m4a,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: 258,
            artworkURLString: artworkURL,
            youtubeVideoId: videoId
        )
    }

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DownloadMockURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    // MARK: - 1. Filename Sanitizer

    func testFilenameSanitizerStripsForbiddenCharsAndDeduplicates() {
        let name1 = DownloadFilenameSanitizer.makeFileName(
            artist: "AC/DC: Live?",
            title: "Back*In\"Black",
            mimeType: "audio/flac",
            existingNames: []
        )
        XCTAssertEqual(name1, "AC DC Live - Back In Black.flac")

        let name2 = DownloadFilenameSanitizer.makeFileName(
            artist: "AC/DC: Live?",
            title: "Back*In\"Black",
            mimeType: "audio/flac",
            existingNames: [name1]
        )
        XCTAssertEqual(name2, "AC DC Live - Back In Black (2).flac")

        XCTAssertEqual(DownloadFilenameSanitizer.fileExtension(forMimeType: "audio/mp4; codecs=\"mp4a.40.2\""), "m4a")
        XCTAssertEqual(DownloadFilenameSanitizer.fileExtension(forMimeType: "audio/mpeg"), "mp3")
    }

    // MARK: - 2. DownloadStore Deduplicated Artwork, Orphan GC & Format Breakdown

    @MainActor
    func testDownloadStoreDeduplicatesArtworkGarbageCollectsAndComputesFormatSplit() throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)

        let flacFile = downloadsDir.appendingPathComponent("Kavinsky - Nightcall.flac")
        let aacFile = downloadsDir.appendingPathComponent("Kavinsky - Pacific Coast Highway.m4a")
        try makeValidFLACPayload(length: 4096).write(to: flacFile)
        try makeValidMP4Payload(length: 1024).write(to: aacFile)

        let artBytes = Data(repeating: 0xAA, count: 256)
        let art1 = store.saveDeduplicatedArtwork(data: artBytes, sourceURLString: "https://example.com/album-art.jpg")
        let art2 = store.saveDeduplicatedArtwork(data: artBytes, sourceURLString: "https://example.com/album-art.jpg")
        XCTAssertNotNil(art1)
        XCTAssertEqual(art1, art2, "Identical artwork URLs must share one deduplicated file")

        store.addOrReplaceRecord(DownloadedTrackRecord(
            id: "vidFlac",
            videoId: "vidFlac",
            track: makeTrack(videoId: "vidFlac", title: "Nightcall"),
            fileName: flacFile.lastPathComponent,
            mimeType: "audio/flac",
            fileSizeBytes: 4096,
            downloadedAt: Date(timeIntervalSince1970: 1000),
            sampleRateHz: 96_000,
            bitDepth: 24,
            artworkFileName: art1
        ))
        store.addOrReplaceRecord(DownloadedTrackRecord(
            id: "vidAac",
            videoId: "vidAac",
            track: makeTrack(videoId: "vidAac", title: "Pacific Coast Highway"),
            fileName: aacFile.lastPathComponent,
            mimeType: "audio/mp4",
            fileSizeBytes: 1024,
            downloadedAt: Date(timeIntervalSince1970: 2000),
            bitrateKbps: 256,
            artworkFileName: art2
        ))

        let summary = store.storageSummary()
        XCTAssertEqual(summary.trackCount, 2)
        XCTAssertEqual(summary.flacCount, 1)
        XCTAssertEqual(summary.flacBytes, 4096)
        XCTAssertEqual(summary.aacCount, 1)
        XCTAssertEqual(summary.aacBytes, 1024)
        XCTAssertEqual(summary.artworkFileCount, 1)

        // Largest-first sort puts 4096-byte FLAC before 1024-byte AAC.
        let largest = store.sortedRecords(by: .largestFirst)
        XCTAssertEqual(largest.map(\.videoId), ["vidFlac", "vidAac"])

        // Removing first track keeps shared artwork because second track still references it.
        store.removeDownload(videoId: "vidFlac")
        XCTAssertEqual(store.storageSummary().artworkFileCount, 1)

        // Removing last track garbage-collects orphaned artwork automatically.
        store.removeDownload(videoId: "vidAac")
        XCTAssertEqual(store.storageSummary().artworkFileCount, 0)
        XCTAssertEqual(store.records.count, 0)
    }

    // MARK: - 3. AudioDiskCache Storage Optimizations

    func testCacheEvictsIncompleteStubsBeforeFullyCachedEntries() throws {
        var now = Date(timeIntervalSince1970: 5_000)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults, now: { now })
        cache.setCapBytesOverrideForTesting(1024) // fits 2 * 512 bytes

        let fullKey = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "fullOld", itag: 140, totalLength: 512))
        let partialKey = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "partialNew", itag: 140, totalLength: 1024))
        let fullNewKey = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "fullNew", itag: 140, totalLength: 512))
        let meta = AudioCacheStreamMetadata(mimeType: "audio/mp4")

        // Write older COMPLETE entry first (512/512)
        XCTAssertTrue(cache.writeSync(key: fullKey, videoId: "fullOld", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: meta))
        now.addTimeInterval(30)
        // Write newer PARTIAL entry (512/1024)
        XCTAssertTrue(cache.writeSync(key: partialKey, videoId: "partialNew", itag: 140, totalLength: 1024, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: meta))
        XCTAssertEqual(cache.usageReportSync().incompleteEntryCount, 1)

        now.addTimeInterval(30)
        // Writing another 512-byte entry pushes total to 1536 > 1024:
        // MUST evict the newer partial stub FIRST instead of the older complete song!
        XCTAssertTrue(cache.writeSync(key: fullNewKey, videoId: "fullNew", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: meta))

        XCTAssertNil(cache.entrySync(forKey: partialKey), "Partial stub must be evicted before complete tracks")
        XCTAssertNotNil(cache.entrySync(forKey: fullKey), "Older complete track must survive partial-first eviction")
        XCTAssertNotNil(cache.entrySync(forKey: fullNewKey))
    }

    func testSkipCachingFlacOptionBlocksLosslessWritesWhileAllowingAAC() throws {
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        cache.setSkipCachingFlac(true)
        XCTAssertTrue(cache.skipCachingFlac)

        let flacKey = try XCTUnwrap(AudioDiskCache.makeKey(source: AudioDiskCache.flacSource, videoId: "v1", itag: 1, totalLength: 512))
        let aacKey = try XCTUnwrap(AudioDiskCache.makeKey(source: AudioDiskCache.defaultSource, videoId: "v1", itag: 140, totalLength: 512))

        XCTAssertFalse(cache.writeSync(
            key: flacKey,
            source: AudioDiskCache.flacSource,
            videoId: "v1",
            itag: 1,
            totalLength: 512,
            range: 0..<512,
            data: makeValidFLACPayload(length: 512),
            metadata: AudioCacheStreamMetadata(mimeType: "audio/flac")
        ))
        XCTAssertTrue(cache.writeSync(
            key: aacKey,
            source: AudioDiskCache.defaultSource,
            videoId: "v1",
            itag: 140,
            totalLength: 512,
            range: 0..<512,
            data: makeValidMP4Payload(length: 512),
            metadata: AudioCacheStreamMetadata(mimeType: "audio/mp4")
        ))
        XCTAssertNil(cache.entrySync(forKey: flacKey))
        XCTAssertNotNil(cache.entrySync(forKey: aacKey))
    }

    // MARK: - 4. Zero-Duplication Cache Promotion & Network Download

    @MainActor
    func testDownloadManagerPromotesFullyCachedTrackWithZeroNetworkAndRemovesDuplicateCache() async throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let prefs = DownloadPreferencesStore(defaults: defaults)
        prefs.quality = .highAAC

        let payload = makeValidMP4Payload(length: 1024, fillByte: 0x42)
        let key = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "cached1", itag: 140, totalLength: 1024))
        XCTAssertTrue(cache.writeSync(
            key: key,
            videoId: "cached1",
            itag: 140,
            totalLength: 1024,
            range: 0..<1024,
            data: payload,
            metadata: AudioCacheStreamMetadata(mimeType: "audio/mp4", bitrateKbps: 128, sampleRateHz: 44_100)
        ))

        var networkCalled = false
        let manager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in
                networkCalled = true
                return nil
            },
            youtubeResolver: { _, _ in
                networkCalled = true
                throw URLError(.notConnectedToInternet)
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: true) },
            freeSpaceProvider: { 10 * 1024 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )

        manager.enqueue(makeTrack(videoId: "cached1", title: "Cached Song", artworkURL: nil))
        await manager.waitUntilIdleForTesting()

        XCTAssertFalse(networkCalled, "Promoted cached track must never hit the network")
        XCTAssertTrue(store.isDownloaded(videoId: "cached1"))
        XCTAssertNil(cache.entrySync(forKey: key), "Promoted cache entry must be removed so zero duplicate bytes remain")
        let savedRecord = try XCTUnwrap(store.record(forVideoId: "cached1"))
        let savedBytes = try Data(contentsOf: store.fileURL(for: savedRecord))
        XCTAssertEqual(savedBytes, payload)
    }

    @MainActor
    func testDownloadManagerFetchesFromNetworkValidatesHeaderAndEnforcesWifiOnlyAndLowSpace() async throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let prefs = DownloadPreferencesStore(defaults: defaults)
        prefs.quality = .highAAC

        let payload = makeValidMP4Payload(length: 2048, fillByte: 0x61)
        DownloadMockURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (resp, payload)
        }

        // 1. Happy path network download
        let manager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in nil },
            youtubeResolver: { vid, _ in
                ResolvedAudioStream(
                    url: URL(string: "https://media.example.com/\(vid).m4a")!,
                    headers: [:],
                    mimeType: "audio/mp4",
                    bitrateKbps: 256,
                    sampleRateHz: 48_000,
                    clientName: "VISIONOS",
                    isHLS: false,
                    durationSeconds: 180
                )
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            freeSpaceProvider: { 10 * 1024 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )

        // Bulk enqueue deduplicates duplicate videoIds
        let trackA = makeTrack(videoId: "net1", title: "Track One", artworkURL: nil)
        let added = manager.enqueueBulk([trackA, trackA])
        XCTAssertEqual(added, 1)
        await manager.waitUntilIdleForTesting()

        XCTAssertTrue(store.isDownloaded(videoId: "net1"))
        XCTAssertTrue(manager.activeItems.isEmpty)

        // 2. Wi-Fi Only pauses when on metered cellular
        prefs.wifiOnly = true
        let wifiManager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in nil },
            youtubeResolver: { _, _ in XCTFail("Should not resolve on cellular when Wi-Fi Only is on"); throw URLError(.cancelled) },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: true, isConstrained: false, isOffline: false) },
            freeSpaceProvider: { 10 * 1024 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )
        wifiManager.enqueue(makeTrack(videoId: "cell1", title: "Cellular Blocked", artworkURL: nil))
        await wifiManager.waitUntilIdleForTesting()
        XCTAssertEqual(wifiManager.status(forVideoId: "cell1"), .paused)

        // 3. Low free disk space (< 250 MB) fails cleanly
        prefs.wifiOnly = false
        let lowSpaceManager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in nil },
            youtubeResolver: { _, _ in XCTFail("Should not resolve when disk space is critically low"); throw URLError(.cancelled) },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            freeSpaceProvider: { 50 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )
        lowSpaceManager.enqueue(makeTrack(videoId: "low1", title: "Low Disk", artworkURL: nil))
        await lowSpaceManager.waitUntilIdleForTesting()
        if case .failed(let msg) = lowSpaceManager.status(forVideoId: "low1") {
            XCTAssertTrue(msg.lowercased().contains("storage"))
        } else {
            XCTFail("Expected low-storage failure status")
        }
    }

    // MARK: - 5. Menu Availability & Custom App Name Branding

    func testMenuAvailabilitySupportsDownloadAndDownloadAll() {
        let onlineTrack = makeTrack(videoId: "vid99")
        let trackActions = TrackMenuAvailability.availableActions(for: onlineTrack, canDownload: true)
        XCTAssertTrue(trackActions.contains(.download))

        let collectionActions = CollectionMenuAvailability.availableActions(
            hasPlay: true,
            hasShuffle: true,
            hasPlayNext: false,
            hasAddToQueue: false,
            shareText: "Playlist",
            hasDownloadAll: true
        )
        XCTAssertTrue(collectionActions.contains(.downloadAll))
    }

    func testCustomAppNameSanitizesPersistsAndResets() {
        let settings = AppearanceSettings(defaults: defaults)
        XCTAssertFalse(settings.hasCustomAppName)
        XCTAssertEqual(settings.effectiveAppName, "ReChord")

        settings.customAppName = "  Ritard\n "
        XCTAssertTrue(settings.hasCustomAppName)
        XCTAssertEqual(settings.effectiveAppName, "Ritard")
        XCTAssertEqual(AppBranding.currentDisplayName(defaults: defaults), "Ritard")

        // Very long names are clamped cleanly to maxAppNameLength.
        let longName = String(repeating: "A", count: 60)
        XCTAssertEqual(AppBranding.sanitizedCustomName(longName)?.count, AppBranding.maxAppNameLength)

        // Reset restores default branding.
        settings.resetAppName()
        XCTAssertFalse(settings.hasCustomAppName)
        XCTAssertEqual(settings.effectiveAppName, "ReChord")
        XCTAssertEqual(AppBranding.currentDisplayName(defaults: defaults), "ReChord")
    }

    // MARK: - 6. Chunked 1 MB Range Downloads & Persistent Queue Across Relaunch

    @MainActor
    func testDownloadManagerUsesChunkedRangeRequestsAndRestoresPersistedQueue() async throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let prefs = DownloadPreferencesStore(defaults: defaults)
        prefs.quality = .highAAC

        // Build a > 1 MB payload so DownloadManager must issue 2 bounded Range: bytes=start-end HTTP 206 chunks.
        let totalSize = Int(DownloadManager.downloadChunkBytes) + 64 * 1024
        let payload = makeValidMP4Payload(length: totalSize, fillByte: 0x3C)
        let rangeLock = NSLock()
        var recordedRanges: [String] = []

        DownloadMockURLProtocol.handler = { req in
            let rangeHeader = req.value(forHTTPHeaderField: "Range") ?? ""
            rangeLock.lock()
            recordedRanges.append(rangeHeader)
            rangeLock.unlock()

            // Parse "bytes=start-end"
            let parts = rangeHeader.replacingOccurrences(of: "bytes=", with: "").split(separator: "-")
            let start = Int(parts.first ?? "0") ?? 0
            let requestedEnd = parts.count > 1 ? (Int(parts[1]) ?? (totalSize - 1)) : (totalSize - 1)
            let clampedEnd = min(requestedEnd, totalSize - 1)
            let slice = payload.subdata(in: start..<(clampedEnd + 1))

            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Range": "bytes \(start)-\(clampedEnd)/\(totalSize)",
                    "Content-Length": "\(slice.count)",
                ]
            )!
            return (resp, slice)
        }

        let manager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in nil },
            youtubeResolver: { vid, _ in
                ResolvedAudioStream(
                    url: URL(string: "https://media.example.com/\(vid).m4a?clen=\(totalSize)")!,
                    headers: [:],
                    mimeType: "audio/mp4",
                    bitrateKbps: 128,
                    sampleRateHz: 44_100,
                    clientName: "VISIONOS",
                    isHLS: false,
                    durationSeconds: 180
                )
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: false, isConstrained: false, isOffline: false) },
            freeSpaceProvider: { 10 * 1024 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )

        manager.enqueue(makeTrack(videoId: "chunked1", title: "Fast Chunked", artworkURL: nil))
        await manager.waitUntilIdleForTesting()

        XCTAssertEqual(recordedRanges.count, 2, "Payload > 1 MB must download in 2 bounded Range chunks")
        XCTAssertTrue(recordedRanges[0].hasPrefix("bytes=0-"))
        XCTAssertTrue(store.isDownloaded(videoId: "chunked1"))
        let savedRecord = try XCTUnwrap(store.record(forVideoId: "chunked1"))
        let savedBytes = try Data(contentsOf: store.fileURL(for: savedRecord))
        XCTAssertEqual(savedBytes.count, totalSize)
        XCTAssertEqual(savedBytes, payload)

        // Verify paused download persists to queue.json and restores in a fresh DownloadManager instance.
        prefs.wifiOnly = true
        let wifiPausedManager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in nil },
            youtubeResolver: { _, _ in throw URLError(.cancelled) },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: true, isConstrained: false, isOffline: false) },
            freeSpaceProvider: { 10 * 1024 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )
        wifiPausedManager.enqueue(makeTrack(videoId: "persist1", title: "Persisted Track", artworkURL: nil))
        await wifiPausedManager.waitUntilIdleForTesting()
        XCTAssertEqual(wifiPausedManager.status(forVideoId: "persist1"), .paused)

        // Simulate app relaunch with a brand new DownloadManager pointing at the same store.
        let relaunchedManager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            losslessResolver: { _, _ in nil },
            youtubeResolver: { _, _ in throw URLError(.cancelled) },
            networkSnapshotProvider: { NetworkPathSnapshot(isExpensive: true, isConstrained: false, isOffline: false) },
            freeSpaceProvider: { 10 * 1024 * 1024 * 1024 },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )
        XCTAssertEqual(relaunchedManager.status(forVideoId: "persist1"), .paused)
    }

    // MARK: - 7. Spotify 429 Exponential Backoff & Persisted Cooldown

    @MainActor
    func testSpotify429AppliesExponentialBackoffAndPersistsAcrossRelaunch() async {
        let source = Always429SpotifySource()
        let now = Date()
        let store1 = SpotifyFrontScreenStore(dataSource: source, defaults: defaults, rateLimitCooldownSeconds: 60)

        // 1st 429 with retry-after=1 -> clamped to 5s
        await store1.loadTopSongs(force: false, now: now)
        XCTAssertEqual(source.topCalls, 1)
        XCTAssertTrue(store1.isRateLimited(.yourTopSongs, now: now.addingTimeInterval(2)))

        // 2nd consecutive 429 after 10s -> exponential backoff kicks in (120s, ignoring tiny retry-after=1!)
        await store1.loadTopSongs(force: false, now: now.addingTimeInterval(10))
        XCTAssertEqual(source.topCalls, 2)
        XCTAssertTrue(store1.isRateLimited(.yourTopSongs, now: now.addingTimeInterval(100)))

        // Relaunched store reads persisted cooldown from UserDefaults and does NOT hammer Spotify again.
        let store2 = SpotifyFrontScreenStore(dataSource: source, defaults: defaults, rateLimitCooldownSeconds: 60)
        await store2.loadTopSongs(force: false, now: now.addingTimeInterval(50))
        XCTAssertEqual(source.topCalls, 2, "Persisted 429 cooldown must suppress immediate retry on relaunch")
    }

    // MARK: - 8. OnlineStreamResourceLoader In-Flight Range Coalescing

    func testResourceLoaderCoalescesOverlappingInFlightRequestsIntoSingleFetch() throws {
        let payload = makeValidMP4Payload(length: 4096, fillByte: 0x2A)
        let networkCountLock = NSLock()
        var networkFetches = 0

        DownloadMockURLProtocol.handler = { req in
            networkCountLock.lock()
            networkFetches += 1
            networkCountLock.unlock()
            // Tiny delay so the 2nd overlapping request arrives while the 1st is in flight.
            Thread.sleep(forTimeInterval: 0.08)
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Range": "bytes 0-\(payload.count - 1)/\(payload.count)",
                    "Content-Length": "\(payload.count)",
                ]
            )!
            return (resp, payload)
        }

        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let rawURL = URL(string: "https://media.example.com/audio.m4a?itag=140&clen=\(payload.count)")!
        let stream = ResolvedAudioStream(
            url: rawURL,
            headers: [:],
            mimeType: "audio/mp4",
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            clientName: "VISIONOS",
            isHLS: false,
            durationSeconds: 180
        )
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DownloadMockURLProtocol.self]
        let loader = OnlineStreamResourceLoader(
            stream: stream,
            videoId: "coalesce1",
            diskCache: cache,
            sessionConfiguration: cfg
        )
        defer { loader.invalidate() }

        let proxied = OnlineStreamResourceLoader.proxiedURL(for: rawURL)
        let exp1 = expectation(description: "req1 finished")
        let exp2 = expectation(description: "req2 finished")

        let req1 = MockCoalesceLoadingRequest(url: proxied, offset: 0, length: payload.count)
        req1.onFinish = { exp1.fulfill() }
        let req2 = MockCoalesceLoadingRequest(url: proxied, offset: 128, length: 1024)
        req2.onFinish = { exp2.fulfill() }

        loader.submitLoadingRequestForTesting(req1)
        loader.submitLoadingRequestForTesting(req2)

        wait(for: [exp1, exp2], timeout: 5.0)
        XCTAssertEqual(req1.receivedData, payload)
        XCTAssertEqual(req2.receivedData, payload.subdata(in: 128..<(128 + 1024)))
        XCTAssertEqual(networkFetches, 1, "Overlapping in-flight request must coalesce and serve from cache without a 2nd HTTP fetch")
    }

    // MARK: - 9. HD Artwork Upgrade, Fallback & Auto-Refresh

    private func makeSolidPNGData(dimension: Int) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: dimension, height: dimension), format: format)
        let img = renderer.image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: dimension, height: dimension))
        }
        return img.pngData() ?? Data()
    }

    func testArtworkDownloadCandidatesUpgradeGoogleAndYouTubeURLsWithFallbacks() {
        let ytm = URL(string: "https://lh3.googleusercontent.com/coverABC=w544-h544-l90-rj")!
        let ytmCandidates = ArtworkURLResolver.downloadCandidateURLs(from: ytm).map(\.absoluteString)
        XCTAssertEqual(ytmCandidates.first, "https://lh3.googleusercontent.com/coverABC=s0")
        XCTAssertTrue(ytmCandidates.contains("https://lh3.googleusercontent.com/coverABC=w544-h544-l90-rj"))

        let ytImg = URL(string: "https://i.ytimg.com/vi/UGfUaFjNNL4/hqdefault.jpg?sqp=abc")!
        let ytCandidates = ArtworkURLResolver.downloadCandidateURLs(from: ytImg).map(\.absoluteString)
        XCTAssertEqual(ytCandidates[0], "https://i.ytimg.com/vi/UGfUaFjNNL4/maxresdefault.jpg")
        XCTAssertEqual(ytCandidates[1], "https://i.ytimg.com/vi/UGfUaFjNNL4/sddefault.jpg")
        XCTAssertEqual(ytCandidates[2], "https://i.ytimg.com/vi/UGfUaFjNNL4/hqdefault.jpg")
    }

    @MainActor
    func testUpgradeLowResDownloadedArtworkReplacesBlurryThumbnailWithHD() async throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let prefs = DownloadPreferencesStore(defaults: defaults)

        let audioFile = downloadsDir.appendingPathComponent("Artist - Song.m4a")
        try makeValidMP4Payload(length: 1024).write(to: audioFile)

        // Simulate a legacy blurry 120x120 thumbnail saved previously.
        let blurryURL = "https://lh3.googleusercontent.com/testcover=w120-h120-l90-rj"
        let blurryArt = store.saveDeduplicatedArtwork(data: makeSolidPNGData(dimension: 120), sourceURLString: blurryURL)
        let record = DownloadedTrackRecord(
            id: "blurry1",
            videoId: "blurry1",
            track: makeTrack(videoId: "blurry1", title: "Song", artist: "Artist", artworkURL: blurryURL),
            fileName: audioFile.lastPathComponent,
            mimeType: "audio/mp4",
            fileSizeBytes: 1024,
            artworkFileName: blurryArt
        )
        store.addOrReplaceRecord(record)
        XCTAssertEqual(store.artworkPixelDimension(for: record), 120)

        let requestedURLsLock = NSLock()
        var requestedURLs: [String] = []
        let hdData = makeSolidPNGData(dimension: 900)
        let manager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            networkSnapshotProvider: { NetworkPathSnapshot(isConnected: true, isExpensive: false, isConstrained: false) },
            artworkFetcher: { url in
                requestedURLsLock.lock()
                requestedURLs.append(url.absoluteString)
                requestedURLsLock.unlock()
                return hdData
            },
            lyricsPrefetcher: { _ in }
        )

        manager.upgradeLowResArtworkIfNeeded()
        await manager.waitForArtworkUpgradeForTesting()

        let updatedRecord = try XCTUnwrap(store.record(forVideoId: "blurry1"))
        XCTAssertEqual(store.artworkPixelDimension(for: updatedRecord), 900, "Blurry 120px artwork must upgrade to crisp 900px HD")
        requestedURLsLock.lock()
        let firstRequested = requestedURLs.first
        requestedURLsLock.unlock()
        XCTAssertEqual(firstRequested, "https://lh3.googleusercontent.com/testcover=s0")
    }

    // MARK: - 10. Repeat Persistence & Offline Downloaded Playlist Looping

    @MainActor
    func testRepeatModePersistsAndOfflinePlaylistLoopsWithoutHittingRadio() async throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let library = LibraryStore()

        let file1 = downloadsDir.appendingPathComponent("A - Track 1.m4a")
        let file2 = downloadsDir.appendingPathComponent("B - Track 2.m4a")
        try makeValidMP4Payload(length: 1024).write(to: file1)
        try makeValidMP4Payload(length: 1024).write(to: file2)

        let t1 = makeTrack(videoId: "dl1", title: "Track 1", artist: "A")
        let t2 = makeTrack(videoId: "dl2", title: "Track 2", artist: "B")
        store.addOrReplaceRecord(DownloadedTrackRecord(id: "dl1", videoId: "dl1", track: t1, fileName: file1.lastPathComponent, mimeType: "audio/mp4", fileSizeBytes: 1024))
        store.addOrReplaceRecord(DownloadedTrackRecord(id: "dl2", videoId: "dl2", track: t2, fileName: file2.lastPathComponent, mimeType: "audio/mp4", fileSizeBytes: 1024))

        let radioCallsLock = NSLock()
        var radioCalls = 0
        let offlineSnapshot = NetworkPathSnapshot(isConnected: false, isExpensive: false, isConstrained: false)

        let controller1 = PlaybackController(
            libraryStore: library,
            userDefaults: defaults,
            downloadStore: store,
            audioDiskCache: cache,
            radioFetcher: { _, _, _ in
                radioCallsLock.lock()
                radioCalls += 1
                radioCallsLock.unlock()
                throw URLError(.notConnectedToInternet)
            },
            networkPathSnapshotProvider: { offlineSnapshot },
            radioRetryDelayNanoseconds: 0
        )
        defer { controller1.stop() }

        XCTAssertEqual(controller1.queue.repeatMode, .off)
        controller1.cycleRepeatMode()
        XCTAssertEqual(controller1.queue.repeatMode, .all)

        // Relaunching PlaybackController must preserve Repeat All across app restarts!
        let controller2 = PlaybackController(
            libraryStore: library,
            userDefaults: defaults,
            downloadStore: store,
            audioDiskCache: cache,
            radioFetcher: { _, _, _ in
                radioCallsLock.lock()
                radioCalls += 1
                radioCallsLock.unlock()
                throw URLError(.notConnectedToInternet)
            },
            networkPathSnapshotProvider: { offlineSnapshot },
            radioRetryDelayNanoseconds: 0
        )
        defer { controller2.stop() }
        XCTAssertEqual(controller2.queue.repeatMode, .all, "Repeat mode must persist across app relaunch")

        controller2.playInOrder(tracks: [t1, t2], startingAt: 1)
        XCTAssertEqual(controller2.currentTrack?.youtubeVideoId, "dl2")

        // Repeat All EOF wraps back to Track 1 offline.
        controller2.handleOnlineTrackEnded()
        XCTAssertEqual(controller2.currentTrack?.youtubeVideoId, "dl1")

        // Repeat All manual Next from last track wraps back to Track 1 offline.
        controller2.playTrackAtQueueIndex(1)
        controller2.nextTrack()
        XCTAssertEqual(controller2.currentTrack?.youtubeVideoId, "dl1")

        // Repeat One: EOF replays Track 2; manual Next on last track wraps to Track 1 instead of dead-ending.
        controller2.cycleRepeatMode()
        XCTAssertEqual(controller2.queue.repeatMode, .one)
        controller2.playTrackAtQueueIndex(1)
        controller2.handleOnlineTrackEnded()
        XCTAssertEqual(controller2.currentTrack?.youtubeVideoId, "dl2")
        controller2.nextTrack()
        XCTAssertEqual(controller2.currentTrack?.youtubeVideoId, "dl1")

        // Repeat Off while offline: EOF stops cleanly and never hammers YT-Radio.
        controller2.cycleRepeatMode()
        XCTAssertEqual(controller2.queue.repeatMode, .off)
        controller2.playTrackAtQueueIndex(1)
        controller2.handleOnlineTrackEnded()
        XCTAssertFalse(controller2.isPlaying)

        radioCallsLock.lock()
        let finalRadioCalls = radioCalls
        radioCallsLock.unlock()
        XCTAssertEqual(finalRadioCalls, 0, "Offline playback must never fire YouTube Radio requests")
    }

    // MARK: - 11. Download Chunk Retry on Transient Network Error

    @MainActor
    func testDownloadManagerRetriesTransientChunkFailureAndSucceeds() async throws {
        let store = DownloadStore(downloadsDirectory: downloadsDir, metadataDirectory: metadataDir)
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let prefs = DownloadPreferencesStore(defaults: defaults)
        prefs.quality = .standardAAC

        let payload = makeValidMP4Payload(length: 4096, fillByte: 0x3C)
        let attemptsLock = NSLock()
        var attempts = 0
        DownloadMockURLProtocol.handler = { req in
            attemptsLock.lock()
            attempts += 1
            let current = attempts
            attemptsLock.unlock()
            if current == 1 {
                let errResp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (errResp, Data())
            }
            let okResp = HTTPURLResponse(
                url: req.url!,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Range": "bytes 0-\(payload.count - 1)/\(payload.count)",
                    "Content-Length": "\(payload.count)",
                ]
            )!
            return (okResp, payload)
        }

        let manager = DownloadManager(
            store: store,
            diskCache: cache,
            preferences: prefs,
            userDefaults: defaults,
            urlSession: makeMockSession(),
            youtubeResolver: { videoId, _ in
                ResolvedAudioStream(
                    url: URL(string: "https://media.example.com/retry.m4a?itag=140&clen=\(payload.count)")!,
                    headers: [:],
                    mimeType: "audio/mp4",
                    bitrateKbps: 128,
                    sampleRateHz: 44_100,
                    clientName: "VISIONOS",
                    isHLS: false,
                    durationSeconds: 180
                )
            },
            networkSnapshotProvider: { NetworkPathSnapshot(isConnected: true, isExpensive: false, isConstrained: false) },
            artworkFetcher: { _ in nil },
            lyricsPrefetcher: { _ in }
        )

        manager.enqueue(makeTrack(videoId: "retry503", title: "Resilient Song", artist: "Artist"))
        await manager.waitUntilIdleForTesting()

        XCTAssertTrue(store.isDownloaded(videoId: "retry503"), "Transient HTTP 503 on a chunk must retry and complete download")
        attemptsLock.lock()
        let totalAttempts = attempts
        attemptsLock.unlock()
        XCTAssertEqual(totalAttempts, 2)
    }

    // MARK: - 12. Cache Metadata Preservation & Pending-Delete Filtering

    func testCachePreservesTrackMetadataAndHidesPinnedEntriesMarkedForDeletion() throws {
        let cache = AudioDiskCache(directory: cacheDir, userDefaults: defaults)
        let key = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "meta1", itag: 140, totalLength: 512))
        let meta = AudioCacheStreamMetadata(
            mimeType: "audio/mp4",
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            durationSeconds: 210,
            clientName: "VISIONOS",
            trackTitle: "Stars Align",
            trackArtist: "HOYO-MiX",
            trackAlbum: "ZZZ OST",
            trackArtworkURLString: "https://lh3.googleusercontent.com/art=w544-h544-l90-rj"
        )
        XCTAssertTrue(cache.writeSync(
            key: key,
            videoId: "meta1",
            itag: 140,
            totalLength: 512,
            range: 0..<512,
            data: makeValidMP4Payload(length: 512),
            metadata: meta
        ))

        let entries = cache.allEntriesSync()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.trackTitle, "Stars Align")
        XCTAssertEqual(entries.first?.trackArtist, "HOYO-MiX")
        XCTAssertEqual(entries.first?.trackArtworkURLString, "https://lh3.googleusercontent.com/art=w544-h544-l90-rj")

        // Pin entry (as if playing), then removeAllEntries (as after manual download):
        // allEntriesSync() must immediately hide the pending-delete entry from Cached Songs UI.
        cache.pinActiveKeySync(key)
        cache.removeAllEntriesSync(forVideoId: "meta1")
        XCTAssertTrue(cache.allEntriesSync().isEmpty, "Pinned entries marked for deletion must not linger in Cached Songs UI")

        // Once unpinned, the deferred deletion completes cleanly.
        cache.unpinActiveKeySync(key)
        XCTAssertNil(cache.entrySync(forKey: key))
    }

    // MARK: - 13. Offline Spotify Shelf Guard

    @MainActor
    func testSpotifyFrontScreenStoreSkipsRefreshWhenOffline() async {
        let source = Always429SpotifySource()
        let store = SpotifyFrontScreenStore(
            dataSource: source,
            defaults: defaults,
            networkSnapshotProvider: { NetworkPathSnapshot(isConnected: false, isExpensive: false, isConstrained: false) }
        )

        await store.loadAllIfNeeded(isConnected: true)
        XCTAssertEqual(source.topCalls, 0, "Offline cold launches must not kick off Spotify WebView token harvests")
    }
}
