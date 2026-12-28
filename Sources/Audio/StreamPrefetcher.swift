// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Background current-track + next-track FLAC/audio prefetcher adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/playback/engine/StreamPrefetcher.kt
//   - app/src/main/kotlin/re/muwmix/yuma/playback/engine/MusicServicePrefetch.kt

import Foundation

/// Background prefetcher that warms the currently playing track to completion in `AudioDiskCache`
/// and then pre-resolves + pre-caches the next track in the queue (writing resolved URLs into
/// `StreamUrlCache` and audio bytes into `AudioDiskCache`) for instant FLAC & YouTube transitions.
public final class StreamPrefetcher: @unchecked Sendable {
    public static let prefetchEnabledKey = "rechord.cache.prefetchEnabled"
    public static let defaultChunkBytes: Int64 = 1024 * 1024 // 1 MB
    public static let maxPrefetchBytesPerTrack: Int64 = 128 * 1024 * 1024 // 128 MB safety cap
    public static let defaultStartupDelayNanoseconds: UInt64 = 1_500_000_000 // 1.5 s

    public typealias LosslessResolveFn = @Sendable (_ track: Track, _ preferences: LosslessPreferencesSnapshot) async -> FlacStreamUrl?
    public typealias YouTubeResolveFn = @Sendable (_ videoId: String) async throws -> ResolvedAudioStream

    private let diskCache: AudioDiskCache
    private let urlCache: StreamUrlCache
    private let userDefaults: UserDefaults
    private let urlSession: URLSession
    private let losslessResolver: LosslessResolveFn
    private let youtubeResolver: YouTubeResolveFn
    private let networkSnapshotProvider: @Sendable () -> NetworkPathSnapshot
    private let startupDelayNanoseconds: UInt64

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?

