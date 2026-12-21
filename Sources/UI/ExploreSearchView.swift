// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

// MARK: - Home Screen (matching upstream dabestakoh/ReChord home.jpg)

struct HomeFeedView: View {
    let playback: PlaybackController
    let libraryStore: LibraryStore
    let spotify: SpotifyAccountStore
    let spotifyFrontStore: SpotifyFrontScreenStore
    let spotifyQueue: SpotifyQueueCoordinator
    let historyStore: ListeningHistoryStore
    let onOpenSettings: () -> Void

    @State private var shelves: [MusicShelf] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var spotifyDestination: SpotifyFrontDestination?

    private var featuredTracks: [Track] {
        var picks: [Track] = []
        if let current = playback.currentTrack {
            picks.append(current)
        }
        for shelf in shelves {
            for track in shelf.tracks where !picks.contains(where: { $0.id == track.id || ($0.youtubeVideoId != nil && $0.youtubeVideoId == track.youtubeVideoId) }) {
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
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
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
                    case .youtubeMusic:
                        youtubeHomeContent
                    case .mixed:
                        mixedHomeContent
                    }
                }
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
            }
            .background(ReChordTheme.background.ignoresSafeArea())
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
            .refreshable {
                await refreshActiveContent(for: activeSource)
            }
            .task(id: "\(spotify.isConnected)-\(activeSource.rawValue)") {
                await loadActiveContentIfNeeded(for: activeSource)
            }
        }
    }

    @ViewBuilder
    private var youtubeHomeContent: some View {
        if isLoading && shelves.isEmpty {
            HStack {
                Spacer()
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Loading YouTube Music…")
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                }
                .padding(.vertical, 60)
                Spacer()
            }
        } else if let loadError, shelves.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(ReChordTheme.secondaryText)
                Text("Could Not Load Feed")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(ReChordTheme.secondaryText)
                    .multilineTextAlignment(.center)
                Button("Try Again") {
                    Task { await loadHome() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Color.white, in: Capsule())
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

        if isLoading && shelves.isEmpty {
            ReChordShelfSkeleton(count: 4)
        } else if let loadError, shelves.isEmpty {
            VStack(spacing: 10) {
                Text("Couldn't load YouTube Music shelves")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(ReChordTheme.secondaryText)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await loadHome() }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.white, in: Capsule())
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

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
            await loadHome()
        case .mixed:
            async let spRefresh: Void = spotifyFrontStore.loadAllIfNeeded(isConnected: spotify.isConnected, force: true)
            async let ytRefresh: Void = loadHome()
            _ = await (spRefresh, ytRefresh)
        }
    }

    private var topBar: some View {
        HStack {
            ReChordLogoMark(size: 30)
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
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Featured")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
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
                            ZStack(alignment: .bottomLeading) {
                                ArtworkView(
                                    image: libraryStore.artworkImage(for: track.artworkFileName),
                                    remoteURL: track.remoteArtworkURL,
                                    cornerRadius: 20
                                )
                                .frame(width: 318, height: 340)

                                LinearGradient(
                                    colors: [
                                        .clear,
                                        .black.opacity(0.28),
                                        .black.opacity(0.84),
                                    ],
                                    startPoint: .center,
                                    endPoint: .bottom
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                                VStack(alignment: .leading, spacing: 5) {
                                    Text(index == 0 && playback.currentTrack != nil ? "Continue Listening" : "Featured Pick")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.white.opacity(0.78))
                                    Text(track.title)
                                        .font(.title3.bold())
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(track.artist)
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.78))
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        Image(systemName: isCurrent && playback.isPlaying ? "waveform" : "play.fill")
                                            .font(.caption2.bold())
                                        Text(isCurrent ? "Now Playing" : "Play Now")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(.black.opacity(0.52), in: Capsule())
                                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.7))
                                    .padding(.top, 4)
                                }
                                .padding(18)
                            }
                            .frame(width: 318, height: 340)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .stroke(ReChordTheme.hairline, lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var recentsSection: some View {
        let chunks = stride(from: 0, to: recentColumnTracks.count, by: 4).map {
            Array(recentColumnTracks[$0..<min($0 + 4, recentColumnTracks.count)])
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Recents")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 10) {
                            ForEach(column) { track in
                                let isCurrent = playback.currentTrack?.id == track.id
                                    || (track.youtubeVideoId != nil && playback.currentTrack?.youtubeVideoId == track.youtubeVideoId)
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
                                            cornerRadius: 8
                                        )
                                        .frame(width: 48, height: 48)
                                        .overlay {
                                            if isCurrent {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(.black.opacity(0.45))
                                                Image(systemName: "waveform")
                                                    .font(.caption.bold())
                                                    .foregroundStyle(.white)
                                            }
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(track.artist)
                                                .font(.caption)
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)

                                        Image(systemName: "ellipsis")
                                            .font(.caption)
                                            .foregroundStyle(ReChordTheme.secondaryText)
                                            .rotationEffect(.degrees(90))
                                    }
                                    .frame(width: 300)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        playback.enqueueNext(track)
                                    } label: {
                                        Label("Play Next", systemImage: "text.insert")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func shelfCarousel(_ shelf: MusicShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shelf.title)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(Array(shelf.tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            playback.play(tracks: shelf.tracks, startingAt: index)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(
                                    image: nil,
                                    remoteURL: track.remoteArtworkURL,
                                    cornerRadius: 12
                                )
                                .frame(width: 144, height: 144)

                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(ReChordTheme.secondaryText)
                                    .lineLimit(1)
                            }
                            .frame(width: 144, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func loadHome() async {
        isLoading = true
        loadError = nil
        do {
            shelves = try await YouTubeMusicClient.shared.fetchHomeShelves()
            AppLog.log("Home", "Loaded \(shelves.count) YouTube Music shelves", level: .debug)
        } catch {
            loadError = error.localizedDescription
            AppLog.log("Home", "Failed to load feed: \(error.localizedDescription)", level: .error)
        }
        isLoading = false
    }
}

// MARK: - Explore Screen

struct ExploreCatalogView: View {
    let playback: PlaybackController
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore
    let onOpenSettings: () -> Void

    @State private var selectedMood: String?
    @State private var moodTracks: [Track] = []
    @State private var isLoadingMood = false
    @State private var shelves: [MusicShelf] = []
    @State private var isLoadingShelves = false
    @State private var loadError: String?
    @State private var showingSpotify = false

    private let moods = [
        "Top Hits", "OPM Classics", "Lo-Fi Beats", "J-Pop", "R&B Chill", "Acoustic", "Workout", "Late Night",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Text("Explore")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.white)
                        Spacer()
                        ReChordGlassCircleButton(
                            systemImage: "person.crop.circle.fill",
                            label: "Settings",
                            size: 40,
                            iconSize: 19,
                            action: onOpenSettings
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                    // Mood pills
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(moods, id: \.self) { mood in
                                let active = selectedMood == mood
                                Button {
                                    if active {
                                        selectedMood = nil
                                        moodTracks = []
                                    } else {
                                        selectedMood = mood
                                        Task { await loadMood(mood) }
                                    }
                                } label: {
                                    Text(mood)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(active ? .black : .white)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 9)
                                        .background(active ? Color.white : ReChordTheme.surfaceElevated, in: Capsule())
                                        .overlay(
                                            Capsule().stroke(ReChordTheme.hairline, lineWidth: active ? 0 : 0.8)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    // Spotify Library entry card
                    Button {
                        showingSpotify = true
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(ReChordTheme.spotifyGreen)
                                    .frame(width: 40, height: 40)
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.headline.bold())
                                    .foregroundStyle(.black)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(spotify.isConnected ? "Open Your Spotify Library" : "Connect Spotify")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("Liked Songs, Top Songs, Songs History, Recent Playlists, or public links")
                                    .font(.caption)
                                    .foregroundStyle(ReChordTheme.secondaryText)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReChordTheme.secondaryText)
                        }
                        .padding(14)
                        .background(ReChordTheme.surfaceContainer, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(ReChordTheme.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)

                    if let selectedMood {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(selectedMood)
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                Spacer()
                                if isLoadingMood {
                                    ProgressView().controlSize(.small).tint(.white)
                                }
                            }
                            .padding(.horizontal, 20)

                            LazyVStack(spacing: 4) {
                                ForEach(moodTracks) { track in
                                    Button {
                                        playback.playOnlineTrackWithRadio(track)
                                    } label: {
                                        TrackRowView(
                                            track: track,
                                            artwork: nil,
                                            isCurrent: playback.currentTrack?.youtubeVideoId == track.youtubeVideoId
                                        )
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 6)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    } else if isLoadingShelves && shelves.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView().tint(.white).padding(.vertical, 40)
                            Spacer()
                        }
                    } else if let loadError, shelves.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.title)
                                .foregroundStyle(ReChordTheme.secondaryText)
                            Text("Couldn't load Explore")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(loadError)
                                .font(.caption)
                                .foregroundStyle(ReChordTheme.secondaryText)
                                .multilineTextAlignment(.center)
                            Button("Try Again") {
                                Task { await loadExploreShelves() }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.white, in: Capsule())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .padding(.horizontal, 24)
                    } else if shelves.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "music.note.list")
                                .font(.title)
                                .foregroundStyle(ReChordTheme.secondaryText)
                            Text("Nothing to explore right now")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("YouTube Music returned no shelves. Tap Retry to check again.")
                                .font(.caption)
                                .foregroundStyle(ReChordTheme.secondaryText)
                                .multilineTextAlignment(.center)
                            Button("Retry") {
                                Task { await loadExploreShelves() }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.white, in: Capsule())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .padding(.horizontal, 24)
                    } else {
                        ForEach(shelves) { shelf in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(shelf.title)
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 20)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 14) {
                                        ForEach(Array(shelf.tracks.enumerated()), id: \.element.id) { index, track in
                                            Button {
                                                playback.play(tracks: shelf.tracks, startingAt: index)
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    ArtworkView(image: nil, remoteURL: track.remoteArtworkURL, cornerRadius: 12)
                                                        .frame(width: 144, height: 144)
                                                    Text(track.title)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(.white)
                                                        .lineLimit(1)
                                                    Text(track.artist)
                                                        .font(.caption)
                                                        .foregroundStyle(ReChordTheme.secondaryText)
                                                        .lineLimit(1)
                                                }
                                                .frame(width: 144, alignment: .leading)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 20)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
            }
            .background(ReChordTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showingSpotify) {
                SpotifyLibraryView(
                    spotify: spotify,
                    historyStore: historyStore,
                    playback: playback
                )
            }
            .task {
                if shelves.isEmpty {
                    await loadExploreShelves()
                }
            }
        }
    }

    private func loadExploreShelves() async {
        isLoadingShelves = true
        loadError = nil
        do {
            shelves = try await YouTubeMusicClient.shared.fetchHomeShelves()
            if shelves.isEmpty {
                AppLog.log("Explore", "Explore returned 0 shelves", level: .info)
            } else {
                AppLog.log("Explore", "Loaded \(shelves.count) shelves", level: .debug)
            }
        } catch {
            loadError = error.localizedDescription
            AppLog.log("Explore", "Failed to load shelves: \(error.localizedDescription)", level: .error)
        }
        isLoadingShelves = false
    }

    private func loadMood(_ mood: String) async {
        isLoadingMood = true
        do {
            moodTracks = try await YouTubeMusicClient.shared.searchSongs(query: mood)
            AppLog.log("Explore", "Loaded \(moodTracks.count) tracks for mood \(mood)", level: .debug)
        } catch {
            moodTracks = []
            AppLog.log("Explore", "Failed to load mood \(mood): \(error.localizedDescription)", level: .error)
        }
        isLoadingMood = false
    }
}

