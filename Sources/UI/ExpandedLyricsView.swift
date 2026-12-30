// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/PlayerLyrics.kt

import SwiftUI
import UIKit

/// Full-screen expanded lyrics overlay with a 60–120 Hz interpolated playhead clock,
/// feathered syllable-by-syllable karaoke wipes, staggered spring wave scrolling,
/// simultaneous overlapping vocal highlights, breathing 3-dot instrumental interludes,
/// instant drag-to-unblur with a floating `Resume Autoscroll` pill, compact top glass pill,
/// and a floating glass scrubber dock (portrait + compact landscape modes).
struct ExpandedLyricsView: View {
    let track: Track
    let currentTimeSeconds: Double
    let durationSeconds: Double
    let artworkImage: UIImage?
    let remoteArtworkURL: URL?
    let accentColor: Color
    let themeStyle: NowPlayingThemeStyle?
    let isLandscape: Bool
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

    @State private var playheadClock = LyricsPlayheadClock()
    @State private var isManualScrolling = false
    @State private var manualScrollResetTask: Task<Void, Never>?
    @State private var waveReleaseTask: Task<Void, Never>?
    @State private var showingOffsetBar = false
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var lastFocalIndex: Int?
    @State private var waveImpulse: CGFloat = 0
    @State private var cachedDocument: LyricsDocument?
    @State private var cachedHasDuet = false
    @State private var cachedClustersByLineId: [Int: [LyricsWordCluster]] = [:]
    @State private var cachedRomanizedByLineId: [Int: String] = [:]

    init(
        track: Track,
        currentTimeSeconds: Double,
        durationSeconds: Double = 0,
        artworkImage: UIImage? = nil,
        remoteArtworkURL: URL? = nil,
        accentColor: Color,
        themeStyle: NowPlayingThemeStyle? = nil,
        isLandscape: Bool = false,
        lyricsService: LyricsService,
        onSeek: @escaping (Double) -> Void,
        onClose: @escaping () -> Void,
        onOpenQueue: @escaping () -> Void,
        isPlaying: Bool,
        onPrevious: @escaping () -> Void,
        onTogglePlayPause: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.track = track
        self.currentTimeSeconds = currentTimeSeconds
        self.durationSeconds = durationSeconds
        self.artworkImage = artworkImage
        self.remoteArtworkURL = remoteArtworkURL
        self.accentColor = accentColor
        self.themeStyle = themeStyle
        self.isLandscape = isLandscape
        self.lyricsService = lyricsService
        self.onSeek = onSeek
        self.onClose = onClose
        self.onOpenQueue = onOpenQueue
        self.isPlaying = isPlaying
        self.onPrevious = onPrevious
        self.onTogglePlayPause = onTogglePlayPause
        self.onNext = onNext
    }

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    /// True known track duration (`0` when an online stream has not reported duration yet).
    private var knownDuration: Double {
        max(0, max(durationSeconds, track.durationSeconds))
    }

    private func sliderUpperBound(for displayedTime: Double) -> Double {
        max(1, knownDuration, displayedTime)
    }

    private var effectiveTheme: NowPlayingThemeStyle {
        themeStyle ?? NowPlayingThemeStyle(
            isLightMode: false,
            isTrueBlack: false,
            primaryForeground: .white,
            secondaryForeground: .white.opacity(0.72),
            accentForeground: accentColor,
            glassDiscFill: .white.opacity(0.14),
            glassDiscStroke: .white.opacity(0.16)
        )
    }

    private var hasNonZeroOffset: Bool {
        abs(lyricsService.currentOffsetSeconds) >= 0.05
    }

    private var formattedOffset: String {
        let value = lyricsService.currentOffsetSeconds
        if abs(value) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", value)
    }

