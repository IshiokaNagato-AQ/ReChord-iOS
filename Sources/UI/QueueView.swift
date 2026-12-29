// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Unified Queue screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/PlayerQueue.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/QueueSwipeRow.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/QueueSelection.kt
//   - app/src/main/java/com/music/bitchord/ui/components/QueueActionNotice.kt

import SwiftUI
import UIKit

/// Unified Android-parity Queue screen used from both Mini-Player and Now Playing.
struct QueueView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    var preferences: QueuePreferencesStore = .shared
    var accentColor: Color? = nil
    var usesEmbeddedBackdrop: Bool = false
    var initialSelectionMode: Bool = false
    var onOpenLyrics: () -> Void = {}
    var onOpenAudioPipeline: () -> Void = {}
    var onDismissQueue: () -> Void = {}

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.rechordReduceBlur) private var reduceBlur
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var showHistory = false
    @State private var selection = QueueSelectionState()
    @State private var undoSnapshot: QueueUndoSnapshot?
    @State private var undoDismissTask: Task<Void, Never>?
    @State private var draggingOffset: Int?
    @State private var dragTranslationY: CGFloat = 0

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    private var effectiveAccent: Color {
        accentColor ?? (usesEmbeddedBackdrop ? .white : palette.primary)
    }

    private var foregroundPrimary: Color {
        usesEmbeddedBackdrop ? .white : palette.onSurface
    }

    private var foregroundSecondary: Color {
        usesEmbeddedBackdrop ? .white.opacity(0.68) : palette.onSurfaceVariant
    }

    private var glassFill: Color {
        usesEmbeddedBackdrop ? .white.opacity(0.14) : palette.surfaceContainerHigh
    }

    private var sectionPlan: QueueSectionPlan {
        QueueSectionPlan.build(
            queue: playback.queue,
            userQueuedIds: preferences.userQueuedTrackIds,
            autoplayEnabled: preferences.autoplayEnabled,
            contextTitle: preferences.activeSourceName,
            autoAddedTrackIds: playback.autoAddedTrackIds
        )
    }

    private var allUpcomingQueueIndices: [Int] {
        (sectionPlan.nextInQueue + sectionPlan.nextFromContext + sectionPlan.autoPlay).map(\.queueIndex)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if !usesEmbeddedBackdrop {
                palette.background.ignoresSafeArea()
            }

            VStack(spacing: 0) {
                headerBar

                if playback.queue.activeTracks.isEmpty {
                    emptyQueueState
                } else {
                    queueScrollList
                }

                if selection.isSelecting {
                    bulkSelectionActionBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let current = playback.currentTrack {
                    bottomTransportDock(track: current)
                }
            }

            if let snapshot = undoSnapshot {
                undoToastBanner(snapshot: snapshot)
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.bottom, selection.isSelecting ? 86 : 254)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(disableMotion ? nil : .spring(response: 0.30, dampingFraction: 0.78), value: selection.isSelecting)
        .animation(disableMotion ? nil : .spring(response: 0.28, dampingFraction: 0.80), value: undoSnapshot?.id)
        .onAppear {
            if initialSelectionMode && !selection.isSelecting {
                selection.enter()
            }
        }
        .onDisappear {
            undoDismissTask?.cancel()
        }
    }

    // MARK: - Header (`Queue` | `Familiar / Discovery` | `Select`)

    private var headerBar: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(foregroundPrimary.opacity(0.42))
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .onTapGesture {
                    onDismissQueue()
                }
                .accessibilityLabel("Close Queue")

            HStack(spacing: 10) {
                Text("Queue")
                    .rechordTypography(ReChordTypography.titleLarge)
                    .foregroundStyle(foregroundPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                autoplayModeHeaderPill

                Spacer(minLength: 4)

                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    selection.toggleSelectionMode()
                } label: {
                    Text(selection.isSelecting ? "Done" : "Select")
                        .rechordTypography(ReChordTypography.bodyMedium)
                        .fontWeight(.semibold)
                        .foregroundStyle(selection.isSelecting ? effectiveAccent : foregroundPrimary.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            selection.isSelecting ? effectiveAccent.opacity(0.18) : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("queue_select_toggle")
            }
            .padding(.horizontal, ReChordSpacing.pageGutter)
            .padding(.bottom, 8)
        }
    }

    private var autoplayModeHeaderPill: some View {
        HStack(spacing: 2) {
            ForEach(AutoplayMode.allCases) { mode in
                let isSelected = preferences.autoplayMode == mode
                Button {
                    guard preferences.autoplayMode != mode else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    if disableMotion {
                        preferences.autoplayMode = mode
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.76)) {
                            preferences.autoplayMode = mode
                        }
                    }
                    playback.handleAutoplayModeChanged(mode.rawValue)
                } label: {
                    Text(mode.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSelected ? (usesEmbeddedBackdrop ? .black : palette.onPrimary) : foregroundPrimary.opacity(0.75))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background {
                            if isSelected {
                                Capsule().fill(effectiveAccent)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(glassFill, in: Capsule())
        .overlay(Capsule().strokeBorder(foregroundPrimary.opacity(0.12), lineWidth: 0.5))
    }

    // MARK: - Scrollable Sectioned Queue List

    private var queueScrollList: some View {
        let plan = sectionPlan

        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 6) {
                // 1. Previously played (collapsible history toggle)
                if !plan.previouslyPlayed.isEmpty {
                    previouslyPlayedSection(items: plan.previouslyPlayed)
                }

                // 2. Next in queue (user-added)
                if !plan.nextInQueue.isEmpty {
                    sectionHeader(
                        title: "Next in queue",
                        subtitle: "\(plan.nextInQueue.count) added",
                        icon: nil
                    )
                    ForEach(plan.nextInQueue) { item in
                        upcomingRow(item: item)
                    }
                }

                // 3. Next from <Source>
                if !plan.nextFromContext.isEmpty {
                    sectionHeader(
                        title: "Next from \(plan.contextTitle)",
                        subtitle: "\(plan.nextFromContext.count) tracks",
                        icon: nil
                    )
                    ForEach(plan.nextFromContext) { item in
                        upcomingRow(item: item)
                    }
                }

                // 4. Repeat / AutoPlay status
                if playback.queue.repeatMode != .off && plan.nextInQueue.isEmpty && plan.nextFromContext.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: playback.queue.repeatMode.systemImage)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(effectiveAccent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(playback.queue.repeatMode == .one ? "Repeating Current Song" : "Repeating \(plan.contextTitle)")
                                .rechordTypography(ReChordTypography.titleMedium)
                                .foregroundStyle(foregroundPrimary)
                            Text(playback.queue.repeatMode == .one
                                 ? "Will replay this song when it ends"
                                 : "Will loop back to the first song (\(playback.queue.activeTracks.count) tracks)")
                                .rechordTypography(ReChordTypography.labelMedium)
                                .foregroundStyle(foregroundSecondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("queue_repeat_status")
                }

                if preferences.autoplayEnabled {
                    autoPlayHeader(count: plan.autoPlay.count)
                    if plan.autoPlay.isEmpty && plan.nextInQueue.isEmpty && plan.nextFromContext.isEmpty && playback.queue.repeatMode == .off {
                        Text("Play an online track or enable Repeat to keep the music going.")
                            .rechordTypography(ReChordTypography.bodyMedium)
                            .foregroundStyle(foregroundSecondary)
                            .padding(.horizontal, ReChordSpacing.pageGutter)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(plan.autoPlay) { item in
                            upcomingRow(item: item)
                        }
                    }
                }

                Color.clear.frame(height: 24)
            }
            .padding(.top, 8)
        }
        .mask(
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 28)
            }
        )
    }

    private func previouslyPlayedSection(items: [QueueRowItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                if disableMotion {
                    showHistory.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showHistory.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(foregroundSecondary)
                    Text("Previously played")
                        .rechordTypography(ReChordTypography.titleMedium)
                        .foregroundStyle(foregroundPrimary)
                    Text("(\(items.count))")
                        .rechordTypography(ReChordTypography.labelMedium)
                        .foregroundStyle(foregroundSecondary)
                    Spacer()
                    Image(systemName: showHistory ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(foregroundSecondary)
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("queue_history_toggle")

            if showHistory {
                ForEach(items) { item in
                    Button {
                        playback.playTrackAtQueueIndex(item.queueIndex)
                    } label: {
                        queueRowContent(item: item, showDragHandle: false)
                            .opacity(0.74)
                    }
                    .buttonStyle(.plain)
                    .trackContextMenu(
                        track: item.track,
                        playback: playback,
                        preferences: preferences
                    )
                }
            }
        }
    }

    private func sectionHeader(title: String, subtitle: String?, icon: String?) -> some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(foregroundPrimary.opacity(0.88))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(foregroundPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .rechordTypography(ReChordTypography.labelMedium)
                        .foregroundStyle(foregroundSecondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func autoPlayHeader(count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "infinity")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(effectiveAccent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("AutoPlay")
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(foregroundPrimary)
                Text(preferences.autoplayMode.subtitle)
                    .rechordTypography(ReChordTypography.labelMedium)
                    .foregroundStyle(foregroundSecondary)
            }
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .rechordTypography(ReChordTypography.labelMedium)
                    .foregroundStyle(foregroundSecondary)
            }
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .accessibilityIdentifier("queue_autoplay_section")
    }

    // MARK: - Queue Row with 45% Swipe & Drag-to-Reorder

    @ViewBuilder
    private func upcomingRow(item: QueueRowItem) -> some View {
        let isDragging = draggingOffset != nil && draggingOffset == item.upNextOffset

        QueueSwipeRow(
            isEnabled: !selection.isSelecting && draggingOffset == nil,
            destructiveColor: palette.destructiveRed,
            accentColor: effectiveAccent,
            reduceAnimation: disableMotion,
            onSwipeRemove: {
                removeSingleItem(item)
            },
            onSwipeAddToQueue: {
                addItemToNextInQueue(item)
            }
        ) {
            queueRowContent(item: item, showDragHandle: !selection.isSelecting)
                .background(isDragging ? glassFill.opacity(0.75) : Color.clear)
                .contentShape(Rectangle())
                .onTapGesture {
                    if selection.isSelecting {
                        UISelectionFeedbackGenerator().selectionChanged()
                        selection.toggle(queueIndex: item.queueIndex)
                    } else {
                        playback.playTrackAtQueueIndex(item.queueIndex)
                    }
                }
        }
        .trackContextMenu(
            track: item.track,
            playback: playback,
            preferences: preferences,
            onRemoveFromQueue: {
                removeSingleItem(item)
            }
        )
        .offset(y: isDragging ? dragTranslationY : 0)
        .zIndex(isDragging ? 2 : 0)
        .accessibilityIdentifier("queue_row_\(item.upNextOffset ?? item.queueIndex)")
    }

    private func queueRowContent(item: QueueRowItem, showDragHandle: Bool) -> some View {
        let isSelected = selection.selectedQueueIndices.contains(item.queueIndex)

        return HStack(spacing: 12) {
            if selection.isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSelected ? effectiveAccent : foregroundSecondary)
                    .frame(width: 24)
            }

            ArtworkView(
                image: libraryStore.artworkImage(for: item.track.artworkFileName),
                remoteURL: item.track.remoteArtworkURL,
                cornerRadius: ReChordRadius.queueThumb,
                resolution: .thumbnail
            )
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.track.title)
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(foregroundPrimary)
                    .lineLimit(1)
                Text(item.track.artist)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(foregroundSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if showDragHandle, let upNextOffset = item.upNextOffset {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(foregroundSecondary.opacity(0.85))
                    .frame(width: 34, height: 44)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                if draggingOffset == nil {
                                    draggingOffset = upNextOffset
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                                dragTranslationY = value.translation.height
                            }
                            .onEnded { value in
                                let rowHeight: CGFloat = 60
                                let deltaSteps = Int((value.translation.height / rowHeight).rounded())
                                let maxIndex = max(0, playback.queue.upNextTracks.count - 1)
                                let target = max(0, min(maxIndex, upNextOffset + deltaSteps))
                                if target != upNextOffset {
                                    if disableMotion {
                                        PlaybackQueueSync.moveUpNext(on: playback, from: upNextOffset, to: target)
                                    } else {
                                        withAnimation(.easeInOut(duration: 0.20)) {
                                            PlaybackQueueSync.moveUpNext(on: playback, from: upNextOffset, to: target)
                                        }
                                    }
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                                draggingOffset = nil
                                dragTranslationY = 0
                            }
                    )
                    .accessibilityLabel("Reorder \(item.track.title)")
                    .accessibilityIdentifier("queue_drag_handle_\(upNextOffset)")
            }
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .padding(.vertical, 6)
    }

    // MARK: - Actions & Undo Toast

    private func removeSingleItem(_ item: QueueRowItem) {
        guard let snapshot = PlaybackQueueSync.removeQueueIndices(
            [item.queueIndex],
            on: playback,
            preferences: preferences,
            message: "Removed \"\(item.track.title)\""
        ) else { return }
        showUndo(snapshot)
    }

    private func addItemToNextInQueue(_ item: QueueRowItem) {
        let snapshot = QueueUndoSnapshot(
            message: "Added \"\(item.track.title)\" to queue",
            previousUpNext: playback.queue.upNextTracks,
            previousUserQueuedIds: preferences.userQueuedTrackIds
        )
        let duplicate = Track(
            id: UUID(),
            bookmarkData: item.track.bookmarkData,
            folderBookmarkId: item.track.folderBookmarkId,
            relativePath: item.track.relativePath,
            fileName: item.track.fileName,
            format: item.track.format,
            title: item.track.title,
            artist: item.track.artist,
            album: item.track.album,
            albumArtist: item.track.albumArtist,
            trackNumber: item.track.trackNumber,
            discNumber: item.track.discNumber,
            year: item.track.year,
            genre: item.track.genre,
            durationSeconds: item.track.durationSeconds,
            sampleRateHz: item.track.sampleRateHz,
            bitDepth: item.track.bitDepth,
            channels: item.track.channels,
            bitrateKbps: item.track.bitrateKbps,
            artworkFileName: item.track.artworkFileName,
            artworkURLString: item.track.artworkURLString,
            youtubeVideoId: item.track.youtubeVideoId,
            replayGain: item.track.replayGain,
            gapless: item.track.gapless,
            embeddedLyrics: item.track.embeddedLyrics,
            dateAdded: item.track.dateAdded
        )
        preferences.userQueuedTrackIds.insert(duplicate.id)
        playback.enqueueNext(duplicate)
        showUndo(snapshot)
    }

    private func showUndo(_ snapshot: QueueUndoSnapshot) {
        undoDismissTask?.cancel()
        undoSnapshot = snapshot
        undoDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if !Task.isCancelled && undoSnapshot?.id == snapshot.id {
                undoSnapshot = nil
            }
        }
    }

    private func undoToastBanner(snapshot: QueueUndoSnapshot) -> some View {
        HStack(spacing: 12) {
            Text(snapshot.message)
                .rechordTypography(ReChordTypography.bodyMedium)
                .foregroundStyle(palette.onSurface)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                undoDismissTask?.cancel()
                PlaybackQueueSync.restore(snapshot: snapshot, on: playback, preferences: preferences)
                undoSnapshot = nil
            } label: {
                Text("Undo")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(palette.onPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(palette.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("queue_undo_button")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .rechordGlassCapsule()
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }

    // MARK: - Bulk Selection Bar

    private var bulkSelectionActionBar: some View {
        let count = selection.count
        let allIndices = allUpcomingQueueIndices
        let allSelected = !allIndices.isEmpty && count == allIndices.count

        return VStack(spacing: 10) {
            HStack {
                Text(count == 0 ? "Select tracks" : "\(count) selected")
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(foregroundPrimary)
                Spacer()
                Button(allSelected ? "Clear All" : "Select All") {
                    UISelectionFeedbackGenerator().selectionChanged()
                    if allSelected {
                        selection.clearSelection()
                    } else {
                        selection.selectAll(indices: allIndices)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(effectiveAccent)
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Button {
                    let sortedIndices = selection.selectedQueueIndices.sorted()
                    let chosenTracks = sortedIndices.compactMap { idx -> Track? in
                        guard playback.queue.activeTracks.indices.contains(idx) else { return nil }
                        return playback.queue.activeTracks[idx]
                    }
                    guard !chosenTracks.isEmpty else { return }
                    let snapshot = QueueUndoSnapshot(
                        message: "Moved \(chosenTracks.count) track\(chosenTracks.count == 1 ? "" : "s") to Play Next",
                        previousUpNext: playback.queue.upNextTracks,
                        previousUserQueuedIds: preferences.userQueuedTrackIds
                    )
                    // Move selected upcoming tracks to Play Next without leaving duplicates behind.
                    if let currentIndex = playback.queue.currentIndex {
                        for idx in sortedIndices.reversed() where idx > currentIndex {
                            playback.removeFromQueue(at: idx)
                        }
                    }
                    for track in chosenTracks.reversed() {
                        preferences.userQueuedTrackIds.insert(track.id)
                        playback.enqueueNext(track)
                    }
                    selection.exit()
                    showUndo(snapshot)
                } label: {
                    Label("Play Next", systemImage: "text.insert")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(foregroundPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(glassFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
                .opacity(count == 0 ? 0.45 : 1.0)

                Button {
                    let label = "Removed \(count) track\(count == 1 ? "" : "s")"
                    if let snapshot = PlaybackQueueSync.removeQueueIndices(
                        selection.selectedQueueIndices,
                        on: playback,
                        preferences: preferences,
                        message: label
                    ) {
                        selection.exit()
                        showUndo(snapshot)
                    }
                } label: {
                    Label("Remove", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(palette.destructiveRed, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
                .opacity(count == 0 ? 0.45 : 1.0)
                .accessibilityIdentifier("queue_bulk_remove_button")
            }
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .background(usesEmbeddedBackdrop ? .black.opacity(0.28) : palette.surfaceContainer)
    }

    // MARK: - Compact Bottom Transport Dock (`queue-autoplay.jpg`)

    private func bottomTransportDock(track: Track) -> some View {
        let isLiked = preferences.isLiked(track)
        let indicator = AudioOutputIndicatorModel.resolve(
            track: track,
            streamInfo: playback.activeStreamInfo,
            snapshot: playback.audioSnapshot,
            isLoadingStream: playback.isLoadingStream
        )
        let isLightDock = !usesEmbeddedBackdrop && !palette.isDark

        return VStack(spacing: 11) {
            // Current track title & artist
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.title3.bold())
                    .foregroundStyle(effectiveAccent)
                    .lineLimit(1)
                Text(track.artist)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(foregroundSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 5 circular glass buttons (Prev, Play/Pause, Next, Like, More)
            HStack(spacing: 0) {
                dockCircleButton("backward.fill", label: "Previous Track") {
                    playback.previousTrack()
                }
                Spacer(minLength: 4)
                dockCircleButton(playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "Pause" : "Play") {
                    playback.togglePlayPause()
                }
                Spacer(minLength: 4)
                dockCircleButton("forward.fill", label: "Next Track") {
                    playback.nextTrack()
                }
                Spacer(minLength: 4)
                dockCircleButton(
                    isLiked ? "heart.fill" : "heart",
                    label: isLiked ? "Unlike" : "Like",
                    isHighlighted: isLiked
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    preferences.toggleLike(track)
                }
                Spacer(minLength: 4)
                dockCircleButton("ellipsis", label: "Audio Pipeline & Info") {
                    playback.refreshAudioSnapshot()
                    onOpenAudioPipeline()
                }
            }

            // Centered audio source spec pill
            AudioSourceSpecPill(
                model: indicator,
                isLightMode: isLightDock,
                secondaryForeground: foregroundSecondary
            ) {
                playback.refreshAudioSnapshot()
                onOpenAudioPipeline()
            }

            // System volume row
            ReChordVolumeRow(tint: foregroundPrimary)

            // Centered Lossless shimmer badge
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
                isLightMode: isLightDock,
                fallback: foregroundSecondary
            )
            Button {
                playback.refreshAudioSnapshot()
                onOpenAudioPipeline()
            } label: {
                ReChordLosslessBadge(
                    label: badgeLabel,
                    systemImage: activeIsLossless ? "waveform" : (track.isOnline ? "dot.radiowaves.left.and.right" : "waveform"),
                    isLossless: activeIsLossless,
                    tint: badgeTint
                )
            }
            .buttonStyle(.plain)

            // Bottom control row: [Lyrics] [Shuffle | Repeat | AutoPlay] [Active Queue square]
            HStack(spacing: 12) {
                Button(action: onOpenLyrics) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(foregroundPrimary.opacity(0.84))
                        .frame(width: 44, height: 44)
                        .background(glassFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Lyrics")

                // 3-segment Shuffle | Repeat | AutoPlay glass capsule
                HStack(spacing: 4) {
                    capsuleModeButton(
                        icon: "shuffle",
                        label: "Shuffle",
                        isActive: playback.queue.isShuffled
                    ) {
                        playback.toggleShuffle()
                    }
                    capsuleModeButton(
                        icon: playback.queue.repeatMode.systemImage,
                        label: repeatModeAccessibilityLabel,
                        isActive: playback.queue.repeatMode != .off
                    ) {
                        playback.cycleRepeatMode()
                    }
                    capsuleModeButton(
                        icon: "infinity",
                        label: "AutoPlay",
                        isActive: preferences.autoplayEnabled
                    ) {
                        preferences.toggleAutoplay()
                        playback.handleAutoplayEnabledChanged(preferences.autoplayEnabled)
                    }
                }
                .padding(4)
                .background(glassFill, in: Capsule())
                .overlay(Capsule().strokeBorder(foregroundPrimary.opacity(0.12), lineWidth: 0.5))

                Button(action: onDismissQueue) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(usesEmbeddedBackdrop ? .black : palette.onPrimary)
                        .frame(width: 44, height: 44)
                        .background(effectiveAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Queue")
                .accessibilityIdentifier("queue_close_button")
            }

            // Live hardware output indicator pill
            AudioOutputRoutePill(
                model: indicator,
                isLightMode: isLightDock,
                secondaryForeground: foregroundSecondary
            ) {
                playback.refreshAudioSnapshot()
                onOpenAudioPipeline()
            }
        }
        .padding(.horizontal, ReChordSpacing.pageGutter + 4)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(usesEmbeddedBackdrop ? .black.opacity(0.24) : palette.surfaceContainer)
    }

    private func dockCircleButton(
        _ icon: String,
        label: String,
        isHighlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(isHighlighted ? (usesEmbeddedBackdrop ? .black : palette.onPrimary) : effectiveAccent)
                .frame(width: 48, height: 48)
                .background(isHighlighted ? effectiveAccent : glassFill, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var repeatModeAccessibilityLabel: String {
        switch playback.queue.repeatMode {
        case .off: return "Repeat Off"
        case .all: return "Repeat Playlist"
        case .one: return "Repeat Song"
        }
    }

    private func capsuleModeButton(
        icon: String,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? (usesEmbeddedBackdrop ? .black : palette.onPrimary) : foregroundPrimary.opacity(0.76))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background {
                    if isActive {
                        Capsule().fill(effectiveAccent)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var emptyQueueState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "list.bullet")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(foregroundSecondary)
            Text("Queue Is Empty")
                .rechordTypography(ReChordTypography.titleLarge)
                .foregroundStyle(foregroundPrimary)
            Text("Pick a song or album to start playing.")
                .rechordTypography(ReChordTypography.bodyMedium)
                .foregroundStyle(foregroundSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 45% Swipe Row (`QueueSwipeRow.kt`)

private struct QueueSwipeRow<Content: View>: View {
    let isEnabled: Bool
    let destructiveColor: Color
    let accentColor: Color
    let reduceAnimation: Bool
    let onSwipeRemove: () -> Void
    let onSwipeAddToQueue: () -> Void
    let content: Content

    @State private var offsetX: CGFloat = 0
    @State private var rowWidth: CGFloat = 340
    @State private var crossedThreshold = false

    init(
        isEnabled: Bool,
        destructiveColor: Color,
        accentColor: Color,
        reduceAnimation: Bool,
        onSwipeRemove: @escaping () -> Void,
        onSwipeAddToQueue: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.isEnabled = isEnabled
        self.destructiveColor = destructiveColor
        self.accentColor = accentColor
        self.reduceAnimation = reduceAnimation
        self.onSwipeRemove = onSwipeRemove
        self.onSwipeAddToQueue = onSwipeAddToQueue
        self.content = content()
    }

    var body: some View {
        ZStack {
            // Revealed action backdrop
            HStack(spacing: 0) {
                if offsetX > 6 {
                    HStack(spacing: 8) {
                        Image(systemName: "text.badge.plus")
                            .font(.system(size: 16, weight: .bold))
                        Text("Add to queue")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.black)
                    .padding(.leading, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(accentColor.opacity(min(1, Double(offsetX / max(1, rowWidth * 0.45)))))
                } else if offsetX < -6 {
                    HStack(spacing: 8) {
                        Text("Remove")
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "trash.fill")
                            .font(.system(size: 16, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.trailing, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .background(destructiveColor.opacity(min(1, Double(-offsetX / max(1, rowWidth * 0.45)))))
                }
            }

            content
                .offset(x: offsetX)
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { rowWidth = max(1, geo.size.width) }
                    .onChange(of: geo.size.width) { _, newW in rowWidth = max(1, newW) }
            }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onChanged { value in
                    guard isEnabled, abs(value.translation.width) > abs(value.translation.height) * 1.2 else {
                        return
                    }
                    let clamped = max(-rowWidth * 0.65, min(rowWidth * 0.65, value.translation.width))
                    offsetX = clamped
                    let nowCrossed = QueueSwipeAction.resolve(translationX: clamped, rowWidth: rowWidth) != nil
                    if nowCrossed && !crossedThreshold {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    crossedThreshold = nowCrossed
                }
                .onEnded { value in
                    guard isEnabled else {
                        offsetX = 0
                        crossedThreshold = false
                        return
                    }
                    let action = QueueSwipeAction.resolve(translationX: value.translation.width, rowWidth: rowWidth)
                    if reduceAnimation {
                        offsetX = 0
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            offsetX = 0
                        }
                    }
                    crossedThreshold = false
                    switch action {
                    case .remove:
                        onSwipeRemove()
                    case .addToQueue:
                        onSwipeAddToQueue()
                    case nil:
                        break
                    }
                }
        )
        .accessibilityAction(named: "Remove from Queue") {
            onSwipeRemove()
        }
        .accessibilityAction(named: "Add to Queue") {
            onSwipeAddToQueue()
        }
    }
}

// MARK: - Previews

private enum QueuePreviewFixtures {
    @MainActor
    static func makePlayback() -> (LibraryStore, PlaybackController, QueuePreferencesStore) {
        let store = LibraryStore()
        let playback = PlaybackController(libraryStore: store)
        let prefs = QueuePreferencesStore(defaults: UserDefaults(suiteName: "rechord.preview.queue") ?? .standard)
        prefs.activeSourceName = "Looks Can Kill"
        let tracks = [
            Track(relativePath: "ytm://0", fileName: "0.flac", format: .flac, title: "Intro (Previous)", artist: "Red Velvet", album: "The ReVe Festival", durationSeconds: 112, sampleRateHz: 44_100, bitDepth: 16, youtubeVideoId: "prev0"),
            Track(relativePath: "ytm://1", fileName: "1.flac", format: .flac, title: "Psycho", artist: "Red Velvet", album: "The ReVe Festival", durationSeconds: 210, sampleRateHz: 44_100, bitDepth: 16, youtubeVideoId: "curr1"),
            Track(relativePath: "ytm://2", fileName: "2.flac", format: .flac, title: "In & Out", artist: "Red Velvet", album: "The ReVe Festival", durationSeconds: 193, sampleRateHz: 44_100, bitDepth: 16, youtubeVideoId: "next2"),
            Track(relativePath: "ytm://3", fileName: "3.m4a", format: .m4a, title: "Supernova", artist: "aespa", album: "Armageddon", durationSeconds: 179, youtubeVideoId: "auto3"),
            Track(relativePath: "ytm://4", fileName: "4.m4a", format: .m4a, title: "Magnetic", artist: "ILLIT", album: "SUPER REAL ME", durationSeconds: 160, youtubeVideoId: "auto4"),
        ]
        playback.play(tracks: tracks, startingAt: 1)
        playback.pause()
        prefs.userQueuedTrackIds = [tracks[2].id]
        return (store, playback, prefs)
    }
}

#Preview("Queue · Dark") {
    let (store, playback, prefs) = QueuePreviewFixtures.makePlayback()
    return QueueView(
        libraryStore: store,
        playback: playback,
        preferences: prefs,
        accentColor: ArtworkMeshPalette.fallback.accent,
        usesEmbeddedBackdrop: true
    )
    .background(Color.black.ignoresSafeArea())
    .environment(\.rechordPalette, .dark)
    .preferredColorScheme(.dark)
}

#Preview("Queue · Light") {
    let (store, playback, prefs) = QueuePreviewFixtures.makePlayback()
    return QueueView(
        libraryStore: store,
        playback: playback,
        preferences: prefs,
        usesEmbeddedBackdrop: false
    )
    .environment(\.rechordPalette, .light)
    .preferredColorScheme(.light)
}

#Preview("Queue · Multi-Select") {
    let (store, playback, prefs) = QueuePreviewFixtures.makePlayback()
    return QueueView(
        libraryStore: store,
        playback: playback,
        preferences: prefs,
        accentColor: ArtworkMeshPalette.fallback.accent,
        usesEmbeddedBackdrop: true,
        initialSelectionMode: true
    )
    .background(Color.black.ignoresSafeArea())
    .environment(\.rechordPalette, .dark)
    .preferredColorScheme(.dark)
}
