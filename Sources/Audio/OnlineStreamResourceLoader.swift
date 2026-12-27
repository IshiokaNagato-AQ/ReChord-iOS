// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Bridges `AVURLAsset` range requests through `URLSession` using bounded byte-range chunks
/// (never open-ended `bytes=0-`), matching YumaPlayer's `ChunkedDataSource` so `googlevideo.com`
/// receives both the exact client headers and bounded `Range: bytes=start-end` requests.
///
/// All mutable state and `AVAssetResourceLoadingRequest` callbacks are confined strictly to
/// `delegateQueue` so `invalidate()` never races with `AVAssetResourceLoader` or `URLSession`.
final class OnlineStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private static let customSchemePrefix = "rechord-stream-"
    private static let defaultChunkBytes: Int64 = 1024 * 1024      // 1 MB
    private static let smallChunkBytes: Int64 = 512 * 1024         // 512 KB (ANDROID_VR / TVHTML5_SIMPLY)
    static let maxReResolveAttempts = 2

    private final class ChunkedRequestState {
        let loadingRequest: AVAssetResourceLoadingRequest
        let chunkSize: Int64
        var nextOffset: Int64
        var targetEnd: Int64?
        var currentTask: URLSessionDataTask?
        var bytesReceivedInCurrentChunk: Int64 = 0
        var bytesDelivered: Int64 = 0

        init(
            loadingRequest: AVAssetResourceLoadingRequest,
            chunkSize: Int64,
            startOffset: Int64,
            targetEnd: Int64?
        ) {
            self.loadingRequest = loadingRequest
            self.chunkSize = chunkSize
            self.nextOffset = startOffset
            self.targetEnd = targetEnd
        }
    }

    // All mutable properties below are accessed exclusively on `delegateQueue`.
    private var stream: ResolvedAudioStream
    private let onReResolve: (@Sendable () async throws -> ResolvedAudioStream)?
    private let delegateQueue = DispatchQueue(label: "com.rechord.audio.resourceloader", qos: .userInitiated)
    private var statesByTaskID: [Int: ChunkedRequestState] = [:]
    private var statesByRequestID: [ObjectIdentifier: ChunkedRequestState] = [:]
    private var knownContentLength: Int64?
    private var loggedFirstChunk = false
    private var isInvalidated = false
    private var bytesServedTotal: Int64 = 0
    private var reResolveAttempts = 0
    private var isReResolving = false
    private var statesWaitingForReResolve: [ChunkedRequestState] = []
    private var reResolveTask: Task<Void, Never>?
    private var session: URLSession!

    init(
        stream: ResolvedAudioStream,
        onReResolve: (@Sendable () async throws -> ResolvedAudioStream)? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.stream = stream
        self.onReResolve = onReResolve
        self.knownContentLength = Self.parseClen(from: stream.url)
        super.init()
        let config = sessionConfiguration ?? {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.timeoutIntervalForRequest = 20
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            return cfg
        }()
        let opQueue = OperationQueue()
        opQueue.underlyingQueue = delegateQueue
        opQueue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: opQueue)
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
            statesWaitingForReResolve.removeAll()
            isReResolving = false

            for state in states {
                state.currentTask?.cancel()
                state.currentTask = nil
                if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
                    state.loadingRequest.finishLoading()
                }
            }
            session.invalidateAndCancel()
        }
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

    /// Returns true if an HTTP status or `URLError` is eligible for mid-song stream re-resolve.
    static func isRetryableMidSongFailure(statusCode: Int?, error: NSError?) -> Bool {
        if statusCode == 403 {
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
        guard !isInvalidated else { return false }
        guard restoredURL(from: loadingRequest.request.url) != nil else {
            return false
        }

        let chunkSize = Self.chunkSize(for: stream.url)
        let startOffset: Int64
        let targetEnd: Int64?

        if let dataRequest = loadingRequest.dataRequest {
            let total = knownContentLength ?? Self.parseClen(from: stream.url)
            let range = Self.computeByteRange(
                requestedOffset: dataRequest.requestedOffset,
                currentOffset: dataRequest.currentOffset,
                requestedLength: dataRequest.requestedLength,
                requestsAllDataToEndOfResource: dataRequest.requestsAllDataToEndOfResource,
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
        let reqID = ObjectIdentifier(loadingRequest)
        statesByRequestID[reqID] = state

        if isReResolving {
            statesWaitingForReResolve.append(state)
        } else {
            startNextChunk(for: state)
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let reqID = ObjectIdentifier(loadingRequest)
        let state = statesByRequestID.removeValue(forKey: reqID)
        if let taskID = state?.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
        }
        statesWaitingForReResolve.removeAll { ObjectIdentifier($0.loadingRequest) == reqID }
        state?.currentTask?.cancel()
        state?.currentTask = nil
    }

    // MARK: - Chunk Scheduling (runs on `delegateQueue`)

    private func startNextChunk(for state: ChunkedRequestState) {
        guard !isInvalidated, !state.loadingRequest.isCancelled, !state.loadingRequest.isFinished else {
            cleanup(state)
            return
        }

        let start = state.nextOffset
        let maxChunkEnd = start + state.chunkSize - 1
        let end: Int64
        if let targetEnd = state.targetEnd {
            let clampedTarget = knownContentLength.map { min(targetEnd, $0 - 1) } ?? targetEnd
            end = min(maxChunkEnd, clampedTarget)
        } else if let known = knownContentLength, known > 0 {
            end = min(maxChunkEnd, known - 1)
        } else {
            end = maxChunkEnd
        }

        guard end >= start else {
            finish(state, error: nil)
            return
        }

        let rangeHeader = "bytes=\(start)-\(end)"
        var req = URLRequest(url: stream.url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        for (key, value) in stream.headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        req.setValue(rangeHeader, forHTTPHeaderField: "Range")

        state.bytesReceivedInCurrentChunk = 0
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
        if let taskID = state.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
        }
        state.currentTask = nil

        if !statesWaitingForReResolve.contains(where: { ObjectIdentifier($0.loadingRequest) == ObjectIdentifier(state.loadingRequest) }) {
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
                    self.stream = refreshed
                    if let clen = Self.parseClen(from: refreshed.url), clen > 0 {
                        self.knownContentLength = clen
                    }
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
            }

            if let info = state.loadingRequest.contentInformationRequest {
                info.contentType = resolvedUTType()
                info.contentLength = resolvedTotal
                info.isByteRangeAccessSupported = true
                AppLog.log("StreamLoader", "Content info: HTTP \(http.statusCode) length=\(info.contentLength) type=\(info.contentType ?? "-")")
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
        state.loadingRequest.dataRequest?.respond(with: payload)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isInvalidated,
              let state = statesByTaskID.removeValue(forKey: task.taskIdentifier)
        else {
            return
        }
        guard !state.loadingRequest.isFinished, !state.loadingRequest.isCancelled else {
            return
        }

        if let error = error as NSError? {
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                // If waiting for mid-song re-resolve, leave state queued; otherwise clean up.
                if !statesWaitingForReResolve.contains(where: { ObjectIdentifier($0.loadingRequest) == ObjectIdentifier(state.loadingRequest) }) {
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

        // If AVPlayer asked for a range larger than one chunk (e.g. open-ended to EOF),
        // seamlessly issue the next bounded Range chunk until targetEnd is reached.
        if state.loadingRequest.dataRequest != nil,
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
            if state.bytesDelivered > 0, state.loadingRequest.dataRequest?.requestsAllDataToEndOfResource == true {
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
        cleanup(state)
        guard !state.loadingRequest.isFinished, !state.loadingRequest.isCancelled else { return }
        if let error {
            state.loadingRequest.finishLoading(with: error)
        } else {
            state.loadingRequest.finishLoading()
        }
    }

    private func cleanup(_ state: ChunkedRequestState) {
        let reqID = ObjectIdentifier(state.loadingRequest)
        statesByRequestID.removeValue(forKey: reqID)
        if let taskID = state.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
        }
        statesWaitingForReResolve.removeAll { ObjectIdentifier($0.loadingRequest) == reqID }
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

    private func resolvedUTType() -> String {
        let lower = stream.mimeType.lowercased()
        if lower.hasPrefix("video/mp4") {
            return UTType.mpeg4Movie.identifier
        }
        return UTType.mpeg4Audio.identifier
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
