// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Adapted from dabestakoh/ReChord (GPL-3.0):
//   - app/src/main/java/com/music/bitchord/ui/components/MiniPlayer.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/NowPlayingScreen.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/LandscapePlayer.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/ThinSlider.kt

import SwiftUI
import UIKit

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
                            image: libraryStore.artworkImage(for: track.artworkFileName) ?? track.youtubeVideoId.flatMap { DownloadStore.shared.artworkImage(forVideoId: $0) },
                            remoteURL: track.remoteArtworkURL,
                            cornerRadius: ReChordRadius.rowThumb,
                            resolution: .thumbnail
                        )
                        .frame(width: 40, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.onSurface)
                                .lineLimit(1)
                            HStack(spacing: 5) {
                                if !playback.isLoadingStream {
                                    MiniPlayerAudioBadge(
                                        model: AudioOutputIndicatorModel.resolve(
                                            track: track,
                                            streamInfo: playback.activeStreamInfo,
                                            snapshot: playback.audioSnapshot,
                                            isLoadingStream: playback.isLoadingStream
                                        )
                                    )
                                }
                                Text(playback.isLoadingStream ? "Connecting stream…" : track.artist)
                                    .font(.caption)
                                    .foregroundStyle(palette.onSurfaceVariant)
                                    .lineLimit(1)
                            }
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
            .rechordGlassCapsule(style: .regular, interactive: true)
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

