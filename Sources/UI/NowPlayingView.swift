// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

// Adapted from dabestakoh/ReChord (GPL-3.0):
//   - app/src/main/java/com/music/bitchord/ui/components/MiniPlayer.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/NowPlayingScreen.kt

/// Pure gesture classification for `MiniPlayerBar` horizontal track swipes and vertical pull-up.
public enum MiniPlayerGestureAction: Equatable, Sendable {
    case next
    case previous
    case expand

    public static func resolveDrag(
        translation: CGSize,
        horizontalThreshold: CGFloat = 72,
        verticalExpandThreshold: CGFloat = 48,
        verticalBias: CGFloat = 1.5
    ) -> MiniPlayerGestureAction? {
        if translation.height <= -verticalExpandThreshold,
           abs(translation.height) >= abs(translation.width) * verticalBias {
            return .expand
        }
        if translation.width <= -horizontalThreshold,
           abs(translation.width) > abs(translation.height) {
            return .next
        }
        if translation.width >= horizontalThreshold,
           abs(translation.width) > abs(translation.height) {
            return .previous
        }
        return nil
    }
}

/// Floating Liquid Glass Mini Player pill matching upstream `dabestakoh/ReChord` (`home.jpg` / `local-music.jpg`).
struct MiniPlayerBar: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    let onTap: () -> Void
    var onOpenQueue: () -> Void = {}

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @State private var dragOffset: CGSize = .zero
    @State private var isPressed: Bool = false

    var body: some View {
        if let track = playback.currentTrack {
            HStack(spacing: 10) {
                Button(action: onTap) {
                    HStack(spacing: 10) {
                        ArtworkView(
                            image: libraryStore.artworkImage(for: track.artworkFileName),
                            remoteURL: track.remoteArtworkURL,
                            cornerRadius: ReChordRadius.rowThumb
                        )
                        .frame(width: 40, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.onSurface)
                                .lineLimit(1)
                            Text(playback.isLoadingStream ? "Connecting stream…" : track.artist)
                                .font(.caption)
                                .foregroundStyle(palette.onSurfaceVariant)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(MiniPlayerPressObserverStyle(isPressed: $isPressed))
                .accessibilityLabel("Now Playing: \(track.title) by \(track.artist)")
                .accessibilityIdentifier("mini_player_open")

                if playback.isLoadingStream {
                    ProgressView()
                        .tint(palette.onSurface)
                        .frame(width: 34, height: 34)
                } else {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        playback.togglePlayPause()
                    } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.onSurface)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    playback.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.onSurface)
                        .frame(width: 32, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next Track")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onOpenQueue()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.onSurface.opacity(0.88))
                        .frame(width: 32, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Queue")
                .accessibilityIdentifier("mini_player_queue")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .rechordGlassCapsule()
            .shadow(color: .black.opacity(palette.isDark ? 0.48 : 0.14), radius: 14, y: 6)
            .frame(maxWidth: 440)
            .scaleEffect(isPressed && !reduceAnimation ? 1.04 : 1.0)
            .animation(reduceAnimation ? nil : .spring(response: 0.28, dampingFraction: 0.72), value: isPressed)
            .padding(.horizontal, ReChordSpacing.pageGutter)
            .offset(
                x: reduceAnimation ? 0 : max(-28, min(28, dragOffset.width * 0.25)),
                y: reduceAnimation ? 0 : max(-18, min(0, dragOffset.height * 0.35))
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        dragOffset = value.translation
                    }
                    .onEnded { value in
                        let action = MiniPlayerGestureAction.resolveDrag(translation: value.translation)
                        if reduceAnimation {
                            dragOffset = .zero
                        } else {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.68)) {
                                dragOffset = .zero
                            }
                        }
                        switch action {
                        case .expand:
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onTap()
                        case .next:
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            playback.nextTrack()
                        case .previous:
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            playback.previousTrack()
                        case nil:
                            break
                        }
                    }
            )
            .accessibilityIdentifier("mini_player_bar")
        }
    }
}

private struct MiniPlayerPressObserverStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                isPressed = pressed
            }
    }
}

