// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Now Playing controls, motion, and mesh backdrop adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/PlayerControls.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/ArtworkMeshBackdrop.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/ExpandedPlayPauseMotion.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/PlayerSkipMotion.kt

import CoreGraphics
import Foundation
import SwiftUI
import UIKit

// MARK: - Pure Non-Layout Logic (Unit Tested)

/// Classifies artwork swipe gestures on Now Playing (horizontal skip, upward Queue, downward dismiss).
public enum NowPlayingArtworkSwipeAction: Equatable, Sendable {
    case next
    case previous
    case openQueue
    case dismiss

    public static func resolve(
        translation: CGSize,
        horizontalThreshold: CGFloat = 64,
        verticalQueueThreshold: CGFloat = 72,
        verticalDismissThreshold: CGFloat = 88
    ) -> NowPlayingArtworkSwipeAction? {
        let absX = abs(translation.width)
        let absY = abs(translation.height)
        if absX > absY * 1.15 {
            if translation.width <= -horizontalThreshold { return .next }
            if translation.width >= horizontalThreshold { return .previous }
            return nil
        }
        if absY > absX * 1.25 {
            if translation.height <= -verticalQueueThreshold { return .openQueue }
            if translation.height >= verticalDismissThreshold { return .dismiss }
        }
        return nil
    }
}

/// Resolves the `"Playing from <Source>"` caption shown under the top grabber.
public enum NowPlayingOriginCaption {
    private static func sanitized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) })
        else {
            return nil
        }
        return trimmed
    }

    public static func resolve(activeSourceName: String?, track: Track?) -> String {
        if let explicit = sanitized(activeSourceName) {
            return "Playing from \(explicit)"
        }
        if let track {
            if let album = sanitized(track.album), album.lowercased() != "unknown album" {
                return "Playing from \(album)"
            }
            return track.isOnline ? "Playing from YouTube Music" : "Playing from Library"
        }
        return "Playing from \(AppBranding.currentDisplayName)"
    }
}

/// Single-line synced lyric strip model with sung/unsung split for word-synced lines.
public struct NowPlayingLyricStripModel: Equatable, Sendable {
    public let sungPrefix: String
    public let unsungSuffix: String

    public init(sungPrefix: String, unsungSuffix: String = "") {
        self.sungPrefix = sungPrefix
        self.unsungSuffix = unsungSuffix
    }

    public static func resolve(
        state: LyricsLoadState,
        currentTimeSeconds: Double,
        offsetSeconds: Double,
        romanizationEnabled: Bool
    ) -> NowPlayingLyricStripModel? {
        guard case .loaded(let doc) = state, !doc.lines.isEmpty else { return nil }

        if doc.syncMode.isSynced {
            let idx = doc.activeLineIndex(at: currentTimeSeconds, userOffsetSeconds: offsetSeconds) ?? 0
            guard doc.lines.indices.contains(idx) else { return nil }
            let line = doc.lines[idx]

            if romanizationEnabled, let rom = LyricsRomanizer.romanizeIfNonLatin(line.text) {
                return NowPlayingLyricStripModel(sungPrefix: rom, unsungSuffix: "")
            }

            if doc.syncMode == .wordSynced, line.hasWordTimings {
                let activeWordIdx = doc.activeWordIndex(
                    in: line,
                    at: currentTimeSeconds,
                    userOffsetSeconds: offsetSeconds
                )
                if let activeWordIdx {
                    let sung = line.words.prefix(activeWordIdx + 1).map(\.text).joined()
                    let unsung = line.words.dropFirst(activeWordIdx + 1).map(\.text).joined()
                    return NowPlayingLyricStripModel(sungPrefix: sung, unsungSuffix: unsung)
                }
                return NowPlayingLyricStripModel(sungPrefix: "", unsungSuffix: line.text)
            }

            return NowPlayingLyricStripModel(sungPrefix: line.text, unsungSuffix: "")
        }

        // Plain lyrics fallback: show first non-empty line
        if let first = doc.lines.first(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let text = romanizationEnabled ? (LyricsRomanizer.romanizeIfNonLatin(first.text) ?? first.text) : first.text
            return NowPlayingLyricStripModel(sungPrefix: text, unsungSuffix: "")
        }
        return nil
    }
}

