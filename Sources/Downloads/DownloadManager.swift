// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Coordinates manual single-track, bulk (playlist/album/multiselect), and cache-promotion downloads.
///
/// Key guarantees:
/// - Max 2 concurrent downloads so foreground playback stays responsive.
/// - Zero-duplication storage optimization: promotes 100%-cached tracks straight from `AudioDiskCache`
///   without re-fetching over the network, and removes temporary cache copies once downloaded.
/// - Bounded streaming writes (`urlSession.bytes`) to `.part` staging files with container header
///   validation before atomic move into `Documents/Downloads/`.
/// - Enforces Wi-Fi-only preference and 250 MB free-storage safety headroom.
@MainActor
@Observable
public final class DownloadManager {
    public static let shared = DownloadManager()

    public static let maxConcurrentDownloads = 2
    public static let maxSingleFileBytes: Int64 = 512 * 1024 * 1024 // 512 MB safety cap
    public static let downloadChunkBytes: Int64 = 1024 * 1024 // 1 MB Range chunks (avoids YouTube single-stream throttling)
    public static let maxChunkRetryAttempts = 3

    private struct PersistedQueueEntry: Codable, Sendable {
        let id: String
        let track: Track
        let isPaused: Bool
        let addedAt: Date
    }

    public typealias LosslessResolveFn = @Sendable (_ track: Track, _ preferences: LosslessPreferencesSnapshot) async -> FlacStreamUrl?
    public typealias YouTubeResolveFn = @Sendable (_ videoId: String, _ quality: AudioQuality) async throws -> ResolvedAudioStream
    public typealias ArtworkFetchFn = @Sendable (_ url: URL) async -> Data?
    public typealias LyricsPrefetchFn = @Sendable (_ track: Track) async -> Void
    public typealias SpotifyMatchFn = @Sendable (_ reference: SpotifyTrackReference) async -> Track?

    public private(set) var activeItems: [ActiveDownloadItem] = []
    public private(set) var spotifyBatchResolvingCount: Int = 0

    @ObservationIgnored public let store: DownloadStore
    @ObservationIgnored public let preferences: DownloadPreferencesStore
    @ObservationIgnored private let diskCache: AudioDiskCache
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private let ownsURLSession: Bool
    @ObservationIgnored private let losslessResolver: LosslessResolveFn
    @ObservationIgnored private let youtubeResolver: YouTubeResolveFn
    @ObservationIgnored private let networkSnapshotProvider: @Sendable () -> NetworkPathSnapshot
    @ObservationIgnored private let freeSpaceProvider: @Sendable () -> Int64?
    @ObservationIgnored private let minimumFreeSpaceBytes: Int64
    @ObservationIgnored private let artworkFetcher: ArtworkFetchFn
    @ObservationIgnored private let lyricsPrefetcher: LyricsPrefetchFn
    @ObservationIgnored private let spotifyMatcher: SpotifyMatchFn

    @ObservationIgnored private var runningTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var spotifyBatchTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var artworkUpgradeTask: Task<Void, Never>?
    @ObservationIgnored private let queueFileURL: URL

