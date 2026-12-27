// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import AVFoundation
import CoreMedia
import Foundation
import MediaPlayer
import Observation
import UIKit

/// Dual-engine playback controller:
/// - Local files (FLAC/MP3/M4A-ALAC): sample-accurate gapless `AVAudioEngine` + `CoreAudioTrackDecoder`
/// - Online YouTube Music streams: `AVPlayer` with matched client headers, Lock Screen controls, and Radio autoplay
@MainActor
@Observable
public final class PlaybackController {
    public private(set) var queue = PlaybackQueue()
    public private(set) var isPlaying: Bool = false
    public private(set) var isLoadingStream: Bool = false
    public private(set) var currentTimeSeconds: Double = 0
    public private(set) var durationSeconds: Double = 0
    public private(set) var audioSnapshot: AudioSessionSnapshot
    public private(set) var activeStreamInfo: ResolvedAudioStream?
    public private(set) var playbackError: String?

    public var currentTrack: Track? { queue.currentTrack }

    private let libraryStore: LibraryStore
    private let youtubeClient: YouTubeMusicClient

    // Local CoreAudio gapless engine
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let decodeQueue = DispatchQueue(label: "com.rechord.audio.decode", qos: .userInitiated)

    // Online AVPlayer engine (AAC/M4A & HLS)
    private let onlinePlayer = AVPlayer()
    private var isUsingOnlinePlayer = false
    @ObservationIgnored private nonisolated(unsafe) var onlineEndObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var onlineStatusObs: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var onlineRateObs: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var onlineFailObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var onlineResourceLoader: OnlineStreamResourceLoader?
    private var onlineResolveTask: Task<Void, Never>?
    private var localStartTask: Task<Void, Never>?
    private var pendingOnlineSeekTarget: Double?
    private let remoteArtworkCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 40
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private let remoteArtworkSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    private var currentGraphSampleRate: Double = 0
    private var generation: UInt64 = 0
    private var activeDecoder: CoreAudioTrackDecoder?
    private var preloadedNextDecoder: (trackId: UUID, trackIndex: Int, decoder: CoreAudioTrackDecoder)?
    private var wasPlayingBeforeInterruption = false

    // Tracking accurate sample-based timeline across gapless local transitions.
    private var scheduledTrackStartSampleTime: AVAudioFramePosition = 0
    private var seekBaseSeconds: Double = 0
    private var currentTrackSampleRate: Double = 44_100
    private var isDecodingLoopRunning = false
    private var buffersInFlight = 0
    private let maxBuffersInFlight = 4

    private enum DrainAction {
        case none
        case stopAtEndOfQueue
        case startNextTrackWithNewRate(trackId: UUID, fallbackIndex: Int)
    }

    private struct PendingBoundary {
        let boundarySampleTime: AVAudioFramePosition
        let trackId: UUID
        let trackIndex: Int
        let durationSeconds: Double
        let sampleRate: Double
    }

    private var drainAction: DrainAction = .none
    private var totalScheduledFramesSinceStart: AVAudioFramePosition = 0
    private var pendingBoundaries: [PendingBoundary] = []

    @ObservationIgnored private nonisolated(unsafe) var progressTimer: Timer?
    @ObservationIgnored private nonisolated(unsafe) var routeObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var engineConfigObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var mediaServicesResetObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var remoteCommandTokens: [(MPRemoteCommand, Any)] = []

    public init(libraryStore: LibraryStore, youtubeClient: YouTubeMusicClient = .shared) {
        self.libraryStore = libraryStore
        self.youtubeClient = youtubeClient
        self.audioSnapshot = AudioSessionSnapshot.captureCurrent()
        engine.attach(playerNode)
        onlinePlayer.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession(preferredSampleRate: nil)
        setupRemoteCommands()
        observeSessionNotifications()
        startProgressTimer()
    }

