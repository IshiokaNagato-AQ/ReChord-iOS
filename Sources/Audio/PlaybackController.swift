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
    public private(set) var autoAddedTrackIds: Set<UUID> = []

    /// Fired on `@MainActor` whenever `currentTrack` transitions (including while locked/backgrounded
    /// when SwiftUI `.onChange` is suspended).
    @ObservationIgnored public var onCurrentTrackChanged: ((Track?) -> Void)?

    public var currentTrack: Track? { queue.currentTrack }

    private let libraryStore: LibraryStore
    private let youtubeClient: YouTubeMusicClient
    private let userDefaults: UserDefaults
    private let downloadStore: DownloadStore
    private let audioDiskCache: AudioDiskCache
    private let streamUrlCache: StreamUrlCache
    private let streamPrefetcher: StreamPrefetcher
    private let radioFetcher: (@Sendable (_ videoId: String, _ mode: String, _ seedArtist: String?) async throws -> [Track])?
    private let streamResolver: (@Sendable (_ videoId: String) async throws -> ResolvedAudioStream)?
    private let losslessResolver: (@Sendable (_ track: Track, _ preferences: LosslessPreferencesSnapshot) async -> FlacStreamUrl?)?
    private let networkPathSnapshotProvider: @Sendable () -> NetworkPathSnapshot
    private let radioRetryDelayNanoseconds: UInt64
    private var lastNotifiedTrackId: UUID?

    // Local CoreAudio gapless engine
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let decodeQueue = DispatchQueue(label: "com.rechord.audio.decode", qos: .userInitiated)

    // Online AVPlayer engine (AAC/M4A & HLS)
    private let onlinePlayer = AVPlayer()
    private var isUsingOnlinePlayer = false
    @ObservationIgnored private nonisolated(unsafe) var onlineEndObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var onlineStatusObs: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var onlineDurationObs: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var onlineRateObs: NSKeyValueObservation?
    @ObservationIgnored private nonisolated(unsafe) var onlineFailObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var onlineResourceLoader: OnlineStreamResourceLoader?
    private var onlineResolveTask: Task<Void, Never>?
    private var radioFetchTask: Task<Void, Never>?
    private var localStartTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var transitionBackgroundGuard: PlaybackBackgroundTaskGuard?
    private var pendingOnlineSeekTarget: Double?
    private var onlineClampedEndSeconds: Double?
    private var didTriggerOnlineEndForGeneration: UInt64?
    private var currentTrackFlacOnly = false
    private var didFallbackFromLosslessForGeneration: UInt64?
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

    public static let repeatModeDefaultsKey = "rechord.queue.repeatMode"

    public init(
        libraryStore: LibraryStore,
        youtubeClient: YouTubeMusicClient = .shared,
        userDefaults: UserDefaults = .standard,
        downloadStore: DownloadStore = .shared,
        audioDiskCache: AudioDiskCache = .shared,
        streamUrlCache: StreamUrlCache? = nil,
        streamPrefetcher: StreamPrefetcher? = nil,
        radioFetcher: (@Sendable (_ videoId: String, _ mode: String, _ seedArtist: String?) async throws -> [Track])? = nil,
        streamResolver: (@Sendable (_ videoId: String) async throws -> ResolvedAudioStream)? = nil,
        losslessResolver: (@Sendable (_ track: Track, _ preferences: LosslessPreferencesSnapshot) async -> FlacStreamUrl?)? = nil,
        networkPathSnapshotProvider: @escaping @Sendable () -> NetworkPathSnapshot = { NetworkPathMonitor.shared.snapshot },
        radioRetryDelayNanoseconds: UInt64 = 250_000_000
    ) {
        self.libraryStore = libraryStore
        self.youtubeClient = youtubeClient
        self.userDefaults = userDefaults
        self.downloadStore = downloadStore
        self.audioDiskCache = audioDiskCache
        let resolvedUrlCache = streamUrlCache
            ?? ((streamResolver == nil && losslessResolver == nil) ? StreamUrlCache.shared : StreamUrlCache())
        self.streamUrlCache = resolvedUrlCache
        if let streamPrefetcher {
            self.streamPrefetcher = streamPrefetcher
        } else {
            let ytClient = youtubeClient
            self.streamPrefetcher = StreamPrefetcher(
                diskCache: audioDiskCache,
                urlCache: resolvedUrlCache,
                userDefaults: userDefaults,
                losslessResolver: { track, prefs in
                    if let losslessResolver {
                        return await losslessResolver(track, prefs)
                    }
                    return await LosslessStreamService.shared.resolve(
                        track: track,
                        preferences: prefs,
                        allowInteractiveVerification: false
                    )
                },
                youtubeResolver: { videoId in
                    if let streamResolver {
                        return try await streamResolver(videoId)
                    }
                    return try await ytClient.resolveAudioStream(videoId: videoId)
                },
                networkSnapshotProvider: networkPathSnapshotProvider,
                isDownloadedProvider: { [downloadStore] videoId in
                    downloadStore.isDownloadedSync(videoId: videoId)
                }
            )
        }
        self.radioFetcher = radioFetcher
        self.streamResolver = streamResolver
        self.losslessResolver = losslessResolver
        self.networkPathSnapshotProvider = networkPathSnapshotProvider
        self.radioRetryDelayNanoseconds = radioRetryDelayNanoseconds
        self.audioSnapshot = AudioSessionSnapshot.captureCurrent()
        if let savedRepeatRaw = userDefaults.string(forKey: Self.repeatModeDefaultsKey),
           let savedRepeat = RepeatMode(rawValue: savedRepeatRaw) {
            self.queue.repeatMode = savedRepeat
        }
        engine.attach(playerNode)
        onlinePlayer.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession(preferredSampleRate: nil)
        setupRemoteCommands()
        observeSessionNotifications()
        startProgressTimer()
    }

    deinit {
        streamPrefetcher.cancel()
        progressTimer?.invalidate()
        transitionBackgroundGuard?.end()
        for observer in [routeObserver, interruptionObserver, engineConfigObserver, mediaServicesResetObserver, onlineEndObserver, onlineFailObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        onlineStatusObs?.invalidate()
        onlineDurationObs?.invalidate()
        onlineRateObs?.invalidate()
        onlineResourceLoader?.invalidate()
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        remoteArtworkSession.invalidateAndCancel()
    }

    /// Returns a corrected `forwardPlaybackEndTime` (in seconds) when CoreMedia reports an
    /// inflated container duration (commonly ~2x on YouTube DASH fMP4 `itag=140` streams),
    /// or `nil` when `AVPlayerItem`'s natural end time should be used untouched.
    public nonisolated static func correctedForwardEndTimeSeconds(
        knownDurationSeconds: Double,
        itemDurationSeconds: Double,
        isHLS: Bool,
        isLossless: Bool
    ) -> Double? {
        guard !isHLS,
              knownDurationSeconds.isFinite, knownDurationSeconds > 0,
              itemDurationSeconds.isFinite, itemDurationSeconds > 0
        else {
            return nil
        }
        let ratioThreshold = isLossless ? 1.85 : 1.35
        let minExcessSeconds = isLossless ? 30.0 : 5.0
        let excess = itemDurationSeconds - knownDurationSeconds
        guard itemDurationSeconds > knownDurationSeconds * ratioThreshold,
              excess > minExcessSeconds
        else {
            return nil
        }
        // Small 0.5s tail grace prevents clipping the final decoded audio frame.
        return min(itemDurationSeconds, knownDurationSeconds + 0.5)
    }

    /// Safety-net predicate for advancing when an `AVPlayerItem` with a clamped duration
    /// overshoots its corrected end time without posting `AVPlayerItemDidPlayToEndTime`.
    public nonisolated static func shouldTriggerClampedOnlineEOF(
        elapsedSeconds: Double,
        clampedEndSeconds: Double?,
        isPlaying: Bool,
        hasPendingSeek: Bool,
        isWaitingForBuffer: Bool
    ) -> Bool {
        guard isPlaying,
              !hasPendingSeek,
              !isWaitingForBuffer,
              let clampedEnd = clampedEndSeconds,
              clampedEnd.isFinite, clampedEnd > 0,
              elapsedSeconds.isFinite
        else {
            return false
        }
        return elapsedSeconds >= clampedEnd + 0.75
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

    /// Filters and deduplicates radio recommendations against all `videoId`s already in the queue.
    public nonisolated static func filterRadioCandidates(
        _ candidates: [Track],
        excludingVideoIds: Set<String>,
        limit: Int = 15
    ) -> [Track] {
        guard limit > 0 else { return [] }
        var seen = excludingVideoIds
        var result: [Track] = []
        result.reserveCapacity(min(limit, candidates.count))
        for track in candidates {
            guard let videoId = track.youtubeVideoId, !videoId.isEmpty else { continue }
            if seen.insert(videoId).inserted {
                result.append(track)
                if result.count >= limit {
                    break
                }
            }
        }
        return result
    }

    private var isAutoplayEnabledSetting: Bool {
        Self.isAutoplayEnabled(defaults: userDefaults)
    }

    private var currentAutoplayModeSetting: String {
        Self.currentAutoplayMode(defaults: userDefaults)
    }

    private func activeQueueVideoIds(including extraVideoId: String? = nil) -> Set<String> {
        var ids = Set(queue.activeTracks.compactMap(\.youtubeVideoId))
        if let extraVideoId, !extraVideoId.isEmpty {
            ids.insert(extraVideoId)
        }
        return ids
    }

    private func notifyCurrentTrackIfChanged() {
        let current = currentTrack
        let currentId = current?.id
        guard currentId != lastNotifiedTrackId else { return }
        lastNotifiedTrackId = currentId
        onCurrentTrackChanged?(current)
    }

    private func beginTransitionBackgroundGuard(name: String) {
        let previous = transitionBackgroundGuard
        transitionBackgroundGuard = PlaybackBackgroundTaskGuard(name: name)
        previous?.end()
    }

    private func endTransitionBackgroundGuard() {
        transitionBackgroundGuard?.end()
        transitionBackgroundGuard = nil
    }

    // Internal test hooks for deterministic offline verification.
    func awaitPendingRadioTaskForTesting() async {
        await radioFetchTask?.value
    }

    func awaitPendingResolveTaskForTesting() async {
        await onlineResolveTask?.value
    }

    /// Returns true when playback is parked at or within 0.25 s of track EOF (`BUG-02`).
    public nonisolated static func isAtEndOfTrack(currentTimeSeconds: Double, durationSeconds: Double) -> Bool {
        durationSeconds > 0 && currentTimeSeconds >= max(0, durationSeconds - 0.25)
    }

    // MARK: - Public Transport API

    public func play(tracks: [Track], startingAt index: Int = 0) {
        autoAddedTrackIds.removeAll()
        radioFetchTask?.cancel()
        radioFetchTask = nil
        queue.setQueue(tracks, startAt: index)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Plays `tracks` in random shuffled order (picking a random first track rather than pinning index 0).
    public func playShuffled(tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        autoAddedTrackIds.removeAll()
        radioFetchTask?.cancel()
        radioFetchTask = nil
        queue.setShuffledQueue(tracks)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Plays `tracks` in order with shuffle explicitly disabled.
    public func playInOrder(tracks: [Track], startingAt index: Int = 0) {
        guard !tracks.isEmpty else { return }
        autoAddedTrackIds.removeAll()
        radioFetchTask?.cancel()
        radioFetchTask = nil
        queue.setOrderedQueue(tracks, startAt: index)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Stops playback and empties the entire queue (`BUG-24`).
    public func clearQueue() {
        autoAddedTrackIds.removeAll()
        stop()
        queue.clear()
        durationSeconds = 0
        updateNowPlayingInfo()
    }

    /// Plays a single online track and populates Up Next with YouTube Music Radio recommendations
    /// when AutoPlay is enabled.
    public func playOnlineTrackWithRadio(_ track: Track) {
        autoAddedTrackIds.removeAll()
        radioFetchTask?.cancel()
        radioFetchTask = nil
        queue.setQueue([track], startAt: 0)
        startCurrentTrack(seekSeconds: 0)
        guard track.youtubeVideoId != nil else { return }
        guard isAutoplayEnabledSetting else {
            AppLog.log("YT-Radio", "AutoPlay=false mode=\(currentAutoplayModeSetting) count=0", level: .info)
            return
        }
        guard !networkPathSnapshotProvider().isOffline else { return }
        let expectedGen = generation
        let mode = currentAutoplayModeSetting
        seedUpcomingRadioInBackground(from: track, mode: mode, expectedGen: expectedGen)
    }

    /// Applies live AutoPlay ON/OFF changes from the Queue UI.
    /// - Turning OFF immediately removes queued auto-added radio tracks.
    /// - Turning ON seeds Up Next if an online track is playing with no upcoming tracks.
    public func handleAutoplayEnabledChanged(_ enabled: Bool) {
        radioFetchTask?.cancel()
        radioFetchTask = nil
        if !enabled {
            let removed = removeUpcomingAutoAddedTracks()
            AppLog.log("YT-Radio", "AutoPlay toggled OFF; removed \(removed) auto-added tracks", level: .info)
            return
        }
        guard !networkPathSnapshotProvider().isOffline else { return }
        guard let current = currentTrack, current.youtubeVideoId != nil else { return }
        guard queue.upNextTracks.isEmpty else { return }
        let expectedGen = generation
        let mode = currentAutoplayModeSetting
        seedUpcomingRadioInBackground(from: current, mode: mode, expectedGen: expectedGen)
    }

    /// Applies live Familiar/Discovery AutoPlay mode changes from the Queue UI by refreshing
    /// upcoming auto-added radio tracks (or seeding them if Up Next is empty).
    public func handleAutoplayModeChanged(_ mode: String) {
        radioFetchTask?.cancel()
        radioFetchTask = nil
        let normalized = mode.lowercased() == "discovery" ? "discovery" : "familiar"
        guard !networkPathSnapshotProvider().isOffline else { return }
        guard isAutoplayEnabledSetting, let current = currentTrack, current.youtubeVideoId != nil else { return }
        let removed = removeUpcomingAutoAddedTracks()
        guard removed > 0 || queue.upNextTracks.isEmpty else { return }
        let expectedGen = generation
        AppLog.log("YT-Radio", "AutoPlay mode changed to \(normalized); refreshing \(removed) queued tracks", level: .info)
        seedUpcomingRadioInBackground(from: current, mode: normalized, expectedGen: expectedGen)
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
        streamPrefetcher.cancel()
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
                schedulePrefetchAroundCurrentTrack()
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
        if let nextIdx = queue.nextTrackIndex(forAutoAdvance: false) {
            queue.select(index: nextIdx)
            startCurrentTrack(seekSeconds: 0)
            return
        }
        // In Repeat One mode, manually pressing Next on the last track wraps to the start of the
        // playlist (or restarts a single track) instead of dead-ending or triggering online radio.
        if queue.repeatMode == .one, !queue.activeTracks.isEmpty {
            queue.select(index: 0)
            startCurrentTrack(seekSeconds: 0)
            return
        }
        if isAutoplayEnabledSetting, let seedTrack = currentTrack, seedTrack.youtubeVideoId != nil {
            if networkPathSnapshotProvider().isOffline {
                // Never hammer YouTube Radio while offline; loop multi-track offline playlists smoothly.
                if queue.activeTracks.count > 1 {
                    queue.select(index: 0)
                    startCurrentTrack(seekSeconds: 0)
                }
                return
            }
            seedAndAdvanceAutoplay(from: seedTrack, reason: "Next", stopOnEmpty: true)
            return
        }
        stop()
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
        streamPrefetcher.cancel()
        onlineResolveTask?.cancel()
        onlineResolveTask = nil
        radioFetchTask?.cancel()
        radioFetchTask = nil
        localStartTask?.cancel()
        localStartTask = nil
        endTransitionBackgroundGuard()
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
        if lastNotifiedTrackId != nil {
            lastNotifiedTrackId = nil
            onCurrentTrackChanged?(nil)
        }
        updateNowPlayingInfo()
    }

    public func toggleShuffle() {
        queue.toggleShuffle()
        invalidatePreloadedLocalNext()
    }

    public func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
        userDefaults.set(queue.repeatMode.rawValue, forKey: Self.repeatModeDefaultsKey)
        AppLog.log("Playback", "Repeat mode -> \(queue.repeatMode.rawValue)")
        invalidatePreloadedLocalNext()
    }

    public func enqueueNext(_ track: Track) {
        let wasEmpty = currentTrack == nil
        autoAddedTrackIds.remove(track.id)
        queue.enqueueNext(track)
        invalidatePreloadedLocalNext()
        if wasEmpty {
            startCurrentTrack(seekSeconds: 0)
        }
    }

    public func removeFromQueue(at index: Int) {
        let removingCurrent = (queue.currentIndex == index)
        if queue.activeTracks.indices.contains(index) {
            autoAddedTrackIds.remove(queue.activeTracks[index].id)
        }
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

    @discardableResult
    private func removeUpcomingAutoAddedTracks() -> Int {
        guard let currentIdx = queue.currentIndex, !autoAddedTrackIds.isEmpty else { return 0 }
        let start = currentIdx + 1
        guard start < queue.activeTracks.count else { return 0 }
        var removedCount = 0
        for idx in stride(from: queue.activeTracks.count - 1, through: start, by: -1) {
            let trackId = queue.activeTracks[idx].id
            if autoAddedTrackIds.contains(trackId) {
                autoAddedTrackIds.remove(trackId)
                queue.remove(at: idx)
                removedCount += 1
            }
        }
        if removedCount > 0 {
            invalidatePreloadedLocalNext()
        }
        return removedCount
    }

    private func invalidatePreloadedLocalNext() {
        preloadedNextDecoder = nil
        // If gapless buffers for a now-stale upcoming track were already queued into `playerNode`,
        // rebuild the local schedule cleanly from the current position (`BUG-05`).
        if !isUsingOnlinePlayer, !pendingBoundaries.isEmpty, currentTrack != nil {
            let elapsed = computeElapsedSeconds()
            let wasPlaying = isPlaying
            startCurrentTrack(seekSeconds: elapsed, autoPlay: wasPlaying)
        } else if isUsingOnlinePlayer, isPlaying {
            schedulePrefetchAroundCurrentTrack()
        }
    }

    private func schedulePrefetchAroundCurrentTrack() {
        guard isUsingOnlinePlayer, isPlaying, let current = currentTrack else { return }
        let nextTrack: Track? = {
            guard queue.repeatMode != .one,
                  let nextIdx = queue.nextTrackIndex(forAutoAdvance: true),
                  queue.activeTracks.indices.contains(nextIdx)
            else {
                return nil
            }
            let candidate = queue.activeTracks[nextIdx]
            return candidate.id == current.id ? nil : candidate
        }()
        streamPrefetcher.prefetchAround(
            currentTrack: current,
            currentStream: activeStreamInfo,
            nextTrack: nextTrack
        )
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

        autoAddedTrackIds.remove(track.id)
        notifyCurrentTrackIfChanged()

        generation &+= 1
        let activeGeneration = generation
        streamPrefetcher.cancel()
        onlineResolveTask?.cancel()
        onlineResolveTask = nil
        radioFetchTask?.cancel()
        radioFetchTask = nil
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

    private func makeOnlineCachePredicate(
        isOffline: Bool,
        wantLossless: Bool,
        flacQuality: FlacQuality,
        ytQuality: AudioQuality,
        isMetered: Bool
    ) -> (@Sendable (AudioDiskCacheEntryIndex) -> Bool)? {
        if isOffline {
            return nil
        }
        return { @Sendable (entry: AudioDiskCacheEntryIndex) -> Bool in
            if wantLossless {
                return flacQuality.isCachedFlacEntryCompatible(entry)
            }
            return ytQuality.isCachedYouTubeEntryCompatible(
                itag: entry.itag,
                bitrateKbps: entry.bitrateKbps,
                isMetered: isMetered
            )
        }
    }

    private func makeYouTubeCachePredicate(
        isOffline: Bool,
        ytQuality: AudioQuality,
        isMetered: Bool
    ) -> (@Sendable (AudioDiskCacheEntryIndex) -> Bool)? {
        if isOffline {
            return nil
        }
        return { @Sendable (entry: AudioDiskCacheEntryIndex) -> Bool in
            ytQuality.isCachedYouTubeEntryCompatible(
                itag: entry.itag,
                bitrateKbps: entry.bitrateKbps,
                isMetered: isMetered
            )
        }
    }

    private func startOnlineTrack(
        track: Track,
        videoId: String,
        seekSeconds: Double,
        autoPlay: Bool,
        expectedGen: UInt64,
        skipLossless: Bool = false
    ) {
        isLoadingStream = true
        isPlaying = false
        currentTimeSeconds = seekSeconds
        durationSeconds = track.durationSeconds
        updateNowPlayingInfo()

        // Acquire background execution guard synchronously before any async hop so iOS
        // cannot suspend the app between tracks while the screen is locked.
        beginTransitionBackgroundGuard(name: "ReChordNextTrackResolve")

        onlineResolveTask = Task { [weak self] in
            guard let self else { return }

            AppLog.log("Playback", "Starting online track \"\(track.title)\" videoId=\(videoId)\(skipLossless ? " (lossless fallback)" : "")")
            do {
                let losslessPrefs = LosslessPreferencesSnapshot.current(defaults: self.userDefaults)
                let ytQuality = AudioQualityPreferences.currentAudioQuality(defaults: self.userDefaults)
                let netSnapshot = self.networkPathSnapshotProvider()
                let wantLossless = !skipLossless && losslessPrefs.shouldAttemptLossless(isMetered: netSnapshot.isMetered)
                let flacOnly = !skipLossless && losslessPrefs.shouldSkipLossyFallback(isMetered: netSnapshot.isMetered)
                self.currentTrackFlacOnly = flacOnly
                let preferredCacheSource = wantLossless ? AudioDiskCache.flacSource : AudioDiskCache.defaultSource
                let fallbackCacheSource = wantLossless ? AudioDiskCache.defaultSource : AudioDiskCache.flacSource
                let fallbackDuration = track.durationSeconds > 0 ? track.durationSeconds : nil
                let isOffline = netSnapshot.isOffline
                let isMetered = netSnapshot.isMetered
                let onlinePreferredPredicate = self.makeOnlineCachePredicate(
                    isOffline: isOffline,
                    wantLossless: wantLossless,
                    flacQuality: losslessPrefs.flacQuality,
                    ytQuality: ytQuality,
                    isMetered: isMetered
                )

                let ytQualityTag = "yt:\(ytQuality.effective(isMetered: isMetered).rawValue)"
                let flacQualityTag = "flac:\(losslessPrefs.flacQuality.rawValue)"
                let preferredUrlKey = StreamUrlCacheKey(
                    videoId: videoId,
                    source: preferredCacheSource,
                    qualityTag: wantLossless ? flacQualityTag : ytQualityTag
                )
                let ytUrlKey = StreamUrlCacheKey(
                    videoId: videoId,
                    source: AudioDiskCache.defaultSource,
                    qualityTag: ytQualityTag
                )

                // Priority order: Permanent Manual Download -> AudioDiskCache -> StreamUrlCache -> Network.
                let stream: ResolvedAudioStream
                if let downloaded = self.downloadStore.localPlaybackRecordSync(forVideoId: videoId) {
                    guard self.generation == expectedGen, !Task.isCancelled else { return }
                    AppLog.log(
                        "Downloads",
                        "Playing local download videoId=\(videoId) file=\(downloaded.record.fileName) bytes=\(downloaded.record.fileSizeBytes)",
                        level: .info
                    )
                    stream = downloaded.record.toResolvedAudioStream(localFileURL: downloaded.fileURL)
                } else if let cachedPreferred = await self.audioDiskCache.latestFullyCachedEntry(
                    source: preferredCacheSource,
                    videoId: videoId,
                    matching: onlinePreferredPredicate
                ) {
                    guard self.generation == expectedGen, !Task.isCancelled else { return }
                    AppLog.log(
                        "Cache",
                        "Cache hit (full track, source=\(preferredCacheSource)) videoId=\(videoId) itag=\(cachedPreferred.itag) bytes=\(cachedPreferred.totalLength)",
                        level: .info
                    )
                    stream = OnlineStreamResourceLoader.makeCachedStream(
                        for: cachedPreferred,
                        fallbackDuration: fallbackDuration
                    )
                } else if isOffline,
                          !flacOnly,
                          let cachedFallback = await self.audioDiskCache.latestFullyCachedEntry(
                              source: fallbackCacheSource,
                              videoId: videoId
                          ) {
                    guard self.generation == expectedGen, !Task.isCancelled else { return }
                    AppLog.log(
                        "Cache",
                        "Cache hit (offline fallback source=\(fallbackCacheSource)) videoId=\(videoId) itag=\(cachedFallback.itag) bytes=\(cachedFallback.totalLength)",
                        level: .info
                    )
                    stream = OnlineStreamResourceLoader.makeCachedStream(
                        for: cachedFallback,
                        fallbackDuration: fallbackDuration
                    )
                } else if !isOffline,
                          let memCached = self.streamUrlCache.get(key: preferredUrlKey) {
                    guard self.generation == expectedGen, !Task.isCancelled else { return }
                    AppLog.log(
                        "Playback",
                        "Stream URL RAM cache hit (source=\(preferredCacheSource)) videoId=\(videoId) client=\(memCached.clientName)",
                        level: .info
                    )
                    stream = memCached
                } else {
                    AppLog.log(
                        "Cache",
                        "Cache miss (full track, source=\(preferredCacheSource)) videoId=\(videoId) itag=0 bytes=0",
                        level: .info
                    )
                    var resolvedLossless: ResolvedAudioStream?
                    if wantLossless {
                        let flacHit: FlacStreamUrl?
                        if let customLossless = self.losslessResolver {
                            flacHit = await customLossless(track, losslessPrefs)
                        } else {
                            flacHit = await LosslessStreamService.shared.resolve(track: track, preferences: losslessPrefs)
                        }
                        guard self.generation == expectedGen, !Task.isCancelled else { return }
                        if let flacHit {
                            let converted = flacHit.toResolvedAudioStream(
                                fallbackDuration: fallbackDuration,
                                requestedQuality: losslessPrefs.flacQuality
                            )
                            let storeKey = StreamUrlCacheKey(
                                videoId: videoId,
                                source: converted.cacheSource,
                                qualityTag: flacQualityTag
                            )
                            self.streamUrlCache.put(key: storeKey, stream: converted, explicitExpiresAtMs: flacHit.expiresAtMs)
                            resolvedLossless = converted
                        } else if flacOnly {
                            throw LosslessPlaybackError.noLosslessStreamAvailable
                        }
                    }

                    if let resolvedLossless {
                        stream = resolvedLossless
                    } else if wantLossless,
                              let cachedYT = await self.audioDiskCache.latestFullyCachedEntry(
                                  source: AudioDiskCache.defaultSource,
                                  videoId: videoId,
                                  matching: self.makeYouTubeCachePredicate(
                                      isOffline: isOffline,
                                      ytQuality: ytQuality,
                                      isMetered: isMetered
                                  )
                              ) {
                        guard self.generation == expectedGen, !Task.isCancelled else { return }
                        AppLog.log(
                            "Cache",
                            "Cache hit (lossy fallback after FLAC miss) videoId=\(videoId) itag=\(cachedYT.itag) bytes=\(cachedYT.totalLength)",
                            level: .info
                        )
                        stream = OnlineStreamResourceLoader.makeCachedStream(
                            for: cachedYT,
                            fallbackDuration: fallbackDuration
                        )
                    } else if !isOffline, let memYT = self.streamUrlCache.get(key: ytUrlKey) {
                        guard self.generation == expectedGen, !Task.isCancelled else { return }
                        AppLog.log("Playback", "Stream URL RAM cache hit (YT fallback) videoId=\(videoId) client=\(memYT.clientName)")
                        stream = memYT
                    } else if let customResolver = self.streamResolver {
                        let resolvedYT = try await customResolver(videoId)
                        self.streamUrlCache.put(key: ytUrlKey, stream: resolvedYT)
                        stream = resolvedYT
                    } else {
                        let resolvedYT = try await self.youtubeClient.resolveAudioStream(videoId: videoId)
                        self.streamUrlCache.put(key: ytUrlKey, stream: resolvedYT)
                        stream = resolvedYT
                    }
                }
                guard self.generation == expectedGen, !Task.isCancelled else { return }

                AppLog.log("Playback", "Stream ready: \(stream.mimeType) source=\(stream.cacheSource) client=\(stream.clientName) hls=\(stream.isHLS) dur=\(stream.durationSeconds.map { String(format: "%.1fs", $0) } ?? "-") host=\(stream.url.host ?? "-")")
                self.activeStreamInfo = stream
                if let streamDuration = stream.durationSeconds, streamDuration > 0 {
                    self.durationSeconds = streamDuration
                }
                self.configureAudioSession(preferredSampleRate: stream.sampleRateHz.map(Double.init))
                try self.activateSessionIfNeeded()

                let asset: AVURLAsset
                if stream.url.isFileURL {
                    // Permanently downloaded local file: direct AVURLAsset (zero cache duplication, zero network).
                    asset = AVURLAsset(url: stream.url)
                } else if stream.isHLS {
                    var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]
                    if let ua = stream.headers["User-Agent"] {
                        options[AVURLAssetHTTPUserAgentKey] = ua
                    }
                    asset = AVURLAsset(url: stream.url, options: options)
                } else {
                    let client = self.youtubeClient
                    let customResolver = self.streamResolver
                    let customLossless = self.losslessResolver
                    let reResolveTrack = track
                    let reResolvePrefs = losslessPrefs
                    let activeStreamIsLossless = stream.isLosslessStream
                    let activeStreamIsFLAC = stream.isFLAC
                    let urlCacheForReResolve = self.streamUrlCache
                    let loader = OnlineStreamResourceLoader(
                        stream: stream,
                        videoId: videoId,
                        track: track,
                        diskCache: self.audioDiskCache,
                        onReResolve: {
                            urlCacheForReResolve.removeAll(forVideoId: videoId)
                            // Never splice an AAC/M4A stream into an active FLAC/lossless AVPlayer byte stream:
                            // if lossless re-resolve fails mid-song, fail cleanly so handleOnlineFailure restarts
                            // AVPlayer cleanly on YouTube Music at the current timestamp.
                            if activeStreamIsLossless {
                                let flacHit: FlacStreamUrl?
                                if let customLossless {
                                    flacHit = await customLossless(reResolveTrack, reResolvePrefs)
                                } else {
                                    flacHit = await LosslessStreamService.shared.resolve(track: reResolveTrack, preferences: reResolvePrefs)
                                }
                                if let flacHit {
                                    let refreshed = flacHit.toResolvedAudioStream(
                                        fallbackDuration: fallbackDuration,
                                        requestedQuality: reResolvePrefs.flacQuality
                                    )
                                    if refreshed.isLosslessStream && refreshed.isFLAC == activeStreamIsFLAC {
                                        let key = StreamUrlCacheKey(
                                            videoId: videoId,
                                            source: refreshed.cacheSource,
                                            qualityTag: flacQualityTag
                                        )
                                        urlCacheForReResolve.put(key: key, stream: refreshed, explicitExpiresAtMs: flacHit.expiresAtMs)
                                        return refreshed
                                    }
                                }
                                throw LosslessPlaybackError.noLosslessStreamAvailable
                            }
                            if let customResolver {
                                let refreshedYT = try await customResolver(videoId)
                                urlCacheForReResolve.put(key: ytUrlKey, stream: refreshedYT)
                                return refreshedYT
                            }
                            let refreshedYT = try await client.resolveAudioStream(videoId: videoId)
                            urlCacheForReResolve.put(key: ytUrlKey, stream: refreshedYT)
                            return refreshedYT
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
                    MainActor.assumeIsolated {
                        self?.triggerOnlineTrackEndedOnce(expectedGen: expectedGen)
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
                    // isLoadingStream / isPlaying flip in the timeControlStatus observer once audio truly plays;
                    // transitionBackgroundGuard remains held until `.playing` or failure/stop.
                    self.onlinePlayer.play()
                } else {
                    self.isLoadingStream = false
                    self.endTransitionBackgroundGuard()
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
                self.endTransitionBackgroundGuard()
            }
        }
    }

    private func triggerOnlineTrackEndedOnce(expectedGen: UInt64) {
        guard generation == expectedGen, didTriggerOnlineEndForGeneration != expectedGen else { return }
        didTriggerOnlineEndForGeneration = expectedGen
        // Acquire background guard synchronously before leaving the EOF callback
        // to eliminate the iOS background suspension window at track end.
        beginTransitionBackgroundGuard(name: "ReChordEOFTransition")
        handleOnlineTrackEnded()
    }

    private func applyOnlineForwardPlaybackEndTimeIfNeeded(for item: AVPlayerItem, expectedGen: UInt64) {
        guard generation == expectedGen, item.status == .readyToPlay, let stream = activeStreamInfo else { return }
        let itemDur = CMTimeGetSeconds(item.duration)
        guard let clampedEnd = Self.correctedForwardEndTimeSeconds(
            knownDurationSeconds: durationSeconds,
            itemDurationSeconds: itemDur,
            isHLS: stream.isHLS,
            isLossless: stream.isLosslessStream
        ) else {
            return
        }
        if let existing = onlineClampedEndSeconds, abs(existing - clampedEnd) < 0.05 {
            return
        }
        onlineClampedEndSeconds = clampedEnd
        item.forwardPlaybackEndTime = CMTime(seconds: clampedEnd, preferredTimescale: 1000)
        AppLog.log(
            "Playback",
            String(format: "Clamped inflated AVPlayerItem duration (item=%.1fs known=%.1fs -> forwardEnd=%.1fs)", itemDur, durationSeconds, clampedEnd)
        )
    }

    func handleOnlineTrackEnded() {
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
        if isAutoplayEnabledSetting, let finishedTrack = currentTrack, finishedTrack.youtubeVideoId != nil {
            if networkPathSnapshotProvider().isOffline {
                AppLog.log("YT-Radio", "Skipping EOF AutoPlay radio fetch while offline", level: .debug)
            } else {
                seedAndAdvanceAutoplay(from: finishedTrack, reason: "EOF", stopOnEmpty: false)
                return
            }
        }

        isPlaying = false
        currentTimeSeconds = durationSeconds
        endTransitionBackgroundGuard()
        updateNowPlayingInfo()
    }

    private func fetchRadioWithRetry(
        videoId: String,
        mode: String,
        seedArtist: String?,
        expectedGen: UInt64
    ) async -> [Track] {
        let fetcher: @Sendable (String, String, String?) async throws -> [Track] = radioFetcher ?? { [youtubeClient] vid, m, artist in
            try await youtubeClient.fetchUpNextRadio(videoId: vid, mode: m, seedArtist: artist)
        }
        for attempt in 1...2 {
            do {
                return try await fetcher(videoId, mode, seedArtist)
            } catch is CancellationError {
                return []
            } catch {
                guard generation == expectedGen, !Task.isCancelled else { return [] }
                if attempt == 1 {
                    AppLog.log(
                        "YT-Radio",
                        "Radio fetch attempt 1 failed for videoId=\(videoId) mode=\(mode): \(error.localizedDescription); retrying once",
                        level: .error
                    )
                    if radioRetryDelayNanoseconds > 0 {
                        try? await Task.sleep(nanoseconds: radioRetryDelayNanoseconds)
                    }
                    guard generation == expectedGen, !Task.isCancelled else { return [] }
                } else {
                    AppLog.log(
                        "YT-Radio",
                        "Radio fetch failed after retry for videoId=\(videoId) mode=\(mode): \(error.localizedDescription)",
                        level: .error
                    )
                }
            }
        }
        return []
    }

    private func seedUpcomingRadioInBackground(from seedTrack: Track, mode: String, expectedGen: UInt64) {
        guard let videoId = seedTrack.youtubeVideoId else { return }
        let seedArtist = seedTrack.artist
        radioFetchTask?.cancel()
        radioFetchTask = Task { [weak self] in
            guard let self else { return }
            let radio = await self.fetchRadioWithRetry(
                videoId: videoId,
                mode: mode,
                seedArtist: seedArtist,
                expectedGen: expectedGen
            )
            guard self.generation == expectedGen, !Task.isCancelled, self.isAutoplayEnabledSetting else { return }
            let excluded = self.activeQueueVideoIds(including: videoId)
            let filtered = Self.filterRadioCandidates(radio, excludingVideoIds: excluded, limit: 15)
            AppLog.log("YT-Radio", "AutoPlay=true mode=\(mode) count=\(filtered.count)", level: .info)
            for rec in filtered {
                self.autoAddedTrackIds.insert(rec.id)
                self.queue.append(rec)
            }
            if !filtered.isEmpty, self.isPlaying {
                self.schedulePrefetchAroundCurrentTrack()
            }
        }
    }

    private func seedAndAdvanceAutoplay(from seedTrack: Track, reason: String, stopOnEmpty: Bool) {
        guard let seedVideoId = seedTrack.youtubeVideoId else {
            if stopOnEmpty { stop() }
            return
        }
        let expectedGen = generation
        let mode = currentAutoplayModeSetting
        let seedArtist = seedTrack.artist
        beginTransitionBackgroundGuard(name: "ReChord\(reason)AutoPlay")
        isLoadingStream = true
        isPlaying = false
        radioFetchTask?.cancel()
        radioFetchTask = nil
        onlineResolveTask?.cancel()
        onlineResolveTask = Task { [weak self] in
            guard let self else { return }
            let radio = await self.fetchRadioWithRetry(
                videoId: seedVideoId,
                mode: mode,
                seedArtist: seedArtist,
                expectedGen: expectedGen
            )
            guard self.generation == expectedGen, !Task.isCancelled else { return }
            guard self.isAutoplayEnabledSetting else {
                self.isLoadingStream = false
                self.endTransitionBackgroundGuard()
                return
            }
            let excluded = self.activeQueueVideoIds(including: seedVideoId)
            let filtered = Self.filterRadioCandidates(radio, excludingVideoIds: excluded, limit: 15)
            AppLog.log("YT-Radio", "\(reason) AutoPlay=true mode=\(mode) count=\(filtered.count)", level: .info)
            guard !filtered.isEmpty else {
                if stopOnEmpty {
                    self.stop()
                } else {
                    self.isLoadingStream = false
                    self.isPlaying = false
                    self.currentTimeSeconds = self.durationSeconds
                    self.endTransitionBackgroundGuard()
                    self.updateNowPlayingInfo()
                }
                return
            }
            let nextIndex = self.queue.activeTracks.count
            for rec in filtered {
                self.autoAddedTrackIds.insert(rec.id)
                self.queue.append(rec)
            }
            if !filtered.isEmpty, self.isPlaying {
                self.schedulePrefetchAroundCurrentTrack()
            }
            if self.queue.select(index: nextIndex) != nil {
                self.startCurrentTrack(seekSeconds: 0, autoPlay: true)
            } else {
                self.isLoadingStream = false
                self.endTransitionBackgroundGuard()
            }
        }
    }

    private func clearOnlineObservers() {
        onlineStatusObs?.invalidate()
        onlineStatusObs = nil
        onlineDurationObs?.invalidate()
        onlineDurationObs = nil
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
            let itemDur = CMTimeGetSeconds(item.duration)
            let durLabel = (itemDur.isFinite && itemDur > 0) ? String(format: "%.1fs", itemDur) : "-"
            AppLog.log("Playback", "item.status=\(statusName) itemDur=\(durLabel)")
            if item.status == .readyToPlay {
                Task { @MainActor [weak self] in
                    guard let self, self.generation == expectedGen else { return }
                    self.applyOnlineForwardPlaybackEndTimeIfNeeded(for: item, expectedGen: expectedGen)
                    self.refreshAudioSnapshot()
                }
                return
            }
            guard item.status == .failed else { return }
            let message = Self.describePlayerError(item.error, errorLog: item.errorLog())
            AppLog.log("Playback", "item failed: \(message)")
            Task { @MainActor [weak self] in
                self?.handleOnlineFailure(message, expectedGen: expectedGen)
            }
        }

        // 1b) Clamp inflated CoreMedia DASH fMP4 durations (e.g. 2x duration bug on itag=140)
        // as soon as item.duration resolves so AVPlayer fires AVPlayerItemDidPlayToEndTime at real EOF.
        onlineDurationObs = item.observe(\.duration, options: [.initial, .new]) { [weak self] item, _ in
            let dur = CMTimeGetSeconds(item.duration)
            guard dur.isFinite, dur > 0 else { return }
            Task { @MainActor [weak self] in
                self?.applyOnlineForwardPlaybackEndTimeIfNeeded(for: item, expectedGen: expectedGen)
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
                    self.endTransitionBackgroundGuard()
                    self.refreshAudioSnapshot()
                    self.updateNowPlayingInfo()
                    self.schedulePrefetchAroundCurrentTrack()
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

        // If a lossless or addon stream fails to load/decode and FLAC-only mode is off,
        // seamlessly restart the current track on YouTube Music at the current timestamp.
        if let failedStream = activeStreamInfo,
           (failedStream.isLosslessStream || failedStream.cacheSource != AudioDiskCache.defaultSource),
           !currentTrackFlacOnly,
           didFallbackFromLosslessForGeneration != expectedGen,
           let track = currentTrack,
           let videoId = track.youtubeVideoId {
            didFallbackFromLosslessForGeneration = expectedGen
            streamUrlCache.removeAll(forVideoId: videoId)
            streamPrefetcher.cancel()
            let resumeSeconds = max(0, currentTimeSeconds)
            AppLog.log(
                "Lossless",
                "Lossless playback failed (\(message)); falling back to YouTube Music at \(Int(resumeSeconds))s",
                level: .error
            )
            onlineResolveTask?.cancel()
            onlineResolveTask = nil
            teardownOnlinePlayer()
            activeStreamInfo = nil
            playbackError = nil
            startOnlineTrack(
                track: track,
                videoId: videoId,
                seekSeconds: resumeSeconds,
                autoPlay: true,
                expectedGen: expectedGen,
                skipLossless: true
            )
            return
        }

        teardownOnlinePlayer()
        isLoadingStream = false
        isPlaying = false
        playbackError = message
        endTransitionBackgroundGuard()
        updateNowPlayingInfo()
    }

    /// Internal test seam for exercising lossless -> YouTube Music fallback on AVPlayer item failure.
    internal func triggerOnlineFailureForTesting(_ message: String) {
        handleOnlineFailure(message, expectedGen: generation)
    }

    private func teardownOnlinePlayer() {
        clearOnlineObservers()
        onlineClampedEndSeconds = nil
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
        let isOffline = networkPathSnapshotProvider().isOffline
        if let videoId = track.youtubeVideoId,
           let localArt = downloadStore.artworkImage(forVideoId: videoId) {
            let maxPx = max(localArt.size.width * localArt.scale, localArt.size.height * localArt.scale)
            // Use saved downloaded artwork immediately if offline or already crisp HD (>= 600px).
            if isOffline || maxPx >= 600 || track.remoteArtworkURL == nil {
                if let url = track.remoteArtworkURL {
                    remoteArtworkCache.setObject(localArt, forKey: url as NSURL)
                }
                updateNowPlayingInfo()
                return
            }
        }
        guard !isOffline, let url = track.remoteArtworkURL else {
            updateNowPlayingInfo()
            return
        }
        let key = url as NSURL
        if remoteArtworkCache.object(forKey: key) != nil {
            updateNowPlayingInfo()
            return
        }
        let candidates = ArtworkURLResolver.downloadCandidateURLs(from: url)
        let session = remoteArtworkSession
        Task { [weak self] in
            guard let self else { return }
            for candidateURL in candidates {
                if let (data, resp) = try? await session.data(from: candidateURL),
                   let http = resp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode),
                   let image = UIImage(data: data) {
                    let cost = data.count
                    self.remoteArtworkCache.setObject(image, forKey: key, cost: cost)
                    if self.generation == expectedGen {
                        self.updateNowPlayingInfo()
                    }
                    return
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
                self.endTransitionBackgroundGuard()

                self.refreshAudioSnapshot()
                self.updateNowPlayingInfo()
                self.preloadNextTrackIfAvailable(forGeneration: expectedGen)
            } catch {
                guard self.generation == expectedGen, !Task.isCancelled else { return }
                self.playbackError = error.localizedDescription
                self.isPlaying = false
                self.endTransitionBackgroundGuard()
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
                        if Self.shouldTriggerClampedOnlineEOF(
                            elapsedSeconds: elapsed,
                            clampedEndSeconds: self.onlineClampedEndSeconds,
                            isPlaying: self.isPlaying,
                            hasPendingSeek: false,
                            isWaitingForBuffer: self.onlinePlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
                        ) {
                            let expectedGen = self.generation
                            AppLog.log(
                                "Playback",
                                String(format: "Clamped EOF fallback triggered at elapsed=%.1fs (forwardEnd=%.1fs)", elapsed, self.onlineClampedEndSeconds ?? 0)
                            )
                            self.onlinePlayer.pause()
                            self.triggerOnlineTrackEndedOnce(expectedGen: expectedGen)
                        }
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
            notifyCurrentTrackIfChanged()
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
        } else if let videoId = track.youtubeVideoId,
                  let downloadedImage = downloadStore.artworkImage(forVideoId: videoId) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: downloadedImage.size) { _ in downloadedImage }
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
