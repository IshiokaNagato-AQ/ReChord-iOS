// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/PlayerLyrics.kt

import SwiftUI
import UIKit

/// Full-screen expanded lyrics overlay supporting word-synced, line-synced, and plain-text lyrics,
/// four animation styles (`Motion`, `Lift`, `Wave`, `Plain`), auto-scroll, tap-to-seek,
/// per-song `0.1 s` offset control, `StringTransform.toLatin` romanization, and `"source: <provider>"` footer.
struct ExpandedLyricsView: View {
    let track: Track
    let currentTimeSeconds: Double
    let accentColor: Color
    let lyricsService: LyricsService
    let onSeek: (Double) -> Void
    let onClose: () -> Void
    let onOpenQueue: () -> Void
    let isPlaying: Bool
    let onPrevious: () -> Void
    let onTogglePlayPause: () -> Void
    let onNext: () -> Void

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.rechordReduceBlur) private var reduceBlur
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var isManualScrolling = false
    @State private var manualScrollResetTask: Task<Void, Never>?

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    private var formattedOffset: String {
        let value = lyricsService.currentOffsetSeconds
        if abs(value) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", value)
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            controlsBar

            ZStack(alignment: .bottomTrailing) {
                lyricsBody

                if isManualScrolling, let doc = lyricsService.currentDocument, doc.syncMode.isSynced {
                    Button {
                        isManualScrolling = false
                    } label: {
                        Label("Sync", systemImage: "arrow.down.to.line")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white, in: Capsule())
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 20)
                    .padding(.bottom, 12)
                    .accessibilityLabel("Resume lyrics auto-scroll")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomDock
        }
        .onDisappear {
            manualScrollResetTask?.cancel()
        }
    }

    // MARK: - Header & Controls

    private var topHeader: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(.white.opacity(0.45))
                .frame(width: 38, height: 5)
                .padding(.top, 12)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.headline.bold())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Lyrics")
            }
            .padding(.horizontal, 20)
        }
        .padding(.bottom, 10)
    }

    private var controlsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Animation style selector (`Motion`, `Lift`, `Wave`, `Plain`)
                Menu {
                    ForEach(LyricsAnimationStyle.allCases) { style in
                        Button {
                            lyricsService.animationStyle = style
                        } label: {
                            if lyricsService.animationStyle == style {
                                Label(style.displayName, systemImage: "checkmark")
                            } else {
                                Text(style.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.caption2.weight(.semibold))
                        Text(lyricsService.animationStyle.displayName)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.14), in: Capsule())
                }
                .accessibilityIdentifier("lyrics_style_picker")

                // Romanization toggle (`StringTransform.toLatin`)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    lyricsService.romanizationEnabled.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "character.book.closed")
                            .font(.caption2.weight(.semibold))
                        Text("Romanize")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(lyricsService.romanizationEnabled ? .black : .white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(lyricsService.romanizationEnabled ? Color.white : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lyrics_romanize_toggle")

                // Per-song timing offset in 0.1 s steps + reset (synced lyrics only)
                if let doc = lyricsService.currentDocument, doc.syncMode.isSynced {
                    HStack(spacing: 4) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            lyricsService.adjustOffset(by: -0.1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.caption2.bold())
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delay lyrics 0.1 seconds")

                        Text(formattedOffset)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(minWidth: 42)

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            lyricsService.adjustOffset(by: 0.1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption2.bold())
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Advance lyrics 0.1 seconds")

                        if abs(lyricsService.currentOffsetSeconds) >= 0.05 {
                            Button("Reset") {
                                lyricsService.resetOffset()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 4)
                            .buttonStyle(.plain)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.14), in: Capsule())
                    .accessibilityIdentifier("lyrics_offset_controls")
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Main Lyrics Content

    @ViewBuilder
    private var lyricsBody: some View {
        switch lyricsService.state {
        case .idle, .loading:
            VStack(spacing: 14) {
                Spacer()
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
                Text("Searching lyrics…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .notFound:
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "quote.bubble")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                Text("No lyrics found")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Checked BetterLyrics, LRCLIB, NetEase, and YouTube Music.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button("Retry") {
                    Task { await lyricsService.load(for: track, forceRefresh: true) }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(Color.white, in: Capsule())
                .buttonStyle(.plain)
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .loaded(let document):
            lyricsScrollView(document: document)
        }
    }

    private func lyricsScrollView(document: LyricsDocument) -> some View {
        let activeIdx = document.activeLineIndex(
            at: currentTimeSeconds,
            userOffsetSeconds: lyricsService.currentOffsetSeconds
        )
        let hasDuet = document.lines.contains(where: \.alignTrailing)

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: document.syncMode.isSynced ? 22 : 16) {
                    Color.clear.frame(height: 18)

                    ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                        lyricLineRow(
                            document: document,
                            line: line,
                            index: index,
                            activeIndex: activeIdx,
                            hasDuet: hasDuet
                        )
                        .id(line.id)
                    }

                    // Required provider attribution footer
                    Text("source: \(document.provider)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 20)
                        .padding(.bottom, 48)
                        .accessibilityIdentifier("lyrics_source_footer")
                }
                .padding(.horizontal, 24)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { _ in
                        guard document.syncMode.isSynced else { return }
                        isManualScrolling = true
                        manualScrollResetTask?.cancel()
                    }
                    .onEnded { _ in
                        guard document.syncMode.isSynced else { return }
                        manualScrollResetTask?.cancel()
                        manualScrollResetTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            if !Task.isCancelled {
                                isManualScrolling = false
                            }
                        }
                    }
            )
            .onChange(of: activeIdx) { _, newIdx in
                guard !isManualScrolling, let newIdx, document.lines.indices.contains(newIdx) else { return }
                let targetId = document.lines[newIdx].id
                if effectiveReduceAnimation {
                    proxy.scrollTo(targetId, anchor: .center)
                } else {
                    withAnimation(.timingCurve(0.41, 0.0, 0.12, 0.99, duration: 0.40)) {
                        proxy.scrollTo(targetId, anchor: .center)
                    }
                }
            }
            .onChange(of: isManualScrolling) { _, manual in
                guard !manual, let activeIdx, document.lines.indices.contains(activeIdx) else { return }
                let targetId = document.lines[activeIdx].id
                if effectiveReduceAnimation {
                    proxy.scrollTo(targetId, anchor: .center)
                } else {
                    withAnimation(.timingCurve(0.41, 0.0, 0.12, 0.99, duration: 0.40)) {
                        proxy.scrollTo(targetId, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func lyricLineRow(
        document: LyricsDocument,
        line: LyricsLine,
        index: Int,
        activeIndex: Int?,
        hasDuet: Bool
    ) -> some View {
        let isSynced = document.syncMode.isSynced
        let isActive = isSynced && activeIndex == index
        let distance = activeIndex.map { abs(index - $0) } ?? 0
        let style: LyricsAnimationStyle = effectiveReduceAnimation ? .plain : lyricsService.animationStyle

        let baseFontSize: CGFloat = line.isBackingVocal ? 23 : (isSynced ? 34 : 30)
        let lineOpacity: Double = {
            if !isSynced {
                return line.isBackingVocal ? 0.72 : 0.92
            }
            if isActive {
                return line.isBackingVocal ? 0.78 : 1.0
            }
            switch style {
            case .motion:
                return line.isBackingVocal ? 0.28 : max(0.24, 0.46 - Double(min(distance, 4)) * 0.05)
            case .lift:
                return line.isBackingVocal ? 0.30 : 0.40
            case .wave:
                return line.isBackingVocal ? 0.30 : max(0.26, 0.55 - Double(min(distance, 5)) * 0.06)
            case .plain:
                return line.isBackingVocal ? 0.36 : 0.45
            }
        }()

        let lineScale: CGFloat = {
            guard isSynced, !effectiveReduceAnimation else { return 1.0 }
            switch style {
            case .motion:
                return isActive ? 1.03 : 0.98
            case .lift:
                return isActive ? 1.02 : 1.0
            case .wave:
                return isActive ? 1.04 : (distance == 1 ? 1.01 : 0.98)
            case .plain:
                return 1.0
            }
        }()

        let yOffset: CGFloat = {
            guard isSynced, !effectiveReduceAnimation else { return 0 }
            switch style {
            case .lift:
                return isActive ? -4 : 0
            case .wave:
                return isActive ? -3 : (distance == 1 ? -1 : 0)
            case .motion, .plain:
                return 0
            }
        }()

        let isTrailing = line.alignTrailing
        let xOffset: CGFloat = {
            guard isSynced, !effectiveReduceAnimation, style == .wave else { return 0 }
            return isActive ? (isTrailing ? -4 : 4) : 0
        }()

        let blurRadius: CGFloat = {
            guard isSynced, !isActive, !effectiveReduceAnimation, !reduceBlur, style == .motion else {
                return 0
            }
            return min(2.2, CGFloat(distance) * 0.55)
        }()

        let romanized = lyricsService.romanizationEnabled ? LyricsRomanizer.romanizeIfNonLatin(line.text) : nil
        let stackAlignment: HorizontalAlignment = isTrailing ? .trailing : .leading
        let frameAlignment: Alignment = isTrailing ? .trailing : .leading
        let scaleAnchor: UnitPoint = isTrailing ? .trailing : .leading
        let duetInset: CGFloat = hasDuet ? 36 : 0

        let content = VStack(alignment: stackAlignment, spacing: 5) {
            if document.syncMode == .wordSynced && line.hasWordTimings {
                wordSyncedText(
                    document: document,
                    line: line,
                    isActiveLine: isActive,
                    fontSize: baseFontSize
                )
            } else {
                Text(line.text)
                    .font(.system(size: baseFontSize, weight: line.isBackingVocal ? .bold : .heavy))
                    .foregroundStyle(.white)
                    .lineSpacing(isSynced ? 6 : 5)
            }

            if let romanized {
                Text(romanized)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineSpacing(4)
            }
        }
        .multilineTextAlignment(isTrailing ? .trailing : .leading)
        .padding(.leading, isTrailing ? duetInset : 0)
        .padding(.trailing, isTrailing ? 0 : duetInset)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .opacity(lineOpacity)
        .scaleEffect(lineScale, anchor: scaleAnchor)
        .offset(x: xOffset, y: yOffset)
        .blur(radius: blurRadius)
        .animation(
            effectiveReduceAnimation ? nil : .timingCurve(0.41, 0.0, 0.12, 0.99, duration: 0.36),
            value: activeIndex
        )

        if let start = line.startTime {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isManualScrolling = false
                let target = max(0, start - document.offsetSeconds - lyricsService.currentOffsetSeconds)
                onSeek(target)
            } label: {
                content
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Double tap to seek to this lyric line")
        } else {
            content
        }
    }

    /// Renders word-by-word highlighting strictly when the provider supplied real word timings.
    private func wordSyncedText(
        document: LyricsDocument,
        line: LyricsLine,
        isActiveLine: Bool,
        fontSize: CGFloat
    ) -> Text {
        let activeWordIdx = isActiveLine
            ? document.activeWordIndex(
                in: line,
                at: currentTimeSeconds,
                userOffsetSeconds: lyricsService.currentOffsetSeconds
            )
            : nil
        let weight: Font.Weight = line.isBackingVocal ? .bold : .heavy

        return line.words.enumerated().reduce(Text("")) { partial, pair in
            let (idx, word) = pair
            let color: Color
            if !isActiveLine {
                color = .white
            } else if let activeWordIdx {
                color = idx <= activeWordIdx ? .white : .white.opacity(0.42)
            } else {
                color = .white.opacity(0.42)
            }
            return partial + Text(word.text)
                .font(.system(size: fontSize, weight: weight))
                .foregroundColor(color)
        }
    }

    // MARK: - Compact Bottom Dock

    private var bottomDock: some View {
        HStack(spacing: 16) {
            dockButton("backward.fill", label: "Previous Track", action: onPrevious)
            dockButton(isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play", action: onTogglePlayPause)
            dockButton("forward.fill", label: "Next Track", action: onNext)

            Spacer()

            Button(action: onClose) {
                Image(systemName: "quote.bubble.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Lyrics")

            Button(action: onOpenQueue) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show Queue")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .background(.black.opacity(0.24))
    }

    private func dockButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(accentColor)
                .frame(width: 46, height: 46)
                .background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Previews

private enum PreviewLyricsFixtures {
    static let sampleTrack = Track(
        relativePath: "ytm://preview",
        fileName: "preview.m4a",
        format: .m4a,
        title: "Lemon",
        artist: "Kenshi Yonezu",
        album: "STRAY SHEEP",
        durationSeconds: 256,
        youtubeVideoId: "preview"
    )

    static let wordSyncedDoc = LyricsDocument(
        provider: "BetterLyrics",
        syncMode: .wordSynced,
        lines: [
            LyricsLine(
                id: 0,
                startTime: 10,
                endTime: 14,
                text: "Midnight city lights are fading slow",
                words: [
                    LyricsWord(id: 0, startTime: 10.0, endTime: 11.0, text: "Midnight "),
                    LyricsWord(id: 1, startTime: 11.0, endTime: 11.8, text: "city "),
                    LyricsWord(id: 2, startTime: 11.8, endTime: 12.6, text: "lights "),
                    LyricsWord(id: 3, startTime: 12.6, endTime: 13.3, text: "are fading "),
                    LyricsWord(id: 4, startTime: 13.3, endTime: 14.0, text: "slow"),
                ]
            ),
            LyricsLine(
                id: 1,
                startTime: 14,
                endTime: 18,
                text: "Waiting on the avenue",
                words: [
                    LyricsWord(id: 0, startTime: 14.0, endTime: 15.2, text: "Waiting "),
                    LyricsWord(id: 1, startTime: 15.2, endTime: 16.5, text: "on the "),
                    LyricsWord(id: 2, startTime: 16.5, endTime: 18.0, text: "avenue"),
                ]
            ),
            LyricsLine(id: 2, startTime: 18, endTime: 22, text: "(ooh, ooh)", isBackingVocal: true),
        ]
    )

    static let japaneseSyncedDoc = LyricsDocument(
        provider: "LRCLIB",
        syncMode: .lineSynced,
        lines: [
            LyricsLine(id: 0, startTime: 5, endTime: 10, text: "夢ならばどれほどよかったでしょう"),
            LyricsLine(id: 1, startTime: 10, endTime: 16, text: "未だにあなたのことを夢にみる"),
        ]
    )

    static let plainDoc = LyricsDocument(
        provider: "YouTube Music",
        syncMode: .plain,
        lines: [
            LyricsLine(id: 0, text: "First verse line without timestamps"),
            LyricsLine(id: 1, text: "Second verse line in plain fallback mode"),
        ]
    )
}

#Preview("Expanded Lyrics · Word-Synced (Motion)") {
    let service = LyricsService(providers: [], cache: LyricsCache(cacheFileURL: nil))
    service.applyPreviewState(.loaded(PreviewLyricsFixtures.wordSyncedDoc), query: LyricsQuery(track: PreviewLyricsFixtures.sampleTrack))
    return ExpandedLyricsView(
        track: PreviewLyricsFixtures.sampleTrack,
        currentTimeSeconds: 12.2,
        accentColor: .white,
        lyricsService: service,
        onSeek: { _ in },
        onClose: {},
        onOpenQueue: {},
        isPlaying: true,
        onPrevious: {},
        onTogglePlayPause: {},
        onNext: {}
    )
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Expanded Lyrics · Japanese Romanized (LRCLIB)") {
    let prefs = LyricsPreferencesStore(defaults: UserDefaults(suiteName: "rechord.preview.lyrics.jp") ?? .standard)
    prefs.romanizationEnabled = true
    let service = LyricsService(providers: [], cache: LyricsCache(cacheFileURL: nil), preferences: prefs)
    service.applyPreviewState(.loaded(PreviewLyricsFixtures.japaneseSyncedDoc), query: LyricsQuery(track: PreviewLyricsFixtures.sampleTrack))
    return ExpandedLyricsView(
        track: PreviewLyricsFixtures.sampleTrack,
        currentTimeSeconds: 11.0,
        accentColor: .white,
        lyricsService: service,
        onSeek: { _ in },
        onClose: {},
        onOpenQueue: {},
        isPlaying: true,
        onPrevious: {},
        onTogglePlayPause: {},
        onNext: {}
    )
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Expanded Lyrics · Plain Fallback") {
    let service = LyricsService(providers: [], cache: LyricsCache(cacheFileURL: nil))
    service.applyPreviewState(.loaded(PreviewLyricsFixtures.plainDoc), query: LyricsQuery(track: PreviewLyricsFixtures.sampleTrack))
    return ExpandedLyricsView(
        track: PreviewLyricsFixtures.sampleTrack,
        currentTimeSeconds: 0,
        accentColor: .white,
        lyricsService: service,
        onSeek: { _ in },
        onClose: {},
        onOpenQueue: {},
        isPlaying: false,
        onPrevious: {},
        onTogglePlayPause: {},
        onNext: {}
    )
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Expanded Lyrics · Not Found") {
    let service = LyricsService(providers: [], cache: LyricsCache(cacheFileURL: nil))
    service.applyPreviewState(.notFound, query: LyricsQuery(track: PreviewLyricsFixtures.sampleTrack))
    return ExpandedLyricsView(
        track: PreviewLyricsFixtures.sampleTrack,
        currentTimeSeconds: 0,
        accentColor: .white,
        lyricsService: service,
        onSeek: { _ in },
        onClose: {},
        onOpenQueue: {},
        isPlaying: false,
        onPrevious: {},
        onTogglePlayPause: {},
        onNext: {}
    )
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
}
