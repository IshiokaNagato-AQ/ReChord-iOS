// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Bridges `AVURLAsset` range requests through `URLSession` so `googlevideo.com` receives the exact
/// client `User-Agent` and headers (which CoreMedia strips/overrides on `AVURLAssetHTTPHeaderFieldsKey`).
final class OnlineStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private static let customSchemePrefix = "rechord-stream-"

    private let stream: ResolvedAudioStream
    private let delegateQueue = DispatchQueue(label: "com.rechord.audio.resourceloader", qos: .userInitiated)
    private let lock = NSLock()
    private var activeTasks: [Int: (request: AVAssetResourceLoadingRequest, task: URLSessionDataTask)] = [:]
    private var loggedFirstRange = false
    private var session: URLSession!

    init(stream: ResolvedAudioStream) {
        self.stream = stream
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
        let pairs = Array(activeTasks.values)
        activeTasks.removeAll()
        lock.unlock()

        for pair in pairs {
            pair.task.cancel()
            if !pair.request.isFinished && !pair.request.isCancelled {
                pair.request.finishLoading()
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

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        for (key, value) in stream.headers {
            req.setValue(value, forHTTPHeaderField: key)
        }

        let rangeHeader: String
        if let dataRequest = loadingRequest.dataRequest {
            let start = dataRequest.currentOffset > 0 ? dataRequest.currentOffset : dataRequest.requestedOffset
            if dataRequest.requestsAllDataToEndOfResource {
                rangeHeader = "bytes=\(start)-"
            } else {
                let end = max(start, start + Int64(dataRequest.requestedLength) - 1)
                rangeHeader = "bytes=\(start)-\(end)"
            }
        } else {
            rangeHeader = "bytes=0-1"
        }
        req.setValue(rangeHeader, forHTTPHeaderField: "Range")

        let task = session.dataTask(with: req)
        lock.lock()
        activeTasks[task.taskIdentifier] = (loadingRequest, task)
        let shouldLog = !loggedFirstRange
        loggedFirstRange = true
        lock.unlock()

        if shouldLog {
            AppLog.log("StreamLoader", "Proxying \(stream.clientName) via URLSession (\(rangeHeader))")
        }
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        lock.lock()
        let match = activeTasks.first { $0.value.request === loadingRequest }
        if let key = match?.key {
            activeTasks.removeValue(forKey: key)
        }
        lock.unlock()
        match?.value.task.cancel()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let entry = activeTasks[dataTask.taskIdentifier]
        lock.unlock()
        guard let loadingRequest = entry?.request else {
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
                if !loadingRequest.isFinished && !loadingRequest.isCancelled {
                    loadingRequest.finishLoading(with: err)
                }
                lock.lock()
                activeTasks.removeValue(forKey: dataTask.taskIdentifier)
                lock.unlock()
                completionHandler(.cancel)
                return
            }

            if let info = loadingRequest.contentInformationRequest {
                info.contentType = resolvedUTType()
                info.contentLength = Self.parseTotalLength(from: http)
                info.isByteRangeAccessSupported = true
                AppLog.log("StreamLoader", "Content info: HTTP \(http.statusCode) length=\(info.contentLength) type=\(info.contentType ?? "-")")
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let entry = activeTasks[dataTask.taskIdentifier]
        lock.unlock()
        guard let loadingRequest = entry?.request, !loadingRequest.isCancelled else { return }
        loadingRequest.dataRequest?.respond(with: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let entry = activeTasks.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let loadingRequest = entry?.request, !loadingRequest.isFinished, !loadingRequest.isCancelled else {
            return
        }

        if let error = error as NSError?, !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) {
            AppLog.log("StreamLoader", "Task error: \(error.localizedDescription) [\(error.domain) \(error.code)]")
            loadingRequest.finishLoading(with: error)
        } else {
            loadingRequest.finishLoading()
        }
    }

    // MARK: - Helpers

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
