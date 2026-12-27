// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

private final class MockStreamURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var recordedRequests: [URLRequest] = []

    static func reset(handler: Handler?) {
        lock.lock()
        self.handler = handler
        self.recordedRequests = []
        lock.unlock()
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.count
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try currentHandler(request)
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

private final class MockStreamLoadingRequest: StreamLoadingRequest, @unchecked Sendable {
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
    private(set) var byteRangeSupported = false
    private(set) var receivedData = Data()
    private(set) var finishError: Error?

    private let onFinish: () -> Void

    init(
        url: URL,
        requestedOffset: Int64,
        requestedLength: Int,
        requestsAllDataToEndOfResource: Bool = false,
        hasContentInformationRequest: Bool = true,
        hasDataRequest: Bool = true,
        onFinish: @escaping () -> Void
    ) {
        self.url = url
        self.requestedOffset = requestedOffset
        self.currentOffset = requestedOffset
        self.requestedLength = requestedLength
        self.requestsAllDataToEndOfResource = requestsAllDataToEndOfResource
        self.hasContentInformationRequest = hasContentInformationRequest
        self.hasDataRequest = hasDataRequest
        self.onFinish = onFinish
    }

    func populateContentInformation(contentType: String, contentLength: Int64, byteRangeSupported: Bool) {
        self.contentType = contentType
        self.contentLength = contentLength
        self.byteRangeSupported = byteRangeSupported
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

final class OnlineStreamResourceLoaderTests: XCTestCase {
    private var tempCacheDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        MockStreamURLProtocol.reset(handler: nil)
        tempCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordLoaderCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCacheDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.loader.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        MockStreamURLProtocol.reset(handler: nil)
        if let tempCacheDir {
            try? FileManager.default.removeItem(at: tempCacheDir)
        }
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    private func makeStream(
        urlString: String = "https://rr1---sn.googlevideo.com/videoplayback?itag=140&clen=2048"
    ) -> ResolvedAudioStream {
        ResolvedAudioStream(
            url: URL(string: urlString)!,
            headers: ["User-Agent": "TestAgent"],
            mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            clientName: "VISIONOS",
            isHLS: false,
            durationSeconds: 180
        )
    }

    private func makeMockSessionConfig() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockStreamURLProtocol.self]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return cfg
    }

    private func makeValidMP4Payload(length: Int, fillByte: UInt8) -> Data {
        precondition(length >= 16)
        var data = Data(repeating: fillByte, count: length)
        let header: [UInt8] = [
            0x00, 0x00, 0x00, 0x18,
            0x66, 0x74, 0x79, 0x70, // "ftyp"
            0x4D, 0x34, 0x41, 0x20, // "M4A "
            0x00, 0x00, 0x00, 0x00,
        ]
        data.replaceSubrange(0..<header.count, with: header)
        return data
    }

    private static func parseRangeHeader(_ value: String?) -> (Int, Int)? {
        guard let value, value.hasPrefix("bytes=") else { return nil }
        let parts = value.dropFirst("bytes=".count).split(separator: "-")
        guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]), end >= start else {
            return nil
        }
        return (start, end)
    }

    // MARK: - B1.1 (BUG-01): Concurrent invalidate() thread safety

    func testConcurrentInvalidateIsThreadSafe() async {
        let loader = OnlineStreamResourceLoader(stream: makeStream())
        _ = loader.makeAsset()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    loader.invalidate()
                }
            }
        }
        // Calling invalidate again after concurrent teardown must remain a safe no-op.
        loader.invalidate()
    }

    // MARK: - BUG-08 & B1.5: Range math, clamping & EOF edge cases

    func testComputeByteRangeUsesRequestedOffsetPlusLengthNotCurrentOffset() {
        let r = OnlineStreamResourceLoader.computeByteRange(
            requestedOffset: 100,
            currentOffset: 500,
            requestedLength: 1000,
            requestsAllDataToEndOfResource: false,
            knownContentLength: 5000
        )
        XCTAssertEqual(r.startOffset, 500)
        XCTAssertEqual(r.targetEnd, 1099)
        XCTAssertFalse(r.finishImmediately)
    }

    func testComputeByteRangeFinishesImmediatelyOnZeroLengthOrPastEOF() {
        let zeroLen = OnlineStreamResourceLoader.computeByteRange(
            requestedOffset: 0,
            currentOffset: 0,
            requestedLength: 0,
            requestsAllDataToEndOfResource: false,
            knownContentLength: 2048
        )
        XCTAssertTrue(zeroLen.finishImmediately)

        let pastEOF = OnlineStreamResourceLoader.computeByteRange(
            requestedOffset: 2048,
            currentOffset: 2048,
            requestedLength: 512,
            requestsAllDataToEndOfResource: true,
            knownContentLength: 2048
        )
        XCTAssertTrue(pastEOF.finishImmediately)
    }

    func testClampedPayloadNeverExceedsTargetEnd() {
        let data = Data([0, 1, 2, 3, 4, 5, 6, 7])
        let clamped = OnlineStreamResourceLoader.clampedPayload(data, nextOffset: 100, targetEnd: 103)
        XCTAssertEqual(clamped, Data([0, 1, 2, 3]))

        let empty = OnlineStreamResourceLoader.clampedPayload(data, nextOffset: 104, targetEnd: 103)
        XCTAssertTrue(empty.isEmpty)
    }

    // MARK: - B2: Retryable mid-song failure detection

    func testMidSongRetryableFailureClassifier() {
        XCTAssertTrue(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 403, error: nil))
        XCTAssertFalse(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 404, error: nil))
        XCTAssertFalse(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 416, error: nil))
        XCTAssertTrue(
            OnlineStreamResourceLoader.isRetryableMidSongFailure(
                statusCode: nil,
                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
            )
        )
        XCTAssertTrue(
            OnlineStreamResourceLoader.isRetryableMidSongFailure(
                statusCode: nil,
                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
            )
        )
        XCTAssertFalse(
            OnlineStreamResourceLoader.isRetryableMidSongFailure(
                statusCode: nil,
                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
            )
        )
        XCTAssertEqual(OnlineStreamResourceLoader.maxReResolveAttempts, 2)
    }

    // MARK: - B8.2: Write-Through Disk Caching via Mock URLProtocol

    func testWriteThroughPersistsDownloadedChunksToDiskCache() throws {
        let totalLength = 2048
        let payload = makeValidMP4Payload(length: totalLength, fillByte: 0x5A)
        let stream = makeStream(urlString: "https://rr1---sn.googlevideo.com/videoplayback?itag=140&clen=\(totalLength)")
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)

        MockStreamURLProtocol.reset { request in
            let (start, end) = Self.parseRangeHeader(request.value(forHTTPHeaderField: "Range")) ?? (0, totalLength - 1)
            let clampedEnd = min(end, totalLength - 1)
            let slice = payload.subdata(in: start..<(clampedEnd + 1))
            let headers = [
                "Content-Type": "audio/mp4",
                "Content-Range": "bytes \(start)-\(clampedEnd)/\(totalLength)",
                "Content-Length": "\(slice.count)",
            ]
            let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (response, slice)
        }

        let loader = OnlineStreamResourceLoader(
            stream: stream,
            videoId: "vidWrite1",
            diskCache: cache,
            sessionConfiguration: makeMockSessionConfig()
        )
        let proxied = OnlineStreamResourceLoader.proxiedURL(for: stream.url)

        // Request 1: first half [0, 1024)
        let exp1 = expectation(description: "first chunk finishes")
        let req1 = MockStreamLoadingRequest(url: proxied, requestedOffset: 0, requestedLength: 1024) {
            exp1.fulfill()
        }
        loader.submitLoadingRequestForTesting(req1)
        wait(for: [exp1], timeout: 5)
        XCTAssertNil(req1.finishError)
        XCTAssertEqual(req1.receivedData, payload.subdata(in: 0..<1024))

        // Request 2: second half [1024, 2048)
        let exp2 = expectation(description: "second chunk finishes")
        let req2 = MockStreamLoadingRequest(url: proxied, requestedOffset: 1024, requestedLength: 1024) {
            exp2.fulfill()
        }
        loader.submitLoadingRequestForTesting(req2)
        wait(for: [exp2], timeout: 5)
        XCTAssertNil(req2.finishError)
        XCTAssertEqual(req2.receivedData, payload.subdata(in: 1024..<2048))

        loader.invalidate()
        loader.drainDelegateQueueForTesting()

        let key = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidWrite1", itag: 140, totalLength: Int64(totalLength)))
        let cached = cache.readSync(key: key, range: 0..<Int64(totalLength))
        XCTAssertEqual(cached, payload)
        XCTAssertTrue(cache.entrySync(forKey: key)?.isFullyCached ?? false)
        XCTAssertEqual(MockStreamURLProtocol.requestCount, 2)
    }

    func testWriteThroughMultiChunkSingleRequestAndPinUnpinOnInvalidate() throws {
        // 1,200,000 bytes with default 1 MB chunk -> forces 2 sequential Range requests for one AVPlayer request
        let totalLength = 1_200_000
        let payload = makeValidMP4Payload(length: totalLength, fillByte: 0x3C)
        let stream = makeStream(urlString: "https://rr1---sn.googlevideo.com/videoplayback?itag=140&clen=\(totalLength)")
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)

        MockStreamURLProtocol.reset { request in
            let (start, end) = Self.parseRangeHeader(request.value(forHTTPHeaderField: "Range")) ?? (0, totalLength - 1)
            let clampedEnd = min(end, totalLength - 1)
            let slice = payload.subdata(in: start..<(clampedEnd + 1))
            let headers = [
                "Content-Type": "audio/mp4",
                "Content-Range": "bytes \(start)-\(clampedEnd)/\(totalLength)",
                "Content-Length": "\(slice.count)",
            ]
            let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (response, slice)
        }

        let loader = OnlineStreamResourceLoader(
            stream: stream,
            videoId: "vidMulti",
            diskCache: cache,
            sessionConfiguration: makeMockSessionConfig()
        )
        let proxied = OnlineStreamResourceLoader.proxiedURL(for: stream.url)

        let exp = expectation(description: "multi-chunk request finishes")
        let req = MockStreamLoadingRequest(
            url: proxied,
            requestedOffset: 0,
            requestedLength: totalLength,
            requestsAllDataToEndOfResource: true
        ) {
            exp.fulfill()
        }
        loader.submitLoadingRequestForTesting(req)
        wait(for: [exp], timeout: 10)
        XCTAssertNil(req.finishError)
        XCTAssertEqual(req.receivedData, payload)
        XCTAssertEqual(MockStreamURLProtocol.requestCount, 2)

        let key = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidMulti", itag: 140, totalLength: Int64(totalLength)))
        // While loader is active, key is pinned so clearAll(preservingActive: true) must NOT evict it
        cache.clearAllSync(preservingActive: true)
        XCTAssertNotNil(cache.entrySync(forKey: key), "Active playing entry must stay pinned")
        XCTAssertEqual(cache.readSync(key: key, range: 0..<Int64(totalLength)), payload)

        // After invalidate(), key is unpinned and clearAll(preservingActive: true) can evict it
        loader.invalidate()
        loader.drainDelegateQueueForTesting()
        cache.clearAllSync(preservingActive: true)
        XCTAssertNil(cache.entrySync(forKey: key), "Entry should be unpinned after invalidate()")
    }

    func testMidSongReResolveWithDifferentItagAndLengthNeverSplicesCacheEntries() throws {
        // Chunk 1 uses ANDROID_VR (512 KB chunk) itag=140, clen=700_000 -> succeeds.
        // Chunk 2 returns 403 -> B2 re-resolves to itag=141, clen=800_000 -> succeeds.
        // Bytes from itag=141 MUST NOT be spliced into itag=140's cache entry.
        let len140 = 700_000
        let len141 = 800_000
        let payload140 = makeValidMP4Payload(length: len140, fillByte: 0x11)
        let payload141 = makeValidMP4Payload(length: len141, fillByte: 0x22)

        let initialStream = makeStream(urlString: "https://rr1---sn.googlevideo.com/videoplayback?c=ANDROID_VR&itag=140&clen=\(len140)")
        let refreshedStream = makeStream(urlString: "https://rr2---sn.googlevideo.com/videoplayback?c=ANDROID_VR&itag=141&clen=\(len141)")
        let cache = AudioDiskCache(directory: tempCacheDir, userDefaults: defaults)

        MockStreamURLProtocol.reset { request in
            let urlStr = request.url!.absoluteString
            let (start, end) = Self.parseRangeHeader(request.value(forHTTPHeaderField: "Range")) ?? (0, 512 * 1024 - 1)

            if urlStr.contains("itag=140") {
                if start == 0 {
                    let clampedEnd = min(end, len140 - 1)
                    let slice = payload140.subdata(in: start..<(clampedEnd + 1))
                    let headers = [
                        "Content-Type": "audio/mp4",
                        "Content-Range": "bytes \(start)-\(clampedEnd)/\(len140)",
                        "Content-Length": "\(slice.count)",
                    ]
                    let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
                    return (response, slice)
                } else {
                    let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (response, Data())
                }
            } else {
                let clampedEnd = min(end, len141 - 1)
                let slice = payload141.subdata(in: start..<(clampedEnd + 1))
                let headers = [
                    "Content-Type": "audio/mp4",
                    "Content-Range": "bytes \(start)-\(clampedEnd)/\(len141)",
                    "Content-Length": "\(slice.count)",
                ]
                let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
                return (response, slice)
            }
        }

        let loader = OnlineStreamResourceLoader(
            stream: initialStream,
            videoId: "vidSplit",
            diskCache: cache,
            onReResolve: { refreshedStream },
            sessionConfiguration: makeMockSessionConfig()
        )
        let proxied = OnlineStreamResourceLoader.proxiedURL(for: initialStream.url)

        let exp = expectation(description: "re-resolved request completes")
        let req = MockStreamLoadingRequest(url: proxied, requestedOffset: 0, requestedLength: len140) {
            exp.fulfill()
        }
        loader.submitLoadingRequestForTesting(req)
        wait(for: [exp], timeout: 10)
        XCTAssertNil(req.finishError)
        XCTAssertEqual(req.receivedData.count, len140)

        loader.invalidate()
        loader.drainDelegateQueueForTesting()

        let key140 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidSplit", itag: 140, totalLength: Int64(len140)))
        let key141 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidSplit", itag: 141, totalLength: Int64(len141)))

        let entry140 = try XCTUnwrap(cache.entrySync(forKey: key140))
        XCTAssertEqual(entry140.ranges, [try XCTUnwrap(CachedByteRange(start: 0, end: 512 * 1024))])
        XCTAssertFalse(entry140.isFullyCached, "Old entry must NOT be spliced with refreshed itag=141 bytes")
        XCTAssertEqual(cache.readSync(key: key140, range: 0..<(512 * 1024)), payload140.subdata(in: 0..<(512 * 1024)))

        let entry141 = try XCTUnwrap(cache.entrySync(forKey: key141))
        XCTAssertEqual(entry141.ranges, [try XCTUnwrap(CachedByteRange(start: 512 * 1024, end: Int64(len140)))])
        XCTAssertFalse(entry141.isFullyCached)
    }
}