    private var shouldRunHighFrequencyClock: Bool {
        guard isPlaying,
              !effectiveReduceAnimation,
              !isScrubbing,
              let doc = lyricsService.currentDocument,
              doc.syncMode.isSynced
        else {
            return false
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderPill
                .padding(.top, isLandscape ? 8 : 10)
                .padding(.horizontal, isLandscape ? 14 : 16)

            if showingOffsetBar, let doc = lyricsService.currentDocument, doc.syncMode.isSynced {
                inlineOffsetStepperBar
                    .padding(.top, 8)
                    .padding(.horizontal, isLandscape ? 14 : 16)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            TimelineView(.animation(paused: !shouldRunHighFrequencyClock)) { context in
                let liveTime: Double = {
                    if isScrubbing { return scrubValue }
                    if shouldRunHighFrequencyClock {
                        return playheadClock.interpolatedTime(at: context.date)
                    }
                    return currentTimeSeconds
                }()

                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        lyricsBody(liveTime: liveTime)

                        if isManualScrolling, let doc = lyricsService.currentDocument, doc.syncMode.isSynced {
                            resumeAutoscrollPill
                                .padding(.bottom, 16)
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomGlassDock(displayedTime: liveTime)
                        .padding(.horizontal, isLandscape ? 14 : 16)
                        .padding(.bottom, isLandscape ? 10 : 14)
                }
            }
        }
        .animation(effectiveReduceAnimation ? nil : .easeOut(duration: 0.20), value: showingOffsetBar)
        .animation(effectiveReduceAnimation ? nil : .easeOut(duration: 0.20), value: isManualScrolling)
        .onAppear {
            syncPlayheadClock(forceReset: true)
            rebuildDocumentCaches()
        }
        .onChange(of: currentTimeSeconds) { _, _ in
            syncPlayheadClock(forceReset: false)
        }
        .onChange(of: durationSeconds) { _, _ in
            syncPlayheadClock(forceReset: false)
        }
        .onChange(of: isPlaying) { _, _ in
            syncPlayheadClock(forceReset: false)
        }
        .onChange(of: lyricsService.currentDocument) { _, _ in
            rebuildDocumentCaches()
        }
        .onChange(of: lyricsService.romanizationEnabled) { _, _ in
            rebuildDocumentCaches()
        }
        .onChange(of: track.id) { _, _ in
            isScrubbing = false
            scrubValue = 0
            isManualScrolling = false
            showingOffsetBar = false
            lastFocalIndex = nil
            waveImpulse = 0
            manualScrollResetTask?.cancel()
            waveReleaseTask?.cancel()
            syncPlayheadClock(forceReset: true)
            rebuildDocumentCaches()
        }
        .onDisappear {
            manualScrollResetTask?.cancel()
            waveReleaseTask?.cancel()
        }
    }

    private func rebuildDocumentCaches() {
        guard let document = lyricsService.currentDocument else {
            cachedDocument = nil
            cachedHasDuet = false
            cachedClustersByLineId = [:]
            cachedRomanizedByLineId = [:]
            return
        }

        cachedDocument = document
        cachedHasDuet = document.lines.contains(where: \.isOppositeAligned)

        var clusters: [Int: [LyricsWordCluster]] = [:]
        if document.syncMode.isSynced {
            clusters.reserveCapacity(document.lines.count)
            for (idx, line) in document.lines.enumerated() {
                if line.hasWordTimings {
                    clusters[line.id] = LyricsMotionEngine.groupWordClusters(line.words)
                } else if line.startTime != nil {
                    let nextStart = (idx + 1 < document.lines.count) ? document.lines[idx + 1].startTime : nil
                    let estimatedWords = LyricsMotionEngine.estimatedSweepWords(
                        for: line,
                        nextLineStartTime: nextStart
                    )
                    if !estimatedWords.isEmpty {
                        clusters[line.id] = LyricsMotionEngine.groupWordClusters(estimatedWords)
                    }
                }
            }
        }
        cachedClustersByLineId = clusters

        if lyricsService.romanizationEnabled {
            var romanized: [Int: String] = [:]
            romanized.reserveCapacity(document.lines.count)
            for line in document.lines {
                if let rom = LyricsRomanizer.romanizeIfNonLatin(line.text) {
                    romanized[line.id] = rom
                }
            }
            cachedRomanizedByLineId = romanized
        } else {
            cachedRomanizedByLineId = [:]
        }
    }

    private func syncPlayheadClock(forceReset: Bool) {
        let now = Date()
        if forceReset {
            playheadClock = LyricsPlayheadClock(
                anchorPlaybackTime: currentTimeSeconds,
                anchorDate: now,
                isPlaying: isPlaying,
                durationSeconds: knownDuration
            )
        } else {
            playheadClock = playheadClock.synced(
                playbackTime: currentTimeSeconds,
                isPlaying: isPlaying,
                durationSeconds: knownDuration,
                now: now
            )
        }
    }

    private func jumpPlayhead(to targetSeconds: Double) {
        let clamped = knownDuration > 0
            ? min(knownDuration, max(0, targetSeconds))
            : max(0, targetSeconds)
        playheadClock = LyricsPlayheadClock(
            anchorPlaybackTime: clamped,
            anchorDate: Date(),
            isPlaying: isPlaying,
            durationSeconds: knownDuration
        )
        onSeek(clamped)
    }

    private func scheduleManualScrollAutoResume() {
        manualScrollResetTask?.cancel()
        manualScrollResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled {
                isManualScrolling = false
            }
        }
    }

