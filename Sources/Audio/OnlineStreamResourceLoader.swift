// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Chunked range streaming & cache-first disk read/write-through adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/playback/engine/ChunkedDataSource.kt
//   - app/src/main/kotlin/re/muwmix/yuma/playback/engine/MusicServiceDataSourceFactories.kt
//   - app/src/main/kotlin/re/muwmix/yuma/playback/resolvers/DiskCacheDataSpecProbe.kt

import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Internal abstraction over `AVAssetResourceLoadingRequest` so `OnlineStreamResourceLoader`
/// can be exercised end-to-end with `URLSession` + mock `URLProtocol` in offline XCTests.
internal protocol StreamLoadingRequest: AnyObject {
    var identity: ObjectIdentifier { get }
    var url: URL? { get }
    var isFinished: Bool { get }
    var isCancelled: Bool { get }
    var hasContentInformationRequest: Bool { get }
    var hasDataRequest: Bool { get }
    var requestedOffset: Int64 { get }
    var currentOffset: Int64 { get }
    var requestedLength: Int { get }
    var requestsAllDataToEndOfResource: Bool { get }

    func populateContentInformation(contentType: String, contentLength: Int64, byteRangeSupported: Bool)
    func respond(with data: Data)
    func finishLoading()
    func finishLoading(with error: Error?)
}

private final class LiveStreamLoadingRequest: StreamLoadingRequest {
    let raw: AVAssetResourceLoadingRequest

    init(_ raw: AVAssetResourceLoadingRequest) {
        self.raw = raw
    }

    var identity: ObjectIdentifier { ObjectIdentifier(raw) }
    var url: URL? { raw.request.url }
    var isFinished: Bool { raw.isFinished }
    var isCancelled: Bool { raw.isCancelled }
    var hasContentInformationRequest: Bool { raw.contentInformationRequest != nil }
    var hasDataRequest: Bool { raw.dataRequest != nil }
    var requestedOffset: Int64 { raw.dataRequest?.requestedOffset ?? 0 }
    var currentOffset: Int64 { raw.dataRequest?.currentOffset ?? 0 }
    var requestedLength: Int { raw.dataRequest?.requestedLength ?? 0 }
    var requestsAllDataToEndOfResource: Bool { raw.dataRequest?.requestsAllDataToEndOfResource ?? false }

    func populateContentInformation(contentType: String, contentLength: Int64, byteRangeSupported: Bool) {
        guard let info = raw.contentInformationRequest else { return }
        info.contentType = contentType
        info.contentLength = contentLength
        info.isByteRangeAccessSupported = byteRangeSupported
    }

    func respond(with data: Data) {
        raw.dataRequest?.respond(with: data)
    }

    func finishLoading() {
        raw.finishLoading()
    }

    func finishLoading(with error: Error?) {
        raw.finishLoading(with: error)
    }
}