/// Full-bleed / framed Now Playing Default Skin (Portrait + 2-column Landscape) with animated
/// artwork mesh backdrop, live synced lyric strip, ReChordThinSlider, system volume, AirPlay,
/// and unified Queue & Expanded Lyrics overlays.
struct NowPlayingView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    private let injectedLyricsService: LyricsService?
    var preferences: QueuePreferencesStore = .shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.rechordPalette) private var themePalette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private enum NowPlayingSheetRoute: Identifiable {
        case audioPipeline(Track)
        case monochromeVerification(MonochromeVerificationRequest)

        var id: String {
            switch self {
            case .audioPipeline(let track): return "pipeline-\(track.id.uuidString)"
            case .monochromeVerification(let req): return "mono-\(req.id.uuidString)"
            }
        }
    }

    @State private var fallbackLyricsService = LyricsService()
    @State private var monochromeSession = MonochromeSessionStore.shared
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var activeModalSheet: NowPlayingSheetRoute?
    @State private var showingQueue: Bool
    @State private var showingLyrics = false
    @State private var isFramedArtwork = false
    @State private var meshPalette: ArtworkMeshPalette = .fallback
    @State private var artworkDragOffset: CGFloat = 0

    private static let paletteSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 12
        return URLSession(configuration: cfg)
    }()

    init(
        libraryStore: LibraryStore,
        playback: PlaybackController,
        lyricsService: LyricsService? = nil,
        preferences: QueuePreferencesStore = .shared,
        initialShowQueue: Bool = false
    ) {
        self.libraryStore = libraryStore
        self.playback = playback
        self.injectedLyricsService = lyricsService
        self.preferences = preferences
        self._showingQueue = State(initialValue: initialShowQueue)
    }

    private var activeLyricsService: LyricsService {
        injectedLyricsService ?? fallbackLyricsService
    }

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    private var displayedTime: Double {
        isScrubbing ? scrubValue : playback.currentTimeSeconds
    }

    private var style: NowPlayingThemeStyle {
        NowPlayingThemeStyle.resolve(palette: themePalette, mesh: meshPalette)
    }

    private var lyricStripModel: NowPlayingLyricStripModel? {
        NowPlayingLyricStripModel.resolve(
            state: activeLyricsService.state,
            currentTimeSeconds: playback.currentTimeSeconds,
            offsetSeconds: activeLyricsService.currentOffsetSeconds,
            romanizationEnabled: activeLyricsService.romanizationEnabled
        )
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height && geo.size.width >= 540

            ZStack {
                ArtworkMeshBackdropView(mesh: meshPalette, palette: themePalette)

                if let track = playback.currentTrack {
                    if isLandscape {
                        landscapePlayerLayout(track: track, size: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        portraitOverlayHost(track: track, size: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    }
                } else {
                    emptyNothingPlaying
                }
            }
        }
        .animation(disableMotion ? nil : .easeInOut(duration: 0.22), value: showingQueue)
        .animation(disableMotion ? nil : .easeInOut(duration: 0.22), value: showingLyrics)
        .task(id: playback.currentTrack?.id) {
            isScrubbing = false
            scrubValue = 0
            DownloadManager.shared.upgradeLowResArtworkIfNeeded()
            await updatePalette(for: playback.currentTrack)
            await activeLyricsService.load(for: playback.currentTrack)
        }
        .onChange(of: monochromeSession.pendingVerificationRequest) { _, request in
            guard let request else { return }
            if activeModalSheet == nil {
                activeModalSheet = .monochromeVerification(request)
            } else {
                monochromeSession.cancelUnpresentedVerificationRequest(id: request.id)
            }
        }
        .sheet(item: $activeModalSheet) { route in
            switch route {
            case .audioPipeline(let track):
                AudioPipelineSheet(
                    track: track,
                    playback: playback
                )
                .presentationDetents([.medium, .large])
            case .monochromeVerification:
                MonochromeWebCheckSheet(sessionStore: monochromeSession) { ok in
                    monochromeSession.completeInteractiveVerification(succeeded: ok)
                }
            }
        }
    }

    // MARK: - Portrait Host

    @ViewBuilder
    private func portraitOverlayHost(track: Track, size: CGSize) -> some View {
        if showingLyrics {
            let heroArt = resolvedHeroArtwork(for: track)
            ExpandedLyricsView(
                track: track,
                currentTimeSeconds: playback.currentTimeSeconds,
                durationSeconds: max(playback.durationSeconds, track.durationSeconds),
                artworkImage: heroArt.image,
                remoteArtworkURL: heroArt.remoteURL,
                accentColor: style.accentForeground,
                themeStyle: style,
                isLandscape: false,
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
            QueueView(
                libraryStore: libraryStore,
                playback: playback,
                preferences: preferences,
                accentColor: style.accentForeground,
                usesEmbeddedBackdrop: !style.isLightMode,
                onOpenLyrics: {
                    showingQueue = false
                    showingLyrics = true
                },
                onOpenAudioPipeline: {
                    if let current = playback.currentTrack {
                        activeModalSheet = .audioPipeline(current)
                    }
                },
                onDismissQueue: {
                    showingQueue = false
                }
            )
            .transition(.opacity)
        } else {
            portraitDefaultPlayer(track: track, size: size)
                .transition(.opacity)
        }
    }

    // MARK: - Portrait Default Skin (`now-playing-default.jpg`)

    private func portraitDefaultPlayer(track: Track, size: CGSize) -> some View {
        let heroHeight = min(max(260, size.height * 0.43), 390)

        return VStack(spacing: 0) {
            // Top artwork region + centered grabber & "Playing from …" caption (no chevron.down circle)
            ZStack(alignment: .top) {
                portraitArtwork(track: track, width: size.width, height: heroHeight)

                // Subtle top luminance scrim (kept light so full-bleed artwork stays crisp)
                LinearGradient(
                    colors: [
                        (style.isLightMode ? Color.white : Color.black).opacity(0.18),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 84)
                .allowsHitTesting(false)

                topOriginHeader(track: track)
                    .padding(.top, 10)
            }
            .frame(width: size.width)

            VStack(spacing: 14) {
                // Centered audio spec line (`NerdStats`)
                audioSpecButton(for: track)

                // Track title & artist marquee + GlassDiscPair (Like / More)
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        ReChordMarqueeText(
                            text: track.title,
                            font: .title2.bold(),
                            color: style.accentForeground
                        )
                        ReChordMarqueeText(
                            text: track.artist,
                            font: .subheadline.weight(.medium),
                            color: style.secondaryForeground
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    GlassDiscPair(
                        track: track,
                        isLiked: preferences.isLiked(track),
                        style: style,
                        onToggleLike: { preferences.toggleLike(track) },
                        isFramedArtwork: isFramedArtwork,
                        onToggleArtworkStyle: {
                            if disableMotion {
                                isFramedArtwork.toggle()
                            } else {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                                    isFramedArtwork.toggle()
                                }
                            }
                        },
                        onOpenAudioPipeline: {
                            playback.refreshAudioSnapshot()
                            activeModalSheet = .audioPipeline(track)
                        },
                        onOpenLyrics: { showingLyrics = true },
                        onOpenQueue: { showingQueue = true }
                    )
                    .fixedSize()
                }

                // Single-line synced lyric strip (wired to real LyricsService)
                SyncedLyricStripView(
                    model: lyricStripModel,
                    isLoading: activeLyricsService.state == .loading,
                    style: style
                ) {
                    showingQueue = false
                    showingLyrics = true
                }

                // ReChordThinSlider + Elapsed / Lossless shimmer / Remaining
                scrubberSection(track: track)

                // Transport Controls (Skip Conveyor + Play/Pause Spring Morph)
                transportRow

                if let err = playback.playbackError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }

                // System Volume row (`MPVolumeView`)
                ReChordVolumeRow(tint: style.primaryForeground)

                Spacer(minLength: 2)

                // Clean 3-button bottom row (`Lyrics | AirPlay | Queue`) + live output indicator pill
                NowPlayingBottomActionRow(
                    showingLyrics: showingLyrics,
                    showingQueue: showingQueue,
                    outputIndicator: outputIndicator(for: track),
                    style: style,
                    onTapLyrics: {
                        showingQueue = false
                        showingLyrics = true
                    },
                    onTapQueue: {
                        showingLyrics = false
                        showingQueue = true
                    },
                    onTapOutput: {
                        playback.refreshAudioSnapshot()
                        activeModalSheet = .audioPipeline(track)
                    }
                )
                .padding(.bottom, 8)
            }
            .padding(.horizontal, ReChordSpacing.playerGutter - 6)
            .padding(.top, 2)
        }
    }

    /// Resolves crisp hero artwork: uses local downloaded cover art when crisp (>= 600px) or offline,
    /// and prefers the high-res remote hero URL when online if an older download saved a blurry thumbnail.
    private func resolvedHeroArtwork(for track: Track) -> (image: UIImage?, remoteURL: URL?) {
        if let localLib = libraryStore.artworkImage(for: track.artworkFileName) {
            return (localLib, track.remoteArtworkURL)
        }
        if let videoId = track.youtubeVideoId,
           let downloadedArt = DownloadStore.shared.artworkImage(forVideoId: videoId) {
            let maxPx = max(downloadedArt.size.width * downloadedArt.scale, downloadedArt.size.height * downloadedArt.scale)
            let isOffline = NetworkPathMonitor.shared.snapshot.isOffline
            if isOffline || maxPx >= DownloadStore.minimumCrispArtworkDimension || track.remoteArtworkURL == nil {
                return (downloadedArt, track.remoteArtworkURL)
            }
            // Online with a blurry legacy downloaded thumbnail: render HD remote hero while background upgrade saves HD to disk.
            return (nil, track.remoteArtworkURL)
        }
        return (nil, track.remoteArtworkURL)
    }

    private func portraitArtwork(track: Track, width: CGFloat, height: CGFloat) -> some View {
        let pausedScale: CGFloat = (!playback.isPlaying && !disableMotion) ? (isFramedArtwork ? 0.88 : 0.96) : 1.0
        let heroArt = resolvedHeroArtwork(for: track)

        return Group {
            if isFramedArtwork {
                ArtworkView(
                    image: heroArt.image,
                    remoteURL: heroArt.remoteURL,
                    cornerRadius: 8,
                    resolution: .hero
                )
                .aspectRatio(1, contentMode: .fit)
                .frame(maxHeight: max(180, height - 72))
                .shadow(color: .black.opacity(style.isLightMode ? 0.16 : 0.42), radius: 22, y: 12)
                .padding(.top, 64)
                .padding(.horizontal, 28)
                .frame(minWidth: width, maxWidth: width, minHeight: height, alignment: .center)
            } else {
                ArtworkView(
                    image: heroArt.image,
                    remoteURL: heroArt.remoteURL,
                    cornerRadius: 0,
                    resolution: .hero
                )
                .frame(width: width, height: height)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.66),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }
        .scaleEffect(pausedScale)
        .offset(x: disableMotion ? 0 : artworkDragOffset)
        .animation(disableMotion ? nil : .spring(response: 0.38, dampingFraction: 0.75), value: playback.isPlaying)
        .contentShape(Rectangle())
        .gesture(artworkSwipeGesture)
        .accessibilityIdentifier("now_playing_artwork")
    }

    // MARK: - Landscape 2-Column Layout (`landscape-default.jpg`)

    private func landscapePlayerLayout(track: Track, size: CGSize) -> some View {
        let leftWidth = size.width * 0.46
        let heroArt = resolvedHeroArtwork(for: track)

        return HStack(spacing: 0) {
            // Left column: artwork dissolving into right mesh + bottom 3-button strip
            ZStack(alignment: .bottom) {
                ArtworkView(
                    image: heroArt.image,
                    remoteURL: heroArt.remoteURL,
                    cornerRadius: isFramedArtwork ? 8 : 0,
                    resolution: .hero
                )
                .frame(width: leftWidth, height: size.height)
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.72),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .offset(x: disableMotion ? 0 : artworkDragOffset)
                .gesture(artworkSwipeGesture)
                .accessibilityIdentifier("now_playing_artwork")

                // Bottom readability scrim + 3-button action row
                NowPlayingBottomActionRow(
                    showingLyrics: showingLyrics,
                    showingQueue: showingQueue,
                    outputIndicator: outputIndicator(for: track),
                    style: style,
                    onTapLyrics: {
                        showingQueue = false
                        showingLyrics.toggle()
                    },
                    onTapQueue: {
                        showingLyrics = false
                        showingQueue.toggle()
                    },
                    onTapOutput: {
                        playback.refreshAudioSnapshot()
                        activeModalSheet = .audioPipeline(track)
                    }
                )
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        colors: [.clear, (style.isLightMode ? Color.white : Color.black).opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .frame(width: leftWidth)

            // Right column: controls OR inline Lyrics / Queue keeping artwork visible on the left
            Group {
                if showingLyrics {
                    ExpandedLyricsView(
                        track: track,
                        currentTimeSeconds: playback.currentTimeSeconds,
                        durationSeconds: max(playback.durationSeconds, track.durationSeconds),
                        artworkImage: nil,
                        remoteArtworkURL: nil,
                        accentColor: style.accentForeground,
                        themeStyle: style,
                        isLandscape: true,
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
                } else if showingQueue {
                    QueueView(
                        libraryStore: libraryStore,
                        playback: playback,
                        preferences: preferences,
                        accentColor: style.accentForeground,
                        usesEmbeddedBackdrop: !style.isLightMode,
                        onOpenLyrics: {
                            showingQueue = false
                            showingLyrics = true
                        },
                        onOpenAudioPipeline: {
                            activeModalSheet = .audioPipeline(track)
                        },
                        onDismissQueue: {
                            showingQueue = false
                        }
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 14) {
                            topOriginHeader(track: track)
                                .padding(.top, 8)

                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    ReChordMarqueeText(
                                        text: track.title,
                                        font: .title2.bold(),
                                        color: style.accentForeground
                                    )
                                    ReChordMarqueeText(
                                        text: track.artist,
                                        font: .subheadline.weight(.medium),
                                        color: style.secondaryForeground
                                    )
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                GlassDiscPair(
                                    track: track,
                                    isLiked: preferences.isLiked(track),
                                    style: style,
                                    onToggleLike: { preferences.toggleLike(track) },
                                    isFramedArtwork: isFramedArtwork,
                                    onToggleArtworkStyle: { isFramedArtwork.toggle() },
                                    onOpenAudioPipeline: {
                                        playback.refreshAudioSnapshot()
                                        activeModalSheet = .audioPipeline(track)
                                    },
                                    onOpenLyrics: { showingLyrics = true },
                                    onOpenQueue: { showingQueue = true }
                                )
                                .fixedSize()
                            }

                            SyncedLyricStripView(
                                model: lyricStripModel,
                                isLoading: activeLyricsService.state == .loading,
                                style: style
                            ) {
                                showingQueue = false
                                showingLyrics = true
                            }

                            scrubberSection(track: track)
                            transportRow
                            ReChordVolumeRow(tint: style.primaryForeground)
                            audioSpecButton(for: track)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Shared Subsections

    private func topOriginHeader(track: Track) -> some View {
        Button {
            dismiss()
        } label: {
            VStack(spacing: 6) {
                Capsule()
                    .fill(style.primaryForeground.opacity(0.55))
                    .frame(width: 38, height: 5)

                Text(NowPlayingOriginCaption.resolve(activeSourceName: preferences.activeSourceName, track: track))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.primaryForeground.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .rechordGlassCapsule(style: .clear, interactive: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Now Playing")
        .accessibilityIdentifier("now_playing_origin_header")
    }

    private func outputIndicator(for track: Track) -> AudioOutputIndicatorModel {
        AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: playback.activeStreamInfo,
            snapshot: playback.audioSnapshot,
            isLoadingStream: playback.isLoadingStream
        )
    }

    private func audioSpecButton(for track: Track) -> some View {
        AudioSourceSpecPill(
            model: outputIndicator(for: track),
            isLightMode: style.isLightMode,
            secondaryForeground: style.secondaryForeground
        ) {
            playback.refreshAudioSnapshot()
            activeModalSheet = .audioPipeline(track)
        }
    }

    private func scrubberSection(track: Track) -> some View {
        let indicator = outputIndicator(for: track)
        let activeIsLossless = indicator.tier == .hiResLossless || indicator.tier == .lossless
        let activeIsHiRes = indicator.tier == .hiResLossless
        let badgeLabel: String = {
            if activeIsHiRes { return "Hi-Res Lossless" }
            if activeIsLossless { return "Lossless" }
            if playback.activeStreamInfo?.isHLS == true { return "HLS" }
            return indicator.sourceFormatLabel
        }()
        let badgeTint = AudioOutputAccentPalette.color(
            for: indicator.tier,
            isLightMode: style.isLightMode,
            fallback: style.secondaryForeground
        )
        return VStack(spacing: 4) {
            ReChordThinSlider(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(1, playback.durationSeconds),
                tint: style.accentForeground,
                accessibilityLabel: "Playback Position",
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        playback.seek(to: scrubValue)
                    }
                }
            )
            .accessibilityIdentifier("now_playing_thin_slider")

            HStack {
                Text(TimeFormatting.mmss(displayedTime))
                Spacer()
                Button {
                    playback.refreshAudioSnapshot()
                    activeModalSheet = .audioPipeline(track)
                } label: {
                    ReChordLosslessBadge(
                        label: badgeLabel,
                        systemImage: activeIsLossless ? "waveform" : (track.isOnline ? "dot.radiowaves.left.and.right" : "waveform"),
                        isLossless: activeIsLossless,
                        tint: badgeTint
                    )
                }
                .buttonStyle(.plain)
                Spacer()
                Text("-\(TimeFormatting.mmss(max(0, playback.durationSeconds - displayedTime)))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(style.secondaryForeground)
        }
    }

    private var transportRow: some View {
        HStack(spacing: 16) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                playback.toggleShuffle()
            } label: {
                Group {
                    if playback.queue.isShuffled {
                        Image(systemName: "shuffle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(style.accentForeground)
                            .frame(width: 38, height: 38)
                            .rechordGlassCircle(style: .clear, interactive: true)
                    } else {
                        Image(systemName: "shuffle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(style.secondaryForeground.opacity(0.82))
                            .frame(width: 38, height: 38)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.queue.isShuffled ? "Shuffle On" : "Shuffle Off")
            .accessibilityIdentifier("now_playing_shuffle_button")

            Spacer(minLength: 4)

            SkipConveyorButton(isForward: false, tint: style.accentForeground) {
                playback.previousTrack()
            }
            PlayPauseMorphButton(
                isPlaying: playback.isPlaying,
                isLoading: playback.isLoadingStream,
                tint: style.accentForeground
            ) {
                playback.togglePlayPause()
            }
            SkipConveyorButton(isForward: true, tint: style.accentForeground) {
                playback.nextTrack()
            }

            Spacer(minLength: 4)

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                playback.cycleRepeatMode()
            } label: {
                Group {
                    if playback.queue.repeatMode != .off {
                        Image(systemName: playback.queue.repeatMode.systemImage)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(style.accentForeground)
                            .frame(width: 38, height: 38)
                            .rechordGlassCircle(style: .clear, interactive: true)
                    } else {
                        Image(systemName: playback.queue.repeatMode.systemImage)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(style.secondaryForeground.opacity(0.82))
                            .frame(width: 38, height: 38)
                    }
                }
                .overlay(alignment: .bottom) {
                    if playback.queue.repeatMode != .off {
                        Circle()
                            .fill(style.accentForeground)
                            .frame(width: 4, height: 4)
                            .offset(y: -4)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(repeatButtonAccessibilityLabel)
            .accessibilityIdentifier("now_playing_repeat_button")
        }
        .padding(.vertical, 2)
    }

    private var repeatButtonAccessibilityLabel: String {
        switch playback.queue.repeatMode {
        case .off: return "Repeat Off"
        case .all: return "Repeat Playlist"
        case .one: return "Repeat Song"
        }
    }

    private var artworkSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                if abs(value.translation.width) > abs(value.translation.height) {
                    artworkDragOffset = max(-54, min(54, value.translation.width * 0.35))
                }
            }
            .onEnded { value in
                let action = NowPlayingArtworkSwipeAction.resolve(translation: value.translation)
                if disableMotion {
                    artworkDragOffset = 0
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.76)) {
                        artworkDragOffset = 0
                    }
                }
                switch action {
                case .next:
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    playback.nextTrack()
                case .previous:
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    playback.previousTrack()
                case .openQueue:
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showingLyrics = false
                    showingQueue = true
                case .dismiss:
                    dismiss()
                case nil:
                    break
                }
            }
    }

    private var emptyNothingPlaying: some View {
        VStack(spacing: 12) {
            Text("Nothing Playing")
                .font(.headline)
                .foregroundStyle(style.primaryForeground)
            Button("Close") { dismiss() }
                .foregroundStyle(style.accentForeground)
        }
    }

    private func updatePalette(for track: Track?) async {
        guard let track else {
            meshPalette = .fallback
            return
        }
        if let localImage = libraryStore.artworkImage(for: track.artworkFileName)
            ?? track.youtubeVideoId.flatMap({ DownloadStore.shared.artworkImage(forVideoId: $0) }) {
            let extracted = await Task.detached(priority: .utility) {
                ArtworkMeshPalette.extract(from: localImage)
            }.value
            guard !Task.isCancelled else { return }
            meshPalette = extracted
            return
        }
        if let rawURL = track.remoteArtworkURL {
            // Request a compact thumbnail for color extraction rather than decoding a full `=s0` cover.
            let thumbURL = ArtworkURLResolver.resolvedURL(from: rawURL, tier: .thumbnail)
            let session = Self.paletteSession
            do {
                let (data, _) = try await session.data(from: thumbURL)
                guard !Task.isCancelled else { return }
                let extracted = await Task.detached(priority: .utility) { () -> ArtworkMeshPalette? in
                    guard let image = UIImage(data: data) else { return nil }
                    return ArtworkMeshPalette.extract(from: image)
                }.value
                guard !Task.isCancelled else { return }
                meshPalette = extracted ?? .fallback
                return
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                meshPalette = .fallback
                return
            }
        }
        guard !Task.isCancelled else { return }
        meshPalette = .fallback
    }
}

private struct AudioPipelineSheet: View {
    let track: Track
    let playback: PlaybackController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let streamInfo = playback.activeStreamInfo
        let snapshot = playback.audioSnapshot
        let indicator = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: streamInfo,
            snapshot: snapshot,
            isLoadingStream: playback.isLoadingStream
        )
        let isLight = colorScheme == .light
        let tierColor = AudioOutputAccentPalette.color(for: indicator.tier, isLightMode: isLight, fallback: .secondary)
        let statusColor = AudioOutputAccentPalette.statusDotColor(for: indicator.rateStatus, isLightMode: isLight, fallback: .secondary)

        NavigationStack {
            List {
                Section("Live Signal Path") {
                    signalStepRow(
                        icon: indicator.tier == .standard ? "dot.radiowaves.left.and.right" : "waveform",
                        tint: tierColor,
                        title: "\(indicator.sourceFormatLabel) · \(indicator.sourceSpecLabel)",
                        subtitle: indicator.sourceOriginLabel
                    )
                    signalStepRow(
                        icon: rateStatusIcon(indicator.rateStatus),
                        tint: statusColor,
                        title: indicator.rateStatus.detailDescription,
                        subtitle: indicator.isFromDiskCache ? "Served from local disk cache" : (track.isOnline ? "Live network stream" : "Local file playback")
                    )
                    signalStepRow(
                        icon: indicator.outputSymbolName,
                        tint: .primary,
                        title: indicator.outputRouteLabel,
                        subtitle: indicator.outputSpecLabel
                    )
                }

                Section(track.isOnline ? "Online Stream" : "Source File") {
                    if let streamInfo {
                        if streamInfo.isLosslessStream {
                            let originLabel = streamInfo.losslessOrigin ?? streamInfo.clientName
                            LabeledContent("Source", value: "\(originLabel) (Lossless)")
                            LabeledContent("Transport", value: streamInfo.isFLAC ? "Direct FLAC" : "Direct Lossless")
                            if let depth = streamInfo.bitDepth, depth > 0 {
                                LabeledContent("Bit Depth", value: "\(depth)-bit")
                            }
                        } else {
                            let originLabel = streamInfo.losslessOrigin ?? "YouTube Music (\(streamInfo.clientName))"
                            LabeledContent("Source", value: originLabel)
                            LabeledContent("Transport", value: streamInfo.isHLS ? "HLS Manifest" : "Direct \(indicator.sourceFormatLabel)")
                        }
                        LabeledContent("Delivery", value: streamInfo.isFromDiskCache ? "Disk Cache" : "Live Stream")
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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        playback.refreshAudioSnapshot()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Audio Output")
                }
            }
        }
    }

    private func rateStatusIcon(_ status: AudioOutputRateStatus) -> String {
        switch status {
        case .nativeMatch:
            return "checkmark.seal.fill"
        case .resampled:
            return "arrow.triangle.2.circlepath"
        case .bluetoothWireless:
            return "wave.3.right"
        case .unavailable:
            return "waveform.path.ecg"
        }
    }

    private func signalStepRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - SwiftUI Previews (Portrait & Landscape, Dark / AMOLED / Light)

private enum NowPlayingPreviewFixtures {
    @MainActor
    static func makeFixture() -> (LibraryStore, PlaybackController, LyricsService, QueuePreferencesStore) {
        let store = LibraryStore()
        let playback = PlaybackController(libraryStore: store)
        let prefs = QueuePreferencesStore(defaults: UserDefaults(suiteName: "rechord.preview.nowplaying") ?? .standard)
        prefs.activeSourceName = "Looks Can Kill"

        let track = Track(
            relativePath: "local/psycho.flac",
            fileName: "psycho.flac",
            format: .flac,
            title: "Psycho",
            artist: "Red Velvet",
            album: "The ReVe Festival: Finale",
            durationSeconds: 210,
            sampleRateHz: 44_100,
            bitDepth: 16
        )
        playback.play(tracks: [track], startingAt: 0)
        playback.pause()

        let lyrics = LyricsService(providers: [], cache: LyricsCache(cacheFileURL: nil))
        let doc = LyricsDocument(
            provider: "BetterLyrics",
            syncMode: .wordSynced,
            lines: [
                LyricsLine(
                    id: 0,
                    startTime: 0,
                    endTime: 10,
                    text: "Hey now we'll be okay",
                    words: [
                        LyricsWord(id: 0, startTime: 0, endTime: 2, text: "Hey now "),
                        LyricsWord(id: 1, startTime: 2, endTime: 10, text: "we'll be okay"),
                    ]
                )
            ]
        )
        lyrics.applyPreviewState(.loaded(doc), query: LyricsQuery(track: track))
        return (store, playback, lyrics, prefs)
    }
}

#Preview("Now Playing Portrait · Dark") {
    let (store, playback, lyrics, prefs) = NowPlayingPreviewFixtures.makeFixture()
    return NowPlayingView(libraryStore: store, playback: playback, lyricsService: lyrics, preferences: prefs)
        .environment(\.rechordPalette, .dark)
        .preferredColorScheme(.dark)
}

#Preview("Now Playing Portrait · True Black") {
    let (store, playback, lyrics, prefs) = NowPlayingPreviewFixtures.makeFixture()
    return NowPlayingView(libraryStore: store, playback: playback, lyricsService: lyrics, preferences: prefs)
        .environment(\.rechordPalette, .amoled)
        .preferredColorScheme(.dark)
}

#Preview("Now Playing Portrait · Light") {
    let (store, playback, lyrics, prefs) = NowPlayingPreviewFixtures.makeFixture()
    return NowPlayingView(libraryStore: store, playback: playback, lyricsService: lyrics, preferences: prefs)
        .environment(\.rechordPalette, .light)
        .preferredColorScheme(.light)
}

#Preview("Now Playing Landscape · Dark", traits: .landscapeLeft) {
    let (store, playback, lyrics, prefs) = NowPlayingPreviewFixtures.makeFixture()
    return NowPlayingView(libraryStore: store, playback: playback, lyricsService: lyrics, preferences: prefs)
        .environment(\.rechordPalette, .dark)
        .preferredColorScheme(.dark)
}
