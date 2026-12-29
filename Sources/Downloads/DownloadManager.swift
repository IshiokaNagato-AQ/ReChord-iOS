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
    }

    deinit {
        for task in runningTasks.values {
            task.cancel()
        }
        for task in spotifyBatchTasks {
            task.cancel()
        }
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
                pumpQueue()
            case .queued, .resolving, .downloading:
                break
            }
            return
        }
        activeItems.append(ActiveDownloadItem(id: videoId, track: track, state: .queued))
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
            defer {
                self.spotifyBatchResolvingCount = max(0, self.spotifyBatchResolvingCount - references.count)
            }
            for ref in references {
                if Task.isCancelled { break }
                if let matched = await matcher(ref) {
                    self.enqueue(matched)
                }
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
        pumpQueue()
    }

    public func resume(videoId: String) {
        if let idx = activeItems.firstIndex(where: { $0.id == videoId }) {
            activeItems[idx].state = .queued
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
        spotifyBatchTasks.removeAll()
        spotifyBatchResolvingCount = 0
        let ids = activeItems.map(\.id)
        activeItems.removeAll()
        for id in ids {
            cleanupPartFile(forVideoId: id)
        }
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

    nonisolated private static func downloadStreamToFile(
        session: URLSession,
        stream: ResolvedAudioStream,
        destinationPartURL: URL,
        onProgress: @escaping @Sendable (_ progress: Double, _ receivedBytes: Int64, _ totalBytes: Int64?) -> Void
    ) async throws -> Int64 {
        var request = URLRequest(url: stream.url)
        for (key, value) in stream.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.timeoutInterval = 45

        let (asyncBytes, response) = try await session.bytes(for: request)
        defer { asyncBytes.task.cancel() }

        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode)
        else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(
                domain: "ReChordDownloads",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(code)."]
            )
        }

        let expectedLength: Int64? = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        if let expectedLength, expectedLength > maxSingleFileBytes {
            throw NSError(
                domain: "ReChordDownloads",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "File exceeds the 512 MB download safety limit."]
            )
        }

        FileManager.default.createFile(atPath: destinationPartURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationPartURL)
        defer { try? handle.close() }

        var buffer = Data()
        let flushSize = 128 * 1024 // 128 KB write slices
        buffer.reserveCapacity(flushSize)
        var totalReceived: Int64 = 0
        var lastReportedProgress: Double = -1

        for try await byte in asyncBytes {
            if Task.isCancelled { throw CancellationError() }
            buffer.append(byte)
            totalReceived += 1
            if totalReceived > maxSingleFileBytes {
                throw NSError(
                    domain: "ReChordDownloads",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "File exceeded the 512 MB download safety limit."]
                )
            }
            if buffer.count >= flushSize {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)

                let progress: Double = {
                    if let expectedLength, expectedLength > 0 {
                        return min(0.99, Double(totalReceived) / Double(expectedLength))
                    }
                    return 0
                }()
                if abs(progress - lastReportedProgress) >= 0.02 || lastReportedProgress < 0 {
                    lastReportedProgress = progress
                    onProgress(progress, totalReceived, expectedLength)
                }
            }
        }

        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: false)
        }
        try handle.synchronize()

        guard totalReceived > 0 else {
            throw NSError(
                domain: "ReChordDownloads",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Server returned an empty audio stream."]
            )
        }
        return totalReceived
    }

    nonisolated private static func readFileHeader(at url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return (try handle.read(upToCount: maxBytes)) ?? Data()
    }

    private func fetchAndStoreArtworkIfPresent(for track: Track) async -> String? {
        guard let urlString = track.artworkURLString,
              let url = URL(string: urlString)
        else {
            return nil
        }
        // Skip network if we already have this exact artwork URL deduplicated on disk.
        let expectedName = DownloadStore.artworkFileName(forURLString: urlString)
        let existingURL = store.artworkDirectory.appendingPathComponent(expectedName, isDirectory: false)
        if FileManager.default.fileExists(atPath: existingURL.path) {
            return expectedName
        }
        guard let data = await artworkFetcher(url) else { return nil }
        return store.saveDeduplicatedArtwork(data: data, sourceURLString: urlString)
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
    }
}
