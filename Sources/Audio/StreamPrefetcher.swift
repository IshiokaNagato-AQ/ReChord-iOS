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
    private let ownsURLSession: Bool
    private let losslessResolver: LosslessResolveFn
    private let youtubeResolver: YouTubeResolveFn
    private let networkSnapshotProvider: @Sendable () -> NetworkPathSnapshot
    private let isDownloadedProvider: @Sendable (_ videoId: String) -> Bool
    private let startupDelayNanoseconds: UInt64
    private let chunkBytes: Int64
    private let maxPrefetchBytesPerTrack: Int64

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
        isDownloadedProvider: @escaping @Sendable (_ videoId: String) -> Bool = { _ in false },
        startupDelayNanoseconds: UInt64 = StreamPrefetcher.defaultStartupDelayNanoseconds,
        chunkBytes: Int64 = StreamPrefetcher.defaultChunkBytes,
        maxPrefetchBytesPerTrack: Int64 = StreamPrefetcher.maxPrefetchBytesPerTrack
    ) {
        self.diskCache = diskCache
        self.urlCache = urlCache
        self.userDefaults = userDefaults
        self.losslessResolver = losslessResolver
        self.youtubeResolver = youtubeResolver
        self.networkSnapshotProvider = networkSnapshotProvider
        self.isDownloadedProvider = isDownloadedProvider
        self.startupDelayNanoseconds = startupDelayNanoseconds
        self.chunkBytes = max(1, chunkBytes)
        self.maxPrefetchBytesPerTrack = max(1, maxPrefetchBytesPerTrack)
        if let urlSession {
            self.urlSession = urlSession
            self.ownsURLSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 20
            self.urlSession = URLSession(configuration: cfg)
            self.ownsURLSession = true
        }
    }

    deinit {
        cancel()
        if ownsURLSession {
            urlSession.invalidateAndCancel()
        }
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
        // Skip if already permanently downloaded (zero duplication) or playing from local file / disk cache.
        if let currentTrack,
           let currentVideoId = currentTrack.youtubeVideoId,
           !currentVideoId.isEmpty,
           let currentStream,
           !currentStream.isHLS,
           !currentStream.isFromDiskCache,
           !currentStream.url.isFileURL,
           !isDownloadedProvider(currentVideoId) {
            await warmStreamToDiskCache(
                videoId: currentVideoId,
                track: currentTrack,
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
              nextVideoId != currentTrack?.youtubeVideoId,
              !isDownloadedProvider(nextVideoId)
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
            track: nextTrack,
            stream: nextStream,
            expectedGen: expectedGen,
            label: "next \"\(nextTrack.title)\""
        )
    }

    private func warmStreamToDiskCache(
        videoId: String,
        track: Track,
        stream: ResolvedAudioStream,
        expectedGen: UInt64,
        label: String
    ) async {
        // Skip byte warming when disk caching is turned off, or when Skip Caching FLACs is enabled for lossless streams.
        if AudioDiskCache.isSkipCachingFlacEnabled(defaults: userDefaults),
           (stream.isLosslessStream || stream.cacheSource == AudioDiskCache.flacSource) {
            return
        }
        let usage = await diskCache.usageReport()
        if let capBytes = usage.capBytes, capBytes <= 0 {
            return
        }
        let effectiveTrackCap: Int64 = {
            if let capBytes = usage.capBytes {
                return min(maxPrefetchBytesPerTrack, capBytes)
            }
            return maxPrefetchBytesPerTrack
        }()
        if effectiveTrackCap <= 0 {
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
            losslessOrigin: stream.losslessOrigin,
            trackTitle: track.title,
            trackArtist: track.artist,
            trackAlbum: track.album,
            trackArtworkURLString: track.artworkURLString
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
                if total <= 0 || total > effectiveTrackCap || offset >= total {
                    break
                }
            }

            let chunkEnd: Int64 = {
                let rawEnd = offset + chunkBytes - 1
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
                let (asyncBytes, response) = try await urlSession.bytes(for: req)
                defer {
                    asyncBytes.task.cancel()
                }
                guard isCurrentGeneration(expectedGen) else { return }
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode)
                else {
                    return
                }
                // Reject non-range HTTP 200 at non-zero offset to avoid corrupting cache offsets.
                if http.statusCode == 200 && offset > 0 {
                    return
                }

                let parsedTotal = OnlineStreamResourceLoader.parseTotalLength(from: http)
                // Abort immediately before buffering any body bytes if advertised size exceeds our cap.
                if parsedTotal > effectiveTrackCap || http.expectedContentLength > effectiveTrackCap {
                    return
                }

                if http.statusCode == 200 {
                    let knownTotal: Int64? = {
                        if parsedTotal > 0 { return parsedTotal }
                        if let known = totalLength, known > 0 { return known }
                        return nil
                    }()

                    if let resolvedTotal = knownTotal {
                        guard resolvedTotal > 0, resolvedTotal <= effectiveTrackCap else {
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

                        // Stream non-range HTTP 200 in bounded chunk slices so RAM stays <= 1 chunk.
                        let reserveCap = Int(min(chunkBytes, min(resolvedTotal, 256 * 1024)))
                        var chunkBuffer = Data()
                        chunkBuffer.reserveCapacity(reserveCap)
                        var totalReceived: Int64 = 0

                        for try await byte in asyncBytes {
                            if totalReceived >= resolvedTotal {
                                break
                            }
                            chunkBuffer.append(byte)
                            totalReceived += 1
                            if (totalReceived & 0x3FFF) == 0 && !isCurrentGeneration(expectedGen) {
                                return
                            }
                            if Int64(chunkBuffer.count) >= chunkBytes || totalReceived == resolvedTotal {
                                let writeEnd = offset + Int64(chunkBuffer.count)
                                let ok = await diskCache.write(
                                    key: key,
                                    source: source,
                                    videoId: videoId,
                                    itag: itag,
                                    totalLength: resolvedTotal,
                                    range: offset..<writeEnd,
                                    data: chunkBuffer,
                                    metadata: metadata
                                )
                                guard ok else { return }
                                offset = writeEnd
                                chunkBuffer.removeAll(keepingCapacity: true)
                                if offset >= resolvedTotal {
                                    break
                                }
                            }
                        }

                        if !chunkBuffer.isEmpty && isCurrentGeneration(expectedGen) {
                            let writeEnd = offset + Int64(chunkBuffer.count)
                            guard writeEnd <= resolvedTotal else { return }
                            let ok = await diskCache.write(
                                key: key,
                                source: source,
                                videoId: videoId,
                                itag: itag,
                                totalLength: resolvedTotal,
                                range: offset..<writeEnd,
                                data: chunkBuffer,
                                metadata: metadata
                            )
                            guard ok else { return }
                            offset = writeEnd
                        }
                        break
                    } else {
                        // Unknown Content-Length on HTTP 200: strictly bound RAM to a single chunk.
                        let unknownMax = Int(min(chunkBytes, effectiveTrackCap))
                        guard unknownMax > 0 else { return }
                        var chunkBuffer = Data()
                        chunkBuffer.reserveCapacity(min(unknownMax, 64 * 1024))
                        for try await byte in asyncBytes {
                            if chunkBuffer.count >= unknownMax {
                                return
                            }
                            chunkBuffer.append(byte)
                            if (chunkBuffer.count & 0x3FFF) == 0 && !isCurrentGeneration(expectedGen) {
                                return
                            }
                        }
                        guard isCurrentGeneration(expectedGen), !chunkBuffer.isEmpty else { return }
                        let resolvedTotal = Int64(chunkBuffer.count)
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
                        let ok = await diskCache.write(
                            key: key,
                            source: source,
                            videoId: videoId,
                            itag: itag,
                            totalLength: resolvedTotal,
                            range: 0..<resolvedTotal,
                            data: chunkBuffer,
                            metadata: metadata
                        )
                        guard ok else { return }
                        offset = resolvedTotal
                        break
                    }
                } else {
                    // Ranged response (e.g. HTTP 206 Partial Content).
                    let resolvedTotal: Int64
                    if parsedTotal > 0 {
                        resolvedTotal = parsedTotal
                    } else if let known = totalLength, known > 0 {
                        resolvedTotal = known
                    } else {
                        return
                    }
                    guard resolvedTotal > 0, resolvedTotal <= effectiveTrackCap else {
                        return
                    }
                    totalLength = resolvedTotal

                    let remaining = resolvedTotal - offset
                    guard remaining > 0 else { break }
                    let expectedChunkMax = Int(min(chunkEnd - offset + 1, min(chunkBytes, remaining)))
                    guard expectedChunkMax > 0 else { break }
                    // Abort immediately if a rogue 206 advertises more bytes than requested.
                    if http.expectedContentLength > Int64(expectedChunkMax) {
                        return
                    }

                    var chunkBuffer = Data()
                    chunkBuffer.reserveCapacity(min(expectedChunkMax, 256 * 1024))
                    for try await byte in asyncBytes {
                        if chunkBuffer.count >= expectedChunkMax {
                            return
                        }
                        chunkBuffer.append(byte)
                        if (chunkBuffer.count & 0x3FFF) == 0 && !isCurrentGeneration(expectedGen) {
                            return
                        }
                    }
                    guard isCurrentGeneration(expectedGen), !chunkBuffer.isEmpty else { return }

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

                    let writeEnd = offset + Int64(chunkBuffer.count)
                    let ok = await diskCache.write(
                        key: key,
                        source: source,
                        videoId: videoId,
                        itag: itag,
                        totalLength: resolvedTotal,
                        range: offset..<writeEnd,
                        data: chunkBuffer,
                        metadata: metadata
                    )
                    guard ok else { return }
                    offset = writeEnd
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