    // MARK: - Compact Top Glass Pill & On-Demand Offset Bar

    private var topHeaderPill: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(effectiveTheme.primaryForeground)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Lyrics")

            if !isLandscape {
                ArtworkView(
                    image: artworkImage,
                    remoteURL: remoteArtworkURL,
                    cornerRadius: 17,
                    resolution: .thumbnail
                )
                .frame(width: 34, height: 34)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(effectiveTheme.glassDiscStroke, lineWidth: 0.6))
            }

            VStack(alignment: .leading, spacing: 1) {
                ReChordMarqueeText(
                    text: track.title,
                    font: .subheadline.weight(.bold),
                    color: effectiveTheme.primaryForeground
                )
                Text(track.artist)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(effectiveTheme.secondaryForeground)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hasNonZeroOffset, let doc = lyricsService.currentDocument, doc.syncMode.isSynced {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showingOffsetBar.toggle()
                } label: {
                    Text(formattedOffset)
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(effectiveTheme.isLightMode ? .white : .black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(effectiveTheme.accentForeground, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Lyrics timing offset \(formattedOffset)")
            }

            toolsMenuButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(glassSurfaceBackground(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(effectiveTheme.glassDiscStroke, lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(effectiveTheme.isLightMode ? 0.08 : 0.24), radius: 12, y: 4)
    }

    private var toolsMenuButton: some View {
        Menu {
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
                Label("Animation: \(lyricsService.animationStyle.displayName)", systemImage: "sparkles")
            }
            .accessibilityIdentifier("lyrics_style_picker")

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                lyricsService.romanizationEnabled.toggle()
            } label: {
                if lyricsService.romanizationEnabled {
                    Label("Romanize Lyrics", systemImage: "checkmark")
                } else {
                    Label("Romanize Lyrics", systemImage: "character.book.closed")
                }
            }
            .accessibilityIdentifier("lyrics_romanize_toggle")

            if let doc = lyricsService.currentDocument, doc.syncMode.isSynced {
                Divider()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showingOffsetBar.toggle()
                } label: {
                    let suffix = hasNonZeroOffset ? " (\(formattedOffset))" : ""
                    Label(
                        showingOffsetBar ? "Hide Timing Offset" : "Timing Offset…\(suffix)",
                        systemImage: "timer"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(effectiveTheme.primaryForeground)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .accessibilityLabel("Lyrics Options")
        .accessibilityIdentifier("lyrics_tools_menu")
    }

    private var inlineOffsetStepperBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "timer")
                .font(.caption.weight(.semibold))
                .foregroundStyle(effectiveTheme.secondaryForeground)

            Text("Offset")
                .font(.caption.weight(.semibold))
                .foregroundStyle(effectiveTheme.secondaryForeground)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                lyricsService.adjustOffset(by: -0.1)
            } label: {
                Image(systemName: "minus")
                    .font(.caption.bold())
                    .foregroundStyle(effectiveTheme.primaryForeground)
                    .frame(width: 26, height: 26)
                    .background(effectiveTheme.glassDiscFill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delay lyrics 0.1 seconds")

            Text(formattedOffset)
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(effectiveTheme.primaryForeground)
                .lineLimit(1)
                .frame(minWidth: 42)
                .contentTransition(.numericText())

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                lyricsService.adjustOffset(by: 0.1)
            } label: {
                Image(systemName: "plus")
                    .font(.caption.bold())
                    .foregroundStyle(effectiveTheme.primaryForeground)
                    .frame(width: 26, height: 26)
                    .background(effectiveTheme.glassDiscFill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Advance lyrics 0.1 seconds")

            if hasNonZeroOffset {
                Button("Reset") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    lyricsService.resetOffset()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(effectiveTheme.accentForeground)
                .lineLimit(1)
                .buttonStyle(.plain)
            }

            Button("Done") {
                showingOffsetBar = false
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(effectiveTheme.primaryForeground)
            .lineLimit(1)
            .padding(.leading, 2)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(glassSurfaceBackground(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(effectiveTheme.glassDiscStroke, lineWidth: 0.6)
        )
        .accessibilityIdentifier("lyrics_offset_controls")
    }

    private var resumeAutoscrollPill: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            manualScrollResetTask?.cancel()
            isManualScrolling = false
        } label: {
            Text("Resume Autoscroll")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(effectiveTheme.primaryForeground)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(glassSurfaceBackground(cornerRadius: 22))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(effectiveTheme.glassDiscStroke, lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(effectiveTheme.isLightMode ? 0.10 : 0.34), radius: 14, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Resume lyrics auto-scroll")
        .accessibilityIdentifier("lyrics_resume_autoscroll")
    }

    // MARK: - Main Lyrics Content

    @ViewBuilder
    private func lyricsBody(liveTime: Double) -> some View {
        switch lyricsService.state {
        case .idle, .loading:
            VStack(spacing: 14) {
                Spacer()
                ProgressView()
                    .tint(effectiveTheme.primaryForeground)
                    .scaleEffect(1.2)
                Text("Searching lyrics…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(effectiveTheme.secondaryForeground)
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .notFound:
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "quote.bubble")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(effectiveTheme.secondaryForeground.opacity(0.6))
                Text("No lyrics found")
                    .font(.headline)
                    .foregroundStyle(effectiveTheme.primaryForeground)
                Text("Checked BiniLyrics, LyricsPlus, Deezer, NetEase, LRCLIB, and YouTube Music.")
                    .font(.caption)
                    .foregroundStyle(effectiveTheme.secondaryForeground)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button("Retry") {
                    Task { await lyricsService.load(for: track, forceRefresh: true) }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(effectiveTheme.isLightMode ? .white : .black)
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(effectiveTheme.primaryForeground, in: Capsule())
                .buttonStyle(.plain)
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .loaded(let document):
            lyricsScrollView(document: document, liveTime: liveTime)
        }
    }

    private func lyricsScrollView(document: LyricsDocument, liveTime: Double) -> some View {
        let userOffset = lyricsService.currentOffsetSeconds
        let effectiveTime = liveTime + document.offsetSeconds + userOffset
        let activeIndices = document.activeLineIndices(at: liveTime, userOffsetSeconds: userOffset)
        let focalIdx = document.focalLineIndex(
            at: liveTime,
            userOffsetSeconds: userOffset,
            lookaheadSeconds: LyricsMotionEngine.defaultPreScrollLookaheadSeconds
        )
        let interlude = LyricsMotionEngine.interludeState(
            in: document,
            at: liveTime,
            userOffsetSeconds: userOffset
        )
        let interludeKey: Int = interlude.map { $0.anchorAfterLineIndex ?? -1 } ?? -2
        let hasDuet = cachedHasDuet
        let focalAnchor = UnitPoint(x: 0.5, y: 0.38)

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: document.syncMode.isSynced ? (isLandscape ? 16 : 22) : 14) {
                    Color.clear.frame(height: isLandscape ? 16 : 36)

                    // Intro breathing 3-dot interlude before line 0
                    if let interlude, interlude.anchorAfterLineIndex == nil {
                        let introAlignment: HorizontalAlignment = (document.lines.first?.isOppositeAligned == true)
                            ? .trailing
                            : .leading
                        InstrumentalInterludeView(
                            interlude: interlude,
                            alignment: introAlignment,
                            tint: effectiveTheme.primaryForeground,
                            reduceAnimation: effectiveReduceAnimation
                        )
                        .id("lyrics_intro_interlude")
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }

                    ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                        VStack(alignment: line.isOppositeAligned ? .trailing : .leading, spacing: 14) {
                            lyricLineRow(
                                document: document,
                                line: line,
                                index: index,
                                focalIndex: focalIdx,
                                isActive: interlude == nil && activeIndices.contains(index),
                                effectiveTime: effectiveTime,
                                hasDuet: hasDuet
                            )

                            if let interlude, interlude.anchorAfterLineIndex == index {
                                let nextTrailing = (index + 1 < document.lines.count)
                                    ? document.lines[index + 1].isOppositeAligned
                                    : line.isOppositeAligned
                                InstrumentalInterludeView(
                                    interlude: interlude,
                                    alignment: nextTrailing ? .trailing : .leading,
                                    tint: effectiveTheme.primaryForeground,
                                    reduceAnimation: effectiveReduceAnimation
                                )
                                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                            }
                        }
                        .id(line.id)
                    }

                    // Required provider attribution footer
                    Text("source: \(document.provider)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(effectiveTheme.secondaryForeground.opacity(0.75))
                        .padding(.top, 18)
                        .padding(.bottom, isLandscape ? 44 : 96)
                        .accessibilityIdentifier("lyrics_source_footer")
                }
                .padding(.horizontal, isLandscape ? 20 : 24)
                .animation(
                    effectiveReduceAnimation ? nil : .easeInOut(duration: 0.28),
                    value: interludeKey
                )
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.05),
                        .init(color: .black, location: 0.87),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { _ in
                        guard document.syncMode.isSynced else { return }
                        if !isManualScrolling {
                            isManualScrolling = true
                            waveReleaseTask?.cancel()
                            waveImpulse = 0
                        }
                        // Also arm the inactivity timer here so iOS 17 UIScrollView gesture
                        // cancellation mid-drag never strands the user in manual-scroll mode.
                        scheduleManualScrollAutoResume()
                    }
                    .onEnded { _ in
                        guard document.syncMode.isSynced else { return }
                        scheduleManualScrollAutoResume()
                    }
            )
            .onAppear {
                lastFocalIndex = focalIdx
                if let focalIdx, document.lines.indices.contains(focalIdx) {
                    proxy.scrollTo(document.lines[focalIdx].id, anchor: focalAnchor)
                } else if interlude?.anchorAfterLineIndex == nil {
                    proxy.scrollTo("lyrics_intro_interlude", anchor: .top)
                }
            }
            .onChange(of: focalIdx) { _, newIdx in
                let previous = lastFocalIndex
                lastFocalIndex = newIdx
                guard !isManualScrolling else { return }

                if let newIdx, document.lines.indices.contains(newIdx) {
                    let targetId = document.lines[newIdx].id
                    if effectiveReduceAnimation {
                        proxy.scrollTo(targetId, anchor: focalAnchor)
                    } else {
                        triggerWaveCascadeIfAdvancing(from: previous, to: newIdx)
                        withAnimation(.spring(response: 0.52, dampingFraction: 0.88)) {
                            proxy.scrollTo(targetId, anchor: focalAnchor)
                        }
                    }
                } else if previous != nil {
                    // Returned to intro (e.g. seek to 0 or Repeat-One restart)
                    let scrollToIntro = {
                        if interlude?.anchorAfterLineIndex == nil {
                            proxy.scrollTo("lyrics_intro_interlude", anchor: .top)
                        } else if let firstId = document.lines.first?.id {
                            proxy.scrollTo(firstId, anchor: focalAnchor)
                        }
                    }
                    if effectiveReduceAnimation {
                        scrollToIntro()
                    } else {
                        withAnimation(.spring(response: 0.52, dampingFraction: 0.88)) {
                            scrollToIntro()
                        }
                    }
                }
            }
            .onChange(of: isManualScrolling) { _, manual in
                guard !manual else { return }
                let scrollToTarget = {
                    if let focalIdx, document.lines.indices.contains(focalIdx) {
                        proxy.scrollTo(document.lines[focalIdx].id, anchor: focalAnchor)
                    } else if interlude?.anchorAfterLineIndex == nil {
                        proxy.scrollTo("lyrics_intro_interlude", anchor: .top)
                    } else if let firstId = document.lines.first?.id {
                        proxy.scrollTo(firstId, anchor: focalAnchor)
                    }
                }
                if effectiveReduceAnimation {
                    scrollToTarget()
                } else {
                    withAnimation(.spring(response: 0.52, dampingFraction: 0.88)) {
                        scrollToTarget()
                    }
                }
            }
        }
        .id(track.id)
    }

    private func triggerWaveCascadeIfAdvancing(from previous: Int?, to next: Int) {
        let style = lyricsService.animationStyle
        guard !effectiveReduceAnimation,
              style == .motion || style == .wave,
              let previous,
              next > previous,
              next - previous <= 2
        else {
            return
        }

        // Prime lower lines with a brief downward lag without animation, then release after
        // one display frame (~16 ms) so SwiftUI does not coalesce 0 -> 1 -> 0 into a no-op.
        waveReleaseTask?.cancel()
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            waveImpulse = 1.0
        }
        waveReleaseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            waveImpulse = 0.0
        }
    }

    @ViewBuilder
    private func lyricLineRow(
        document: LyricsDocument,
        line: LyricsLine,
        index: Int,
        focalIndex: Int?,
        isActive: Bool,
        effectiveTime: Double,
        hasDuet: Bool
    ) -> some View {
        let isSynced = document.syncMode.isSynced
        let visual = LyricsMotionEngine.lineVisualState(
            style: lyricsService.animationStyle,
            lineIndex: index,
            focalIndex: focalIndex,
            isActive: isActive,
            isBackground: line.isBackground,
            isManualScrolling: isManualScrolling,
            isSynced: isSynced,
            reduceAnimation: effectiveReduceAnimation,
            reduceBlur: reduceBlur
        )

        let fontSize = isLandscape ? max(18, visual.baseFontSize - 4) : visual.baseFontSize
        let isTrailing = line.isOppositeAligned
        let style: LyricsAnimationStyle = effectiveReduceAnimation ? .plain : lyricsService.animationStyle

        let liftOffsetY: CGFloat = {
            guard isSynced, !effectiveReduceAnimation else { return 0 }
            switch style {
            case .lift:
                return isActive ? -4 : 0
            case .wave:
                let dist = focalIndex.map { abs(index - $0) } ?? 0
                return isActive ? -3 : (dist == 1 ? -1 : 0)
            case .motion, .plain:
                return 0
            }
        }()

        let xOffset: CGFloat = {
            guard isSynced, !effectiveReduceAnimation, style == .wave else { return 0 }
            return isActive ? (isTrailing ? -4 : 4) : 0
        }()

        let cacheMatchesDocument = (cachedDocument == document)
        let romanized = (lyricsService.romanizationEnabled && cacheMatchesDocument)
            ? cachedRomanizedByLineId[line.id]
            : (lyricsService.romanizationEnabled ? LyricsRomanizer.romanizeIfNonLatin(line.text) : nil)
        let stackAlignment: HorizontalAlignment = isTrailing ? .trailing : .leading
        let frameAlignment: Alignment = isTrailing ? .trailing : .leading
        let scaleAnchor: UnitPoint = isTrailing ? .trailing : .leading
        let duetInset: CGFloat = hasDuet ? (isLandscape ? 28 : 42) : 0

        let lineClusters: [LyricsWordCluster]? = {
            guard isSynced else { return nil }
            if cacheMatchesDocument, let cached = cachedClustersByLineId[line.id], !cached.isEmpty {
                return cached
            }
            if line.hasWordTimings {
                return LyricsMotionEngine.groupWordClusters(line.words)
            }
            if line.startTime != nil {
                let nextStart = (index + 1 < document.lines.count) ? document.lines[index + 1].startTime : nil
                let fallbackWords = LyricsMotionEngine.estimatedSweepWords(for: line, nextLineStartTime: nextStart)
                return fallbackWords.isEmpty ? nil : LyricsMotionEngine.groupWordClusters(fallbackWords)
            }
            return nil
        }()
        let isEstimatedLine = !line.hasWordTimings

        let content = VStack(alignment: stackAlignment, spacing: 5) {
            if let lineClusters, !lineClusters.isEmpty {
                KaraokeLineTextView(
                    line: line,
                    precomputedClusters: lineClusters,
                    isActiveLine: isActive,
                    effectiveTime: effectiveTime,
                    fontSize: fontSize,
                    primaryColor: effectiveTheme.primaryForeground,
                    glowTint: effectiveTheme.isLightMode ? effectiveTheme.accentForeground : .white,
                    reduceAnimation: effectiveReduceAnimation,
                    isEstimated: isEstimatedLine
                )
                .transaction { $0.animation = nil }
            } else {
                Text(line.text)
                    .font(.system(size: fontSize, weight: line.isBackground ? .bold : .heavy))
                    .foregroundStyle(effectiveTheme.primaryForeground)
                    .lineSpacing(isSynced ? 6 : 5)
            }

            if let romanized {
                Text(romanized)
                    .font(.system(size: isLandscape ? 16 : 19, weight: .bold))
                    .foregroundStyle(effectiveTheme.primaryForeground.opacity(0.84))
                    .lineSpacing(4)
            }
        }
        .multilineTextAlignment(isTrailing ? .trailing : .leading)
        .padding(.leading, isTrailing ? duetInset : 0)
        .padding(.trailing, isTrailing ? 0 : duetInset)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .opacity(visual.opacity)
        .scaleEffect(visual.scale, anchor: scaleAnchor)
        .offset(x: xOffset, y: liftOffsetY)
        .blur(radius: visual.blurRadius)
        .animation(
            effectiveReduceAnimation ? nil : .easeOut(duration: 0.22),
            value: isManualScrolling
        )
        .animation(
            effectiveReduceAnimation ? nil : .spring(response: 0.44, dampingFraction: 0.86),
            value: isActive
        )
        .animation(
            effectiveReduceAnimation ? nil : .spring(response: 0.46, dampingFraction: 0.86),
            value: focalIndex
        )
        // Staggered wave catch-up offset with per-line cascade delay
        .offset(y: effectiveReduceAnimation ? 0 : waveImpulse * visual.waveOffsetPoints)
        .animation(
            effectiveReduceAnimation
                ? nil
                : .spring(response: 0.48, dampingFraction: 0.82).delay(visual.cascadeDelaySeconds),
            value: waveImpulse
        )

        if let start = line.startTime {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                manualScrollResetTask?.cancel()
                isManualScrolling = false
                let target = max(0, start - document.offsetSeconds - lyricsService.currentOffsetSeconds)
                jumpPlayhead(to: target)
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

    // MARK: - Floating Bottom Glass Dock (Portrait & Compact Landscape)

    @ViewBuilder
    private func bottomGlassDock(displayedTime: Double) -> some View {
        if isLandscape {
            compactLandscapeDock(displayedTime: displayedTime)
        } else {
            portraitGlassDock(displayedTime: displayedTime)
        }
    }

    private func portraitGlassDock(displayedTime: Double) -> some View {
        let sliderMax = sliderUpperBound(for: displayedTime)
        let displayedDuration = knownDuration > 0 ? knownDuration : sliderMax

        return VStack(spacing: 10) {
            VStack(spacing: 4) {
                ReChordThinSlider(
                    value: Binding(
                        get: { displayedTime },
                        set: { scrubValue = $0 }
                    ),
                    in: 0...sliderMax,
                    idleHeight: 5,
                    activeHeight: 9,
                    tint: effectiveTheme.primaryForeground,
                    accessibilityLabel: "Playback Position",
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            manualScrollResetTask?.cancel()
                            isManualScrolling = false
                            jumpPlayhead(to: scrubValue)
                        } else {
                            scrubValue = displayedTime
                        }
                    }
                )
                .accessibilityIdentifier("lyrics_scrubber")

                HStack {
                    Text(TimeFormatting.mmss(displayedTime))
                        .contentTransition(.numericText(countsDown: false))
                        .animation(
                            effectiveReduceAnimation ? nil : .easeInOut(duration: 0.22),
                            value: Int(displayedTime)
                        )
                    Spacer()
                    Text(TimeFormatting.mmss(displayedDuration))
                }
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(effectiveTheme.secondaryForeground)
            }

            HStack(spacing: 0) {
                Button(action: onClose) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(effectiveTheme.accentForeground)
                        .frame(width: 40, height: 40)
                        .background(effectiveTheme.glassDiscFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Lyrics")

                Spacer()

                SkipConveyorButton(
                    isForward: false,
                    tint: effectiveTheme.primaryForeground,
                    iconSize: 22,
                    action: onPrevious
                )

                circularPlayPauseButton(diameter: 54, iconSize: 23)
                    .padding(.horizontal, 14)

                SkipConveyorButton(
                    isForward: true,
                    tint: effectiveTheme.primaryForeground,
                    iconSize: 22,
                    action: onNext
                )

                Spacer()

                Button(action: onOpenQueue) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(effectiveTheme.primaryForeground.opacity(0.88))
                        .frame(width: 40, height: 40)
                        .background(effectiveTheme.glassDiscFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Queue")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background(glassSurfaceBackground(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(effectiveTheme.glassDiscStroke, lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(effectiveTheme.isLightMode ? 0.10 : 0.30), radius: 16, y: 6)
    }

    private func compactLandscapeDock(displayedTime: Double) -> some View {
        let sliderMax = sliderUpperBound(for: displayedTime)
        let displayedDuration = knownDuration > 0 ? knownDuration : sliderMax

        return HStack(spacing: 10) {
            Button(action: onPrevious) {
                Image(systemName: "backward.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(effectiveTheme.primaryForeground)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Previous Track")

            circularPlayPauseButton(diameter: 34, iconSize: 15)

            Button(action: onNext) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(effectiveTheme.primaryForeground)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next Track")

            Text(TimeFormatting.mmss(displayedTime))
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(effectiveTheme.secondaryForeground)
                .contentTransition(.numericText(countsDown: false))
                .animation(
                    effectiveReduceAnimation ? nil : .easeInOut(duration: 0.22),
                    value: Int(displayedTime)
                )
                .frame(minWidth: 34, alignment: .trailing)

            ReChordThinSlider(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubValue = $0 }
                ),
                in: 0...sliderMax,
                idleHeight: 4,
                activeHeight: 8,
                tint: effectiveTheme.primaryForeground,
                accessibilityLabel: "Playback Position",
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        manualScrollResetTask?.cancel()
                        isManualScrolling = false
                        jumpPlayhead(to: scrubValue)
                    } else {
                        scrubValue = displayedTime
                    }
                }
            )
            .accessibilityIdentifier("lyrics_scrubber")

            Text(TimeFormatting.mmss(displayedDuration))
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(effectiveTheme.secondaryForeground)
                .frame(minWidth: 34, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(glassSurfaceBackground(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(effectiveTheme.glassDiscStroke, lineWidth: 0.7)
        )
    }

    private func circularPlayPauseButton(diameter: CGFloat, iconSize: CGFloat) -> some View {
        let iconTint: Color = effectiveTheme.isLightMode ? .white : .black
        return Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onTogglePlayPause()
        } label: {
            ZStack {
                Circle()
                    .fill(effectiveTheme.primaryForeground)
                    .frame(width: diameter, height: diameter)
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 3)

                Image(systemName: "play.fill")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(iconTint)
                    .opacity(isPlaying ? 0 : 1)
                    .scaleEffect(isPlaying ? 0.55 : 1.0)
                    .offset(x: 1)

                Image(systemName: "pause.fill")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(iconTint)
                    .opacity(isPlaying ? 1 : 0)
                    .scaleEffect(isPlaying ? 1.0 : 0.55)
            }
            .animation(
                effectiveReduceAnimation ? nil : .spring(response: 0.30, dampingFraction: 0.68),
                value: isPlaying
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }

    @ViewBuilder
    private func glassSurfaceBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceBlur {
            shape.fill(effectiveTheme.isLightMode ? Color.white.opacity(0.92) : Color.black.opacity(0.76))
        } else if effectiveTheme.isLightMode {
            shape
                .fill(.regularMaterial)
                .overlay(shape.fill(effectiveTheme.glassDiscFill.opacity(0.45)))
        } else {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(0.28)))
        }
    }
}

// MARK: - Previews

private enum PreviewLyricsFixtures {
    static let sampleTrack = Track(
        relativePath: "ytm://preview",
        fileName: "preview.m4a",
        format: .m4a,
        title: "Just the Way You Are",
        artist: "Bruno Mars",
        album: "Doo-Wops & Hooligans",
        durationSeconds: 220,
        youtubeVideoId: "preview"
    )

    static let wordSyncedDoc = LyricsDocument(
        provider: "BiniLyrics",
        syncMode: .wordSynced,
        lines: [
            LyricsLine(
                id: 0,
                startTime: 6.0,
                endTime: 9.5,
                text: "Oh, oh-oh-oh",
                words: [
                    LyricsWord(id: 0, startTime: 6.0, endTime: 7.4, text: "Oh, "),
                    LyricsWord(id: 1, startTime: 7.4, endTime: 8.1, text: "oh-"),
                    LyricsWord(id: 2, startTime: 8.1, endTime: 8.8, text: "oh-"),
                    LyricsWord(id: 3, startTime: 8.8, endTime: 9.5, text: "oh"),
                ],
                isBackground: true,
                isOppositeAligned: true
            ),
            LyricsLine(
                id: 1,
                startTime: 10.0,
                endTime: 14.5,
                text: "Oh, her eyes, her eyes make the stars look like they're not shinin'",
                words: [
                    LyricsWord(id: 0, startTime: 10.0, endTime: 10.5, text: "Oh, "),
                    LyricsWord(id: 1, startTime: 10.5, endTime: 10.9, text: "her "),
                    LyricsWord(id: 2, startTime: 10.9, endTime: 11.4, text: "eyes, "),
                    LyricsWord(id: 3, startTime: 11.4, endTime: 11.8, text: "her "),
                    LyricsWord(id: 4, startTime: 11.8, endTime: 12.2, text: "eyes "),
                    LyricsWord(id: 5, startTime: 12.2, endTime: 12.6, text: "make "),
                    LyricsWord(id: 6, startTime: 12.6, endTime: 12.9, text: "the "),
                    LyricsWord(id: 7, startTime: 12.9, endTime: 13.3, text: "stars "),
                    LyricsWord(id: 8, startTime: 13.3, endTime: 13.6, text: "look "),
                    LyricsWord(id: 9, startTime: 13.6, endTime: 13.9, text: "like "),
                    LyricsWord(id: 10, startTime: 13.9, endTime: 14.1, text: "they're "),
                    LyricsWord(id: 11, startTime: 14.1, endTime: 14.3, text: "not "),
                    LyricsWord(id: 12, startTime: 14.3, endTime: 14.4, text: "shi"),
                    LyricsWord(id: 13, startTime: 14.4, endTime: 14.5, text: "nin'"),
                ]
            ),
            LyricsLine(
                id: 2,
                startTime: 15.0,
                endTime: 19.0,
                text: "Her hair, her hair falls perfectly without her tryin'"
            ),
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
        currentTimeSeconds: 13.1,
        durationSeconds: 220,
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
        durationSeconds: 256,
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
        durationSeconds: 220,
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
        durationSeconds: 220,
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
