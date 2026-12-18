// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Bridges `AVURLAsset` range requests through `URLSession` using bounded byte-range chunks
/// (never open-ended `bytes=0-`), matching YumaPlayer's `ChunkedDataSource` so `googlevideo.com`
/// receives both the exact client headers and bounded `Range: bytes=start-end` requests.
final class OnlineStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private static let customSchemePrefix = "rechord-stream-"
    private static let defaultChunkBytes: Int64 = 1024 * 1024      // 1 MB
    private static let smallChunkBytes: Int64 = 512 * 1024         // 512 KB (ANDROID_VR / TVHTML5_SIMPLY)

    private final class ChunkedRequestState {
        let loadingRequest: AVAssetResourceLoadingRequest
        let url: URL
        let chunkSize: Int64
        var nextOffset: Int64
        var targetEnd: Int64?
        var currentTask: URLSessionDataTask?
        var bytesReceivedInCurrentChunk: Int64 = 0

        init(
            loadingRequest: AVAssetResourceLoadingRequest,
            url: URL,
            chunkSize: Int64,
            startOffset: Int64,
            targetEnd: Int64?
        ) {
            self.loadingRequest = loadingRequest
            self.url = url
            self.chunkSize = chunkSize
            self.nextOffset = startOffset
            self.targetEnd = targetEnd
        }
    }

    private let stream: ResolvedAudioStream
    private let delegateQueue = DispatchQueue(label: "com.rechord.audio.resourceloader", qos: .userInitiated)
    private let lock = NSLock()
    private var statesByTaskID: [Int: ChunkedRequestState] = [:]
    private var statesByRequestID: [ObjectIdentifier: ChunkedRequestState] = [:]
    private var knownContentLength: Int64?
    private var loggedFirstChunk = false
    private var session: URLSession!

    init(stream: ResolvedAudioStream) {
        self.stream = stream
        self.knownContentLength = Self.parseClen(from: stream.url)
        super.init()
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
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

    func invalidate() {
        lock.lock()
        let states = Array(statesByRequestID.values)
        statesByTaskID.removeAll()
        statesByRequestID.removeAll()
        lock.unlock()

        for state in states {
            state.currentTask?.cancel()
            if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
                state.loadingRequest.finishLoading()
            }
        }
        session.invalidateAndCancel()
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let url = restoredURL(from: loadingRequest.request.url) else {
            return false
        }

        let chunkSize = Self.chunkSize(for: url)
        let startOffset: Int64
        let targetEnd: Int64?

        if let dataRequest = loadingRequest.dataRequest {
            startOffset = dataRequest.currentOffset > 0 ? dataRequest.currentOffset : dataRequest.requestedOffset
            if dataRequest.requestsAllDataToEndOfResource {
                if let total = knownContentLength ?? Self.parseClen(from: url), total > 0 {
                    targetEnd = max(startOffset, total - 1)
                } else {
                    targetEnd = nil
                }
            } else {
                targetEnd = max(startOffset, startOffset + Int64(dataRequest.requestedLength) - 1)
            }
        } else {
            startOffset = 0
            targetEnd = 1
        }

        let state = ChunkedRequestState(
            loadingRequest: loadingRequest,
            url: url,
            chunkSize: chunkSize,
            startOffset: startOffset,
            targetEnd: targetEnd
        )
        let reqID = ObjectIdentifier(loadingRequest)
        lock.lock()
        statesByRequestID[reqID] = state
        lock.unlock()

        startNextChunk(for: state)
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let reqID = ObjectIdentifier(loadingRequest)
        lock.lock()
        let state = statesByRequestID.removeValue(forKey: reqID)
        if let taskID = state?.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
        }
        lock.unlock()
        state?.currentTask?.cancel()
    }

    // MARK: - Chunk Scheduling

    private func startNextChunk(for state: ChunkedRequestState) {
        guard !state.loadingRequest.isCancelled, !state.loadingRequest.isFinished else {
            cleanup(state)
            return
        }

        let start = state.nextOffset
        let maxChunkEnd = start + state.chunkSize - 1
        let end: Int64
        if let targetEnd = state.targetEnd {
            end = min(maxChunkEnd, targetEnd)
        } else {
            end = maxChunkEnd
        }

        guard end >= start else {
            finish(state, error: nil)
            return
        }

        let rangeHeader = "bytes=\(start)-\(end)"
        var req = URLRequest(url: state.url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        for (key, value) in stream.headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        req.setValue(rangeHeader, forHTTPHeaderField: "Range")

        state.bytesReceivedInCurrentChunk = 0
        let task = session.dataTask(with: req)
        state.currentTask = task

        lock.lock()
        statesByTaskID[task.taskIdentifier] = state
        let shouldLog = !loggedFirstChunk
        loggedFirstChunk = true
        lock.unlock()

        if shouldLog {
            AppLog.log("StreamLoader", "Proxying \(stream.clientName) via chunked URLSession (\(rangeHeader), chunk=\(state.chunkSize / 1024)KB)")
        }
        task.resume()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let state = statesByTaskID[dataTask.taskIdentifier]
        lock.unlock()
        guard let state, !state.loadingRequest.isCancelled else {
            completionHandler(.cancel)
            return
        }

        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                let range = dataTask.originalRequest?.value(forHTTPHeaderField: "Range") ?? "-"
                AppLog.log("StreamLoader", "HTTP \(http.statusCode) for \(range)")
                let err = NSError(
                    domain: NSURLErrorDomain,
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Stream request failed (HTTP \(http.statusCode))"]
                )
                finish(state, error: err)
                completionHandler(.cancel)
                return
            }

            let parsedTotal = Self.parseTotalLength(from: http)
            let resolvedTotal = parsedTotal > 0 ? parsedTotal : (knownContentLength ?? Self.parseClen(from: state.url) ?? 0)
            if resolvedTotal > 0 {
                knownContentLength = resolvedTotal
                if state.targetEnd == nil {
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
        lock.lock()
        let state = statesByTaskID[dataTask.taskIdentifier]
        lock.unlock()
        guard let state, !state.loadingRequest.isCancelled else { return }

        state.bytesReceivedInCurrentChunk += Int64(data.count)
        state.nextOffset += Int64(data.count)
        state.loadingRequest.dataRequest?.respond(with: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let state = statesByTaskID.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let state, !state.loadingRequest.isFinished, !state.loadingRequest.isCancelled else {
            return
        }

        if let error = error as NSError? {
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                cleanup(state)
                return
            }
            AppLog.log("StreamLoader", "Task error: \(error.localizedDescription) [\(error.domain) \(error.code)]")
            finish(state, error: error)
            return
        }

        // If AVPlayer asked for a range larger than one chunk (e.g. open-ended to EOF),
        // seamlessly issue the next bounded Range chunk until targetEnd is reached.
        if state.loadingRequest.dataRequest != nil,
           state.bytesReceivedInCurrentChunk > 0,
           let targetEnd = state.targetEnd,
           state.nextOffset <= targetEnd {
            startNextChunk(for: state)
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
        lock.lock()
        statesByRequestID.removeValue(forKey: reqID)
        if let taskID = state.currentTask?.taskIdentifier {
            statesByTaskID.removeValue(forKey: taskID)
        }
        lock.unlock()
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

    private static func parseClen(from url: URL) -> Int64? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "clen" })?.value,
              let clen = Int64(raw), clen > 0
        else {
            return nil
        }
        return clen
    }

    private static func parseTotalLength(from response: HTTPURLResponse) -> Int64 {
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
