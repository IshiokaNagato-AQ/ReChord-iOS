// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Explore screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/ExploreScreen.kt
//   - app/src/main/java/com/music/bitchord/ui/components/SongActionsMenu.kt
//   - app/src/main/java/com/music/bitchord/ui/components/BrowseActionsMenu.kt

import SwiftUI

struct ExploreCatalogView: View {
    let playback: PlaybackController
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore
    let onOpenSettings: () -> Void
    var scrollToTopToken: Int = 0

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation

    @State private var shelves: [MusicShelf] = []
    @State private var isLoadingShelves = false
    @State private var loadError: String?
    @State private var selectedMood: ExploreMoodItem?
    @State private var showingRadio = false
    @State private var shelvesLoadTask: Task<Void, Never>?
    @State private var moodActionTask: Task<Void, Never>?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: ReChordSpacing.shelfBottomPadding) {
                        Color.clear.frame(height: 0).id("rechord_scroll_top")
                        // Header
                    HStack {
                        Text("Explore")
                            .rechordTypography(ReChordTypography.displayLarge)
                            .foregroundStyle(palette.onBackground)
                        Spacer()
                        Button {
                            showingRadio = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Radio")
                                    .rechordTypography(ReChordTypography.labelMedium)
                            }
                            .foregroundStyle(palette.onSurface)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(palette.surfaceContainerHigh, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("explore_radio_button")

                        ReChordGlassCircleButton(
                            systemImage: "person.crop.circle.fill",
                            label: "Settings",
                            size: 40,
                            iconSize: 19,
                            action: onOpenSettings
                        )
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.top, 8)

                    // New Releases / Featured YouTube Shelves
                    if isLoadingShelves && shelves.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ReChordShimmerBlock(width: 140, height: 22, cornerRadius: ReChordRadius.skeletonLine)
                                .padding(.horizontal, ReChordSpacing.pageGutter)
                            ReChordShelfSkeleton(count: 4)
                        }
                    } else if let loadError, shelves.isEmpty {
                        ReChordCard(cornerRadius: ReChordRadius.tile) {
                            VStack(spacing: 10) {
                                Image(systemName: "wifi.exclamationmark")
                                    .font(.title2)
                                    .foregroundStyle(palette.onSurfaceVariant)
                                Text("Couldn't load Explore shelves")
                                    .rechordTypography(ReChordTypography.titleMedium)
                                    .foregroundStyle(palette.onSurface)
                                Text(loadError)
                                    .rechordTypography(ReChordTypography.bodyMedium)
                                    .foregroundStyle(palette.onSurfaceVariant)
                                    .multilineTextAlignment(.center)
                                ReChordPillButton("Try Again", style: .primary) {
                                    triggerLoadExploreShelves(forceRefresh: true)
                                }
                                .frame(maxWidth: 160)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(20)
                        }
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                    } else {
                        ForEach(shelves) { shelf in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(shelf.title)
                                    .rechordTypography(ReChordTypography.headlineMedium)
                                    .foregroundStyle(palette.onBackground)
                                    .padding(.horizontal, ReChordSpacing.pageGutter)
                                    .collectionContextMenu(
                                        title: shelf.title,
                                        shareText: shelf.title,
                                        onPlay: shelf.tracks.isEmpty ? nil : {
                                            QueuePreferencesStore.shared.activeSourceName = shelf.title
                                            playback.playInOrder(tracks: shelf.tracks, startingAt: 0)
                                        },
                                        onShuffle: shelf.tracks.isEmpty ? nil : {
                                            QueuePreferencesStore.shared.activeSourceName = shelf.title
                                            playback.playShuffled(tracks: shelf.tracks)
                                        },
                                        onPlayNext: shelf.tracks.isEmpty ? nil : {
                                            TrackQueueActionHelper.playNext(shelf.tracks, playback: playback)
                                        },
                                        onAddToQueue: shelf.tracks.isEmpty ? nil : {
                                            TrackQueueActionHelper.addToQueue(shelf.tracks, playback: playback)
                                        }
                                    )

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: ReChordSpacing.shelfGap) {
                                        ForEach(Array(shelf.tracks.enumerated()), id: \.element.id) { index, track in
                                            Button {
                                                QueuePreferencesStore.shared.activeSourceName = shelf.title
                                                playback.play(tracks: shelf.tracks, startingAt: index)
                                            } label: {
                                                ReChordShelfCard(title: track.title, subtitle: track.artist) {
                                                    ArtworkView(
                                                        image: nil,
                                                        remoteURL: track.remoteArtworkURL,
                                                        cornerRadius: ReChordRadius.shelfCard
                                                    )
                                                }
                                            }
                                            .buttonStyle(.plain)
                                            .trackContextMenu(track: track, playback: playback)
                                        }
                                    }
                                    .padding(.horizontal, ReChordSpacing.pageGutter)
                                }
                            }
                        }
                    }

                    // Moods & Genres 2-Column Duotone Sleeves (ExploreScreen.kt)
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Moods & Genres")
                            .rechordTypography(ReChordTypography.headlineMedium)
                            .foregroundStyle(palette.onBackground)
                            .padding(.horizontal, ReChordSpacing.pageGutter)

                        LazyVGrid(columns: gridColumns, spacing: 12) {
                            ForEach(ExploreMoodCatalog.genresAndMoods) { mood in
                                Button {
                                    selectedMood = mood
                                } label: {
                                    MoodGenreSleeveCard(mood: mood)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("explore_mood_\(mood.id)")
                                .collectionContextMenu(
                                    title: mood.title,
                                    shareText: "\(mood.title) — \(mood.subtitle)",
                                    onPlay: { performMoodAction(mood, mode: .play) },
                                    onShuffle: { performMoodAction(mood, mode: .shuffle) },
                                    onPlayNext: { performMoodAction(mood, mode: .playNext) },
                                    onAddToQueue: { performMoodAction(mood, mode: .addToQueue) }
                                )
                            }
                        }
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                    }
                }
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    if reduceAnimation {
                        proxy.scrollTo("rechord_scroll_top", anchor: .top)
                    } else {
                        withAnimation(.easeOut(duration: 0.45)) {
                            proxy.scrollTo("rechord_scroll_top", anchor: .top)
                        }
                    }
                }
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $selectedMood) { mood in
                MoodPlaylistDetailView(mood: mood, playback: playback)
            }
            .navigationDestination(isPresented: $showingRadio) {
                RadioMixesView(playback: playback)
            }
            .refreshable {
                await loadExploreShelves(forceRefresh: true)
            }
            .task {
                if shelves.isEmpty {
                    await loadExploreShelves(forceRefresh: false)
                }
            }
            .onDisappear {
                shelvesLoadTask?.cancel()
                shelvesLoadTask = nil
                moodActionTask?.cancel()
                moodActionTask = nil
            }
        }
    }

    private func triggerLoadExploreShelves(forceRefresh: Bool) {
        shelvesLoadTask?.cancel()
        shelvesLoadTask = Task {
            await loadExploreShelves(forceRefresh: forceRefresh)
        }
    }

    private func loadExploreShelves(forceRefresh: Bool = false) async {
        isLoadingShelves = true
        loadError = nil
        do {
            let fetched = try await YouTubeMusicClient.shared.fetchHomeShelves(forceRefresh: forceRefresh)
            guard !Task.isCancelled else { return }
            shelves = fetched
            if shelves.isEmpty {
                AppLog.log("Explore", "Explore returned 0 shelves", level: .info)
            } else {
                AppLog.log("Explore", "Loaded \(shelves.count) shelves", level: .debug)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
            AppLog.log("Explore", "Failed to load shelves: \(error.localizedDescription)", level: .error)
        }
        isLoadingShelves = false
    }

    private enum MoodCollectionAction {
        case play
        case shuffle
        case playNext
        case addToQueue
    }

    private func performMoodAction(_ mood: ExploreMoodItem, mode: MoodCollectionAction) {
        moodActionTask?.cancel()
        moodActionTask = Task { @MainActor in
            do {
                let tracks = try await YouTubeMusicClient.shared.searchSongs(query: mood.searchQuery)
                guard !Task.isCancelled, !tracks.isEmpty else { return }
                switch mode {
                case .play:
                    QueuePreferencesStore.shared.activeSourceName = mood.title
                    playback.playInOrder(tracks: tracks, startingAt: 0)
                case .shuffle:
                    QueuePreferencesStore.shared.activeSourceName = mood.title
                    playback.playShuffled(tracks: tracks)
                case .playNext:
                    TrackQueueActionHelper.playNext(tracks, playback: playback)
                case .addToQueue:
                    TrackQueueActionHelper.addToQueue(tracks, playback: playback)
                }
            } catch is CancellationError {
                return
            } catch {
                AppLog.log("Explore", "Failed mood collection action for \(mood.title): \(error.localizedDescription)", level: .error)
            }
        }
    }
}

