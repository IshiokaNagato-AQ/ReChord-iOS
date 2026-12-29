// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Home screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/HomeScreen.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/TopPicksShelf.kt
//   - app/src/main/java/com/music/bitchord/ui/components/SongActionsMenu.kt
//   - app/src/main/java/com/music/bitchord/ui/components/BrowseActionsMenu.kt

import SwiftUI

struct HomeFeedView: View {
    let playback: PlaybackController
    let libraryStore: LibraryStore
    let spotify: SpotifyAccountStore
    let spotifyFrontStore: SpotifyFrontScreenStore
    let spotifyQueue: SpotifyQueueCoordinator
    let historyStore: ListeningHistoryStore
    let onOpenSettings: () -> Void
    var scrollToTopToken: Int = 0

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.rechordReduceBlur) private var reduceBlur

    @State private var shelves: [MusicShelf] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var spotifyDestination: SpotifyFrontDestination?
    @State private var showingRadio = false
    @State private var selectedMood: ExploreMoodItem?
    @State private var moodActionTask: Task<Void, Never>?
    @State private var appearance = AppearanceSettings.shared

    private var featuredTracks: [Track] {
        var picks: [Track] = []
        if let current = playback.currentTrack {
            picks.append(current)
        }
        for shelf in shelves {
            for track in shelf.tracks where !picks.contains(where: {
                $0.id == track.id || ($0.youtubeVideoId != nil && $0.youtubeVideoId == track.youtubeVideoId)
            }) {
                picks.append(track)
                if picks.count >= 6 { break }
            }
            if picks.count >= 6 { break }
        }
        return picks
    }

    private var recentColumnTracks: [Track] {
        let localRecents = historyStore.recentTracks
        if !localRecents.isEmpty {
            return Array(localRecents.prefix(12))
        }
        return Array((shelves.first?.tracks ?? []).prefix(12))
    }

    var body: some View {
        let activeSource = spotifyFrontStore.effectiveHomeSource(isConnected: spotify.isConnected)

        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: ReChordSpacing.shelfBottomPadding) {
                        Color.clear.frame(height: 0).id("rechord_scroll_top")
                        topBar

                    if spotify.isConnected {
                        HomeSourceSwitchBar(selection: activeSource) { chosen in
                            spotifyFrontStore.setHomeSource(chosen)
                        }
                    } else {
                        ConnectSpotifyBannerCard {
                            spotifyDestination = .connect
                        }
                    }

                    switch activeSource {
                    case .spotify:
                        ForEach(spotifyFrontStore.visibleSpotifyShelves) { kind in
                            SpotifyHomeShelfSection(
                                kind: kind,
                                frontStore: spotifyFrontStore,
                                spotifyQueue: spotifyQueue,
                                playback: playback,
                                historyStore: historyStore,
                                onSeeAll: { spotifyDestination = $0 }
                            )
                        }
                        homeShortcutsBlock
                    case .youtubeMusic:
                        youtubeHomeContent
                    case .mixed:
                        mixedHomeContent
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
            .navigationDestination(item: $spotifyDestination) { destination in
                switch destination {
                case .connect:
                    SpotifyLibraryView(
                        spotify: spotify,
                        historyStore: historyStore,
                        playback: playback,
                        spotifyQueue: spotifyQueue
                    )
                case .collection(let route):
                    SpotifyCollectionDetailView(
                        route: route,
                        spotify: spotify,
                        historyStore: historyStore,
                        playback: playback,
                        spotifyQueue: spotifyQueue
                    )
                case .allPlaylists(let title, let playlists):
                    SpotifyPlaylistsListView(
                        title: title,
                        playlists: playlists,
                        spotify: spotify,
                        historyStore: historyStore,
                        playback: playback,
                        spotifyQueue: spotifyQueue
                    )
                }
            }
            .navigationDestination(isPresented: $showingRadio) {
                RadioMixesView(playback: playback)
            }
            .navigationDestination(item: $selectedMood) { mood in
                MoodPlaylistDetailView(mood: mood, playback: playback)
            }
            .refreshable {
                await refreshActiveContent(for: activeSource)
            }
            .task(id: "\(spotify.isConnected)-\(activeSource.rawValue)") {
                await loadActiveContentIfNeeded(for: activeSource)
            }
            .onDisappear {
                moodActionTask?.cancel()
                moodActionTask = nil
            }
        }
    }

    // MARK: - YouTube & Mixed Home Content

    @ViewBuilder
    private var youtubeHomeContent: some View {
        if isLoading && shelves.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                ReChordShimmerBlock(width: nil, height: 320, cornerRadius: ReChordRadius.shelfCard)
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                ReChordShelfSkeleton(count: 4)
            }
        } else if let loadError, shelves.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(palette.onSurfaceVariant)
                Text("Could Not Load Feed")
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(palette.onSurface)
                Text(loadError)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                ReChordPillButton("Try Again", style: .primary) {
                    Task { await loadHome() }
                }
                .frame(maxWidth: 180)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .padding(.horizontal, 24)
        } else {
            if !featuredTracks.isEmpty {
                featuredSection
            }

            if !recentColumnTracks.isEmpty {
                recentsSection
            }

            homeShortcutsBlock

            findYourMoodSection

            ForEach(shelves) { shelf in
                shelfCarousel(shelf)
            }
        }
    }

    @ViewBuilder
    private var mixedHomeContent: some View {
        let slots = SpotifyFrontScreenStore.interleave(
            spotifyShelves: spotifyFrontStore.visibleSpotifyShelves,
            youtubeShelfIds: shelves.map(\.id)
        )
        let ytById = Dictionary(uniqueKeysWithValues: shelves.map { ($0.id, $0) })

        ForEach(slots) { slot in
            switch slot {
            case .spotify(let kind):
                SpotifyHomeShelfSection(
                    kind: kind,
                    frontStore: spotifyFrontStore,
                    spotifyQueue: spotifyQueue,
                    playback: playback,
                    historyStore: historyStore,
                    onSeeAll: { spotifyDestination = $0 }
                )
            case .youtube(let id):
                if let shelf = ytById[id] {
                    shelfCarousel(shelf)
                }
            }
        }

        homeShortcutsBlock

        if isLoading && shelves.isEmpty {
            ReChordShelfSkeleton(count: 4)
        } else if let loadError, shelves.isEmpty {
            VStack(spacing: 10) {
                Text("Couldn't load YouTube Music shelves")
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(palette.onSurface)
                Text(loadError)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                ReChordPillButton("Retry", style: .primary) {
                    Task { await loadHome() }
                }
                .frame(maxWidth: 150)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            ReChordLogoMark(size: 32)
            if appearance.hasCustomAppName || AppBranding.defaultInAppName != "ReChord" {
                Text(appearance.effectiveAppName)
                    .rechordTypography(ReChordTypography.titleLarge)
                    .foregroundStyle(palette.onBackground)
                    .lineLimit(1)
            }
            Spacer()
            ReChordGlassCircleButton(
                systemImage: "person.crop.circle.fill",
                label: "Settings",
                size: 40,
                iconSize: 19,
                action: onOpenSettings
            )
            .accessibilityIdentifier("button_settings")
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .padding(.top, 8)
    }

    // MARK: - Featured (TopPicksShelf)

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Featured")
                .rechordTypography(ReChordTypography.headlineMedium)
                .foregroundStyle(palette.onBackground)
                .padding(.horizontal, ReChordSpacing.pageGutter)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: ReChordSpacing.shelfGap) {
                    ForEach(Array(featuredTracks.enumerated()), id: \.element.id) { index, track in
                        let isCurrent = playback.currentTrack?.id == track.id
                            || (track.youtubeVideoId != nil && playback.currentTrack?.youtubeVideoId == track.youtubeVideoId)
                        Button {
                            if isCurrent {
                                playback.togglePlayPause()
                            } else if track.isOnline {
                                playback.playOnlineTrackWithRadio(track)
                            } else {
                                playback.play(tracks: [track], startingAt: 0)
                            }
                        } label: {
                            topPickCard(track: track, index: index, isCurrent: isCurrent)
                        }
                        .buttonStyle(.plain)
                        .trackContextMenu(track: track, playback: playback)
                    }
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
            }
        }
    }

    private func topPickCard(track: Track, index: Int, isCurrent: Bool) -> some View {
        let cardWidth: CGFloat = 316
        let cardHeight: CGFloat = 356
        let shape = RoundedRectangle(cornerRadius: ReChordRadius.shelfCard, style: .continuous)

        return ZStack(alignment: .bottomLeading) {
            ArtworkView(
                image: libraryStore.artworkImage(for: track.artworkFileName),
                remoteURL: track.remoteArtworkURL,
                cornerRadius: ReChordRadius.shelfCard
            )
            .frame(width: cardWidth, height: cardHeight)

            // Blurred bottom readability strip (solid gradient fallback when Reduce Blur is enabled)
            if !reduceBlur {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .frame(height: cardHeight * 0.42)
                    .mask(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.85), .black],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.42),
                    .init(color: .black.opacity(0.38), location: 0.68),
                    .init(color: .black.opacity(0.86), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Subtle ReChord brand mark at top-right (matching TopPicksShelf.kt)
            VStack {
                HStack {
                    Spacer()
                    ReChordLogoMark(size: 16)
                        .opacity(0.82)
                }
                Spacer()
            }
            .padding(12)

            VStack(alignment: .leading, spacing: 4) {
                Text(index == 0 && playback.currentTrack != nil ? "Continue Listening" : "Featured Pick")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.80))
                Text(track.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Image(systemName: isCurrent && playback.isPlaying ? "waveform" : "play.fill")
                        .font(.caption2.bold())
                    Text(isCurrent ? "Now Playing" : "Play Now")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: ReChordRadius.tile, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ReChordRadius.tile, style: .continuous)
                        .stroke(.white.opacity(0.18), lineWidth: 0.6)
                )
                .padding(.top, 5)
            }
            .padding(16)
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.8))
    }

    // MARK: - Recents (4-row horizontal columns)

    private var recentsSection: some View {
        let chunks = stride(from: 0, to: recentColumnTracks.count, by: 4).map {
            Array(recentColumnTracks[$0..<min($0 + 4, recentColumnTracks.count)])
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Recents")
                .rechordTypography(ReChordTypography.headlineMedium)
                .foregroundStyle(palette.onBackground)
                .padding(.horizontal, ReChordSpacing.pageGutter)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 8) {
                            ForEach(column) { track in
                                let isCurrent = playback.currentTrack?.id == track.id
                                    || (track.youtubeVideoId != nil && playback.currentTrack?.youtubeVideoId == track.youtubeVideoId)
                                HStack(spacing: 4) {
                                    Button {
                                        if track.isOnline {
                                            playback.playOnlineTrackWithRadio(track)
                                        } else {
                                            playback.play(tracks: [track], startingAt: 0)
                                        }
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkView(
                                                image: libraryStore.artworkImage(for: track.artworkFileName),
                                                remoteURL: track.remoteArtworkURL,
                                                cornerRadius: ReChordRadius.compactThumb,
                                                resolution: .thumbnail
                                            )
                                            .frame(width: 48, height: 48)
                                            .overlay {
                                                if isCurrent {
                                                    RoundedRectangle(cornerRadius: ReChordRadius.compactThumb, style: .continuous)
                                                        .fill(.black.opacity(0.45))
                                                    Image(systemName: "waveform")
                                                        .font(.caption.bold())
                                                        .foregroundStyle(.white)
                                                }
                                            }

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(track.title)
                                                    .rechordTypography(ReChordTypography.titleMedium)
                                                    .foregroundStyle(palette.onSurface)
                                                    .lineLimit(1)
                                                Text(track.artist)
                                                    .rechordTypography(ReChordTypography.bodyMedium)
                                                    .foregroundStyle(palette.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    TrackMoreButton(track: track, playback: playback)
                                }
                                .frame(width: 300)
                                .trackContextMenu(track: track, playback: playback)
                            }
                        }
                    }
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
            }
        }
    }

    // MARK: - Home Shortcuts Block (Radio)

    private var homeShortcutsBlock: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)

            Button {
                showingRadio = true
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(palette.primary)
                        .frame(width: 24, height: 24)

                    Text("Radio")
                        .rechordTypography(ReChordTypography.bodyLarge)
                        .foregroundStyle(palette.onSurface)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home_shortcut_radio")

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
    }

    // MARK: - Find Your Mood Shelf

    private var findYourMoodSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find Your Mood")
                .rechordTypography(ReChordTypography.headlineMedium)
                .foregroundStyle(palette.onBackground)
                .padding(.horizontal, ReChordSpacing.pageGutter)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: ReChordSpacing.shelfGap) {
                    ForEach(ExploreMoodCatalog.coreMoods) { mood in
                        Button {
                            selectedMood = mood
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .bottomLeading) {
                                    LinearGradient(
                                        colors: [
                                            ReChordColorTokens.hex(mood.stripeHex),
                                            ReChordColorTokens.hex(mood.secondaryHex),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )

                                    VStack {
                                        HStack {
                                            Spacer()
                                            ReChordLogoMark(size: 13)
                                                .opacity(0.75)
                                        }
                                        Spacer()
                                    }
                                    .padding(10)

                                    Image(systemName: mood.systemImage)
                                        .font(.system(size: 32, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .padding(14)
                                }
                                .frame(width: ReChordSpacing.shelfCardWidth, height: ReChordSpacing.shelfCardWidth)
                                .clipShape(RoundedRectangle(cornerRadius: ReChordRadius.shelfCard, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: ReChordRadius.shelfCard, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 0.5)
                                )

                                Text(mood.title)
                                    .rechordTypography(ReChordTypography.titleMedium)
                                    .foregroundStyle(palette.onSurface)
                                    .lineLimit(1)
                            }
                            .frame(width: ReChordSpacing.shelfCardWidth, alignment: .leading)
                        }
                        .buttonStyle(.plain)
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
    }

    // MARK: - Standard YouTube Shelf Carousel

    private func shelfCarousel(_ shelf: MusicShelf) -> some View {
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
                AppLog.log("Home", "Failed mood collection action for \(mood.title): \(error.localizedDescription)", level: .error)
            }
        }
    }

    // MARK: - Data Loading

    private func loadActiveContentIfNeeded(for source: HomeContentSource) async {
        switch source {
        case .spotify:
            await spotifyFrontStore.loadAllIfNeeded(isConnected: spotify.isConnected)
        case .youtubeMusic:
            await loadHomeIfEmpty()
        case .mixed:
            async let spLoad: Void = spotifyFrontStore.loadAllIfNeeded(isConnected: spotify.isConnected)
            async let ytLoad: Void = loadHomeIfEmpty()
            _ = await (spLoad, ytLoad)
        }
    }

    private func loadHomeIfEmpty() async {
        if shelves.isEmpty {
            await loadHome()
        }
    }

    private func refreshActiveContent(for source: HomeContentSource) async {
        switch source {
        case .spotify:
            await spotifyFrontStore.loadAllIfNeeded(isConnected: spotify.isConnected, force: true)
        case .youtubeMusic:
            await loadHome(forceRefresh: true)
        case .mixed:
            async let spRefresh: Void = spotifyFrontStore.loadAllIfNeeded(isConnected: spotify.isConnected, force: true)
            async let ytRefresh: Void = loadHome(forceRefresh: true)
            _ = await (spRefresh, ytRefresh)
        }
    }

    private func loadHome(forceRefresh: Bool = false) async {
        isLoading = true
        loadError = nil
        do {
            let fetched = try await YouTubeMusicClient.shared.fetchHomeShelves(forceRefresh: forceRefresh)
            guard !Task.isCancelled else { return }
            shelves = fetched
            AppLog.log("Home", "Loaded \(shelves.count) YouTube Music shelves", level: .debug)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
            AppLog.log("Home", "Failed to load feed: \(error.localizedDescription)", level: .error)
        }
        isLoading = false
    }
}

#Preview("Home · Dark") {
    let model = AppModel()
    HomeFeedView(
        playback: model.playback,
        libraryStore: model.libraryStore,
        spotify: model.spotify,
        spotifyFrontStore: model.spotifyFrontStore,
        spotifyQueue: model.spotifyQueue,
        historyStore: model.historyStore,
        onOpenSettings: {}
    )
    .preferredColorScheme(.dark)
}
