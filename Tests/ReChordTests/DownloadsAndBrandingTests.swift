// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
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
}