    deinit {
        progressTimer?.invalidate()
        for observer in [routeObserver, interruptionObserver, engineConfigObserver, mediaServicesResetObserver, onlineEndObserver, onlineFailObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        onlineStatusObs?.invalidate()
        onlineRateObs?.invalidate()
        onlineResourceLoader?.invalidate()
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        remoteArtworkSession.invalidateAndCancel()
    }

    /// Reads persisted AutoPlay preference (`rechord.queue.autoplayEnabled`, default `true`).
    public nonisolated static func isAutoplayEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: "rechord.queue.autoplayEnabled") == nil {
            return true
        }
        return defaults.bool(forKey: "rechord.queue.autoplayEnabled")
    }

    /// Reads persisted AutoPlay mode (`rechord.queue.autoplayMode`, default `"familiar"`).
    public nonisolated static func currentAutoplayMode(defaults: UserDefaults = .standard) -> String {
        let raw = defaults.string(forKey: "rechord.queue.autoplayMode")?.lowercased() ?? "familiar"
        return raw == "discovery" ? "discovery" : "familiar"
    }

    /// Returns true when playback is parked at or within 0.25 s of track EOF (`BUG-02`).
    public nonisolated static func isAtEndOfTrack(currentTimeSeconds: Double, durationSeconds: Double) -> Bool {
        durationSeconds > 0 && currentTimeSeconds >= max(0, durationSeconds - 0.25)
    }

    // MARK: - Public Transport API

    public func play(tracks: [Track], startingAt index: Int = 0) {
        queue.setQueue(tracks, startAt: index)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Plays `tracks` in random shuffled order (picking a random first track rather than pinning index 0).
    public func playShuffled(tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        queue.setShuffledQueue(tracks)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Plays `tracks` in order with shuffle explicitly disabled.
    public func playInOrder(tracks: [Track], startingAt index: Int = 0) {
        guard !tracks.isEmpty else { return }
        queue.setOrderedQueue(tracks, startAt: index)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Stops playback and empties the entire queue (`BUG-24`).
    public func clearQueue() {
        stop()
        queue.clear()
        durationSeconds = 0
        updateNowPlayingInfo()
    }

    /// Plays a single online track and populates Up Next with YouTube Music Radio recommendations
    /// when AutoPlay is enabled.
    public func playOnlineTrackWithRadio(_ track: Track) {
        queue.setQueue([track], startAt: 0)
        startCurrentTrack(seekSeconds: 0)
        guard let videoId = track.youtubeVideoId else { return }
        guard Self.isAutoplayEnabled() else {
            AppLog.log("YT-Radio", "AutoPlay=false mode=\(Self.currentAutoplayMode()) count=0", level: .info)
            return
        }
        let expectedGen = generation
        let mode = Self.currentAutoplayMode()
        Task { [weak self] in
            guard let self else { return }
            if let radio = try? await self.youtubeClient.fetchUpNextRadio(videoId: videoId, mode: mode),
               self.generation == expectedGen,
               !radio.isEmpty {
                let filtered = radio.filter { $0.youtubeVideoId != videoId }
                AppLog.log("YT-Radio", "AutoPlay=true mode=\(mode) count=\(filtered.count)", level: .info)
                for rec in filtered.prefix(15) {
                    self.queue.append(rec)
                }
            }
        }
    }

    public func playTrackAtQueueIndex(_ index: Int) {
        guard queue.select(index: index) != nil else { return }
        startCurrentTrack(seekSeconds: 0)
    }

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func pause() {
        guard isPlaying else { return }
        currentTimeSeconds = computeElapsedSeconds()
        if isUsingOnlinePlayer {
            onlinePlayer.pause()
        } else {
            playerNode.pause()
        }
        isPlaying = false
        updateNowPlayingInfo()
    }

    public func resume() {
        guard let track = currentTrack else { return }
        let atEOF = Self.isAtEndOfTrack(currentTimeSeconds: currentTimeSeconds, durationSeconds: durationSeconds)
        if isUsingOnlinePlayer {
            if onlinePlayer.currentItem == nil {
                startCurrentTrack(seekSeconds: atEOF ? 0 : currentTimeSeconds)
                return
            }
            do {
                try activateSessionIfNeeded()
                if atEOF {
                    currentTimeSeconds = 0
                    pendingOnlineSeekTarget = 0
                    onlinePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            self?.pendingOnlineSeekTarget = nil
                        }
                    }
                }
                onlinePlayer.play()
                isPlaying = true
                refreshAudioSnapshot()
                updateNowPlayingInfo()
            } catch {
                playbackError = error.localizedDescription
            }
            return
        }

        if activeDecoder == nil && !track.isOnline {
            startCurrentTrack(seekSeconds: atEOF ? 0 : currentTimeSeconds)
            return
        }
        if atEOF {
            startCurrentTrack(seekSeconds: 0)
            return
        }
        do {
            try activateSessionIfNeeded()
            if !engine.isRunning {
                if let decoder = activeDecoder {
                    try configureGraphIfNeeded(for: decoder.processingFormat)
                }
                try engine.start()
            }
            playerNode.play()
            isPlaying = true
            refreshAudioSnapshot()
            updateNowPlayingInfo()
        } catch {
            playbackError = error.localizedDescription
        }
    }

    public func nextTrack() {
        guard let nextIdx = queue.nextTrackIndex(forAutoAdvance: false) else {
            stop()
            return
        }
        queue.select(index: nextIdx)
        startCurrentTrack(seekSeconds: 0)
    }

    public func previousTrack() {
        if currentTimeSeconds > 3.0 {
            seek(to: 0)
            return
        }
        guard let prevIdx = queue.previousTrackIndex() else {
            seek(to: 0)
            return
        }
        queue.select(index: prevIdx)
        startCurrentTrack(seekSeconds: 0)
    }

    public func seek(to seconds: Double) {
        guard currentTrack != nil, seconds.isFinite else { return }
        let upperBound = max(0, durationSeconds)
        let clamped = max(0, min(seconds, upperBound))
        if isUsingOnlinePlayer {
            let target = CMTime(seconds: clamped, preferredTimescale: 1000)
            pendingOnlineSeekTarget = clamped
            currentTimeSeconds = clamped
            updateNowPlayingInfo()
            let expectedGen = generation
            onlinePlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == expectedGen else { return }
                    self.pendingOnlineSeekTarget = nil
                }
            }
            return
        }
        let shouldContinue = isPlaying
        startCurrentTrack(seekSeconds: clamped, autoPlay: shouldContinue)
    }

    public func stop() {
        generation &+= 1
        onlineResolveTask?.cancel()
        onlineResolveTask = nil
        localStartTask?.cancel()
        localStartTask = nil
        pendingOnlineSeekTarget = nil
        wasPlayingBeforeInterruption = false
        teardownOnlinePlayer()
        playerNode.stop()
        activeDecoder = nil
        preloadedNextDecoder = nil
        buffersInFlight = 0
        isDecodingLoopRunning = false
        drainAction = .none
        totalScheduledFramesSinceStart = 0
        pendingBoundaries.removeAll()
        isUsingOnlinePlayer = false
        isLoadingStream = false
        activeStreamInfo = nil
        isPlaying = false
        currentTimeSeconds = 0
        updateNowPlayingInfo()
    }

    public func toggleShuffle() {
        queue.toggleShuffle()
        invalidatePreloadedLocalNext()
    }

    public func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
        invalidatePreloadedLocalNext()
    }

    public func enqueueNext(_ track: Track) {
        let wasEmpty = currentTrack == nil
        queue.enqueueNext(track)
        invalidatePreloadedLocalNext()
        if wasEmpty {
            startCurrentTrack(seekSeconds: 0)
        }
    }

    public func removeFromQueue(at index: Int) {
        let removingCurrent = (queue.currentIndex == index)
        queue.remove(at: index)
        invalidatePreloadedLocalNext()
        if removingCurrent {
            if currentTrack != nil {
                startCurrentTrack(seekSeconds: 0)
            } else {
                stop()
            }
        }
    }

    private func invalidatePreloadedLocalNext() {
        preloadedNextDecoder = nil
        // If gapless buffers for a now-stale upcoming track were already queued into `playerNode`,
        // rebuild the local schedule cleanly from the current position (`BUG-05`).
        if !isUsingOnlinePlayer, !pendingBoundaries.isEmpty, currentTrack != nil {
            let elapsed = computeElapsedSeconds()
            let wasPlaying = isPlaying
            startCurrentTrack(seekSeconds: elapsed, autoPlay: wasPlaying)
        }
    }

    public func refreshAudioSnapshot() {
        audioSnapshot = AudioSessionSnapshot.captureCurrent()
    }

    // MARK: - Dispatch Local vs. Online Track

    private func startCurrentTrack(seekSeconds: Double, autoPlay: Bool = true) {
        guard let track = currentTrack else {
            stop()
            return
        }

        generation &+= 1
        let activeGeneration = generation
        onlineResolveTask?.cancel()
        onlineResolveTask = nil
        localStartTask?.cancel()
        localStartTask = nil
        pendingOnlineSeekTarget = nil
        playbackError = nil
        activeStreamInfo = nil
        isLoadingStream = false

        // Always silence both engines cleanly before switching tracks.
        teardownOnlinePlayer()
        playerNode.stop()
        activeDecoder = nil
        preloadedNextDecoder = nil
        buffersInFlight = 0
        isDecodingLoopRunning = false
        drainAction = .none
        totalScheduledFramesSinceStart = 0
        pendingBoundaries.removeAll()

        if let videoId = track.youtubeVideoId {
            isUsingOnlinePlayer = true
            startOnlineTrack(
                track: track,
                videoId: videoId,
                seekSeconds: seekSeconds,
                autoPlay: autoPlay,
                expectedGen: activeGeneration
            )
            return
        }

        isUsingOnlinePlayer = false
        startLocalTrack(
            track: track,
            seekSeconds: seekSeconds,
            autoPlay: autoPlay,
            expectedGen: activeGeneration
        )
    }

    // MARK: - Online YouTube Music Playback (AVPlayer)

    private func startOnlineTrack(
        track: Track,
        videoId: String,
        seekSeconds: Double,
        autoPlay: Bool,
        expectedGen: UInt64
    ) {
        isLoadingStream = true
        isPlaying = false
        currentTimeSeconds = seekSeconds
        durationSeconds = track.durationSeconds
        updateNowPlayingInfo()

        onlineResolveTask = Task { [weak self] in
            guard let self else { return }
            // Protect next-track resolution when the screen is locked or app is backgrounded (`B1.5`).
            let bgGuard = PlaybackBackgroundTaskGuard(name: "ReChordNextTrackResolve")
            defer { bgGuard.end() }

            AppLog.log("Playback", "Starting online track \"\(track.title)\" videoId=\(videoId)")
            do {
                // B8.3: Cache-first full-track lookup so fully cached songs replay instantly
                // with zero network calls (including in airplane mode).
                let stream: ResolvedAudioStream
                if let cachedEntry = await AudioDiskCache.shared.latestFullyCachedEntry(videoId: videoId) {
                    guard self.generation == expectedGen, !Task.isCancelled else { return }
                    AppLog.log(
                        "Cache",
                        "Cache hit (full track) videoId=\(videoId) itag=\(cachedEntry.itag) bytes=\(cachedEntry.totalLength)",
                        level: .info
                    )
                    stream = OnlineStreamResourceLoader.makeCachedStream(
                        for: cachedEntry,
                        fallbackDuration: track.durationSeconds > 0 ? track.durationSeconds : nil
                    )
                } else {
                    AppLog.log(
                        "Cache",
                        "Cache miss (full track) videoId=\(videoId) itag=0 bytes=0",
                        level: .info
                    )
                    stream = try await self.youtubeClient.resolveAudioStream(videoId: videoId)
                }
                guard self.generation == expectedGen, !Task.isCancelled else { return }

                AppLog.log("Playback", "Stream ready: \(stream.mimeType) client=\(stream.clientName) hls=\(stream.isHLS) host=\(stream.url.host ?? "-")")
                self.activeStreamInfo = stream
                if let streamDuration = stream.durationSeconds, streamDuration > 0 {
                    self.durationSeconds = streamDuration
                }
                self.configureAudioSession(preferredSampleRate: stream.sampleRateHz.map(Double.init))
                try self.activateSessionIfNeeded()

                let asset: AVURLAsset
                if stream.isHLS {
                    var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]
                    if let ua = stream.headers["User-Agent"] {
                        options[AVURLAssetHTTPUserAgentKey] = ua
                    }
                    asset = AVURLAsset(url: stream.url, options: options)
                } else {
                    let client = self.youtubeClient
                    let loader = OnlineStreamResourceLoader(
                        stream: stream,
                        videoId: videoId,
                        diskCache: .shared,
                        onReResolve: {
                            try await client.resolveAudioStream(videoId: videoId)
                        }
                    )
                    self.onlineResourceLoader = loader
                    asset = loader.makeAsset()
                }
                let item = AVPlayerItem(asset: asset)
                self.observeOnlineItem(item, expectedGen: expectedGen)

                self.onlineEndObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == expectedGen else { return }
                        self.handleOnlineTrackEnded()
                    }
                }

                self.onlinePlayer.replaceCurrentItem(with: item)
                if seekSeconds > 0 {
                    let target = CMTime(seconds: seekSeconds, preferredTimescale: 1000)
                    await self.onlinePlayer.seek(to: target)
                    // Re-check generation after async seek (`BUG-07`).
                    guard self.generation == expectedGen, !Task.isCancelled else { return }
                }

                if autoPlay {
                    // isLoadingStream / isPlaying flip in the timeControlStatus observer once audio truly plays
                    self.onlinePlayer.play()
                } else {
                    self.isLoadingStream = false
                }
                self.refreshAudioSnapshot()
                self.updateNowPlayingInfo()
                self.fetchRemoteArtworkIfNeeded(for: track, expectedGen: expectedGen)
            } catch {
                guard self.generation == expectedGen, !Task.isCancelled else { return }
                AppLog.log("Playback", "Resolve failed: \(error.localizedDescription)")
                self.isLoadingStream = false
                self.isPlaying = false
                self.playbackError = error.localizedDescription
            }
        }
    }

    private func handleOnlineTrackEnded() {
        let currentIdx = queue.currentIndex
        let nextIdx = queue.nextTrackIndex(forAutoAdvance: true)
        AppLog.log(
            "Playback",
            "Online track ended; currentIdx=\(currentIdx ?? -1) nextIdx=\(nextIdx ?? -1) queueCount=\(queue.activeTracks.count)",
            level: .info
        )

        if let nextIdx {
            queue.select(index: nextIdx)
            startCurrentTrack(seekSeconds: 0, autoPlay: true)
            return
        }

        // If Up Next is empty at EOF and AutoPlay is enabled, seed radio from the finished track (`B1.5`).
        if Self.isAutoplayEnabled(), let finishedVideoId = currentTrack?.youtubeVideoId {
            let expectedGen = generation
            let mode = Self.currentAutoplayMode()
            isLoadingStream = true
            isPlaying = false
            onlineResolveTask?.cancel()
            onlineResolveTask = Task { [weak self] in
                guard let self else { return }
                let bgGuard = PlaybackBackgroundTaskGuard(name: "ReChordEOFAutoPlay")
                defer { bgGuard.end() }
                let radio = (try? await self.youtubeClient.fetchUpNextRadio(videoId: finishedVideoId, mode: mode)) ?? []
                guard self.generation == expectedGen, !Task.isCancelled else { return }
                let filtered = radio.filter { $0.youtubeVideoId != finishedVideoId }
                AppLog.log("YT-Radio", "EOF AutoPlay=true mode=\(mode) count=\(filtered.count)", level: .info)
                guard !filtered.isEmpty else {
                    self.isLoadingStream = false
                    self.isPlaying = false
                    self.currentTimeSeconds = self.durationSeconds
                    self.updateNowPlayingInfo()
                    return
                }
                let nextIndex = self.queue.activeTracks.count
                for rec in filtered.prefix(15) {
                    self.queue.append(rec)
                }
                if self.queue.select(index: nextIndex) != nil {
                    self.startCurrentTrack(seekSeconds: 0, autoPlay: true)
                }
            }
            return
        }

        isPlaying = false
        currentTimeSeconds = durationSeconds
        updateNowPlayingInfo()
    }

    private func clearOnlineObservers() {
        onlineStatusObs?.invalidate()
        onlineStatusObs = nil
        onlineRateObs?.invalidate()
        onlineRateObs = nil
        if let observer = onlineFailObserver {
            NotificationCenter.default.removeObserver(observer)
            onlineFailObserver = nil
        }
    }

    private nonisolated static func describePlayerError(_ error: Error?, errorLog: AVPlayerItemErrorLog?) -> String {
        var parts: [String] = []
        if let ns = error as NSError? {
            parts.append("\(ns.localizedDescription) [\(ns.domain) \(ns.code)]")
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
                parts.append("underlying: \(underlying.localizedDescription) [\(underlying.domain) \(underlying.code)]")
            }
        } else {
            parts.append("Stream failed to load")
        }
        if let event = errorLog?.events.last {
            parts.append("errorLog: status=\(event.errorStatusCode) domain=\(event.errorDomain) comment=\(event.errorComment ?? "-")")
        }
        return parts.joined(separator: " | ")
    }

    private func observeOnlineItem(_ item: AVPlayerItem, expectedGen: UInt64) {
        clearOnlineObservers()

        // 1) Item failed to load (403, bad URL, codec/container error, etc.)
        onlineStatusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let statusName: String
            switch item.status {
            case .unknown: statusName = "unknown"
            case .readyToPlay: statusName = "readyToPlay"
            case .failed: statusName = "failed"
            @unknown default: statusName = "other"
            }
            AppLog.log("Playback", "item.status=\(statusName)")
            guard item.status == .failed else { return }
            let message = Self.describePlayerError(item.error, errorLog: item.errorLog())
            AppLog.log("Playback", "item failed: \(message)")
            Task { @MainActor [weak self] in
                self?.handleOnlineFailure(message, expectedGen: expectedGen)
            }
        }

        // 2) Died mid-stream
        onlineFailObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = Self.describePlayerError(error, errorLog: (note.object as? AVPlayerItem)?.errorLog())
            AppLog.log("Playback", "failed to play to end: \(message)")
            Task { @MainActor [weak self] in
                self?.handleOnlineFailure(message, expectedGen: expectedGen)
            }
        }

        // 3) Only say "playing" when audio is really playing
        onlineRateObs = onlinePlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            AppLog.log("Playback", "timeControlStatus=\(status.rawValue) waitingReason=\(reason)")
            Task { @MainActor [weak self] in
                guard let self, self.generation == expectedGen, self.playbackError == nil else { return }
                switch status {
                case .playing:
                    self.isLoadingStream = false
                    self.isPlaying = true
                    self.updateNowPlayingInfo()
                case .waitingToPlayAtSpecifiedRate:
                    self.isLoadingStream = true
                case .paused:
                    self.isLoadingStream = false
                    if self.isPlaying {
                        self.isPlaying = false
                        self.updateNowPlayingInfo()
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    private func handleOnlineFailure(_ message: String, expectedGen: UInt64) {
        guard generation == expectedGen else { return }
        teardownOnlinePlayer()
        isLoadingStream = false
        isPlaying = false
        playbackError = message
        updateNowPlayingInfo()
    }

    private func teardownOnlinePlayer() {
        clearOnlineObservers()
        onlineResourceLoader?.invalidate()
        onlineResourceLoader = nil
        if let observer = onlineEndObserver {
            NotificationCenter.default.removeObserver(observer)
            onlineEndObserver = nil
        }
        onlinePlayer.pause()
        onlinePlayer.replaceCurrentItem(with: nil)
    }

    private func fetchRemoteArtworkIfNeeded(for track: Track, expectedGen: UInt64) {
        guard let url = track.remoteArtworkURL else { return }
        let key = url as NSURL
        if remoteArtworkCache.object(forKey: key) != nil {
            updateNowPlayingInfo()
            return
        }
        let session = remoteArtworkSession
        Task { [weak self] in
            guard let self else { return }
            if let (data, _) = try? await session.data(from: url),
               let image = UIImage(data: data) {
                let cost = data.count
                self.remoteArtworkCache.setObject(image, forKey: key, cost: cost)
                if self.generation == expectedGen {
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    // MARK: - Local CoreAudio Gapless Engine

    private func startLocalTrack(
        track: Track,
        seekSeconds: Double,
        autoPlay: Bool,
        expectedGen: UInt64
    ) {
        currentTimeSeconds = seekSeconds
        durationSeconds = track.durationSeconds
        isPlaying = false

        // Open bookmark + CoreAudio decoder off `@MainActor` (`BUG-03`).
        let bookmarkData = track.bookmarkData
        let format = track.format
        let gapless = track.gapless
        let trackId = track.id

        localStartTask = Task { [weak self] in
            guard let self else { return }
            do {
                let opened: (decoder: CoreAudioTrackDecoder, refreshedBookmark: Data?) = try await withCheckedThrowingContinuation { continuation in
                    self.decodeQueue.async {
                        do {
                            let resolved = try BookmarkStore.resolve(bookmarkData)
                            let decoder = try CoreAudioTrackDecoder(
                                url: resolved.url,
                                format: format,
                                gapless: gapless
                            )
                            continuation.resume(returning: (decoder, resolved.refreshedBookmarkData))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                guard self.generation == expectedGen, !Task.isCancelled else { return }

                if let refreshed = opened.refreshedBookmark {
                    self.libraryStore.updateBookmark(for: trackId, refreshedData: refreshed)
                }

                let decoder = opened.decoder
                self.activeDecoder = decoder
                self.currentTrackSampleRate = decoder.sampleRate
                self.durationSeconds = decoder.durationSeconds > 0 ? decoder.durationSeconds : track.durationSeconds

                let seekFrame = Int64((seekSeconds * decoder.sampleRate).rounded())
                decoder.seek(toTrimmedFrame: seekFrame)
                self.seekBaseSeconds = seekSeconds
                self.currentTimeSeconds = seekSeconds
                self.scheduledTrackStartSampleTime = 0

                try self.configureGraphIfNeeded(for: decoder.processingFormat)
                try self.activateSessionIfNeeded()
                if !self.engine.isRunning {
                    try self.engine.start()
                }

                self.scheduleMoreBuffers(forGeneration: expectedGen, applyFadeIn: seekSeconds > 0)

                if autoPlay {
                    self.playerNode.play()
                    self.isPlaying = true
                } else {
                    self.isPlaying = false
                }

                self.refreshAudioSnapshot()
                self.updateNowPlayingInfo()
                self.preloadNextTrackIfAvailable(forGeneration: expectedGen)
            } catch {
                guard self.generation == expectedGen, !Task.isCancelled else { return }
                self.playbackError = error.localizedDescription
                self.isPlaying = false
            }
        }
    }

    private func openDecoder(for track: Track) throws -> CoreAudioTrackDecoder {
        let resolved = try BookmarkStore.resolve(track.bookmarkData)
        if let refreshed = resolved.refreshedBookmarkData {
            libraryStore.updateBookmark(for: track.id, refreshedData: refreshed)
        }
        return try CoreAudioTrackDecoder(
            url: resolved.url,
            format: track.format,
            gapless: track.gapless
        )
    }

    private func configureGraphIfNeeded(for format: AVAudioFormat) throws {
        let targetRate = format.sampleRate
        configureAudioSession(preferredSampleRate: targetRate)

        if abs(currentGraphSampleRate - targetRate) > 0.5 || !engine.isRunning {
            let wasRunning = engine.isRunning
            if wasRunning {
                engine.stop()
            }
            engine.disconnectNodeOutput(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            currentGraphSampleRate = targetRate
            engine.prepare()
        }
    }

    private func scheduleMoreBuffers(forGeneration expectedGen: UInt64, applyFadeIn: Bool = false) {
        guard expectedGen == generation else { return }
        guard !isDecodingLoopRunning else { return }
        isDecodingLoopRunning = true

        while buffersInFlight < maxBuffersInFlight {
            guard expectedGen == generation, let decoder = activeDecoder else { break }

            do {
                if let buffer = try decoder.readNextChunk(maxFrames: 16_384) {
                    if applyFadeIn && buffersInFlight == 0 {
                        Self.applyShortFadeIn(to: buffer, durationMs: 3.0)
                    }
                    totalScheduledFramesSinceStart += AVAudioFramePosition(buffer.frameLength)
                    buffersInFlight += 1
                    playerNode.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == expectedGen else { return }
                            self.buffersInFlight = max(0, self.buffersInFlight - 1)
                            if self.buffersInFlight == 0, self.activeDecoder == nil {
                                self.executeDrainAction(forGeneration: expectedGen)
                            } else {
                                self.scheduleMoreBuffers(forGeneration: expectedGen)
                            }
                        }
                    }
                } else {
                    handleEndOfDecodedTrack(forGeneration: expectedGen)
                    if activeDecoder == nil {
                        break
                    }
                }
            } catch {
                // Clean failure state on decode error (`BUG-10`).
                playerNode.stop()
                activeDecoder = nil
                pendingBoundaries.removeAll()
                buffersInFlight = 0
                drainAction = .none
                isPlaying = false
                playbackError = error.localizedDescription
                updateNowPlayingInfo()
                break
            }
        }

        isDecodingLoopRunning = false
    }

    private func handleEndOfDecodedTrack(forGeneration expectedGen: UInt64) {
        guard expectedGen == generation else { return }
        guard let nextIdx = queue.nextTrackIndex(forAutoAdvance: true) else {
            activeDecoder = nil
            drainAction = .stopAtEndOfQueue
            if buffersInFlight == 0 {
                executeDrainAction(forGeneration: expectedGen)
            }
            return
        }

        let nextTrack = queue.activeTracks[nextIdx]
        // If the next track in a mixed queue is online, drain local track then switch cleanly.
        if nextTrack.isOnline {
            activeDecoder = nil
            drainAction = .startNextTrackWithNewRate(trackId: nextTrack.id, fallbackIndex: nextIdx)
            if buffersInFlight == 0 {
                executeDrainAction(forGeneration: expectedGen)
            }
            return
        }

        let nextDecoder: CoreAudioTrackDecoder?
        if let preloaded = preloadedNextDecoder, preloaded.trackId == nextTrack.id {
            nextDecoder = preloaded.decoder
            preloadedNextDecoder = nil
        } else {
            nextDecoder = try? openDecoder(for: nextTrack)
        }

        guard let nextDecoder else {
            activeDecoder = nil
            drainAction = .stopAtEndOfQueue
            if buffersInFlight == 0 {
                executeDrainAction(forGeneration: expectedGen)
            }
            return
        }

        if abs(nextDecoder.sampleRate - currentGraphSampleRate) < 0.5 {
            let boundary = PendingBoundary(
                boundarySampleTime: totalScheduledFramesSinceStart,
                trackId: nextTrack.id,
                trackIndex: nextIdx,
                durationSeconds: nextDecoder.durationSeconds > 0 ? nextDecoder.durationSeconds : nextTrack.durationSeconds,
                sampleRate: nextDecoder.sampleRate
            )
            pendingBoundaries.append(boundary)
            activeDecoder = nextDecoder
            drainAction = .none
        } else {
            activeDecoder = nil
            drainAction = .startNextTrackWithNewRate(trackId: nextTrack.id, fallbackIndex: nextIdx)
            if buffersInFlight == 0 {
                executeDrainAction(forGeneration: expectedGen)
            }
        }
    }

    private func executeDrainAction(forGeneration expectedGen: UInt64) {
        guard expectedGen == generation else { return }
        let action = drainAction
        drainAction = .none
        switch action {
        case .none:
            break
        case .stopAtEndOfQueue:
            isPlaying = false
            currentTimeSeconds = durationSeconds
            updateNowPlayingInfo()
        case .startNextTrackWithNewRate(let trackId, let fallbackIndex):
            let resolvedIdx = queue.activeTracks.firstIndex(where: { $0.id == trackId }) ?? fallbackIndex
            if queue.select(index: resolvedIdx) != nil {
                startCurrentTrack(seekSeconds: 0, autoPlay: true)
            } else {
                isPlaying = false
                currentTimeSeconds = durationSeconds
                updateNowPlayingInfo()
            }
        }
    }

    private func preloadNextTrackIfAvailable(forGeneration expectedGen: UInt64) {
        guard let nextIdx = queue.nextTrackIndex(forAutoAdvance: true) else { return }
        let nextTrack = queue.activeTracks[nextIdx]
        guard !nextTrack.isOnline else { return }
        let nextTrackId = nextTrack.id
        decodeQueue.async { [weak self] in
            guard let resolved = try? BookmarkStore.resolve(nextTrack.bookmarkData),
                  let decoder = try? CoreAudioTrackDecoder(
                    url: resolved.url,
                    format: nextTrack.format,
                    gapless: nextTrack.gapless
                  )
            else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == expectedGen else { return }
                self.preloadedNextDecoder = (nextTrackId, nextIdx, decoder)
            }
        }
    }

    private static func applyShortFadeIn(to buffer: AVAudioPCMBuffer, durationMs: Double) {
        let fadeFrames = min(Int(buffer.frameLength), Int((buffer.format.sampleRate * durationMs / 1000.0).rounded()))
        guard fadeFrames > 1, let channels = buffer.floatChannelData else { return }
        let channelCount = Int(buffer.format.channelCount)
        for frame in 0..<fadeFrames {
            let t = Float(frame) / Float(fadeFrames - 1)
            let gain = 0.5 * (1.0 - cos(t * .pi))
            for ch in 0..<channelCount {
                channels[ch][frame] *= gain
            }
        }
    }

    // MARK: - Progress Tracking

    private func startProgressTimer() {
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                if self.isUsingOnlinePlayer {
                    // Only fall back to AVPlayerItem.duration when YouTube metadata didn't provide
                    // the duration; CoreMedia frequently reports 2x duration for DASH fMP4 streams.
                    if self.durationSeconds <= 0, let item = self.onlinePlayer.currentItem {
                        let dur = CMTimeGetSeconds(item.duration)
                        if dur.isFinite, dur > 0 {
                            self.durationSeconds = dur
                            self.updateNowPlayingInfo()
                        }
                    }
                    if let pendingSeek = self.pendingOnlineSeekTarget {
                        self.currentTimeSeconds = pendingSeek
                    } else {
                        let elapsed = self.computeElapsedSeconds()
                        self.currentTimeSeconds = self.durationSeconds > 0 ? min(self.durationSeconds, elapsed) : elapsed
                    }
                } else {
                    self.currentTimeSeconds = min(self.durationSeconds, self.computeElapsedSeconds())
                }
            }
        }
    }

    private func computeElapsedSeconds() -> Double {
        if isUsingOnlinePlayer {
            let t = CMTimeGetSeconds(onlinePlayer.currentTime())
            return (t.isFinite && t >= 0) ? t : currentTimeSeconds
        }
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              currentTrackSampleRate > 0
        else {
            return currentTimeSeconds
        }

        while let nextBoundary = pendingBoundaries.first,
              playerTime.sampleTime >= nextBoundary.boundarySampleTime {
            pendingBoundaries.removeFirst()
            let resolvedIdx = queue.activeTracks.firstIndex(where: { $0.id == nextBoundary.trackId }) ?? nextBoundary.trackIndex
            queue.select(index: resolvedIdx)
            scheduledTrackStartSampleTime = nextBoundary.boundarySampleTime
            seekBaseSeconds = 0
            currentTrackSampleRate = nextBoundary.sampleRate
            durationSeconds = nextBoundary.durationSeconds
            updateNowPlayingInfo()
            preloadNextTrackIfAvailable(forGeneration: generation)
        }

        let samplesInCurrentTrack = max(0, playerTime.sampleTime - scheduledTrackStartSampleTime)
        return seekBaseSeconds + (Double(samplesInCurrentTrack) / currentTrackSampleRate)
    }

    // MARK: - AVAudioSession & Route / Interruption Handling

    private func configureAudioSession(preferredSampleRate: Double?) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            if let preferredSampleRate, preferredSampleRate > 0 {
                try? session.setPreferredSampleRate(preferredSampleRate)
            }
            try session.setActive(true)
        } catch {
            playbackError = error.localizedDescription
        }
        refreshAudioSnapshot()
    }

    private func activateSessionIfNeeded() throws {
        try AVAudioSession.sharedInstance().setActive(true)
    }

    private func observeSessionNotifications() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonValue.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshAudioSnapshot()
                if reason == .oldDeviceUnavailable && self.isPlaying {
                    self.pause()
                }
            }
        }

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let typeValue,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue)
                else {
                    return
                }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying {
                        self.pause()
                    }
                case .ended:
                    let shouldResume = self.wasPlayingBeforeInterruption
                    self.wasPlayingBeforeInterruption = false
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
                    if shouldResume && options.contains(.shouldResume) {
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        // Rebuild local AVAudioEngine graph after DAC / Bluetooth / hardware format changes (`BUG-04`).
        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshAudioSnapshot()
                guard !self.isUsingOnlinePlayer, let decoder = self.activeDecoder else { return }
                let wasPlaying = self.isPlaying
                self.currentGraphSampleRate = 0
                do {
                    try self.configureGraphIfNeeded(for: decoder.processingFormat)
                    if wasPlaying {
                        try self.engine.start()
                        self.playerNode.play()
                    }
                } catch {
                    self.playbackError = error.localizedDescription
                    self.isPlaying = false
                }
            }
        }

        // Recover cleanly after CoreAudio media server resets (`BUG-04`).
        mediaServicesResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasPlaying = self.isPlaying
                let savedTime = self.currentTimeSeconds
                self.currentGraphSampleRate = 0
                self.configureAudioSession(preferredSampleRate: nil)
                if self.currentTrack != nil {
                    self.startCurrentTrack(seekSeconds: savedTime, autoPlay: wasPlaying)
                }
            }
        }
    }

    // MARK: - Lock Screen & Control Center

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        let playTok = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        remoteCommandTokens.append((center.playCommand, playTok))

        center.pauseCommand.isEnabled = true
        let pauseTok = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        remoteCommandTokens.append((center.pauseCommand, pauseTok))

        center.togglePlayPauseCommand.isEnabled = true
        let toggleTok = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        remoteCommandTokens.append((center.togglePlayPauseCommand, toggleTok))

        center.nextTrackCommand.isEnabled = true
        let nextTok = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }
        remoteCommandTokens.append((center.nextTrackCommand, nextTok))

        center.previousTrackCommand.isEnabled = true
        let prevTok = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }
        remoteCommandTokens.append((center.previousTrackCommand, prevTok))

        center.changePlaybackPositionCommand.isEnabled = true
        let seekTok = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = posEvent.positionTime
            Task { @MainActor in self?.seek(to: targetTime) }
            return .success
        }
        remoteCommandTokens.append((center.changePlaybackPositionCommand, seekTok))
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: durationSeconds,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTimeSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]

        if let localImage = libraryStore.artworkImage(for: track.artworkFileName) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: localImage.size) { _ in localImage }
        } else if let remoteURL = track.remoteArtworkURL,
                  let remoteImage = remoteArtworkCache.object(forKey: remoteURL as NSURL) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: remoteImage.size) { _ in remoteImage }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// Thread-safe RAII wrapper around `UIApplication.beginBackgroundTask` so expiration and `defer`
/// always end the task exactly once without capturing mutable `var`s in `@Sendable` closures.
private final class PlaybackBackgroundTaskGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    @MainActor
    init(name: String) {
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
        lock.lock()
        taskID = id
        lock.unlock()
    }

    func end() {
        lock.lock()
        let id = taskID
        taskID = .invalid
        lock.unlock()
        guard id != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    deinit {
        end()
    }
}