    public init(
        store: DownloadStore = .shared,
        diskCache: AudioDiskCache = .shared,
        preferences: DownloadPreferencesStore = .shared,
        userDefaults: UserDefaults = .standard,
        urlSession: URLSession? = nil,
        losslessResolver: @escaping LosslessResolveFn = { track, prefs in
            await LosslessStreamService.shared.resolve(
                track: track,
                preferences: prefs,
                allowInteractiveVerification: false
            )
        },
        youtubeResolver: @escaping YouTubeResolveFn = { videoId, quality in
            try await YouTubeMusicClient.shared.resolveAudioStream(
                videoId: videoId,
                audioQuality: quality,
                isMetered: false
            )
        },
        networkSnapshotProvider: @escaping @Sendable () -> NetworkPathSnapshot = { NetworkPathMonitor.shared.snapshot },
        freeSpaceProvider: (@Sendable () -> Int64?)? = nil,
        minimumFreeSpaceBytes: Int64 = DownloadStore.minimumFreeDiskSpaceBytes,
        artworkFetcher: ArtworkFetchFn? = nil,
        lyricsPrefetcher: LyricsPrefetchFn? = nil,
        spotifyMatcher: @escaping SpotifyMatchFn = { ref in
            await SpotifyTrackMatcher.shared.match(ref)
        }
    ) {
        self.store = store
        self.diskCache = diskCache
        self.preferences = preferences
        self.userDefaults = userDefaults
        self.losslessResolver = losslessResolver
        self.youtubeResolver = youtubeResolver
        self.networkSnapshotProvider = networkSnapshotProvider
        self.freeSpaceProvider = freeSpaceProvider ?? { store.freeDiskSpaceBytes() }
        self.minimumFreeSpaceBytes = minimumFreeSpaceBytes
        self.spotifyMatcher = spotifyMatcher
        self.queueFileURL = store.metadataDirectory.appendingPathComponent("queue.json", isDirectory: false)

        let resolvedSession: URLSession
        if let urlSession {
            resolvedSession = urlSession
            self.ownsURLSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 600
            resolvedSession = URLSession(configuration: cfg)
            self.ownsURLSession = true
        }
        self.urlSession = resolvedSession

        self.artworkFetcher = artworkFetcher ?? { url in
            guard let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
                  let host = url.host, !host.isEmpty else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            guard let (data, resp) = try? await resolvedSession.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count > 0, data.count <= 10 * 1024 * 1024
            else {
                return nil
            }
            return data
        }

        self.lyricsPrefetcher = lyricsPrefetcher ?? { track in
            await MainActor.run {
                let svc = LyricsService()
                Task {
                    await svc.load(for: track)
                }
            }
        }

        restorePersistedQueue()
    }

    deinit {
        for task in runningTasks.values {
            task.cancel()
        }
        for task in spotifyBatchTasks {
            task.cancel()
        }
        artworkUpgradeTask?.cancel()
        if ownsURLSession {
            urlSession.invalidateAndCancel()
        }
    }

    // MARK: - Status Queries

    public var inProgressCount: Int {
        activeItems.filter { $0.state.isWorking }.count
    }