    public init(
        diskCache: AudioDiskCache = .shared,
        urlCache: StreamUrlCache = .shared,
        userDefaults: UserDefaults = .standard,
        urlSession: URLSession? = nil,
        losslessResolver: @escaping LosslessResolveFn = { track, prefs in
            await LosslessStreamService.shared.resolve(
                track: track,
                preferences: prefs,
                allowInteractiveVerification: false
            )
        },
        youtubeResolver: @escaping YouTubeResolveFn = { videoId in
            try await YouTubeMusicClient.shared.resolveAudioStream(videoId: videoId)
        },
        networkSnapshotProvider: @escaping @Sendable () -> NetworkPathSnapshot = { NetworkPathMonitor.shared.snapshot },
        startupDelayNanoseconds: UInt64 = StreamPrefetcher.defaultStartupDelayNanoseconds
    ) {
        self.diskCache = diskCache
        self.urlCache = urlCache
        self.userDefaults = userDefaults
        self.losslessResolver = losslessResolver
        self.youtubeResolver = youtubeResolver
        self.networkSnapshotProvider = networkSnapshotProvider
        self.startupDelayNanoseconds = startupDelayNanoseconds
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 20
            self.urlSession = URLSession(configuration: cfg)
        }
    }

    deinit {
        cancel()
    }

    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: prefetchEnabledKey) == nil {
            return true
        }
        return defaults.bool(forKey: prefetchEnabledKey)
    }

    public static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: prefetchEnabledKey)
    }

    /// Cancels any active prefetch immediately (called on skip, pause, stop, or queue mutation).
    public func cancel() {
        lock.lock()
        generation &+= 1
        let task = activeTask
        activeTask = nil
        lock.unlock()
        task?.cancel()
    }

    /// Awaits any active prefetch task (deterministic test seam).
    internal func awaitActivePrefetchForTesting() async {
        lock.lock()
        let task = activeTask
        lock.unlock()
        await task?.value
    }

    /// Starts background prefetching: first completes caching of `currentTrack` (if still partial),
    /// then pre-resolves and caches `nextTrack` into `StreamUrlCache` and `AudioDiskCache`.
    public func prefetchAround(
        currentTrack: Track?,
        currentStream: ResolvedAudioStream?,
        nextTrack: Track?
    ) {
        guard Self.isEnabled(defaults: userDefaults) else {
            cancel()
            return
        }

        let net = networkSnapshotProvider()
        // Never prefetch while offline or on metered + iOS Low Data Mode (matches YumaPlayer).
        if net.isOffline || (net.isExpensive && net.isConstrained) {
            cancel()
            return
        }

        lock.lock()
        generation &+= 1
        let expectedGen = generation
        let previous = activeTask
        let task = Task<Void, Never>(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runPrefetch(
                currentTrack: currentTrack,
                currentStream: currentStream,
                nextTrack: nextTrack,
                expectedGen: expectedGen
            )
        }
        activeTask = task
        lock.unlock()
        previous?.cancel()
    }

    private func isCurrentGeneration(_ expectedGen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == expectedGen && !Task.isCancelled
    }

    private func runPrefetch(
        currentTrack: Track?,
        currentStream: ResolvedAudioStream?,
        nextTrack: Track?,
        expectedGen: UInt64
    ) async {
        if startupDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: startupDelayNanoseconds)
        }
        guard isCurrentGeneration(expectedGen) else { return }

        // Phase 1: Warm remaining bytes of the currently playing track into AudioDiskCache.
        if let currentTrack,
           let currentVideoId = currentTrack.youtubeVideoId,
           !currentVideoId.isEmpty,
           let currentStream,
           !currentStream.isHLS,
           !currentStream.isFromDiskCache {
            await warmStreamToDiskCache(
                videoId: currentVideoId,
                stream: currentStream,
                expectedGen: expectedGen,
                label: "current \"\(currentTrack.title)\""
            )
        }

        guard isCurrentGeneration(expectedGen) else { return }

        // Phase 2: Pre-resolve and warm the next upcoming online track in the queue.
        guard let nextTrack,
              let nextVideoId = nextTrack.youtubeVideoId,
              !nextVideoId.isEmpty,
              nextVideoId != currentTrack?.youtubeVideoId
        else {
            return
        }

        let net = networkSnapshotProvider()
        if net.isOffline || (net.isExpensive && net.isConstrained) {
            return
        }

        let losslessPrefs = LosslessPreferencesSnapshot.current(defaults: userDefaults)
        let ytQuality = AudioQualityPreferences.currentAudioQuality(defaults: userDefaults)
        let wantLossless = losslessPrefs.shouldAttemptLossless(isMetered: net.isMetered)
        let flacOnly = losslessPrefs.shouldSkipLossyFallback(isMetered: net.isMetered)
        let preferredSource = wantLossless ? AudioDiskCache.flacSource : AudioDiskCache.defaultSource

        // Skip if next track is already 100% cached on disk for the requested source & quality tier.
        let alreadyCached = await diskCache.latestFullyCachedEntry(
            source: preferredSource,
            videoId: nextVideoId,
            matching: { entry in
                if wantLossless {
                    return losslessPrefs.flacQuality.isCachedFlacEntryCompatible(entry)
                }
                return ytQuality.isCachedYouTubeEntryCompatible(
                    itag: entry.itag,
                    bitrateKbps: entry.bitrateKbps,
                    isMetered: net.isMetered
                )
            }
        )
        if alreadyCached != nil {
            return
        }

        guard isCurrentGeneration(expectedGen) else { return }

        let qualityTag = wantLossless
            ? "flac:\(losslessPrefs.flacQuality.rawValue)"
            : "yt:\(ytQuality.effective(isMetered: net.isMetered).rawValue)"
        let preferredKey = StreamUrlCacheKey(
            videoId: nextVideoId,
            source: preferredSource,
            qualityTag: qualityTag
        )

        var resolvedStream: ResolvedAudioStream? = urlCache.get(key: preferredKey)
        if resolvedStream == nil {
            let fallbackDuration = nextTrack.durationSeconds > 0 ? nextTrack.durationSeconds : nil
            if wantLossless {
                if let flacHit = await losslessResolver(nextTrack, losslessPrefs) {
                    guard isCurrentGeneration(expectedGen) else { return }
                    let converted = flacHit.toResolvedAudioStream(
                        fallbackDuration: fallbackDuration,
                        requestedQuality: losslessPrefs.flacQuality
                    )
                    let storeKey = StreamUrlCacheKey(
                        videoId: nextVideoId,
                        source: converted.cacheSource,
                        qualityTag: qualityTag
                    )
                    urlCache.put(key: storeKey, stream: converted, explicitExpiresAtMs: flacHit.expiresAtMs)
                    resolvedStream = converted
                    AppLog.log("Prefetch", "Pre-resolved lossless URL for \"\(nextTrack.title)\" (\(converted.displayQualityLine))")
                } else if flacOnly {
                    return
                }
            }

            guard isCurrentGeneration(expectedGen) else { return }

            if resolvedStream == nil {
                let ytKey = StreamUrlCacheKey(
                    videoId: nextVideoId,
                    source: AudioDiskCache.defaultSource,
                    qualityTag: "yt:\(ytQuality.effective(isMetered: net.isMetered).rawValue)"
                )
                if let cachedYT = urlCache.get(key: ytKey) {
                    resolvedStream = cachedYT
                } else if let ytStream = try? await youtubeResolver(nextVideoId) {
                    guard isCurrentGeneration(expectedGen) else { return }
                    urlCache.put(key: ytKey, stream: ytStream)
                    resolvedStream = ytStream
                    AppLog.log("Prefetch", "Pre-resolved YT URL for \"\(nextTrack.title)\" (client=\(ytStream.clientName))")
                }
            }
        }

        guard isCurrentGeneration(expectedGen),
              let nextStream = resolvedStream,
              !nextStream.isHLS,
              !nextStream.isFromDiskCache
        else {
            return
        }

        await warmStreamToDiskCache(
            videoId: nextVideoId,
            stream: nextStream,
            expectedGen: expectedGen,
            label: "next \"\(nextTrack.title)\""
        )
    }

    private func warmStreamToDiskCache(
        videoId: String,
        stream: ResolvedAudioStream,
        expectedGen: UInt64,
        label: String
    ) async {
        // Skip byte warming when disk caching is turned off (URL is still cached in StreamUrlCache).
        let usage = await diskCache.usageReport()
        if let capBytes = usage.capBytes, capBytes <= 0 {
            return
        }

        let source = stream.cacheSource
        let itag = stream.cacheFormatId ?? AudioDiskCache.parseItag(from: stream.url) ?? 0
        let metadata = AudioCacheStreamMetadata(
            mimeType: stream.mimeType,
            bitrateKbps: stream.bitrateKbps,
            sampleRateHz: stream.sampleRateHz,
            durationSeconds: stream.durationSeconds,
            clientName: stream.clientName,
            bitDepth: stream.bitDepth,
            losslessOrigin: stream.losslessOrigin
        )

        var totalLength: Int64? = OnlineStreamResourceLoader.parseClen(from: stream.url)
        var offset: Int64 = 0
        var pinnedKey: String?
        defer {
            if let pinnedKey {
                diskCache.unpinActiveKey(pinnedKey)
            }
        }

        while isCurrentGeneration(expectedGen) {
            if let total = totalLength {
                if total <= 0 || total > Self.maxPrefetchBytesPerTrack || offset >= total {
                    break
                }
                if let capBytes = usage.capBytes, total > capBytes {
                    break
                }
            }

            let chunkEnd: Int64 = {
                let rawEnd = offset + Self.defaultChunkBytes - 1
                if let total = totalLength, total > 0 {
                    return min(rawEnd, total - 1)
                }
                return rawEnd
            }()
            guard chunkEnd >= offset else { break }

            // Skip chunks already cached on disk (e.g. already written by active AVPlayer streaming).
            if let total = totalLength,
               let key = AudioDiskCache.makeKey(source: source, videoId: videoId, itag: itag, totalLength: total),
               let entry = diskCache.entrySync(forKey: key) {
                if pinnedKey != key {
                    if let old = pinnedKey { diskCache.unpinActiveKey(old) }
                    diskCache.pinActiveKey(key)
                    pinnedKey = key
                }
                let rangeTarget = offset..<min(chunkEnd + 1, total)
                if CachedByteRange.covers(entry.ranges, target: rangeTarget) {
                    offset = rangeTarget.upperBound
                    continue
                }
            }

            var req = URLRequest(url: stream.url)
            req.httpMethod = "GET"
            req.timeoutInterval = 20
            for (k, v) in stream.headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.setValue("bytes=\(offset)-\(chunkEnd)", forHTTPHeaderField: "Range")

            do {
                let (data, response) = try await urlSession.data(for: req)
                guard isCurrentGeneration(expectedGen) else { return }
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      !data.isEmpty
                else {
                    return
                }
                // Reject non-range HTTP 200 at non-zero offset to avoid corrupting cache offsets.
                if http.statusCode == 200 && offset > 0 {
                    return
                }

                let parsedTotal = OnlineStreamResourceLoader.parseTotalLength(from: http)
                let resolvedTotal: Int64
                if parsedTotal > 0 {
                    resolvedTotal = parsedTotal
                } else if let known = totalLength, known > 0 {
                    resolvedTotal = known
                } else if http.statusCode == 200 {
                    resolvedTotal = Int64(data.count)
                } else {
                    return
                }

                if resolvedTotal > Self.maxPrefetchBytesPerTrack {
                    return
                }
                if let capBytes = usage.capBytes, resolvedTotal > capBytes {
                    return
                }
                totalLength = resolvedTotal

                guard let key = AudioDiskCache.makeKey(
                    source: source,
                    videoId: videoId,
                    itag: itag,
                    totalLength: resolvedTotal
                ) else {
                    return
                }
                if pinnedKey != key {
                    if let old = pinnedKey { diskCache.unpinActiveKey(old) }
                    diskCache.pinActiveKey(key)
                    pinnedKey = key
                }

                let remaining = resolvedTotal - offset
                let clampedData = Int64(data.count) > remaining ? data.prefix(Int(remaining)) : data
                guard !clampedData.isEmpty else { break }

                let writeEnd = offset + Int64(clampedData.count)
                let ok = await diskCache.write(
                    key: key,
                    source: source,
                    videoId: videoId,
                    itag: itag,
                    totalLength: resolvedTotal,
                    range: offset..<writeEnd,
                    data: clampedData,
                    metadata: metadata
                )
                guard ok else { return }
                offset = writeEnd
                if http.statusCode == 200 && writeEnd >= resolvedTotal {
                    break
                }
            } catch {
                return
            }
        }

        if let total = totalLength, total > 0, offset >= total, isCurrentGeneration(expectedGen) {
            AppLog.log("Prefetch", "Cached \(label) (\(source), \(total / 1024) KB)")
        }
    }
}