/// Bridges `AVURLAsset` range requests through `AudioDiskCache` (cache-first read-through) and
/// `URLSession` using bounded byte-range chunks (never open-ended `bytes=0-`), matching YumaPlayer's
/// `ChunkedDataSource` + `CacheDataSource` so `googlevideo.com` receives exact client headers and
/// bounded `Range: bytes=start-end` requests while cached tracks play with zero network calls.
///
/// All mutable state and `AVAssetResourceLoadingRequest` callbacks are confined strictly to
/// `delegateQueue` so `invalidate()` never races with `AVAssetResourceLoader` or `URLSession`.
final class OnlineStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private static let customSchemePrefix = "rechord-stream-"
    private static let cachedOnlySyntheticHost = "cache.rechord.local"
    private static let defaultChunkBytes: Int64 = 1024 * 1024      // 1 MB
    private static let smallChunkBytes: Int64 = 512 * 1024         // 512 KB (ANDROID_VR / TVHTML5_SIMPLY)
    static let maxReResolveAttempts = 2

    private final class ChunkedRequestState {
        let loadingRequest: any StreamLoadingRequest
        let chunkSize: Int64
        var nextOffset: Int64
        var targetEnd: Int64?
        var currentTask: URLSessionDataTask?
        var activeRangeStart: Int64 = 0
        var activeRangeEnd: Int64 = -1
        var bytesReceivedInCurrentChunk: Int64 = 0
        var bytesDelivered: Int64 = 0
        /// Set when a server ignores `Range:` and answers HTTP 200 with a body larger than
        /// `targetEnd`, so `didReceive data:` can finish + cancel immediately instead of stalling.
        var shouldEarlyCancelWhenTargetReached = false

        // Write-through chunk buffer bound to the exact stream identity (source, key, itag, totalLength)
        // active when this chunk was issued so B2 re-resolve never splices bytes across entries.
        var chunkStartOffset: Int64 = 0
        var chunkSource: String = AudioDiskCache.defaultSource
        var chunkCacheKey: String?
        var chunkItag: Int = 0
        var chunkTotalLength: Int64 = 0
        var chunkMetadata: AudioCacheStreamMetadata?
        var chunkBuffer: Data = Data()

        init(
            loadingRequest: any StreamLoadingRequest,
            chunkSize: Int64,
            startOffset: Int64,
            targetEnd: Int64?
        ) {
            self.loadingRequest = loadingRequest
            self.chunkSize = chunkSize
            self.nextOffset = startOffset
            self.targetEnd = targetEnd
        }

        func resetChunkBuffer(
            startOffset: Int64,
            source: String,
            cacheKey: String?,
            itag: Int,
            totalLength: Int64,
            metadata: AudioCacheStreamMetadata?
        ) {
            self.chunkStartOffset = startOffset
            self.chunkSource = source
            self.chunkCacheKey = cacheKey
            self.chunkItag = itag
            self.chunkTotalLength = totalLength
            self.chunkMetadata = metadata
            self.chunkBuffer.removeAll(keepingCapacity: true)
        }
    }

    // All mutable properties below are accessed exclusively on `delegateQueue`.
    private var stream: ResolvedAudioStream
    private var isSyntheticCacheOnlyStream: Bool
    private let videoId: String?
    private let trackInfo: Track?
    private let diskCache: AudioDiskCache?
    private let onReResolve: (@Sendable () async throws -> ResolvedAudioStream)?
    private let delegateQueue = DispatchQueue(label: "com.rechord.audio.resourceloader", qos: .userInitiated)
    private var statesByTaskID: [Int: ChunkedRequestState] = [:]
    private var statesByRequestID: [ObjectIdentifier: ChunkedRequestState] = [:]
    private var waitersByInflightTaskID: [Int: [ChunkedRequestState]] = [:]
    private var knownContentLength: Int64?
    private var currentSource: String
    private var currentItag: Int
    private var pinnedCacheKey: String?
    private var loggedFirstChunk = false
    private var isInvalidated = false
    private var bytesServedTotal: Int64 = 0
    private var reResolveAttempts = 0
    private var isReResolving = false
    private var statesWaitingForReResolve: [ChunkedRequestState] = []
    private var reResolveTask: Task<Void, Never>?
    private var session: URLSession!

    /// Constructs a synthetic `ResolvedAudioStream` backed by a fully cached `AudioDiskCache` entry
    /// so `PlaybackController` can start playback immediately with zero network calls (including in airplane mode).
    static func makeCachedStream(for entry: AudioDiskCacheEntryIndex, fallbackDuration: Double? = nil) -> ResolvedAudioStream {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = cachedOnlySyntheticHost
        comps.path = "/videoplayback"
        comps.queryItems = [
            URLQueryItem(name: "itag", value: String(entry.itag)),
            URLQueryItem(name: "clen", value: String(entry.totalLength)),
        ]
        let url = comps.url ?? URL(string: "https://\(cachedOnlySyntheticHost)/videoplayback")!
        return ResolvedAudioStream(
            url: url,
            headers: [:],
            mimeType: entry.mimeType,
            bitrateKbps: entry.bitrateKbps,
            sampleRateHz: entry.sampleRateHz,
            clientName: entry.clientName ?? "DISK_CACHE",
            isHLS: false,
            durationSeconds: entry.durationSeconds ?? fallbackDuration,
            bitDepth: entry.bitDepth,
            losslessOrigin: entry.losslessOrigin,
            cacheSource: entry.source,
            cacheFormatId: entry.itag
        )
    }

    init(
        stream: ResolvedAudioStream,
        videoId: String? = nil,
        track: Track? = nil,
        diskCache: AudioDiskCache? = nil,
        onReResolve: (@Sendable () async throws -> ResolvedAudioStream)? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.stream = stream
        self.isSyntheticCacheOnlyStream = (stream.url.host?.lowercased() == Self.cachedOnlySyntheticHost)
        self.videoId = videoId
        self.trackInfo = track
        self.diskCache = diskCache
        self.onReResolve = onReResolve
        self.knownContentLength = Self.parseClen(from: stream.url)
        self.currentSource = stream.cacheSource
        self.currentItag = stream.cacheFormatId ?? AudioDiskCache.parseItag(from: stream.url) ?? 0
        super.init()
        let config = sessionConfiguration ?? {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.timeoutIntervalForRequest = 20
            cfg.httpMaximumConnectionsPerHost = 2
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            return cfg
        }()
        let opQueue = OperationQueue()
        opQueue.underlyingQueue = delegateQueue
        opQueue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: opQueue)

        if diskCache != nil, videoId != nil {
            delegateQueue.async { [weak self] in
                self?.refreshPinnedCacheKey()
            }
        }
    }

    func makeAsset() -> AVURLAsset {
        var comps = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)
        let origScheme = comps?.scheme ?? "https"
        comps?.scheme = Self.customSchemePrefix + origScheme
        let proxiedURL = comps?.url ?? stream.url
        let asset = AVURLAsset(url: proxiedURL)
        asset.resourceLoader.setDelegate(self, queue: delegateQueue)
        return asset
    }

    /// Thread-safe teardown: executes all state & `AVAssetResourceLoadingRequest` cleanup on `delegateQueue`.
    func invalidate() {
        delegateQueue.async { [self] in
            guard !isInvalidated else { return }
            isInvalidated = true
            reResolveTask?.cancel()
            reResolveTask = nil

            let states = Array(statesByRequestID.values)
            statesByTaskID.removeAll()
            statesByRequestID.removeAll()
            waitersByInflightTaskID.removeAll()
            statesWaitingForReResolve.removeAll()
            isReResolving = false

            for state in states {
                flushChunkBufferToCache(for: state)
                state.currentTask?.cancel()
                state.currentTask = nil
                if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
                    state.loadingRequest.finishLoading()
                }
            }
            unpinCurrentCacheKey()
            session.invalidateAndCancel()
        }
    }

    /// Test-only seam to submit a mock `StreamLoadingRequest` directly on `delegateQueue`.
    internal func submitLoadingRequestForTesting(_ request: any StreamLoadingRequest) {
        delegateQueue.async { [self] in
            _ = handleLoadingRequest(request)
        }
    }

    /// Test-only seam to cancel a mock `StreamLoadingRequest` on `delegateQueue`.
    internal func cancelLoadingRequestForTesting(_ request: any StreamLoadingRequest) {
        delegateQueue.async { [self] in
            cancelLoadingRequest(identity: request.identity)
        }
    }

    /// Test-only barrier ensuring all queued work on `delegateQueue` has finished.
    internal func drainDelegateQueueForTesting() {
        delegateQueue.sync {}
    }

    /// Builds a proxied `rechord-stream-` URL matching `makeAsset()` for unit tests.
    internal static func proxiedURL(for url: URL) -> URL {
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let origScheme = comps?.scheme ?? "https"
        comps?.scheme = customSchemePrefix + origScheme
        return comps?.url ?? url
    }

    // MARK: - Pure Range & Clamping Helpers (Unit Tested)

    /// Computes `(startOffset, targetEnd, shouldFinishImmediately)` from an `AVAssetResourceLoadingDataRequest`.
    static func computeByteRange(
        requestedOffset: Int64,
        currentOffset: Int64,
        requestedLength: Int,
        requestsAllDataToEndOfResource: Bool,
        knownContentLength: Int64?
    ) -> (startOffset: Int64, targetEnd: Int64?, finishImmediately: Bool) {
        let startOffset = currentOffset > 0 ? currentOffset : requestedOffset
        if requestsAllDataToEndOfResource {
            if let total = knownContentLength, total > 0 {
                if startOffset >= total {
                    return (startOffset, total - 1, true)
                }
                return (startOffset, total - 1, false)
            }
            return (startOffset, nil, false)
        }
        guard requestedLength > 0 else {
            return (startOffset, nil, true)
        }
        let requestEnd = requestedOffset + Int64(requestedLength) - 1
        if startOffset > requestEnd {
            return (startOffset, requestEnd, true)
        }
        return (startOffset, requestEnd, false)
    }

    /// Clamps an incoming chunk so `dataRequest.respond(with:)` never writes past `targetEnd`.
    static func clampedPayload(_ data: Data, nextOffset: Int64, targetEnd: Int64?) -> Data {
        guard let targetEnd else { return data }
        let remaining = targetEnd - nextOffset + 1
        guard remaining > 0 else { return Data() }
        if Int64(data.count) <= remaining {
            return data
        }
        return data.prefix(Int(remaining))
    }

    /// Returns true if an HTTP status or `URLError` is eligible for mid-song stream re-resolve
    /// (expired YT googlevideo `403`, expired Monochrome session `401`, or expired CDN `410`).
    static func isRetryableMidSongFailure(statusCode: Int?, error: NSError?) -> Bool {
        if let statusCode, statusCode == 401 || statusCode == 403 || statusCode == 410 {
            return true
        }
        if let error, error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorNetworkConnectionLost,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorTimedOut:
                return true
            default:
                return false
            }
        }
        return false
    }

    // MARK: - AVAssetResourceLoaderDelegate (runs on `delegateQueue`)

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        handleLoadingRequest(LiveStreamLoadingRequest(loadingRequest))
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        cancelLoadingRequest(identity: ObjectIdentifier(loadingRequest))
    }

    private func handleLoadingRequest(_ loadingRequest: any StreamLoadingRequest) -> Bool {
        guard !isInvalidated else { return false }
        guard restoredURL(from: loadingRequest.url) != nil else {
            return false
        }

        let chunkSize = Self.chunkSize(for: stream.url)
        let startOffset: Int64
        let targetEnd: Int64?

        if loadingRequest.hasDataRequest {
            let total = knownContentLength ?? Self.parseClen(from: stream.url)
            let range = Self.computeByteRange(
                requestedOffset: loadingRequest.requestedOffset,
                currentOffset: loadingRequest.currentOffset,
                requestedLength: loadingRequest.requestedLength,
                requestsAllDataToEndOfResource: loadingRequest.requestsAllDataToEndOfResource,
                knownContentLength: total
            )
            if range.finishImmediately {
                if !loadingRequest.isFinished && !loadingRequest.isCancelled {
                    loadingRequest.finishLoading()
                }
                return true
            }
            startOffset = range.startOffset
            targetEnd = range.targetEnd
        } else {
            startOffset = 0
            targetEnd = 1
        }

        let state = ChunkedRequestState(
            loadingRequest: loadingRequest,
            chunkSize: chunkSize,
            startOffset: startOffset,
            targetEnd: targetEnd
        )
        let reqID = loadingRequest.identity
        statesByRequestID[reqID] = state

        if isReResolving {
            statesWaitingForReResolve.append(state)
        } else {
            startNextChunk(for: state)
        }
        return true
    }

    private func cancelLoadingRequest(identity reqID: ObjectIdentifier) {
        let state = statesByRequestID.removeValue(forKey: reqID)
        if let state {
            flushChunkBufferToCache(for: state)
        }
        if let taskID = state?.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
            resumeWaiters(forTaskID: taskID)
        }
        for key in Array(waitersByInflightTaskID.keys) {
            waitersByInflightTaskID[key]?.removeAll { $0.loadingRequest.identity == reqID }
            if waitersByInflightTaskID[key]?.isEmpty == true {
                waitersByInflightTaskID.removeValue(forKey: key)
            }
        }
        statesWaitingForReResolve.removeAll { $0.loadingRequest.identity == reqID }
        state?.currentTask?.cancel()
        state?.currentTask = nil
    }

    // MARK: - Disk Cache Helpers (runs on `delegateQueue`)

    private func activeCacheKey() -> String? {
        guard !stream.isHLS,
              let videoId, !videoId.isEmpty,
              let total = knownContentLength, total > 0
        else {
            return nil
        }
        return AudioDiskCache.makeKey(
            source: currentSource,
            videoId: videoId,
            itag: currentItag,
            totalLength: total
        )
    }

    private func activeStreamMetadata() -> AudioCacheStreamMetadata {
        AudioCacheStreamMetadata(
            mimeType: stream.mimeType,
            bitrateKbps: stream.bitrateKbps,
            sampleRateHz: stream.sampleRateHz,
            durationSeconds: stream.durationSeconds,
            clientName: stream.clientName,
            bitDepth: stream.bitDepth,
            losslessOrigin: stream.losslessOrigin,
            trackTitle: trackInfo?.title,
            trackArtist: trackInfo?.artist,
            trackAlbum: trackInfo?.album,
            trackArtworkURLString: trackInfo?.artworkURLString
        )
    }

    private func refreshPinnedCacheKey() {
        guard let diskCache, !isInvalidated else { return }
        let nextKey = activeCacheKey()
        guard nextKey != pinnedCacheKey else { return }
        if let oldKey = pinnedCacheKey {
            diskCache.unpinActiveKey(oldKey)
        }
        pinnedCacheKey = nextKey
        if let nextKey {
            diskCache.pinActiveKey(nextKey)
        }
    }

    private func unpinCurrentCacheKey() {
        guard let diskCache, let oldKey = pinnedCacheKey else { return }
        pinnedCacheKey = nil
        diskCache.unpinActiveKey(oldKey)
    }

    private func flushChunkBufferToCache(for state: ChunkedRequestState, synchronous: Bool = false) {
        guard !state.chunkBuffer.isEmpty else { return }
        let data = state.chunkBuffer
        let start = state.chunkStartOffset
        let end = start + Int64(data.count)
        let source = state.chunkSource
        let key = state.chunkCacheKey
        let itag = state.chunkItag
        let totalLength = state.chunkTotalLength
        let metadata = state.chunkMetadata

        state.chunkBuffer.removeAll(keepingCapacity: true)

        guard let diskCache,
              let videoId, !videoId.isEmpty,
              let key,
              let metadata,
              totalLength > 0,
              start >= 0,
              end > start,
              end <= totalLength
        else {
            return
        }

        if synchronous {
            _ = diskCache.writeSync(
                key: key,
                source: source,
                videoId: videoId,
                itag: itag,
                totalLength: totalLength,
                range: start..<end,
                data: data,
                metadata: metadata
            )
        } else {
            diskCache.writeAsync(
                key: key,
                source: source,
                videoId: videoId,
                itag: itag,
                totalLength: totalLength,
                range: start..<end,
                data: data,
                metadata: metadata
            )
        }
    }

    private func resumeWaiters(forTaskID taskID: Int) {
        guard let waiters = waitersByInflightTaskID.removeValue(forKey: taskID), !waiters.isEmpty else {
            return
        }
        for waiter in waiters {
            guard !isInvalidated,
                  !waiter.loadingRequest.isFinished,
                  !waiter.loadingRequest.isCancelled
            else {
                continue
            }
            delegateQueue.async { [weak self] in
                self?.startNextChunk(for: waiter)
            }
        }
    }

    // MARK: - Chunk Scheduling (Cache-First Read-Through -> Network, runs on `delegateQueue`)

    private func startNextChunk(for state: ChunkedRequestState) {
        guard !isInvalidated, !state.loadingRequest.isCancelled, !state.loadingRequest.isFinished else {
            cleanup(state)
            return
        }

        let start = state.nextOffset
        // Align chunk fetch boundaries to fixed `chunkSize` blocks so shifted AVPlayer startup probes
        // (e.g. offset 4096..EOF) share the exact same [0, chunkSize-1] block as offset 0..EOF and coalesce cleanly.
        let alignedBlockEnd = ((start / state.chunkSize) + 1) * state.chunkSize - 1
        let end: Int64
        if let targetEnd = state.targetEnd {
            let clampedTarget = knownContentLength.map { min(targetEnd, $0 - 1) } ?? targetEnd
            end = min(alignedBlockEnd, clampedTarget)
        } else if let known = knownContentLength, known > 0 {
            end = min(alignedBlockEnd, known - 1)
        } else {
            end = alignedBlockEnd
        }

        guard end >= start else {
            finish(state, error: nil)
            return
        }

        let requestedChunkBytes = end - start + 1

        // B8.3: Cache-first read-through — serve directly from disk if this byte range is fully cached.
        var missedCache = false
        if let diskCache,
           let videoId, !videoId.isEmpty,
           let cacheKey = activeCacheKey(),
           let total = knownContentLength, total > 0 {
            let readEndExclusive = min(end + 1, total)
            if readEndExclusive > start,
               let cachedData = diskCache.readSync(key: cacheKey, range: start..<readEndExclusive) {
                refreshPinnedCacheKey()
                if state.loadingRequest.hasContentInformationRequest {
                    let utType = resolvedUTType()
                    state.loadingRequest.populateContentInformation(
                        contentType: utType,
                        contentLength: total,
                        byteRangeSupported: true
                    )
                }

                let payload = Self.clampedPayload(cachedData, nextOffset: state.nextOffset, targetEnd: state.targetEnd)
                let deliveredCount = Int64(payload.count)
                AppLog.log(
                    "Cache",
                    "Cache hit videoId=\(videoId) itag=\(currentItag) bytes=\(deliveredCount)",
                    level: .info
                )

                if state.loadingRequest.hasDataRequest, !payload.isEmpty {
                    state.bytesReceivedInCurrentChunk = deliveredCount
                    state.bytesDelivered += deliveredCount
                    bytesServedTotal += deliveredCount
                    state.nextOffset += deliveredCount
                    state.loadingRequest.respond(with: payload)
                }

                if state.loadingRequest.hasDataRequest,
                   let targetEnd = state.targetEnd,
                   state.nextOffset <= targetEnd,
                   state.nextOffset < total {
                    // Dispatch next cached chunk asynchronously on `delegateQueue` so cancellation /
                    // `invalidate()` interleaves cleanly without deep recursion.
                    delegateQueue.async { [weak self] in
                        self?.startNextChunk(for: state)
                    }
                    return
                }

                finish(state, error: nil)
                return
            } else {
                missedCache = true
            }
        }

        // If started in synthetic cache-only mode and the cached entry was evicted or corrupted,
        // recover seamlessly via `onReResolve` (or fail cleanly when offline).
        if isSyntheticCacheOnlyStream {
            if !isInvalidated, onReResolve != nil, reResolveAttempts < Self.maxReResolveAttempts {
                enqueueForMidSongReResolve(state, reason: "cache-fallback")
            } else {
                finish(state, error: URLError(.cannotLoadFromNetwork))
            }
            return
        }

        // Coalesce duplicate or overlapping in-flight byte ranges: if another active chunk task is already
        // fetching bytes starting at or before `start`, wait for it to finish and flush to cache so shifted
        // AVPlayer startup probes turn into instant disk cache hits instead of duplicate 1 MB fetches.
        if diskCache != nil,
           let total = knownContentLength, total > 0,
           !isSyntheticCacheOnlyStream,
           let (leaderTaskID, _) = statesByTaskID.first(where: { (_, leader) in
               leader.loadingRequest.identity != state.loadingRequest.identity
                   && leader.activeRangeEnd >= leader.activeRangeStart
                   && leader.activeRangeStart <= start
                   && leader.activeRangeEnd >= start
           }) {
            waitersByInflightTaskID[leaderTaskID, default: []].append(state)
            return
        }

        if missedCache, let videoId, !videoId.isEmpty {
            AppLog.log(
                "Cache",
                "Cache miss videoId=\(videoId) itag=\(currentItag) bytes=\(requestedChunkBytes)",
                level: .info
            )
        }

        let rangeHeader = "bytes=\(start)-\(end)"
        var req = URLRequest(url: stream.url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        for (key, value) in stream.headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        req.setValue(rangeHeader, forHTTPHeaderField: "Range")

        state.activeRangeStart = start
        state.activeRangeEnd = end
        state.bytesReceivedInCurrentChunk = 0
        state.shouldEarlyCancelWhenTargetReached = false
        state.resetChunkBuffer(
            startOffset: start,
            source: currentSource,
            cacheKey: activeCacheKey(),
            itag: currentItag,
            totalLength: knownContentLength ?? 0,
            metadata: diskCache != nil ? activeStreamMetadata() : nil
        )
        let task = session.dataTask(with: req)
        state.currentTask = task
        statesByTaskID[task.taskIdentifier] = state

        if !loggedFirstChunk {
            loggedFirstChunk = true
            AppLog.log("StreamLoader", "Proxying \(stream.clientName) via chunked URLSession (\(rangeHeader), chunk=\(state.chunkSize / 1024)KB)")
        }
        task.resume()
    }

    // MARK: - Mid-Song Stream Re-Resolve (B2, runs on `delegateQueue`)

    private func canAttemptMidSongReResolve(statusCode: Int?, error: NSError?) -> Bool {
        guard !isInvalidated,
              onReResolve != nil,
              bytesServedTotal > 0,
              reResolveAttempts < Self.maxReResolveAttempts
        else {
            return false
        }
        return Self.isRetryableMidSongFailure(statusCode: statusCode, error: error)
    }

    private func enqueueForMidSongReResolve(_ state: ChunkedRequestState, reason: String) {
        flushChunkBufferToCache(for: state)
        if let taskID = state.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
            resumeWaiters(forTaskID: taskID)
        }
        state.currentTask = nil

        if !statesWaitingForReResolve.contains(where: { $0.loadingRequest.identity == state.loadingRequest.identity }) {
            statesWaitingForReResolve.append(state)
        }

        guard !isReResolving else { return }
        guard let onReResolve else {
            failWaitingStates(with: URLError(.cannotLoadFromNetwork))
            return
        }

        isReResolving = true
        reResolveAttempts += 1
        let attempt = reResolveAttempts
        AppLog.log(
            "YT-Stream",
            "Mid-song re-resolve attempt \(attempt)/\(Self.maxReResolveAttempts) after \(reason)",
            level: .info
        )

        reResolveTask = Task { [weak self] in
            do {
                let refreshed = try await onReResolve()
                self?.delegateQueue.async { [weak self] in
                    guard let self, !self.isInvalidated else { return }
                    let previousSource = self.currentSource
                    let previousItag = self.currentItag
                    let refreshedItag = refreshed.cacheFormatId ?? AudioDiskCache.parseItag(from: refreshed.url) ?? 0
                    self.stream = refreshed
                    self.isSyntheticCacheOnlyStream = (refreshed.url.host?.lowercased() == Self.cachedOnlySyntheticHost)
                    self.currentSource = refreshed.cacheSource
                    self.currentItag = refreshedItag
                    if let clen = Self.parseClen(from: refreshed.url), clen > 0 {
                        self.knownContentLength = clen
                    } else if refreshedItag != previousItag || refreshed.cacheSource != previousSource {
                        // Do not carry the old format's content length onto a different source/itag;
                        // wait for the refreshed stream's Content-Range header before caching.
                        self.knownContentLength = nil
                    }
                    self.refreshPinnedCacheKey()
                    self.isReResolving = false
                    self.reResolveTask = nil
                    let waiting = self.statesWaitingForReResolve
                    self.statesWaitingForReResolve.removeAll()
                    AppLog.log(
                        "YT-Stream",
                        "Mid-song re-resolve succeeded (client=\(refreshed.clientName), resuming \(waiting.count) request(s))",
                        level: .info
                    )
                    for pending in waiting {
                        self.startNextChunk(for: pending)
                    }
                }
            } catch {
                self?.delegateQueue.async { [weak self] in
                    guard let self, !self.isInvalidated else { return }
                    self.isReResolving = false
                    self.reResolveTask = nil
                    AppLog.log("YT-Stream", "Mid-song re-resolve failed: \(error.localizedDescription)", level: .error)
                    self.failWaitingStates(with: error)
                }
            }
        }
    }

    private func failWaitingStates(with error: Error) {
        let waiting = statesWaitingForReResolve
        statesWaitingForReResolve.removeAll()
        for pending in waiting {
            finish(pending, error: error)
        }
    }

    // MARK: - URLSessionDataDelegate (runs on `delegateQueue`)

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isInvalidated,
              let state = statesByTaskID[dataTask.taskIdentifier],
              !state.loadingRequest.isCancelled
        else {
            completionHandler(.cancel)
            return
        }

        if let http = response as? HTTPURLResponse {
            // Clean EOF if a trailing chunk hits HTTP 416 after bytes were already delivered.
            if http.statusCode == 416 && (state.bytesDelivered > 0 || bytesServedTotal > 0) {
                AppLog.log("StreamLoader", "HTTP 416 at offset=\(state.nextOffset) after bytes delivered; treating as clean EOF", level: .debug)
                finish(state, error: nil)
                completionHandler(.cancel)
                return
            }

            if !(200..<300).contains(http.statusCode) {
                let range = dataTask.originalRequest?.value(forHTTPHeaderField: "Range") ?? "-"
                AppLog.log("StreamLoader", "HTTP \(http.statusCode) for \(range)")
                if canAttemptMidSongReResolve(statusCode: http.statusCode, error: nil) {
                    enqueueForMidSongReResolve(state, reason: "status=\(http.statusCode)")
                    completionHandler(.cancel)
                    return
                }
                let err = NSError(
                    domain: NSURLErrorDomain,
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Stream request failed (HTTP \(http.statusCode))"]
                )
                finish(state, error: err)
                completionHandler(.cancel)
                return
            }

            // Never feed a full HTTP 200 payload starting at byte 0 into a non-zero offset request.
            if http.statusCode == 200 && state.nextOffset > 0 {
                AppLog.log("StreamLoader", "Rejected HTTP 200 for non-zero offset=\(state.nextOffset)", level: .error)
                finish(state, error: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }

            let parsedTotal = Self.parseTotalLength(from: http)
            let resolvedTotal = parsedTotal > 0 ? parsedTotal : (knownContentLength ?? Self.parseClen(from: stream.url) ?? 0)
            if resolvedTotal > 0 {
                knownContentLength = resolvedTotal
                if state.targetEnd == nil {
                    state.targetEnd = resolvedTotal - 1
                } else if let existingTarget = state.targetEnd, existingTarget >= resolvedTotal {
                    state.targetEnd = resolvedTotal - 1
                }
                if state.chunkTotalLength != resolvedTotal || state.chunkCacheKey == nil {
                    state.chunkTotalLength = resolvedTotal
                    state.chunkCacheKey = activeCacheKey()
                    refreshPinnedCacheKey()
                }
            }

            if http.statusCode == 200, let targetEnd = state.targetEnd {
                let needed = max(0, targetEnd - state.nextOffset + 1)
                let expected = http.expectedContentLength
                state.shouldEarlyCancelWhenTargetReached = (expected < 0 || expected > needed)
            } else {
                state.shouldEarlyCancelWhenTargetReached = false
            }

            if state.loadingRequest.hasContentInformationRequest {
                let utType = resolvedUTType()
                let rangeSupported = Self.supportsByteRanges(for: http)
                state.loadingRequest.populateContentInformation(
                    contentType: utType,
                    contentLength: resolvedTotal,
                    byteRangeSupported: rangeSupported
                )
                AppLog.log("StreamLoader", "Content info: HTTP \(http.statusCode) length=\(resolvedTotal) type=\(utType) ranges=\(rangeSupported)")
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isInvalidated,
              let state = statesByTaskID[dataTask.taskIdentifier],
              !state.loadingRequest.isCancelled
        else {
            return
        }

        let payload = Self.clampedPayload(data, nextOffset: state.nextOffset, targetEnd: state.targetEnd)
        guard !payload.isEmpty else { return }

        let count = Int64(payload.count)
        state.bytesReceivedInCurrentChunk += count
        state.bytesDelivered += count
        bytesServedTotal += count
        state.nextOffset += count
        if diskCache != nil, state.chunkCacheKey != nil {
            state.chunkBuffer.append(payload)
        }
        state.loadingRequest.respond(with: payload)

        if state.shouldEarlyCancelWhenTargetReached,
           let targetEnd = state.targetEnd,
           state.nextOffset > targetEnd {
            // Avoid stalling AVPlayer by downloading an entire HTTP 200 file on a small probe.
            let taskToCancel = state.currentTask
            if let taskID = taskToCancel?.taskIdentifier {
                statesByTaskID.removeValue(forKey: taskID)
                resumeWaiters(forTaskID: taskID)
            }
            state.currentTask = nil
            finish(state, error: nil)
            taskToCancel?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        guard !isInvalidated,
              let state = statesByTaskID.removeValue(forKey: taskID)
        else {
            resumeWaiters(forTaskID: taskID)
            return
        }
        let hasWaiters = !(waitersByInflightTaskID[taskID]?.isEmpty ?? true)
        guard !state.loadingRequest.isFinished, !state.loadingRequest.isCancelled else {
            flushChunkBufferToCache(for: state, synchronous: hasWaiters)
            resumeWaiters(forTaskID: taskID)
            return
        }

        if let error = error as NSError? {
            flushChunkBufferToCache(for: state, synchronous: hasWaiters)
            resumeWaiters(forTaskID: taskID)
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                // If waiting for mid-song re-resolve, leave state queued; otherwise clean up.
                if !statesWaitingForReResolve.contains(where: { $0.loadingRequest.identity == state.loadingRequest.identity }) {
                    cleanup(state)
                }
                return
            }
            AppLog.log("StreamLoader", "Task error: \(error.localizedDescription) [\(error.domain) \(error.code)]")
            if canAttemptMidSongReResolve(statusCode: nil, error: error) {
                enqueueForMidSongReResolve(state, reason: "status=\(error.code)")
                return
            }
            finish(state, error: error)
            return
        }

        // Persist the completed chunk to `AudioDiskCache` (synchronously when coalesced waiters are pending
        // so they immediately get a 0ms disk cache hit on resume).
        flushChunkBufferToCache(for: state, synchronous: hasWaiters)
        resumeWaiters(forTaskID: taskID)

        // If AVPlayer asked for a range larger than one chunk (e.g. open-ended to EOF),
        // seamlessly issue the next bounded Range chunk until targetEnd is reached.
        if state.loadingRequest.hasDataRequest,
           let targetEnd = state.targetEnd,
           state.nextOffset <= targetEnd {
            if state.bytesReceivedInCurrentChunk > 0 {
                startNextChunk(for: state)
                return
            }
            // 0 bytes returned before reaching targetEnd: clean EOF only if we already reached knownContentLength.
            if let known = knownContentLength, known > 0, state.nextOffset >= known {
                finish(state, error: nil)
                return
            }
            if state.bytesDelivered > 0, state.loadingRequest.requestsAllDataToEndOfResource {
                finish(state, error: nil)
                return
            }
            finish(state, error: URLError(.networkConnectionLost))
            return
        }

        finish(state, error: nil)
    }

    // MARK: - Helpers

    private func finish(_ state: ChunkedRequestState, error: Error?) {
        flushChunkBufferToCache(for: state)
        cleanup(state)
        guard !state.loadingRequest.isFinished, !state.loadingRequest.isCancelled else { return }
        if let error {
            state.loadingRequest.finishLoading(with: error)
        } else {
            state.loadingRequest.finishLoading()
        }
    }

    private func cleanup(_ state: ChunkedRequestState) {
        let reqID = state.loadingRequest.identity
        statesByRequestID.removeValue(forKey: reqID)
        if let taskID = state.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
            resumeWaiters(forTaskID: taskID)
        }
        for key in Array(waitersByInflightTaskID.keys) {
            waitersByInflightTaskID[key]?.removeAll { $0.loadingRequest.identity == reqID }
            if waitersByInflightTaskID[key]?.isEmpty == true {
                waitersByInflightTaskID.removeValue(forKey: key)
            }
        }
        statesWaitingForReResolve.removeAll { $0.loadingRequest.identity == reqID }
        state.currentTask = nil
    }

    private func restoredURL(from proxied: URL?) -> URL? {
        guard let proxied, var comps = URLComponents(url: proxied, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme, scheme.hasPrefix(Self.customSchemePrefix)
        else {
            return nil
        }
        comps.scheme = String(scheme.dropFirst(Self.customSchemePrefix.count))
        return comps.url
    }

    internal static func resolvedUTType(for mimeType: String) -> String {
        let lower = mimeType.lowercased()
        if lower.contains("flac") {
            return UTType("org.xiph.flac")?.identifier ?? "org.xiph.flac"
        }
        if lower.contains("mpeg") || lower.contains("mp3") {
            return UTType.mp3.identifier
        }
        if lower.contains("wav") {
            return UTType.wav.identifier
        }
        if lower.contains("aiff") || lower.contains("aif") {
            return UTType.aiff.identifier
        }
        if lower.hasPrefix("video/mp4") {
            return UTType.mpeg4Movie.identifier
        }
        return UTType.mpeg4Audio.identifier
    }

    private func resolvedUTType() -> String {
        Self.resolvedUTType(for: stream.mimeType)
    }

    private static func chunkSize(for url: URL) -> Int64 {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let cParam = comps.queryItems?.first(where: { $0.name == "c" })?.value?.uppercased()
        else {
            return defaultChunkBytes
        }
        if cParam.hasPrefix("ANDROID_VR") || cParam.hasPrefix("TVHTML5_SIMPLY") {
            return smallChunkBytes
        }
        return defaultChunkBytes
    }

    static func parseClen(from url: URL) -> Int64? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "clen" })?.value,
              let clen = Int64(raw), clen > 0
        else {
            return nil
        }
        return clen
    }

    internal static func supportsByteRanges(for response: HTTPURLResponse) -> Bool {
        if response.statusCode == 206 {
            return true
        }
        if let acceptRanges = response.value(forHTTPHeaderField: "Accept-Ranges"),
           acceptRanges.localizedCaseInsensitiveContains("bytes") {
            return true
        }
        return false
    }

    static func parseTotalLength(from response: HTTPURLResponse) -> Int64 {
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let totalStr = contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        return max(0, response.expectedContentLength)
    }
}