/// Theme-aware backdrop & foreground contrast resolution for Dark, True-Black AMOLED, and Light modes.
struct NowPlayingThemeStyle: Equatable, Sendable {
    let isLightMode: Bool
    let isTrueBlack: Bool
    let primaryForeground: Color
    let secondaryForeground: Color
    let accentForeground: Color
    let glassDiscFill: Color
    let glassDiscStroke: Color

    static func resolve(
        palette: ReChordColorTokens,
        mesh: ArtworkMeshPalette
    ) -> NowPlayingThemeStyle {
        let isLight = !palette.isDark
        let isAmoled = palette.isDark && palette.backgroundHex == 0x000000 && palette.surfaceHex == 0x000000

        if isLight {
            return NowPlayingThemeStyle(
                isLightMode: true,
                isTrueBlack: false,
                primaryForeground: palette.onSurface,
                secondaryForeground: palette.onSurfaceVariant,
                accentForeground: palette.primary,
                glassDiscFill: palette.surfaceContainerHigh.opacity(0.85),
                glassDiscStroke: palette.outline
            )
        }
        return NowPlayingThemeStyle(
            isLightMode: false,
            isTrueBlack: isAmoled,
            primaryForeground: .white,
            secondaryForeground: .white.opacity(0.72),
            accentForeground: mesh.accent,
            glassDiscFill: .white.opacity(0.14),
            glassDiscStroke: .white.opacity(0.16)
        )
    }
}

// MARK: - Artwork Mesh Backdrop (`ArtworkMeshBackdrop.kt`)

