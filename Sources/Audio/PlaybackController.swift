// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import Foundation
import MediaPlayer
import Observation
import UIKit

/// Gapless CoreAudio playback controller with background audio, route/interruption handling,
/// Lock Screen (`MPNowPlayingInfoCenter`) metadata, and remote transport controls.
@MainActor
@Observable
public final class PlaybackController {
    public private(set) var queue = PlaybackQueue()
    public private(set) var isPlaying: Bool = false
    public private(set) var currentTimeSeconds: Double = 0
    public private(set) var durationSeconds: Double = 0
    public private(set) var audioSnapshot: AudioSessionSnapshot
    public private(set) var playbackError: String?

    public var currentTrack: Track? { queue.currentTrack }

    private let libraryStore: LibraryStore
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let decodeQueue = DispatchQueue(label: "com.rechord.audio.decode", qos: .userInitiated)

    private var currentGraphSampleRate: Double = 0
    private var generation: UInt64 = 0
    private var activeDecoder: CoreAudioTrackDecoder?
    private var preloadedNextDecoder: (trackIndex: Int, decoder: CoreAudioTrackDecoder)?

    // Tracking accurate sample-based timeline across gapless transitions.
    private var scheduledTrackStartSampleTime: AVAudioFramePosition = 0
    private var seekBaseSeconds: Double = 0
    private var currentTrackSampleRate: Double = 44_100
    private var isDecodingLoopRunning = false
    private var buffersInFlight = 0
    private let maxBuffersInFlight = 4

    private var progressTimer: Timer?
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

    public init(libraryStore: LibraryStore) {
        self.libraryStore = libraryStore
        self.audioSnapshot = AudioSessionSnapshot.captureCurrent()
        engine.attach(playerNode)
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
        playerNode.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    public func resume() {
        guard currentTrack != nil else { return }
        if activeDecoder == nil {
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
        let clamped = max(0, min(seconds, durationSeconds))
        let shouldContinue = isPlaying
        startCurrentTrack(seekSeconds: clamped, autoPlay: shouldContinue)
    }

    public func stop() {
        generation &+= 1
        playerNode.stop()
        activeDecoder = nil
        preloadedNextDecoder = nil
        buffersInFlight = 0
        isDecodingLoopRunning = false
        drainAction = .none
        totalScheduledFramesSinceStart = 0
        pendingBoundaries.removeAll()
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

    // MARK: - CoreAudio Engine & Gapless Buffer Scheduling

    private func startCurrentTrack(seekSeconds: Double, autoPlay: Bool = true) {
        guard let track = currentTrack else {
            stop()
            return
        }

        generation &+= 1
        let activeGeneration = generation
        playbackError = nil
        playerNode.stop()
        activeDecoder = nil
        preloadedNextDecoder = nil
        buffersInFlight = 0
        isDecodingLoopRunning = false
        drainAction = .none
        totalScheduledFramesSinceStart = 0
        pendingBoundaries.removeAll()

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

            // Prime initial PCM chunks before starting playback to prevent startup underruns.
            scheduleMoreBuffers(forGeneration: activeGeneration, applyFadeIn: seekSeconds > 0)

            if autoPlay {
                playerNode.play()
                isPlaying = true
            } else {
                isPlaying = false
            }

            refreshAudioSnapshot()
            updateNowPlayingInfo()
            preloadNextTrackIfAvailable(forGeneration: activeGeneration)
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
                    // End of current track reached — attempt true sample-accurate gapless handoff!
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

        // Same sample rate: keep scheduling Track B immediately after Track A on the same playerNode (0-sample gap!).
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
            // Different sample rate (e.g. 44.1 kHz -> 96 kHz): finish draining Track A, then switch session/graph cleanly.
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
                self.currentTimeSeconds = min(self.durationSeconds, self.computeElapsedSeconds())
            }
        }
    }

    private func computeElapsedSeconds() -> Double {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              currentTrackSampleRate > 0
        else {
            return currentTimeSeconds
        }

        // Advance UI & Lock Screen metadata the moment rendered audio crosses a gapless boundary.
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
                // Request only; actual hardware rate is always read back via session.sampleRate.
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

        if let image = libraryStore.artworkImage(for: track.artworkFileName) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