/// Full-bleed artwork Now Playing screen with color-extracted mesh gradient and inline Queue view,
/// matching upstream `dabestakoh/ReChord` (`now-playing-default.jpg` & `queue-autoplay.jpg`).
struct NowPlayingView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    private let injectedLyricsService: LyricsService?
    @Environment(\.dismiss) private var dismiss

    @State private var fallbackLyricsService = LyricsService()
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var showingAudioSheet = false
    @State private var showingQueue: Bool
    @State private var showingLyrics = false
    @State private var palette: ArtworkMeshPalette = .fallback

    init(
        libraryStore: LibraryStore,
        playback: PlaybackController,
        lyricsService: LyricsService? = nil,
        initialShowQueue: Bool = false
    ) {
        self.libraryStore = libraryStore
        self.playback = playback
        self.injectedLyricsService = lyricsService
        self._showingQueue = State(initialValue: initialShowQueue)
    }

    private var activeLyricsService: LyricsService {
        injectedLyricsService ?? fallbackLyricsService
    }

    private var displayedTime: Double {
        isScrubbing ? scrubValue : playback.currentTimeSeconds
    }

    var body: some View {
        ZStack {
            meshBackground

            if let track = playback.currentTrack {
                if showingLyrics {
                    ExpandedLyricsView(
                        track: track,
                        currentTimeSeconds: playback.currentTimeSeconds,
                        accentColor: palette.accent,
                        lyricsService: activeLyricsService,
                        onSeek: { playback.seek(to: $0) },
                        onClose: { showingLyrics = false },
                        onOpenQueue: {
                            showingLyrics = false
                            showingQueue = true
                        },
                        isPlaying: playback.isPlaying,
                        onPrevious: { playback.previousTrack() },
                        onTogglePlayPause: { playback.togglePlayPause() },
                        onNext: { playback.nextTrack() }
                    )
                    .transition(.opacity)
                } else if showingQueue {
                    inlineQueueContent(track: track)
                        .transition(.opacity)
                } else {
                    fullBleedPlayerContent(track: track)
                        .transition(.opacity)
                }
            } else {
                VStack(spacing: 12) {
                    Text("Nothing Playing")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Button("Close") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showingQueue)
        .animation(.easeInOut(duration: 0.25), value: showingLyrics)
        .task(id: playback.currentTrack?.id) {
            await updatePalette(for: playback.currentTrack)
        }
        .task(id: "\(playback.currentTrack?.id.uuidString ?? "none")-\(showingLyrics)") {
            guard showingLyrics else { return }
            await activeLyricsService.load(for: playback.currentTrack)
        }
        .sheet(isPresented: $showingAudioSheet) {
            if let track = playback.currentTrack {
                AudioPipelineSheet(
                    track: track,
                    streamInfo: playback.activeStreamInfo,
                    snapshot: playback.audioSnapshot
                )
                .presentationDetents([.medium])
                .preferredColorScheme(.dark)
            }
        }
    }

    // MARK: - Ambient Mesh Backdrop

    private var meshBackground: some View {
        ZStack {
            LinearGradient(
                colors: [palette.top, palette.middle, palette.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [palette.accent.opacity(0.22), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 360
            )
            RadialGradient(
                colors: [palette.top.opacity(0.55), .clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 380
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: palette)
    }

    // MARK: - Main Full-Bleed Player

    private func fullBleedPlayerContent(track: Track) -> some View {
        VStack(spacing: 0) {
            // Full-bleed edge-to-edge artwork fading smoothly into the mesh gradient below
            ZStack(alignment: .top) {
                ArtworkView(
                    image: libraryStore.artworkImage(for: track.artworkFileName),
                    remoteURL: track.remoteArtworkURL,
                    cornerRadius: 0
                )
                .frame(maxWidth: .infinity)
                .frame(height: 390)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.68),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Top drag handle & dismiss button
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.black.opacity(0.32), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Now Playing")

                    Spacer()

                    Capsule()
                        .fill(.white.opacity(0.55))
                        .frame(width: 38, height: 5)

                    Spacer()

                    Color.clear.frame(width: 36, height: 36)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }

            VStack(spacing: 18) {
                // Centered audio pipeline spec line (matching `FLAC · 16-bit · 44.1 kHz · Stereo`)
                Button {
                    playback.refreshAudioSnapshot()
                    showingAudioSheet = true
                } label: {
                    Text(pipelineSummary(for: track))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)

                // Track title & artist
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.title2.bold())
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        playback.refreshAudioSnapshot()
                        showingAudioSheet = true
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                // Scrubber + elapsed / badge / remaining
                VStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { displayedTime },
                            set: { scrubValue = $0 }
                        ),
                        in: 0...max(1, playback.durationSeconds),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                playback.seek(to: scrubValue)
                            }
                        }
                    )
                    .tint(palette.accent)

                    HStack {
                        Text(TimeFormatting.mmss(displayedTime))
                        Spacer()
                        ReChordLosslessBadge(
                            label: track.format.isLossless ? "Lossless" : (playback.activeStreamInfo?.isHLS == true ? "HLS" : track.format.displayBadge),
                            systemImage: track.isOnline ? "dot.radiowaves.left.and.right" : "waveform",
                            isLossless: track.format.isLossless,
                            tint: .white.opacity(0.74)
                        )
                        Spacer()
                        Text("-\(TimeFormatting.mmss(max(0, playback.durationSeconds - displayedTime)))")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                }

                // Bold transport controls
                HStack(spacing: 42) {
                    Button {
                        playback.previousTrack()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 32, weight: .bold))
                    }

                    if playback.isLoadingStream {
                        ProgressView()
                            .tint(palette.accent)
                            .scaleEffect(1.4)
                            .frame(width: 64, height: 64)
                    } else {
                        Button {
                            playback.togglePlayPause()
                        } label: {
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 46, weight: .bold))
                                .frame(width: 64, height: 64)
                        }
                    }

                    Button {
                        playback.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 32, weight: .bold))
                    }
                }
                .foregroundStyle(palette.accent)
                .padding(.vertical, 6)

                if let err = playback.playbackError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                // Bottom action strip (Lyrics / Shuffle / Output / Repeat / Queue)
                HStack(spacing: 0) {
                    Button {
                        showingQueue = false
                        showingLyrics = true
                    } label: {
                        Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(showingLyrics ? palette.accent : .white.opacity(0.75))
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel("Show Lyrics")
                    .accessibilityIdentifier("now_playing_lyrics_button")

                    Button {
                        playback.toggleShuffle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(playback.queue.isShuffled ? palette.accent : .white.opacity(0.65))
                            .frame(maxWidth: .infinity)
                    }

                    Button {
                        playback.refreshAudioSnapshot()
                        showingAudioSheet = true
                    } label: {
                        Image(systemName: "hifispeaker.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(maxWidth: .infinity)
                    }

                    Button {
                        playback.cycleRepeatMode()
                    } label: {
                        Image(systemName: playback.queue.repeatMode.systemImage)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(playback.queue.repeatMode == .off ? .white.opacity(0.65) : palette.accent)
                            .frame(maxWidth: .infinity)
                    }

                    Button {
                        showingQueue = true
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel("Show Queue")
                }

                Text(playback.audioSnapshot.routeSummary)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
        }
    }

    // MARK: - Inline Queue Overlay (matching upstream queue-autoplay.jpg)

    private func inlineQueueContent(track: Track) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(.white.opacity(0.45))
                .frame(width: 38, height: 5)
                .padding(.top, 12)

            HStack {
                Text("Queue")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Spacer()
                if !playback.queue.activeTracks.isEmpty {
                    Button("Clear") {
                        playback.stop()
                        showingQueue = false
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 10)

            HStack(spacing: 8) {
                Image(systemName: "infinity")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Up Next")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("\(playback.queue.upNextTracks.count) tracks queued")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            ScrollView {
                LazyVStack(spacing: 4) {
                    let startOffset = (playback.queue.currentIndex ?? 0) + 1
                    ForEach(Array(playback.queue.upNextTracks.enumerated()), id: \.element.id) { offset, upNext in
                        let queueIdx = startOffset + offset
                        Button {
                            playback.playTrackAtQueueIndex(queueIdx)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(
                                    image: libraryStore.artworkImage(for: upNext.artworkFileName),
                                    remoteURL: upNext.remoteArtworkURL,
                                    cornerRadius: 8
                                )
                                .frame(width: 46, height: 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(upNext.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(upNext.artist)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    playback.removeFromQueue(at: queueIdx)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.5))
                                        .padding(8)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Compact bottom playback dock matching `queue-autoplay.jpg`
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.title3.bold())
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 16) {
                    queueCircleControl("backward.fill") { playback.previousTrack() }
                    queueCircleControl(playback.isPlaying ? "pause.fill" : "play.fill") { playback.togglePlayPause() }
                    queueCircleControl("forward.fill") { playback.nextTrack() }
                    Spacer()
                    Button {
                        showingQueue = false
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 44, height: 44)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide Queue")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 18)
            .background(.black.opacity(0.24))
        }
    }

    private func queueCircleControl(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.accent)
                .frame(width: 48, height: 48)
                .background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func pipelineSummary(for track: Track) -> String {
        if let stream = playback.activeStreamInfo {
            var parts = [stream.isHLS ? "HLS" : "AAC"]
            if let kbps = stream.bitrateKbps { parts.append("\(kbps) kbps") }
            if let sr = stream.sampleRateHz { parts.append(AudioSessionSnapshot.formatSampleRateHz(Double(sr))) }
            parts.append("Stereo")
            return parts.joined(separator: " · ")
        }
        return "\(track.qualitySummary) · \(playback.audioSnapshot.formattedSampleRate)"
    }

    private func updatePalette(for track: Track?) async {
        guard let track else {
            palette = .fallback
            return
        }
        if let localImage = libraryStore.artworkImage(for: track.artworkFileName) {
            palette = ArtworkMeshPalette.extract(from: localImage)
            return
        }
        if let remoteURL = track.remoteArtworkURL,
           let (data, _) = try? await URLSession.shared.data(from: remoteURL),
           let image = UIImage(data: data) {
            palette = ArtworkMeshPalette.extract(from: image)
            return
        }
        palette = .fallback
    }
}

private struct AudioPipelineSheet: View {
    let track: Track
    let streamInfo: ResolvedAudioStream?
    let snapshot: AudioSessionSnapshot

    var body: some View {
        NavigationStack {
            List {
                Section(track.isOnline ? "Online Stream" : "Source File") {
                    if let streamInfo {
                        LabeledContent("Source", value: "YouTube Music (\(streamInfo.clientName))")
                        LabeledContent("Transport", value: streamInfo.isHLS ? "HLS Manifest" : "Direct M4A/AAC")
                        if let kbps = streamInfo.bitrateKbps {
                            LabeledContent("Bitrate", value: "\(kbps) kbps")
                        }
                        if let sr = streamInfo.sampleRateHz {
                            LabeledContent("Stream Sample Rate", value: AudioSessionSnapshot.formatSampleRateHz(Double(sr)))
                        }
                    } else {
                        LabeledContent("Format", value: track.qualitySummary)
                        if let sr = track.sampleRateHz {
                            LabeledContent("Source Sample Rate", value: AudioSessionSnapshot.formatSampleRateHz(Double(sr)))
                        }
                        if let depth = track.bitDepth {
                            LabeledContent("Bit Depth", value: "\(depth)-bit")
                        }
                        if track.gapless.encoderDelayFrames > 0 || track.gapless.encoderPaddingFrames > 0 {
                            LabeledContent("Gapless Trim", value: "Delay \(track.gapless.encoderDelayFrames) / Pad \(track.gapless.encoderPaddingFrames) frames")
                        }
                    }
                }
                Section("Actual CoreAudio Output") {
                    LabeledContent("Route", value: snapshot.routeSummary)
                    LabeledContent("Actual Sample Rate", value: snapshot.formattedSampleRate)
                    LabeledContent("Channels", value: snapshot.formattedChannels)
                    LabeledContent("IO Buffer", value: snapshot.formattedBufferDuration)
                }
                Section {
                    Text("iOS treats preferred sample rate as a request. The rate above is read directly from AVAudioSession.sampleRate.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Audio Pipeline")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