struct ArtworkMeshBackdropView: View {
    let mesh: ArtworkMeshPalette
    let palette: ReChordColorTokens

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.rechordReduceBlur) private var reduceBlur
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion || reduceBlur
    }

    private var isTrueBlack: Bool {
        palette.isDark && palette.backgroundHex == 0x000000 && palette.surfaceHex == 0x000000
    }

    var body: some View {
        Group {
            if !palette.isDark {
                // Light mode: clean airy wash tinted subtly by artwork accent
                ZStack {
                    palette.background
                    LinearGradient(
                        colors: [mesh.accent.opacity(0.20), palette.surface.opacity(0.82), palette.background],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    if !reduceBlur {
                        RadialGradient(
                            colors: [mesh.top.opacity(0.18), .clear],
                            center: .topTrailing,
                            startRadius: 20,
                            endRadius: 360
                        )
                    }
                }
            } else if isTrueBlack {
                // True-Black AMOLED: pure #000000 base with subtle top artwork bloom
                ZStack {
                    Color.black
                    LinearGradient(
                        stops: [
                            .init(color: mesh.top.opacity(0.55), location: 0.0),
                            .init(color: mesh.middle.opacity(0.24), location: 0.42),
                            .init(color: Color.black, location: 0.78),
                            .init(color: Color.black, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            } else if disableMotion {
                staticDarkMesh
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate * 0.22
                    let dx = 0.14 * cos(t)
                    let dy = 0.12 * sin(t * 0.85)
                    ZStack {
                        LinearGradient(
                            colors: [mesh.top, mesh.middle, mesh.bottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        RadialGradient(
                            colors: [mesh.accent.opacity(0.26), .clear],
                            center: UnitPoint(x: 0.78 + dx, y: 0.22 + dy),
                            startRadius: 20,
                            endRadius: 360
                        )
                        RadialGradient(
                            colors: [mesh.top.opacity(0.58), .clear],
                            center: UnitPoint(x: 0.24 - dx, y: 0.78 - dy),
                            startRadius: 24,
                            endRadius: 390
                        )
                    }
                }
            }
        }
        .ignoresSafeArea()
        .animation(disableMotion ? nil : .easeInOut(duration: 0.32), value: mesh)
    }

    private var staticDarkMesh: some View {
        ZStack {
            LinearGradient(
                colors: [mesh.top, mesh.middle, mesh.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [mesh.accent.opacity(0.22), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 360
            )
            RadialGradient(
                colors: [mesh.top.opacity(0.50), .clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 380
            )
        }
    }
}

// MARK: - Marquee Text

/// Smooth horizontal marquee for overflowing track titles & artists (respects `Reduce Animation`).
///
/// Layout safety: the layout-determining base view is always a single-line `Text` constrained by
/// its parent width (never `fixedSize(horizontal: true)`). Natural single-line width measurement
/// and the animated scrolling copy live inside `.background` / `.overlay` so long titles or
/// multi-artist credits can never push `NowPlayingView` wider than the viewport.
struct ReChordMarqueeText: View {
    let text: String
    let font: Font
    let color: Color

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var animate = false

    private struct AnimationKey: Equatable {
        let text: String
        let shouldScroll: Bool
        let travelPoints: Int
    }

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    private var shouldScroll: Bool {
        !disableMotion && textWidth > containerWidth + 4 && containerWidth > 0
    }

    private var travelDistance: CGFloat {
        max(0, textWidth - containerWidth + 24)
    }

    private var animationKey: AnimationKey {
        AnimationKey(
            text: text,
            shouldScroll: shouldScroll,
            travelPoints: Int(travelDistance.rounded())
        )
    }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(shouldScroll ? 0 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { containerWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, newW in containerWidth = newW }
                }
            }
            .background(alignment: .leading) {
                // Measure natural single-line width without ever influencing parent layout width.
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { textWidth = geo.size.width }
                                .onChange(of: geo.size.width) { _, newW in textWidth = newW }
                        }
                    }
                    .hidden()
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .leading) {
                if shouldScroll {
                    let travel = travelDistance
                    let duration = max(4.5, Double(travel) / 28.0)
                    Text(text)
                        .font(font)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .offset(x: animate ? -travel : 0)
                        .animation(
                            animate
                                ? .linear(duration: duration).delay(1.8).repeatForever(autoreverses: true)
                                : nil,
                            value: animate
                        )
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: animationKey) {
                var resetTx = Transaction()
                resetTx.disablesAnimations = true
                withTransaction(resetTx) {
                    animate = false
                }
                guard shouldScroll else { return }
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, shouldScroll else { return }
                animate = true
            }
    }
}

// MARK: - Glass Disc Pair (Like / More)

/// Side-by-side circular glass Like & More discs matching Android `GlassDiscPair`.
struct GlassDiscPair: View {
    let track: Track?
    let isLiked: Bool
    let style: NowPlayingThemeStyle
    let onToggleLike: () -> Void
    let isFramedArtwork: Bool
    let onToggleArtworkStyle: () -> Void
    let onOpenAudioPipeline: () -> Void
    let onOpenLyrics: () -> Void
    let onOpenQueue: () -> Void

    @Environment(\.rechordReduceAnimation) private var reduceAnimation

    init(
        track: Track? = nil,
        isLiked: Bool,
        style: NowPlayingThemeStyle,
        onToggleLike: @escaping () -> Void,
        isFramedArtwork: Bool,
        onToggleArtworkStyle: @escaping () -> Void,
        onOpenAudioPipeline: @escaping () -> Void,
        onOpenLyrics: @escaping () -> Void,
        onOpenQueue: @escaping () -> Void
    ) {
        self.track = track
        self.isLiked = isLiked
        self.style = style
        self.onToggleLike = onToggleLike
        self.isFramedArtwork = isFramedArtwork
        self.onToggleArtworkStyle = onToggleArtworkStyle
        self.onOpenAudioPipeline = onOpenAudioPipeline
        self.onOpenLyrics = onOpenLyrics
        self.onOpenQueue = onOpenQueue
    }

    var body: some View {
        ReChordGlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if let track, track.isOnline, let videoId = track.youtubeVideoId, !videoId.isEmpty {
                    TrackDownloadStatusButton(
                        track: track,
                        foregroundColor: style.primaryForeground,
                        discFill: style.glassDiscFill,
                        discStroke: style.glassDiscStroke,
                        size: 36,
                        iconSize: 15
                    )
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onToggleLike()
                } label: {
                    Group {
                        if isLiked {
                            Image(systemName: "star.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(style.isLightMode ? .white : .black)
                                .frame(width: 36, height: 36)
                                .background(style.accentForeground, in: Circle())
                                .overlay(Circle().strokeBorder(style.glassDiscStroke, lineWidth: 0.6))
                        } else {
                            Image(systemName: "star")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(style.primaryForeground)
                                .frame(width: 36, height: 36)
                                .rechordGlassCircle(style: .clear, interactive: true)
                        }
                    }
                    .scaleEffect(isLiked && !reduceAnimation ? 1.06 : 1.0)
                    .animation(reduceAnimation ? nil : .spring(response: 0.28, dampingFraction: 0.62), value: isLiked)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isLiked ? "Remove from Favorites" : "Favorite")
                .accessibilityIdentifier("now_playing_like_button")

                Menu {
                    Button {
                        onOpenAudioPipeline()
                    } label: {
                        Label("Audio Pipeline", systemImage: "waveform.path.ecg")
                    }

                    Button {
                        onToggleArtworkStyle()
                    } label: {
                        Label(
                            isFramedArtwork ? "Full-Bleed Artwork" : "Framed Artwork",
                            systemImage: isFramedArtwork ? "rectangle.inset.filled" : "photo.artframe"
                        )
                    }

                    Divider()

                    Button {
                        onOpenLyrics()
                    } label: {
                        Label("Expanded Lyrics", systemImage: "quote.bubble")
                    }

                    Button {
                        onOpenQueue()
                    } label: {
                        Label("View Queue", systemImage: "list.bullet")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(style.primaryForeground)
                        .frame(width: 36, height: 36)
                        .rechordGlassCircle(style: .clear, interactive: true)
                }
                .accessibilityLabel("More Track Options")
                .accessibilityIdentifier("now_playing_more_button")
            }
        }
    }
}

// MARK: - Single-Line Synced Lyric Strip

/// Live single-line synced lyric preview above the scrubber; tapping opens `ExpandedLyricsView`.
struct SyncedLyricStripView: View {
    let model: NowPlayingLyricStripModel?
    let isLoading: Bool
    let style: NowPlayingThemeStyle
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if let model {
                    (
                        Text(model.sungPrefix)
                            .foregroundColor(style.primaryForeground)
                            .fontWeight(.semibold)
                        +
                        Text(model.unsungSuffix)
                            .foregroundColor(style.secondaryForeground.opacity(0.65))
                            .fontWeight(.medium)
                    )
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                } else if isLoading {
                    Text("Loading lyrics…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(style.secondaryForeground.opacity(0.72))
                        .lineLimit(1)
                } else {
                    Text("Tap for lyrics")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(style.secondaryForeground.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(style.secondaryForeground.opacity(0.7))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .rechordGlassCapsule(style: .clear, interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.map { "Lyrics: \($0.sungPrefix)\($0.unsungSuffix)" } ?? "Show Lyrics")
        .accessibilityIdentifier("now_playing_lyric_strip")
    }
}

// MARK: - Play/Pause Spring Morph & Skip Conveyor Motion

/// Play/Pause transport button with spring morph (`0.68` damping) & `0.90` press scale.
struct PlayPauseMorphButton: View {
    let isPlaying: Bool
    let isLoading: Bool
    let tint: Color
    var iconSize: CGFloat = 44
    let action: () -> Void

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    var body: some View {
        if isLoading {
            ProgressView()
                .tint(tint)
                .scaleEffect(1.35)
                .frame(width: 64, height: 64)
        } else {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                action()
            } label: {
                ZStack {
                    Image(systemName: "play.fill")
                        .font(.system(size: iconSize, weight: .bold))
                        .opacity(isPlaying ? 0 : 1)
                        .scaleEffect(isPlaying ? 0.55 : 1.0)
                        .rotationEffect(.degrees(isPlaying ? 24 : 0))

                    Image(systemName: "pause.fill")
                        .font(.system(size: iconSize, weight: .bold))
                        .opacity(isPlaying ? 1 : 0)
                        .scaleEffect(isPlaying ? 1.0 : 0.55)
                        .rotationEffect(.degrees(isPlaying ? 0 : -24))
                }
                .foregroundStyle(tint)
                .frame(width: 64, height: 64)
                .animation(disableMotion ? nil : .spring(response: 0.34, dampingFraction: 0.68), value: isPlaying)
            }
            .buttonStyle(TransportPressScaleStyle(reduceAnimation: disableMotion))
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("now_playing_play_pause")
        }
    }
}

/// Skip Previous/Next button with directional conveyor impulse motion (`PlayerSkipMotion.kt`).
struct SkipConveyorButton: View {
    let isForward: Bool
    let tint: Color
    var iconSize: CGFloat = 30
    let action: () -> Void

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var impulseOffset: CGFloat = 0

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if !disableMotion {
                withAnimation(.easeOut(duration: 0.14)) {
                    impulseOffset = isForward ? 8 : -8
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.64)) {
                        impulseOffset = 0
                    }
                }
            }
            action()
        } label: {
            Image(systemName: isForward ? "forward.fill" : "backward.fill")
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(tint)
                .offset(x: impulseOffset)
                .frame(width: 52, height: 52)
        }
        .buttonStyle(TransportPressScaleStyle(reduceAnimation: disableMotion))
        .accessibilityLabel(isForward ? "Next Track" : "Previous Track")
        .accessibilityIdentifier(isForward ? "now_playing_next" : "now_playing_prev")
    }
}

private struct TransportPressScaleStyle: ButtonStyle {
    let reduceAnimation: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceAnimation ? 0.90 : 1.0)
            .animation(reduceAnimation ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

// MARK: - Bottom 3-Button Action Row (`Lyrics | AirPlay | Queue`)

struct NowPlayingBottomActionRow: View {
    let showingLyrics: Bool
    let showingQueue: Bool
    let outputIndicator: AudioOutputIndicatorModel
    let style: NowPlayingThemeStyle
    let onTapLyrics: () -> Void
    let onTapQueue: () -> Void
    let onTapOutput: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Button(action: onTapLyrics) {
                    Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(showingLyrics ? style.accentForeground : style.primaryForeground.opacity(0.78))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Lyrics")
                .accessibilityIdentifier("now_playing_lyrics_button")

                AirPlayRoutePickerView(
                    tintColor: UIColor(style.primaryForeground.opacity(0.80)),
                    activeTintColor: UIColor(style.accentForeground)
                )
                .frame(width: 36, height: 36)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("AirPlay & Output Route")
                .accessibilityIdentifier("now_playing_airplay_button")

                Button(action: onTapQueue) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(showingQueue ? style.accentForeground : style.primaryForeground.opacity(0.78))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Queue")
                .accessibilityIdentifier("now_playing_queue_button")
            }

            AudioOutputRoutePill(
                model: outputIndicator,
                isLightMode: style.isLightMode,
                secondaryForeground: style.secondaryForeground,
                onTap: onTapOutput
            )
        }
    }
}
