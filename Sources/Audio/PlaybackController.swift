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
    private var onlineEndObserver: NSObjectProtocol?
    private var onlineStatusObs: NSKeyValueObservation?
    private var onlineRateObs: NSKeyValueObservation?
    private var onlineFailObserver: NSObjectProtocol?
    private var onlineResourceLoader: OnlineStreamResourceLoader?
    private var onlineResolveTask: Task<Void, Never>?
    private var remoteArtworkCache: [URL: UIImage] = [:]

    private var currentGraphSampleRate: Double = 0
    private var generation: UInt64 = 0
    private var activeDecoder: CoreAudioTrackDecoder?
    private var preloadedNextDecoder: (trackIndex: Int, decoder: CoreAudioTrackDecoder)?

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
        case startNextTrackWithNewRate(Int)
    }

    private struct PendingBoundary {
        let boundarySampleTime: AVAudioFramePosition
        let trackIndex: Int
        let durationSeconds: Double
        let sampleRate: Double
    }

    private var drainAction: DrainAction = .none
    private var totalScheduledFramesSinceStart: AVAudioFramePosition = 0
    private var pendingBoundaries: [PendingBoundary] = []

    private var progressTimer: Timer?
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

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

    // MARK: - Public Transport API

    public func play(tracks: [Track], startingAt index: Int = 0) {
        queue.setQueue(tracks, startAt: index)
        startCurrentTrack(seekSeconds: 0)
    }

    /// Plays a single online track and populates Up Next with YouTube Music Radio recommendations.
    public func playOnlineTrackWithRadio(_ track: Track) {
        queue.setQueue([track], startAt: 0)
        startCurrentTrack(seekSeconds: 0)
        guard let videoId = track.youtubeVideoId else { return }
        let expectedGen = generation
        Task { [weak self] in
            guard let self else { return }
            if let radio = try? await self.youtubeClient.fetchUpNextRadio(videoId: videoId),
               self.generation == expectedGen,
               !radio.isEmpty {
                for rec in radio.prefix(15) {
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
        if isUsingOnlinePlayer {
            if onlinePlayer.currentItem == nil {
                startCurrentTrack(seekSeconds: currentTimeSeconds)
                return
            }
            do {
                try activateSessionIfNeeded()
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
            startCurrentTrack(seekSeconds: currentTimeSeconds)
            return
        }
        do {
            try activateSessionIfNeeded()
            if !engine.isRunning {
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
        guard currentTrack != nil else { return }
        let clamped = max(0, min(seconds, max(durationSeconds, 1)))
        if isUsingOnlinePlayer {
            let target = CMTime(seconds: clamped, preferredTimescale: 1000)
            onlinePlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTimeSeconds = clamped
            updateNowPlayingInfo()
            return
        }
        let shouldContinue = isPlaying
        startCurrentTrack(seekSeconds: clamped, autoPlay: shouldContinue)
    }

    public func stop() {
        generation &+= 1
        onlineResolveTask?.cancel()
        onlineResolveTask = nil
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
        preloadedNextDecoder = nil
    }

    public func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
        preloadedNextDecoder = nil
    }

    public func enqueueNext(_ track: Track) {
        let wasEmpty = currentTrack == nil
        queue.enqueueNext(track)
        preloadedNextDecoder = nil
        if wasEmpty {
            startCurrentTrack(seekSeconds: 0)
        }
    }

    public func removeFromQueue(at index: Int) {
        let removingCurrent = (queue.currentIndex == index)
        queue.remove(at: index)
        preloadedNextDecoder = nil
        if removingCurrent {
            if currentTrack != nil {
                startCurrentTrack(seekSeconds: 0)
            } else {
                stop()
            }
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
            AppLog.log("Playback", "Starting online track \"\(track.title)\" videoId=\(videoId)")
            do {
                let stream = try await self.youtubeClient.resolveAudioStream(videoId: videoId)
                guard self.generation == expectedGen else { return }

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
                    let loader = OnlineStreamResourceLoader(stream: stream)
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
                guard self.generation == expectedGen else { return }
                AppLog.log("Playback", "Resolve failed: \(error.localizedDescription)")
                self.isLoadingStream = false
                self.isPlaying = false
                self.playbackError = error.localizedDescription
            }
        }
    }

    private func handleOnlineTrackEnded() {
        guard let nextIdx = queue.nextTrackIndex(forAutoAdvance: true) else {
            isPlaying = false
            currentTimeSeconds = durationSeconds
            updateNowPlayingInfo()
            return
        }
        queue.select(index: nextIdx)
        startCurrentTrack(seekSeconds: 0, autoPlay: true)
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

    private static func describePlayerError(_ error: Error?, errorLog: AVPlayerItemErrorLog?) -> String {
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
                default:
                    break
                }
            }
        }
    }

    private func handleOnlineFailure(_ message: String, expectedGen: UInt64) {
        guard generation == expectedGen else { return }
        clearOnlineObservers()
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
        if remoteArtworkCache[url] != nil {
            updateNowPlayingInfo()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if let (data, _) = try? await URLSession.shared.data(from: url),
               let image = UIImage(data: data) {
                self.remoteArtworkCache[url] = image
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
        do {
            let decoder = try openDecoder(for: track)
            activeDecoder = decoder
            currentTrackSampleRate = decoder.sampleRate
            durationSeconds = decoder.durationSeconds > 0 ? decoder.durationSeconds : track.durationSeconds

            let seekFrame = Int64((seekSeconds * decoder.sampleRate).rounded())
            decoder.seek(toTrimmedFrame: seekFrame)
            seekBaseSeconds = seekSeconds
            currentTimeSeconds = seekSeconds
            scheduledTrackStartSampleTime = 0

            try configureGraphIfNeeded(for: decoder.processingFormat)
            try activateSessionIfNeeded()
            if !engine.isRunning {
                try engine.start()
            }

            scheduleMoreBuffers(forGeneration: expectedGen, applyFadeIn: seekSeconds > 0)

            if autoPlay {
                playerNode.play()
                isPlaying = true
            } else {
                isPlaying = false
            }

            refreshAudioSnapshot()
            updateNowPlayingInfo()
            preloadNextTrackIfAvailable(forGeneration: expectedGen)
        } catch {
            playbackError = error.localizedDescription
            isPlaying = false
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
                playbackError = error.localizedDescription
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
            drainAction = .startNextTrackWithNewRate(nextIdx)
            if buffersInFlight == 0 {
                executeDrainAction(forGeneration: expectedGen)
            }
            return
        }

        let nextDecoder: CoreAudioTrackDecoder?
        if let preloaded = preloadedNextDecoder, preloaded.trackIndex == nextIdx {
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
                trackIndex: nextIdx,
                durationSeconds: nextDecoder.durationSeconds > 0 ? nextDecoder.durationSeconds : nextTrack.durationSeconds,
                sampleRate: nextDecoder.sampleRate
            )
            pendingBoundaries.append(boundary)
            activeDecoder = nextDecoder
            drainAction = .none
        } else {
            activeDecoder = nil
            drainAction = .startNextTrackWithNewRate(nextIdx)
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
        case .startNextTrackWithNewRate(let nextIdx):
            queue.select(index: nextIdx)
            startCurrentTrack(seekSeconds: 0, autoPlay: true)
        }
    }

    private func preloadNextTrackIfAvailable(forGeneration expectedGen: UInt64) {
        guard let nextIdx = queue.nextTrackIndex(forAutoAdvance: true) else { return }
        let nextTrack = queue.activeTracks[nextIdx]
        guard !nextTrack.isOnline else { return }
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
                self.preloadedNextDecoder = (nextIdx, decoder)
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
                    let elapsed = self.computeElapsedSeconds()
                    self.currentTimeSeconds = self.durationSeconds > 0 ? min(self.durationSeconds, elapsed) : elapsed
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
            queue.select(index: nextBoundary.trackIndex)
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
                    if self.isPlaying {
                        self.pause()
                    }
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
                    if options.contains(.shouldResume) {
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    // MARK: - Lock Screen & Control Center

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = posEvent.positionTime
            Task { @MainActor in self?.seek(to: targetTime) }
            return .success
        }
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
        } else if let remoteURL = track.remoteArtworkURL, let remoteImage = remoteArtworkCache[remoteURL] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: remoteImage.size) { _ in remoteImage }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