    public func status(forVideoId videoId: String) -> DownloadTrackStatus {
        let cleanId = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return .notDownloaded }
        if let active = activeItems.first(where: { $0.id == cleanId }) {
            switch active.state {
            case .queued: return .queued
            case .resolving: return .resolving
            case .downloading(let progress, _, _): return .downloading(progress: progress)
            case .paused: return .paused
            case .failed(let msg): return .failed(msg)
            }
        }
        if let record = store.record(forVideoId: cleanId) {
            return .downloaded(record)
        }
        return .notDownloaded
    }

    public func status(for track: Track) -> DownloadTrackStatus {
        guard let videoId = track.youtubeVideoId, !videoId.isEmpty else {
            return .notDownloaded
        }
        return status(forVideoId: videoId)
    }

    // MARK: - Single, Bulk & Cached Enqueue APIs

    /// Queues a single online track for permanent download.
    public func enqueue(_ track: Track, forceRedownload: Bool = false) {
        guard let videoId = track.youtubeVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !videoId.isEmpty
        else {
            return
        }
        if !forceRedownload && store.isDownloaded(videoId: videoId) {
            // Ensure zero leftover cache duplication even if already downloaded.
            Task { await diskCache.removeAllEntries(forVideoId: videoId) }
            return
        }
        if let idx = activeItems.firstIndex(where: { $0.id == videoId }) {
            switch activeItems[idx].state {
            case .paused, .failed:
                activeItems[idx].state = .queued
                persistQueue()
                pumpQueue()
            case .queued, .resolving, .downloading:
                break
            }
            return
        }
        activeItems.append(ActiveDownloadItem(id: videoId, track: track, state: .queued))
        persistQueue()
        pumpQueue()
    }

    /// Bulk-queues multiple online tracks (playlists, albums, mixes, multiselect), deduplicating by `videoId`.
    @discardableResult
    public func enqueueBulk(_ tracks: [Track]) -> Int {
        var added = 0
        var seen: Set<String> = []
        for track in tracks {
            guard let videoId = track.youtubeVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !videoId.isEmpty,
                  seen.insert(videoId).inserted
            else {
                continue
            }
            if store.isDownloaded(videoId: videoId) {
                Task { await diskCache.removeAllEntries(forVideoId: videoId) }
                continue
            }
            if let idx = activeItems.firstIndex(where: { $0.id == videoId }) {
                if case .failed = activeItems[idx].state {
                    activeItems[idx].state = .queued
                    added += 1
                } else if case .paused = activeItems[idx].state {
                    activeItems[idx].state = .queued
                    added += 1
                }
                continue
            }
            activeItems.append(ActiveDownloadItem(id: videoId, track: track, state: .queued))
            added += 1
        }
        if added > 0 {
            persistQueue()
            pumpQueue()
        }
        return added
    }

    /// Resolves a batch of Spotify playlist/album/liked track references into YouTube tracks and queues them.
    public func enqueueSpotifyReferences(_ references: [SpotifyTrackReference]) {
        guard !references.isEmpty else { return }
        spotifyBatchResolvingCount += references.count
        let matcher = spotifyMatcher
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var remainingInBatch = references.count
            defer {
                if remainingInBatch > 0 {
                    self.spotifyBatchResolvingCount = max(0, self.spotifyBatchResolvingCount - remainingInBatch)
                }
            }
            var unmatchedCount = 0
            for ref in references {
                if Task.isCancelled { break }
                let matched = await matcher(ref)
                remainingInBatch = max(0, remainingInBatch - 1)
                self.spotifyBatchResolvingCount = max(0, self.spotifyBatchResolvingCount - 1)
                if let matched {
                    self.enqueue(matched)
                } else {
                    unmatchedCount += 1
                }
            }
            if unmatchedCount > 0 {
                AppLog.log("Downloads", "Spotify batch finished with \(unmatchedCount) unmatched track(s)", level: .info)
            }
        }
        spotifyBatchTasks.append(task)
    }

    /// Immediately promotes a 100%-cached `AudioDiskCache` entry into `Documents/Downloads/` with ZERO
    /// network transfer, then removes the temporary cache copy to prevent duplicate storage.
    @discardableResult
    public func promoteCachedEntry(_ entry: AudioDiskCacheEntryIndex, track: Track) async -> Bool {
        guard entry.isFullyCached else {
            // Incomplete stub: fall back to normal download pipeline to fetch the full file.
            enqueue(track)
            return false
        }
        let videoId = entry.videoId
        if store.isDownloaded(videoId: videoId) {
            await diskCache.removeAllEntries(forVideoId: videoId)
            return true
        }
        if let free = freeSpaceProvider(), free < minimumFreeSpaceBytes {
            AppLog.log("Downloads", "Skipped cache promotion for \(videoId): low disk space", level: .error)
            return false
        }

        let fileName = store.allocateFileName(
            artist: track.artist,
            title: track.title,
            mimeType: entry.mimeType
        )
        let destURL = store.downloadsDirectory.appendingPathComponent(fileName, isDirectory: false)
        let promoted = await diskCache.promoteFullyCachedEntry(key: entry.key, to: destURL)
        guard promoted else {
            return false
        }

        let artworkFileName = await fetchAndStoreArtworkIfPresent(for: track)
        var compactTrack = track
        compactTrack.youtubeVideoId = videoId
        if compactTrack.durationSeconds <= 0, let cachedDuration = entry.durationSeconds, cachedDuration > 0 {
            compactTrack.durationSeconds = cachedDuration
        }

        let record = DownloadedTrackRecord(
            id: videoId,
            videoId: videoId,
            track: compactTrack,
            fileName: fileName,
            mimeType: entry.mimeType,
            fileSizeBytes: entry.totalLength,
            downloadedAt: Date(),
            bitrateKbps: entry.bitrateKbps,
            sampleRateHz: entry.sampleRateHz,
            bitDepth: entry.bitDepth,
            losslessOrigin: entry.losslessOrigin,
            artworkFileName: artworkFileName
        )
        store.addOrReplaceRecord(record)
        activeItems.removeAll { $0.id == videoId }
        persistQueue()
        AppLog.log("Downloads", "Promoted cached track to Downloads (zero network): \"\(track.title)\" (\(fileName))")
        return true
    }

    /// Bulk-promotes all fully cached entries into permanent Downloads (zero network, zero duplication).
    @discardableResult
    public func promoteCachedEntries(_ items: [(entry: AudioDiskCacheEntryIndex, track: Track)]) async -> Int {
        var promotedCount = 0
        for item in items where item.entry.isFullyCached {
            if await promoteCachedEntry(item.entry, track: item.track) {
                promotedCount += 1
            }
        }
        return promotedCount
    }

    // MARK: - Queue Controls

    public func pause(videoId: String) {
        runningTasks[videoId]?.cancel()
        runningTasks.removeValue(forKey: videoId)
        if let idx = activeItems.firstIndex(where: { $0.id == videoId }) {
            activeItems[idx].state = .paused
        }
        persistQueue()
        pumpQueue()
    }

    public func resume(videoId: String) {
        if let idx = activeItems.firstIndex(where: { $0.id == videoId }) {
            activeItems[idx].state = .queued
            persistQueue()
            pumpQueue()
        }
    }

    public func retry(videoId: String) {
        resume(videoId: videoId)
    }

    public func cancel(videoId: String) {
        runningTasks[videoId]?.cancel()
        runningTasks.removeValue(forKey: videoId)
        activeItems.removeAll { $0.id == videoId }
        cleanupPartFile(forVideoId: videoId)
        persistQueue()
        pumpQueue()
    }

    public func cancelAll() {
        for task in runningTasks.values {
            task.cancel()
        }
        runningTasks.removeAll()
        for task in spotifyBatchTasks {
            task.cancel()
        }
        artworkUpgradeTask?.cancel()
        spotifyBatchTasks.removeAll()
        spotifyBatchResolvingCount = 0
        let ids = activeItems.map(\.id)
        activeItems.removeAll()
        for id in ids {
            cleanupPartFile(forVideoId: id)
        }
        persistQueue()
    }

    /// Deterministic test seam: awaits all active download workers.
    internal func waitUntilIdleForTesting() async {
        while !runningTasks.isEmpty {
            let current = Array(runningTasks.values)
            for task in current {
                await task.value
            }
        }
    }

    // MARK: - Scheduler & Worker

    private func pumpQueue() {
        while runningTasks.count < Self.maxConcurrentDownloads {
            guard let nextIdx = activeItems.firstIndex(where: {
                if case .queued = $0.state { return true }
                return false
            }) else {
                break
            }
            let item = activeItems[nextIdx]
            activeItems[nextIdx].state = .resolving
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.runDownload(videoId: item.id, track: item.track)
                self.runningTasks.removeValue(forKey: item.id)
                self.pumpQueue()
            }
            runningTasks[item.id] = task
        }
    }

    private func runDownload(videoId: String, track: Track) async {
        let qualityPref = preferences.quality
        let streamingLossless = LosslessPreferencesSnapshot.current(defaults: userDefaults)
        let streamingYT = AudioQualityPreferences.currentAudioQuality(defaults: userDefaults)
        let preferLossless = qualityPref.prefersLossless(streamingLossless: streamingLossless)
        let targetYTQuality = qualityPref.effectiveYouTubeQuality(streamingQuality: streamingYT)

        // Check free disk space safety guard before writing anything.
        if let freeBytes = freeSpaceProvider(), freeBytes < minimumFreeSpaceBytes {
            markFailed(videoId: videoId, message: "Not enough free device storage (< 250 MB remaining).")
            return
        }

        // Fast-path optimization: if already 100% cached at matching quality, promote with ZERO network.
        if let promotable = await findPromotableCacheEntry(
            videoId: videoId,
            preferLossless: preferLossless,
            targetYTQuality: targetYTQuality
        ) {
            if await promoteCachedEntry(promotable, track: track) {
                return
            }
        }

        // Enforce network availability & Wi-Fi-only preference before hitting the network.
        let net = networkSnapshotProvider()
        if net.isOffline {
            markFailed(videoId: videoId, message: "Offline — connect to the internet to download.")
            return
        }
        if preferences.wifiOnly && net.isMetered {
            updateState(videoId: videoId, state: .paused)
            persistQueue()
            AppLog.log("Downloads", "Paused \"\(track.title)\" — Wi-Fi Only download setting enabled")
            return
        }

        do {
            // 1. Resolve audio stream (Lossless FLAC first if requested, otherwise/fallback YouTube direct audio).
            var resolvedStream: ResolvedAudioStream?
            if preferLossless {
                if let flac = await losslessResolver(track, streamingLossless) {
                    resolvedStream = flac.toResolvedAudioStream(
                        fallbackDuration: track.durationSeconds > 0 ? track.durationSeconds : nil,
                        requestedQuality: streamingLossless.flacQuality
                    )
                }
            }
            if Task.isCancelled { return }

            if resolvedStream == nil {
                resolvedStream = try await youtubeResolver(videoId, targetYTQuality)
            }
            if Task.isCancelled { return }

            guard let stream = resolvedStream else {
                markFailed(videoId: videoId, message: "No downloadable audio stream available.")
                return
            }
            guard !stream.isHLS else {
                markFailed(videoId: videoId, message: "This track only returned an HLS playlist and cannot be saved as a single file.")
                return
            }
            guard let scheme = stream.url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = stream.url.host, !host.isEmpty
            else {
                markFailed(videoId: videoId, message: "Invalid audio stream URL.")
                return
            }

            // 2. Stream bytes directly to staging .part file OFF the MainActor with bounded memory and live progress.
            updateState(videoId: videoId, state: .downloading(progress: 0, receivedBytes: 0, totalBytes: nil))
            let partURL = partFileURL(forVideoId: videoId)
            try? FileManager.default.removeItem(at: partURL)

            let sessionForWorker = self.urlSession
            let downloadedSize = try await Self.downloadStreamToFile(
                session: sessionForWorker,
                stream: stream,
                destinationPartURL: partURL,
                onProgress: { [weak self] progress, received, total in
                    Task { @MainActor [weak self] in
                        self?.updateState(
                            videoId: videoId,
                            state: .downloading(progress: progress, receivedBytes: received, totalBytes: total)
                        )
                    }
                }
            )
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: partURL)
                return
            }

            // 3. Validate container magic bytes before committing permanently.
            let headerData = try Self.readFileHeader(at: partURL, maxBytes: 12)
            let requiredHeader = AudioDiskCache.requiredHeaderLength(for: stream.mimeType)
            guard headerData.count >= requiredHeader,
                  AudioDiskCache.validateContainerHeader(headerData, mimeType: stream.mimeType)
            else {
                try? FileManager.default.removeItem(at: partURL)
                markFailed(videoId: videoId, message: "Downloaded file failed audio header verification.")
                return
            }

            // 4. Move atomically into Documents/Downloads/<Artist - Title.ext>.
            let fileName = store.allocateFileName(
                artist: track.artist,
                title: track.title,
                mimeType: stream.mimeType
            )
            let finalURL = store.downloadsDirectory.appendingPathComponent(fileName, isDirectory: false)
            if FileManager.default.fileExists(atPath: finalURL.path) {
                _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: partURL)
            } else {
                try FileManager.default.moveItem(at: partURL, to: finalURL)
            }

            // 5. Zero-duplication optimization: purge any temporary cached copies of this song.
            await diskCache.removeAllEntries(forVideoId: videoId)

            // 6. Save deduplicated artwork + prefetch lyrics (best-effort).
            let artworkFileName = await fetchAndStoreArtworkIfPresent(for: track)
            let lyricsTask = lyricsPrefetcher
            Task.detached(priority: .utility) {
                await lyricsTask(track)
            }

            var savedTrack = track
            savedTrack.youtubeVideoId = videoId
            if savedTrack.durationSeconds <= 0, let d = stream.durationSeconds, d > 0 {
                savedTrack.durationSeconds = d
            }

            let record = DownloadedTrackRecord(
                id: videoId,
                videoId: videoId,
                track: savedTrack,
                fileName: fileName,
                mimeType: stream.mimeType,
                fileSizeBytes: downloadedSize,
                downloadedAt: Date(),
                bitrateKbps: stream.bitrateKbps,
                sampleRateHz: stream.sampleRateHz,
                bitDepth: stream.bitDepth,
                losslessOrigin: stream.losslessOrigin,
                artworkFileName: artworkFileName
            )
            store.addOrReplaceRecord(record)
            activeItems.removeAll { $0.id == videoId }
            persistQueue()
            AppLog.log(
                "Downloads",
                "Saved \"\(track.title)\" (\(record.formatBadge), \(ByteCountFormatter.string(fromByteCount: downloadedSize, countStyle: .file))) -> \(fileName)"
            )
        } catch is CancellationError {
            cleanupPartFile(forVideoId: videoId)
        } catch {
            cleanupPartFile(forVideoId: videoId)
            if Task.isCancelled { return }
            markFailed(videoId: videoId, message: error.localizedDescription)
            AppLog.log("Downloads", "Failed \"\(track.title)\": \(error.localizedDescription)", level: .error)
        }
    }

    private func findPromotableCacheEntry(
        videoId: String,
        preferLossless: Bool,
        targetYTQuality: AudioQuality
    ) async -> AudioDiskCacheEntryIndex? {
        if preferLossless {
            if let flacEntry = await diskCache.latestFullyCachedEntry(
                source: AudioDiskCache.flacSource,
                videoId: videoId
            ) {
                return flacEntry
            }
            // Don't promote lossy AAC when user explicitly requested Lossless FLAC — try network FLAC first.
            return nil
        }

        return await diskCache.latestFullyCachedEntry(
            source: AudioDiskCache.defaultSource,
            videoId: videoId,
            matching: { entry in
                targetYTQuality.isCachedYouTubeEntryCompatible(
                    itag: entry.itag,
                    bitrateKbps: entry.bitrateKbps,
                    isMetered: false
                )
            }
        )
    }

    nonisolated private static func parseContentRangeTotal(_ header: String?) -> Int64? {
        guard let header else { return nil }
        guard let slashIdx = header.lastIndex(of: "/") else { return nil }
        let totalStr = header[header.index(after: slashIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let total = Int64(totalStr), total > 0 else { return nil }
        return total
    }

    nonisolated private static func isRetryableDownloadStatus(_ statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

    nonisolated private static func isRetryableDownloadError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed,
                 NSURLErrorResourceUnavailable,
                 NSURLErrorNotConnectedToInternet:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// Downloads an audio stream using bounded 1 MB `Range: bytes=start-end` requests (matching `StreamPrefetcher`),
    /// avoiding YouTube `googlevideo.com`'s ~30 KB/s open-ended single-GET throttle and running ~50-100x faster,
    /// with per-chunk retry on transient network drops (`-1005` / `-1001` / `5xx`).
    nonisolated private static func downloadStreamToFile(
        session: URLSession,
        stream: ResolvedAudioStream,
        destinationPartURL: URL,
        onProgress: @escaping @Sendable (_ progress: Double, _ receivedBytes: Int64, _ totalBytes: Int64?) -> Void
    ) async throws -> Int64 {
        FileManager.default.createFile(atPath: destinationPartURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationPartURL)
        defer { try? handle.close() }

        var knownTotal: Int64? = OnlineStreamResourceLoader.parseClen(from: stream.url)
        if let total = knownTotal, total > maxSingleFileBytes {
            throw NSError(
                domain: "ReChordDownloads",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "File exceeds the 512 MB download safety limit."]
            )
        }

        var offset: Int64 = 0
        let chunkSize = downloadChunkBytes

        while true {
            if Task.isCancelled { throw CancellationError() }
            if let total = knownTotal, offset >= total {
                break
            }

            let chunkEnd: Int64 = {
                let rawEnd = offset + chunkSize - 1
                if let total = knownTotal, total > 0 {
                    return min(rawEnd, total - 1)
                }
                return rawEnd
            }()

            var request = URLRequest(url: stream.url)
            request.httpMethod = "GET"
            for (key, value) in stream.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            request.setValue("bytes=\(offset)-\(chunkEnd)", forHTTPHeaderField: "Range")
            request.timeoutInterval = 120

            var fetchedData: Data?
            var fetchedHTTP: HTTPURLResponse?
            var lastError: Error?

            for attempt in 1...maxChunkRetryAttempts {
                if Task.isCancelled { throw CancellationError() }
                do {
                    let (data, response) = try await session.data(for: request)
                    if Task.isCancelled { throw CancellationError() }
                    guard let http = response as? HTTPURLResponse else {
                        throw NSError(
                            domain: "ReChordDownloads",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Invalid download response."]
                        )
                    }
                    if isRetryableDownloadStatus(http.statusCode), attempt < maxChunkRetryAttempts {
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 350_000_000)
                        continue
                    }
                    fetchedData = data
                    fetchedHTTP = http
                    lastError = nil
                    break
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    lastError = error
                    if isRetryableDownloadError(error), attempt < maxChunkRetryAttempts {
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 350_000_000)
                        continue
                    }
                    throw error
                }
            }

            if let lastError {
                throw lastError
            }
            guard let data = fetchedData, let http = fetchedHTTP else {
                throw NSError(
                    domain: "ReChordDownloads",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid download response."]
                )
            }

            if http.statusCode == 206 {
                let contentRange = http.value(forHTTPHeaderField: "Content-Range")
                if let parsedTotal = parseContentRangeTotal(contentRange) {
                    if parsedTotal > maxSingleFileBytes {
                        throw NSError(
                            domain: "ReChordDownloads",
                            code: -2,
                            userInfo: [NSLocalizedDescriptionKey: "File exceeds the 512 MB download safety limit."]
                        )
                    }
                    knownTotal = parsedTotal
                }
                if data.isEmpty {
                    break
                }
                let nextOffset = offset + Int64(data.count)
                if nextOffset > maxSingleFileBytes {
                    throw NSError(
                        domain: "ReChordDownloads",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "File exceeded the 512 MB download safety limit."]
                    )
                }
                try handle.write(contentsOf: data)
                offset = nextOffset

                let progress: Double = {
                    if let total = knownTotal, total > 0 {
                        return min(0.99, Double(offset) / Double(total))
                    }
                    return 0
                }()
                onProgress(progress, offset, knownTotal)

                if let total = knownTotal, offset >= total {
                    break
                }
                // Short read without Content-Range total signals EOF.
                let expectedChunkCount = chunkEnd - (offset - Int64(data.count)) + 1
                if knownTotal == nil && Int64(data.count) < expectedChunkCount {
                    break
                }
            } else if http.statusCode == 200 {
                // Server ignored Range and returned the full entity in one response.
                guard offset == 0 else {
                    throw NSError(
                        domain: "ReChordDownloads",
                        code: -4,
                        userInfo: [NSLocalizedDescriptionKey: "Upstream server stopped honoring Range requests mid-download."]
                    )
                }
                if Int64(data.count) > maxSingleFileBytes {
                    throw NSError(
                        domain: "ReChordDownloads",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "File exceeded the 512 MB download safety limit."]
                    )
                }
                guard !data.isEmpty else {
                    throw NSError(
                        domain: "ReChordDownloads",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "Server returned an empty audio stream."]
                    )
                }
                try handle.write(contentsOf: data)
                offset = Int64(data.count)
                onProgress(1.0, offset, offset)
                break
            } else if http.statusCode == 416 && offset > 0 {
                // Requested Range Not Satisfiable after reading bytes -> reached EOF cleanly.
                break
            } else {
                throw NSError(
                    domain: "ReChordDownloads",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."]
                )
            }
        }

        try handle.synchronize()
        guard offset > 0 else {
            throw NSError(
                domain: "ReChordDownloads",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Server returned an empty audio stream."]
            )
        }
        return offset
    }

    nonisolated private static func readFileHeader(at url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return (try handle.read(upToCount: maxBytes)) ?? Data()
    }

    private func fetchAndStoreArtworkIfPresent(for track: Track, forceRefresh: Bool = false) async -> String? {
        guard let urlString = track.artworkURLString,
              let rawURL = URL(string: urlString)
        else {
            return nil
        }
        let candidates = ArtworkURLResolver.downloadCandidateURLs(from: rawURL)
        let canonicalKeyURLString = candidates.first?.absoluteString ?? urlString

        // Skip network if we already have crisp deduplicated artwork for this canonical HD URL on disk.
        let expectedName = DownloadStore.artworkFileName(forURLString: canonicalKeyURLString)
        let existingURL = store.artworkDirectory.appendingPathComponent(expectedName, isDirectory: false)
        if !forceRefresh, FileManager.default.fileExists(atPath: existingURL.path) {
            return expectedName
        }

        for candidate in candidates {
            if let data = await artworkFetcher(candidate), !data.isEmpty {
                return store.saveDeduplicatedArtwork(
                    data: data,
                    sourceURLString: canonicalKeyURLString,
                    overwrite: forceRefresh
                )
            }
        }
        return nil
    }

    /// Background helper that upgrades any previously downloaded tracks whose saved cover art is
    /// blurry (< 600px) or missing to crisp HD artwork in place without re-downloading audio.
    public func upgradeLowResArtworkIfNeeded() {
        guard !networkSnapshotProvider().isOffline else { return }
        guard artworkUpgradeTask == nil else { return }
        let candidates = store.records.filter { record in
            guard let raw = record.track.artworkURLString, !raw.isEmpty else { return false }
            guard let dim = store.artworkPixelDimension(for: record) else { return true }
            return dim < DownloadStore.minimumCrispArtworkDimension
        }
        guard !candidates.isEmpty else { return }

        artworkUpgradeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.artworkUpgradeTask = nil }
            var upgraded = 0
            for record in candidates {
                if Task.isCancelled || self.networkSnapshotProvider().isOffline { break }
                if let newFileName = await self.fetchAndStoreArtworkIfPresent(for: record.track, forceRefresh: true) {
                    self.store.updateArtworkFileName(newFileName, forVideoId: record.videoId)
                    upgraded += 1
                }
            }
            if upgraded > 0 {
                AppLog.log("Downloads", "Upgraded \(upgraded) downloaded track artwork image(s) to HD")
            }
        }
    }

    /// Deterministic test seam: awaits any in-flight low-res artwork upgrade task.
    internal func waitForArtworkUpgradeForTesting() async {
        await artworkUpgradeTask?.value
    }

    private func partFileURL(forVideoId videoId: String) -> URL {
        let safe = DownloadFilenameSanitizer.sanitizeComponent(videoId)
        return store.stagingDirectory.appendingPathComponent("\(safe.isEmpty ? UUID().uuidString : safe).part", isDirectory: false)
    }

    private func cleanupPartFile(forVideoId videoId: String) {
        try? FileManager.default.removeItem(at: partFileURL(forVideoId: videoId))
    }

    private func updateState(videoId: String, state: DownloadTaskState) {
        if let idx = activeItems.firstIndex(where: { $0.id == videoId }) {
            activeItems[idx].state = state
        }
    }

    private func markFailed(videoId: String, message: String) {
        updateState(videoId: videoId, state: .failed(message: message))
        persistQueue()
    }

    // MARK: - Persistent Queue Across App Relaunch

    private func persistQueue() {
        let entries: [PersistedQueueEntry] = activeItems.compactMap { item in
            switch item.state {
            case .queued, .resolving, .downloading:
                var compact = item.track
                compact.embeddedLyrics = nil
                return PersistedQueueEntry(id: item.id, track: compact, isPaused: false, addedAt: item.addedAt)
            case .paused:
                var compact = item.track
                compact.embeddedLyrics = nil
                return PersistedQueueEntry(id: item.id, track: compact, isPaused: true, addedAt: item.addedAt)
            case .failed:
                return nil
            }
        }

        if entries.isEmpty {
            try? FileManager.default.removeItem(at: queueFileURL)
            return
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        let tmpURL = store.metadataDirectory.appendingPathComponent("queue.json.tmp", isDirectory: false)
        do {
            try data.write(to: tmpURL, options: [.atomic])
            if FileManager.default.fileExists(atPath: queueFileURL.path) {
                _ = try FileManager.default.replaceItemAt(queueFileURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: queueFileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
        }
    }

    private func restorePersistedQueue() {
        guard FileManager.default.fileExists(atPath: queueFileURL.path),
              let data = try? Data(contentsOf: queueFileURL)
        else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let entries = try? decoder.decode([PersistedQueueEntry].self, from: data) else {
            try? FileManager.default.removeItem(at: queueFileURL)
            return
        }

        var restored: [ActiveDownloadItem] = []
        for entry in entries where !store.isDownloaded(videoId: entry.id) {
            restored.append(
                ActiveDownloadItem(
                    id: entry.id,
                    track: entry.track,
                    state: entry.isPaused ? .paused : .queued,
                    addedAt: entry.addedAt
                )
            )
        }
        activeItems = restored
        if restored.count != entries.count {
            persistQueue()
        }
        if restored.contains(where: { if case .queued = $0.state { return true }; return false }) {
            Task { @MainActor [weak self] in
                self?.pumpQueue()
            }
        }
    }
}