// MARK: - Search Screen (dedicated detached Search button matching upstream)

private enum SearchScope: String, CaseIterable, Identifiable {
    case online = "YouTube Music"
    case local = "Local Library"

    var id: String { rawValue }
}

struct SearchCatalogView: View {
    let playback: PlaybackController
    let libraryStore: LibraryStore
    let onOpenSettings: () -> Void

    @State private var query: String = ""
    @State private var scope: SearchScope = .online
    @State private var onlineResults: [Track] = []
    @State private var isSearching = false
    @State private var searchError: String?

    private let suggestions = ["Stars Align", "Lo-Fi Chill", "OPM Acoustic", "City Pop", "Wuthering Waves OST"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Text("Search")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    ReChordGlassCircleButton(
                        systemImage: "person.crop.circle.fill",
                        label: "Settings",
                        size: 40,
                        iconSize: 19,
                        action: onOpenSettings
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                // Custom OLED pill search field
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ReChordTheme.secondaryText)
                    TextField("Search songs, artists…", text: $query)
                        .foregroundStyle(.white)
                        .submitLabel(.search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("search_text_field")
                        .onSubmit {
                            Task { await runSearch() }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            onlineResults = []
                            searchError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(ReChordTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(ReChordTheme.surfaceElevated, in: Capsule())
                .overlay(Capsule().stroke(ReChordTheme.hairline, lineWidth: 0.8))
                .padding(.horizontal, 20)

                // Scope pills
                HStack(spacing: 8) {
                    ForEach(SearchScope.allCases) { item in
                        let selected = scope == item
                        Button {
                            scope = item
                        } label: {
                            Text(item.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? .black : .white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(selected ? Color.white : ReChordTheme.surfaceElevated, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)

                if scope == .local {
                    let localMatches = libraryStore.search(query: query)
                    if localMatches.isEmpty {
                        Spacer()
                        Text(libraryStore.tracks.isEmpty ? "No local tracks imported yet." : "No matching local tracks.")
                            .font(.subheadline)
                            .foregroundStyle(ReChordTheme.secondaryText)
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(localMatches.enumerated()), id: \.element.id) { idx, track in
                                    Button {
                                        playback.play(tracks: localMatches, startingAt: idx)
                                    } label: {
                                        TrackRowView(
                                            track: track,
                                            artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                            isCurrent: playback.currentTrack?.id == track.id
                                        )
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 6)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
                        }
                    }
                } else {
                    onlineSearchBody
                }
            }
            .background(ReChordTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    @ViewBuilder
    private var onlineSearchBody: some View {
        if isSearching {
            Spacer()
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Searching YouTube Music…")
                    .font(.subheadline)
                    .foregroundStyle(ReChordTheme.secondaryText)
            }
            Spacer()
        } else if let searchError {
            Spacer()
            Text(searchError)
                .font(.subheadline)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Spacer()
        } else if !onlineResults.isEmpty {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(onlineResults) { track in
                        Button {
                            playback.playOnlineTrackWithRadio(track)
                        } label: {
                            TrackRowView(
                                track: track,
                                artwork: nil,
                                isCurrent: playback.currentTrack?.youtubeVideoId == track.youtubeVideoId
                            )
                            .padding(.horizontal, 20)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search_result_row")
                        .contextMenu {
                            Button {
                                playback.enqueueNext(track)
                            } label: {
                                Label("Play Next", systemImage: "text.insert")
                            }
                        }
                    }
                }
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            Task { await runSearch() }
                        } label: {
                            HStack {
                                Image(systemName: "magnifyingglass")
                                Text("Search YouTube Music for \"\(query)\"")
                                    .lineLimit(1)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)
                    }

                    Text("Quick Searches")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)

                    ForEach(suggestions, id: \.self) { term in
                        Button {
                            query = term
                            Task { await runSearch() }
                        } label: {
                            HStack {
                                Image(systemName: "magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(ReChordTheme.secondaryText)
                                Text(term)
                                    .font(.body)
                                    .foregroundStyle(.white)
                                Spacer()
                                Image(systemName: "arrow.up.left")
                                    .font(.caption)
                                    .foregroundStyle(ReChordTheme.secondaryText)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
            }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchError = nil
        do {
            onlineResults = try await YouTubeMusicClient.shared.searchSongs(query: trimmed)
        } catch {
            searchError = error.localizedDescription
        }
        isSearching = false
    }
}