/// Duotone sleeve card matching Android `MoodGenreSleeve` (`1.72` aspect, `18pt` radius, 28%/72% split).
struct MoodGenreSleeveCard: View {
    let mood: ExploreMoodItem

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ReChordRadius.moodCard, style: .continuous)

        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ReChordColorTokens.hex(mood.stripeHex)
                        .frame(width: geo.size.width * 0.28)
                    LinearGradient(
                        colors: [
                            ReChordColorTokens.hex(mood.secondaryHex),
                            ReChordColorTokens.hex(mood.stripeHex).opacity(0.75),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                // Subtle top scrim for text legibility
                LinearGradient(
                    colors: [.black.opacity(0.28), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Decorative trailing glyph
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName: mood.systemImage)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white.opacity(0.22))
                            .padding(10)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(mood.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(mood.subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .aspectRatio(1.72, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.6))
    }
}

/// Detail screen pushed when tapping a Mood, Genre, or Radio station.
struct MoodPlaylistDetailView: View {
    let mood: ExploreMoodItem
    let playback: PlaybackController

    @Environment(\.rechordPalette) private var palette

    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var retryTask: Task<Void, Never>?
    @State private var isSelecting = false
    @State private var selectedTrackIds: Set<UUID> = []
    @State private var downloadNotice: String?

    var body: some View {
        ZStack(alignment: .bottom) {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Hero Header
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [
                            ReChordColorTokens.hex(mood.stripeHex),
                            ReChordColorTokens.hex(mood.secondaryHex),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 170)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(mood.title)
                            .rechordTypography(ReChordTypography.headlineLarge)
                            .foregroundStyle(.white)
                        Text(mood.subtitle)
                            .rechordTypography(ReChordTypography.bodyMedium)
                            .foregroundStyle(.white.opacity(0.84))
                    }
                    .padding(18)
                }
                .clipShape(RoundedRectangle(cornerRadius: ReChordRadius.tile, style: .continuous))
                .padding(.horizontal, ReChordSpacing.pageGutter)
                .collectionContextMenu(
                    title: mood.title,
                    shareText: "\(mood.title) — \(mood.subtitle)",
                    onPlay: tracks.isEmpty ? nil : {
                        QueuePreferencesStore.shared.activeSourceName = mood.title
                        playback.playInOrder(tracks: tracks, startingAt: 0)
                    },
                    onShuffle: tracks.isEmpty ? nil : {
                        QueuePreferencesStore.shared.activeSourceName = mood.title
                        playback.playShuffled(tracks: tracks)
                    },
                    onPlayNext: tracks.isEmpty ? nil : {
                        TrackQueueActionHelper.playNext(tracks, playback: playback)
                    },
                    onAddToQueue: tracks.isEmpty ? nil : {
                        TrackQueueActionHelper.addToQueue(tracks, playback: playback)
                    },
                    onDownloadAll: tracks.isEmpty ? nil : {
                        let queued = DownloadManager.shared.enqueueBulk(tracks)
                        downloadNotice = queued > 0 ? "Queued \(queued) tracks for download." : "All tracks already downloaded."
                    }
                )

                if let downloadNotice {
                    Text(downloadNotice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReChordTheme.spotifyGreen)
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                }

                if !tracks.isEmpty {
                    HStack(spacing: 12) {
                        ReChordPillButton("Play", systemImage: "play.fill", style: .primary) {
                            QueuePreferencesStore.shared.activeSourceName = mood.title
                            playback.playInOrder(tracks: tracks, startingAt: 0)
                        }
                        ReChordPillButton("Shuffle", systemImage: "shuffle", style: .secondary) {
                            QueuePreferencesStore.shared.activeSourceName = mood.title
                            playback.playShuffled(tracks: tracks)
                        }
                        Button {
                            let queued = DownloadManager.shared.enqueueBulk(tracks)
                            downloadNotice = queued > 0 ? "Queued \(queued) tracks for download." : "All tracks already downloaded."
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(palette.onSurface)
                                .frame(width: 44, height: 44)
                                .background(palette.surfaceContainerHigh, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Download all tracks in \(mood.title)")
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                }

                if isLoading && tracks.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(0..<6, id: \.self) { _ in
                            ReChordSongRowSkeleton()
                        }
                    }
                } else if let loadError, tracks.isEmpty {
                    VStack(spacing: 10) {
                        Text("Couldn't load \(mood.title)")
                            .rechordTypography(ReChordTypography.titleMedium)
                            .foregroundStyle(palette.onSurface)
                        Text(loadError)
                            .rechordTypography(ReChordTypography.bodyMedium)
                            .foregroundStyle(palette.onSurfaceVariant)
                            .multilineTextAlignment(.center)
                        ReChordPillButton("Retry", style: .primary) {
                            retryTask?.cancel()
                            retryTask = Task { await loadTracks() }
                        }
                        .frame(maxWidth: 150)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .padding(.horizontal, 24)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            let isSelected = selectedTrackIds.contains(track.id)
                            HStack(spacing: 8) {
                                if isSelecting {
                                    Button {
                                        if isSelected {
                                            selectedTrackIds.remove(track.id)
                                        } else {
                                            selectedTrackIds.insert(track.id)
                                        }
                                    } label: {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(isSelected ? ReChordTheme.spotifyGreen : palette.onSurfaceVariant)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    if isSelecting {
                                        if isSelected {
                                            selectedTrackIds.remove(track.id)
                                        } else {
                                            selectedTrackIds.insert(track.id)
                                        }
                                    } else {
                                        QueuePreferencesStore.shared.activeSourceName = mood.title
                                        playback.play(tracks: tracks, startingAt: index)
                                    }
                                } label: {
                                    TrackRowView(
                                        track: track,
                                        artwork: nil,
                                        isCurrent: isCurrentTrack(track)
                                    )
                                }
                                .buttonStyle(.plain)

                                if !isSelecting {
                                    TrackMoreButton(track: track, playback: playback)
                                }
                            }
                            .padding(.leading, ReChordSpacing.pageGutter)
                            .padding(.trailing, max(8, ReChordSpacing.pageGutter - 8))
                            .padding(.vertical, 6)
                            .trackContextMenu(track: track, playback: playback)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil) + (isSelecting ? 84 : 0))
        }
        .background(palette.background.ignoresSafeArea())

        if isSelecting {
            MultiSelectActionBar(
                selectedCount: selectedTrackIds.count,
                primaryTitle: "Download Selected",
                primaryIcon: "arrow.down.circle.fill",
                primaryAction: {
                    let chosen = tracks.filter { selectedTrackIds.contains($0.id) }
                    let queued = DownloadManager.shared.enqueueBulk(chosen)
                    downloadNotice = queued > 0 ? "Queued \(queued) selected tracks for download." : "Selected tracks already downloaded."
                    isSelecting = false
                    selectedTrackIds.removeAll()
                }
            )
            .padding(.bottom, playback.currentTrack != nil ? 128 : 20)
        }
        }
        .navigationTitle(mood.title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !tracks.isEmpty {
                    if isSelecting {
                        Button(selectedTrackIds.count == tracks.count ? "Deselect All" : "Select All") {
                            if selectedTrackIds.count == tracks.count {
                                selectedTrackIds.removeAll()
                            } else {
                                selectedTrackIds = Set(tracks.map(\.id))
                            }
                        }
                        Button("Done") {
                            isSelecting = false
                            selectedTrackIds.removeAll()
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button("Select") {
                            isSelecting = true
                            selectedTrackIds.removeAll()
                        }
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CollectionMoreButton(
                    title: mood.title,
                    shareText: "\(mood.title) — \(mood.subtitle)",
                    onPlay: tracks.isEmpty ? nil : {
                        QueuePreferencesStore.shared.activeSourceName = mood.title
                        playback.playInOrder(tracks: tracks, startingAt: 0)
                    },
                    onShuffle: tracks.isEmpty ? nil : {
                        QueuePreferencesStore.shared.activeSourceName = mood.title
                        playback.playShuffled(tracks: tracks)
                    },
                    onPlayNext: tracks.isEmpty ? nil : {
                        TrackQueueActionHelper.playNext(tracks, playback: playback)
                    },
                    onAddToQueue: tracks.isEmpty ? nil : {
                        TrackQueueActionHelper.addToQueue(tracks, playback: playback)
                    }
                )
            }
        }
        .task {
            if tracks.isEmpty {
                await loadTracks()
            }
        }
        .onDisappear {
            retryTask?.cancel()
            retryTask = nil
        }
    }

    private func isCurrentTrack(_ track: Track) -> Bool {
        if let videoId = track.youtubeVideoId, !videoId.isEmpty {
            return playback.currentTrack?.youtubeVideoId == videoId
        }
        return playback.currentTrack?.id == track.id
    }

    private func loadTracks() async {
        isLoading = true
        loadError = nil
        do {
            let fetched = try await YouTubeMusicClient.shared.searchSongs(query: mood.searchQuery)
            guard !Task.isCancelled else { return }
            tracks = fetched
            AppLog.log("Explore", "Loaded \(tracks.count) tracks for \(mood.title)", level: .debug)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
            AppLog.log("Explore", "Failed to load \(mood.title): \(error.localizedDescription)", level: .error)
        }
        isLoading = false
    }
}

#Preview("Explore · Dark") {
    let model = AppModel()
    ExploreCatalogView(
        playback: model.playback,
        spotify: model.spotify,
        historyStore: model.historyStore,
        onOpenSettings: {}
    )
    .preferredColorScheme(.dark)
}
