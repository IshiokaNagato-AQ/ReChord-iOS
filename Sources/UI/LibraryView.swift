// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

private enum LibraryHubRoute: Hashable {
    case spotify
    case spotifyCollection(SpotifyCollectionRoute)
    case spotifyPlaylists([SpotifyPlaylistSummary])
    case downloads
    case cachedSongs
    case localMusic
    case history
    case album(AlbumGroup)
    case artist(ArtistGroup)
}

/// Library Hub matching upstream `dabestakoh/ReChord`'s `LibraryScreen.kt`:
/// When Spotify is connected, Spotify appears first (Liked Songs, Playlists, Top Songs, History),
/// followed by Local Music and on-device album shelves.
struct LibraryView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    let spotify: SpotifyAccountStore
    let spotifyFrontStore: SpotifyFrontScreenStore
    let spotifyQueue: SpotifyQueueCoordinator
    let historyStore: ListeningHistoryStore
    let onOpenSettings: () -> Void
    var scrollToTopToken: Int = 0

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @State private var pushedRoute: LibraryHubRoute?
    @State private var downloadStore = DownloadStore.shared
    @State private var downloadManager = DownloadManager.shared
    @State private var cacheUsage: AudioDiskCacheUsage?

    private var downloadsRowDetail: String {
        let active = downloadManager.inProgressCount
        let count = downloadStore.records.count
        if active > 0 {
            return count > 0 ? "\(count) saved · \(active) active" : "\(active) downloading"
        }
        if count == 0 { return "Offline music" }
        let summary = downloadStore.storageSummary()
        return summary.formattedSummary
    }

    private var cachedSongsRowDetail: String {
        guard let usage = cacheUsage else { return "Temporary cache" }
        if usage.entryCount == 0 && usage.totalBytes <= 0 {
            return "Empty"
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: usage.totalBytes, countStyle: .file)
        let count = usage.fullyCachedCount
        return "\(sizeText) · \(count) \(count == 1 ? "song" : "songs")"
    }

    private func refreshCacheUsageSummary() {
        Task {
            let report = await AudioDiskCache.shared.usageReport()
            await MainActor.run {
                self.cacheUsage = report
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Color.clear.frame(height: 0).id("rechord_scroll_top")
                        HStack {
                        Text("Library")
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

                    if spotify.isConnected {
                        // Spotify section FIRST when connected (Liked Songs, Playlists, Top Songs, History)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Spotify")
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                if let name = spotify.accountName, !name.isEmpty {
                                    Text("· \(name)")
                                        .font(.caption)
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 20)

                            VStack(spacing: 0) {
                                libraryLinkRow(
                                    title: "Liked Songs",
                                    detail: spotifyCountDetail(spotifyFrontStore.likedSongsState, unit: "songs", fallback: "Saved"),
                                    icon: "heart.fill",
                                    iconTint: Color(red: 0.45, green: 0.35, blue: 0.96),
                                    accessibilityId: "library_spotify_liked"
                                ) {
                                    pushedRoute = .spotifyCollection(.likedSongs)
                                }
                                .collectionContextMenu(
                                    title: "Liked Songs",
                                    shareText: "Liked Songs — Spotify",
                                    onPlay: { playSpotifyQuickCollection(.likedSongs, shuffle: false) },
                                    onShuffle: { playSpotifyQuickCollection(.likedSongs, shuffle: true) }
                                )
                                linkDivider
                                libraryLinkRow(
                                    title: "Playlists",
                                    detail: spotifyCountDetail(spotifyFrontStore.playlistsState, unit: "playlists", fallback: "All"),
                                    icon: "music.note.list",
                                    iconTint: ReChordTheme.spotifyGreen,
                                    accessibilityId: "library_spotify_playlists"
                                ) {
                                    if let loaded = spotifyFrontStore.playlistsState.value, !loaded.isEmpty {
                                        pushedRoute = .spotifyPlaylists(loaded)
                                    } else {
                                        pushedRoute = .spotify
                                    }
                                }
                                linkDivider
                                libraryLinkRow(
                                    title: "Top Songs",
                                    detail: spotifyCountDetail(spotifyFrontStore.topSongsState, unit: "songs", fallback: "Most played"),
                                    icon: "chart.bar.fill",
                                    iconTint: ReChordTheme.accentRed,
                                    accessibilityId: "library_spotify_top"
                                ) {
                                    pushedRoute = .spotifyCollection(.topSongs)
                                }
                                .collectionContextMenu(
                                    title: "Top Songs",
                                    shareText: "Top Songs — Spotify",
                                    onPlay: { playSpotifyQuickCollection(.topSongs, shuffle: false) },
                                    onShuffle: { playSpotifyQuickCollection(.topSongs, shuffle: true) }
                                )
                                linkDivider
                                libraryLinkRow(
                                    title: "History",
                                    detail: spotifyCountDetail(spotifyFrontStore.listeningHistoryState, unit: "songs", fallback: "Recent"),
                                    icon: "clock.arrow.circlepath",
                                    iconTint: ReChordTheme.spotifyGreen,
                                    accessibilityId: "library_spotify_history"
                                ) {
                                    pushedRoute = .spotifyCollection(.songsHistory)
                                }
                                .collectionContextMenu(
                                    title: "History",
                                    shareText: "Listening History — Spotify",
                                    onPlay: { playSpotifyQuickCollection(.songsHistory, shuffle: false) },
                                    onShuffle: { playSpotifyQuickCollection(.songsHistory, shuffle: true) }
                                )
                                linkDivider
                                libraryLinkRow(
                                    title: "Spotify Account & Import",
                                    detail: spotify.accountName ?? "Connected",
                                    icon: "dot.radiowaves.left.and.right",
                                    iconTint: ReChordTheme.spotifyGreen,
                                    accessibilityId: "library_link_spotify"
                                ) {
                                    pushedRoute = .spotify
                                }
                            }
                            .padding(.horizontal, 20)
                        }

                        // Local Music & On-Device section underneath Spotify
                        VStack(alignment: .leading, spacing: 8) {
                            Text("On This Device")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)

                            VStack(spacing: 0) {
                                libraryLinkRow(
                                    title: "Downloads",
                                    detail: downloadsRowDetail,
                                    icon: "arrow.down.circle.fill",
                                    iconTint: ReChordTheme.spotifyGreen,
                                    accessibilityId: "library_link_downloads"
                                ) {
                                    pushedRoute = .downloads
                                }
                                linkDivider
                                libraryLinkRow(
                                    title: "Cached Songs",
                                    detail: cachedSongsRowDetail,
                                    icon: "internaldrive.fill",
                                    iconTint: .cyan,
                                    accessibilityId: "library_link_cached"
                                ) {
                                    pushedRoute = .cachedSongs
                                }
                                linkDivider
                                libraryLinkRow(
                                    title: "Local Music",
                                    detail: libraryStore.tracks.isEmpty ? "Import files" : "\(libraryStore.tracks.count) tracks",
                                    icon: "folder.fill",
                                    iconTint: .white,
                                    accessibilityId: "library_link_local"
                                ) {
                                    pushedRoute = .localMusic
                                }
                                linkDivider
                                libraryLinkRow(
                                    title: "On-Device History",
                                    detail: historyStore.entries.isEmpty ? "Empty" : "\(historyStore.entries.count) songs",
                                    icon: "clock",
                                    iconTint: .white,
                                    accessibilityId: "library_link_history"
                                ) {
                                    pushedRoute = .history
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    } else {
                        ConnectSpotifyBannerCard {
                            pushedRoute = .spotify
                        }

                        // Upstream LibraryLinkList rows
                        VStack(spacing: 0) {
                            libraryLinkRow(
                                title: "Spotify",
                                detail: "Connect",
                                icon: "dot.radiowaves.left.and.right",
                                iconTint: ReChordTheme.spotifyGreen,
                                accessibilityId: "library_link_spotify"
                            ) {
                                pushedRoute = .spotify
                            }
                            linkDivider
                            libraryLinkRow(
                                title: "Downloads",
                                detail: downloadsRowDetail,
                                icon: "arrow.down.circle.fill",
                                iconTint: ReChordTheme.spotifyGreen,
                                accessibilityId: "library_link_downloads"
                            ) {
                                pushedRoute = .downloads
                            }
                            linkDivider
                            libraryLinkRow(
                                title: "Cached Songs",
                                detail: cachedSongsRowDetail,
                                icon: "internaldrive.fill",
                                iconTint: .cyan,
                                accessibilityId: "library_link_cached"
                            ) {
                                pushedRoute = .cachedSongs
                            }
                            linkDivider
                            libraryLinkRow(
                                title: "Local Music",
                                detail: libraryStore.tracks.isEmpty ? "Import files" : "\(libraryStore.tracks.count) tracks",
                                icon: "folder.fill",
                                iconTint: .white,
                                accessibilityId: "library_link_local"
                            ) {
                                pushedRoute = .localMusic
                            }
                            linkDivider
                            libraryLinkRow(
                                title: "Listening History",
                                detail: historyStore.entries.isEmpty ? "Empty" : "\(historyStore.entries.count) songs",
                                icon: "clock.arrow.circlepath",
                                iconTint: .white,
                                accessibilityId: "library_link_history"
                            ) {
                                pushedRoute = .history
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    // On-Device Albums preview shelf (if user has imported local music)
                    if !libraryStore.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("On Device")
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                Spacer()
                                Button("Show all") {
                                    pushedRoute = .localMusic
                                }
                                .font(.subheadline)
                                .foregroundStyle(ReChordTheme.secondaryText)
                            }
                            .padding(.horizontal, 20)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(libraryStore.albums.prefix(12)) { album in
                                        NavigationLink {
                                            AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkView(
                                                    image: libraryStore.artworkImage(for: album.artworkFileName),
                                                    cornerRadius: 12
                                                )
                                                .frame(width: 144, height: 144)
                                                Text(album.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                Text(album.artist)
                                                    .font(.caption)
                                                    .foregroundStyle(ReChordTheme.secondaryText)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 144, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .collectionContextMenu(
                                            title: album.title,
                                            shareText: "\(album.title) — \(album.artist)",
                                            onPlay: {
                                                playback.playInOrder(tracks: album.tracks, startingAt: 0)
                                            },
                                            onShuffle: {
                                                playback.playShuffled(tracks: album.tracks)
                                            },
                                            onPlayNext: {
                                                TrackQueueActionHelper.playNext(album.tracks, playback: playback)
                                            },
                                            onAddToQueue: {
                                                TrackQueueActionHelper.addToQueue(album.tracks, playback: playback)
                                            }
                                        )
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    // Recent History quick rows if present
                    if !historyStore.recentTracks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Recently Played")
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                Spacer()
                                Button("Show all") {
                                    pushedRoute = .history
                                }
                                .font(.subheadline)
                                .foregroundStyle(ReChordTheme.secondaryText)
                            }
                            .padding(.horizontal, 20)

                            LazyVStack(spacing: 2) {
                                ForEach(Array(historyStore.recentTracks.prefix(6).enumerated()), id: \.element.id) { index, track in
                                    let matchedArtist = libraryStore.matchingArtist(for: track)
                                    let matchedAlbum = libraryStore.matchingAlbum(for: track)
                                    let goToArtist: (() -> Void)? = matchedArtist.map { artist in
                                        { pushedRoute = .artist(artist) }
                                    }
                                    let goToAlbum: (() -> Void)? = matchedAlbum.map { album in
                                        { pushedRoute = .album(album) }
                                    }
                                    let removeLocal: (() -> Void)? = track.isOnline ? nil : {
                                        libraryStore.removeTrack(track)
                                    }

                                    HStack(spacing: 4) {
                                        Button {
                                            if track.isOnline {
                                                playback.playOnlineTrackWithRadio(track)
                                            } else {
                                                playback.play(tracks: historyStore.recentTracks, startingAt: index)
                                            }
                                        } label: {
                                            TrackRowView(
                                                track: track,
                                                artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                                isCurrent: playback.currentTrack?.id == track.id
                                            )
                                            .padding(.vertical, 6)
                                        }
                                        .buttonStyle(.plain)

                                        TrackMoreButton(
                                            track: track,
                                            playback: playback,
                                            onGoToArtist: goToArtist,
                                            onGoToAlbum: goToAlbum,
                                            onRemoveFromLibrary: removeLocal
                                        )
                                    }
                                    .padding(.leading, 20)
                                    .padding(.trailing, 12)
                                    .trackContextMenu(
                                        track: track,
                                        playback: playback,
                                        onGoToArtist: goToArtist,
                                        onGoToAlbum: goToAlbum,
                                        onRemoveFromLibrary: removeLocal
                                    )
                                }
                            }
                        }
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
            .background(ReChordTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $pushedRoute) { route in
                switch route {
                case .spotify:
                    SpotifyLibraryView(
                        spotify: spotify,
                        historyStore: historyStore,
                        playback: playback,
                        spotifyQueue: spotifyQueue
                    )
                case .spotifyCollection(let collectionRoute):
                    SpotifyCollectionDetailView(
                        route: collectionRoute,
                        spotify: spotify,
                        historyStore: historyStore,
                        playback: playback,
                        spotifyQueue: spotifyQueue
                    )
                case .spotifyPlaylists(let playlists):
                    SpotifyPlaylistsListView(
                        title: "Playlists",
                        playlists: playlists,
                        spotify: spotify,
                        historyStore: historyStore,
                        playback: playback,
                        spotifyQueue: spotifyQueue
                    )
                case .downloads:
                    DownloadsView(playback: playback)
                case .cachedSongs:
                    CachedSongsView(historyStore: historyStore, playback: playback)
                case .localMusic:
                    LocalMusicView(libraryStore: libraryStore, playback: playback)
                case .history:
                    ListeningHistoryView(
                        historyStore: historyStore,
                        libraryStore: libraryStore,
                        playback: playback
                    )
                case .album(let album):
                    AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
                case .artist(let artist):
                    ArtistDetailView(artist: artist, libraryStore: libraryStore, playback: playback)
                }
            }
            .task(id: spotify.isConnected) {
                await spotifyFrontStore.loadAllIfNeeded(isConnected: spotify.isConnected)
            }
            .onAppear {
                downloadStore.reconcileWithDisk()
                refreshCacheUsageSummary()
            }
            .onChange(of: pushedRoute) { _, newRoute in
                if newRoute == nil {
                    refreshCacheUsageSummary()
                }
            }
        }
    }

    private func playSpotifyQuickCollection(_ route: SpotifyCollectionRoute, shuffle: Bool) {
        Task {
            let loaded: [SpotifyTrackReference]
            switch route {
            case .likedSongs:
                if let cached = spotifyFrontStore.likedSongsState.value, !cached.isEmpty {
                    loaded = cached
                } else {
                    loaded = (try? await spotify.likedTracks()) ?? []
                }
            case .topSongs:
                if let cached = spotifyFrontStore.topSongsState.value, !cached.isEmpty {
                    loaded = cached
                } else {
                    loaded = (try? await spotify.topTracks()) ?? []
                }
            case .songsHistory:
                if let cached = spotifyFrontStore.listeningHistoryState.value, !cached.isEmpty {
                    loaded = cached
                } else {
                    loaded = (try? await spotify.recentlyPlayed()) ?? []
                }
            case .playlist(let playlist):
                loaded = (try? await spotify.playlistTracks(id: playlist.id)) ?? []
            case .publicImport(_, let tracks):
                loaded = tracks
            }
            guard !loaded.isEmpty else { return }
            let sink = PlaybackControllerSink(playback: playback)
            await spotifyQueue.playList(loaded, startingAt: 0, shuffle: shuffle, sink: sink)
        }
    }

    private func spotifyCountDetail<Item: Equatable>(
        _ state: ShelfLoadState<[Item]>,
        unit: String,
        fallback: String
    ) -> String {
        switch state {
        case .loaded(let items):
            return "\(items.count) \(unit)"
        case .loading:
            return "Loading…"
        case .failed:
            return "Tap to open"
        case .idle:
            return fallback
        }
    }

    private func libraryLinkRow(
        title: String,
        detail: String,
        icon: String,
        iconTint: Color,
        accessibilityId: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(iconTint)
                    .frame(width: 28)
                Text(title)
                    .font(.body)
                    .foregroundStyle(.white)
                Spacer()
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(ReChordTheme.secondaryText)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReChordTheme.secondaryText.opacity(0.6))
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityId)
    }

    private var linkDivider: some View {
        Rectangle()
            .fill(ReChordTheme.hairline)
            .frame(height: 0.6)
            .padding(.leading, 42)
    }
}

// MARK: - Local Music Screen (matching upstream local-music.jpg)

private enum LocalMusicTab: String, CaseIterable, Identifiable {
    case songs = "Songs"
    case hiRes = "Hi-Res"
    case albums = "Albums"
    case artists = "Artists"

    var id: String { rawValue }
}

struct LocalMusicView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController

    @State private var selectedTab: LocalMusicTab = .songs
    @State private var searchText: String = ""
    @State private var pickerMode: ImportPickerMode?
    @State private var selectedAlbum: AlbumGroup?
    @State private var selectedArtist: ArtistGroup?

    private var filteredTracks: [Track] {
        let base = libraryStore.search(query: searchText)
        if selectedTab == .hiRes {
            return base.filter(\.isHiRes)
        }
        return base
    }

    private var totalDurationSeconds: Double {
        libraryStore.tracks.reduce(0) { $0 + $1.durationSeconds }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Centered Local Music header matching upstream local-music.jpg
                VStack(spacing: 4) {
                    Text("Local Music")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                    Text("Audio files on device")
                        .font(.subheadline)
                        .foregroundStyle(ReChordTheme.secondaryText)
                    Text("\(libraryStore.tracks.count) Tracks · \(TimeFormatting.hoursMinutes(totalDurationSeconds))")
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText.opacity(0.85))
                }
                .padding(.top, 8)

                // Play + Shuffle pill buttons
                HStack(spacing: 12) {
                    Button {
                        if !filteredTracks.isEmpty {
                            playback.playInOrder(tracks: filteredTracks, startingAt: 0)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text("Play").font(.headline)
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(filteredTracks.isEmpty)

                    Button {
                        if !filteredTracks.isEmpty {
                            playback.playShuffled(tracks: filteredTracks)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "shuffle")
                            Text("Shuffle").font(.headline)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(ReChordTheme.surfaceElevated, in: Capsule())
                        .overlay(Capsule().stroke(ReChordTheme.outline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(filteredTracks.isEmpty)
                }
                .padding(.horizontal, 20)

                // Pill segmented tabs (Songs / Hi-Res / Albums / Artists)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(LocalMusicTab.allCases) { tab in
                            let active = selectedTab == tab
                            Button {
                                selectedTab = tab
                            } label: {
                                Text(tab.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(active ? .white : ReChordTheme.secondaryText)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(active ? ReChordTheme.outline : Color.clear, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                    .background(ReChordTheme.surfaceContainer, in: Capsule())
                    .padding(.horizontal, 20)
                }

                if libraryStore.isScanning, let status = libraryStore.scanStatus {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(ReChordTheme.secondaryText)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                }

                if let error = libraryStore.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                }

                if libraryStore.tracks.isEmpty && !libraryStore.isScanning {
                    emptyLocalState
                } else {
                    switch selectedTab {
                    case .songs, .hiRes:
                        if filteredTracks.isEmpty {
                            Text(selectedTab == .hiRes ? "No Hi-Res lossless tracks (24-bit or >48 kHz) found yet." : "No matching songs.")
                                .font(.subheadline)
                                .foregroundStyle(ReChordTheme.secondaryText)
                                .padding(.vertical, 36)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                                    let matchedArtist = libraryStore.matchingArtist(for: track)
                                    let matchedAlbum = libraryStore.matchingAlbum(for: track)
                                    let goToArtist: (() -> Void)? = matchedArtist.map { artist in
                                        { selectedArtist = artist }
                                    }
                                    let goToAlbum: (() -> Void)? = matchedAlbum.map { album in
                                        { selectedAlbum = album }
                                    }
                                    let removeLocal: (() -> Void)? = track.isOnline ? nil : {
                                        libraryStore.removeTrack(track)
                                    }

                                    HStack(spacing: 4) {
                                        Button {
                                            playback.play(tracks: filteredTracks, startingAt: index)
                                        } label: {
                                            TrackRowView(
                                                track: track,
                                                artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                                isCurrent: playback.currentTrack?.id == track.id
                                            )
                                            .padding(.vertical, 8)
                                        }
                                        .buttonStyle(.plain)

                                        TrackMoreButton(
                                            track: track,
                                            playback: playback,
                                            onGoToArtist: goToArtist,
                                            onGoToAlbum: goToAlbum,
                                            onRemoveFromLibrary: removeLocal
                                        )
                                    }
                                    .padding(.leading, 20)
                                    .padding(.trailing, 12)
                                    .trackContextMenu(
                                        track: track,
                                        playback: playback,
                                        onGoToArtist: goToArtist,
                                        onGoToAlbum: goToAlbum,
                                        onRemoveFromLibrary: removeLocal
                                    )
                                }
                            }
                        }
                    case .albums:
                        let albums = LibraryStore.groupAlbums(from: libraryStore.search(query: searchText))
                        let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(albums) { album in
                                NavigationLink {
                                    AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ArtworkView(image: libraryStore.artworkImage(for: album.artworkFileName), cornerRadius: 12)
                                            .aspectRatio(1, contentMode: .fit)
                                        Text(album.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(album.artist)
                                            .font(.caption)
                                            .foregroundStyle(ReChordTheme.secondaryText)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .collectionContextMenu(
                                    title: album.title,
                                    shareText: "\(album.title) — \(album.artist)",
                                    onPlay: {
                                        playback.playInOrder(tracks: album.tracks, startingAt: 0)
                                    },
                                    onShuffle: {
                                        playback.playShuffled(tracks: album.tracks)
                                    },
                                    onPlayNext: {
                                        TrackQueueActionHelper.playNext(album.tracks, playback: playback)
                                    },
                                    onAddToQueue: {
                                        TrackQueueActionHelper.addToQueue(album.tracks, playback: playback)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 20)
                    case .artists:
                        let artists = LibraryStore.groupArtists(from: libraryStore.search(query: searchText))
                        LazyVStack(spacing: 4) {
                            ForEach(artists) { artist in
                                NavigationLink {
                                    ArtistDetailView(artist: artist, libraryStore: libraryStore, playback: playback)
                                } label: {
                                    HStack(spacing: 12) {
                                        Circle()
                                            .fill(ReChordTheme.surfaceElevated)
                                            .frame(width: 46, height: 46)
                                            .overlay {
                                                Image(systemName: "person.fill")
                                                    .foregroundStyle(.white.opacity(0.8))
                                            }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(artist.name)
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.white)
                                            Text("\(artist.albumCount) \(artist.albumCount == 1 ? "album" : "albums") · \(artist.tracks.count) \(artist.tracks.count == 1 ? "song" : "songs")")
                                                .font(.caption)
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(ReChordTheme.secondaryText)
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)
                                .collectionContextMenu(
                                    title: artist.name,
                                    shareText: artist.name,
                                    onPlay: {
                                        playback.playInOrder(tracks: artist.tracks, startingAt: 0)
                                    },
                                    onShuffle: {
                                        playback.playShuffled(tracks: artist.tracks)
                                    },
                                    onPlayNext: {
                                        TrackQueueActionHelper.playNext(artist.tracks, playback: playback)
                                    },
                                    onAddToQueue: {
                                        TrackQueueActionHelper.addToQueue(artist.tracks, playback: playback)
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        pickerMode = .folders
                    } label: {
                        Label("Import Music Folder…", systemImage: "folder.badge.plus")
                    }
                    Button {
                        pickerMode = .audioFiles
                    } label: {
                        Label("Import Audio Files…", systemImage: "doc.badge.plus")
                    }
                    if !libraryStore.folders.isEmpty {
                        Divider()
                        Button {
                            Task { await libraryStore.rescanFolders() }
                        } label: {
                            Label("Rescan Imported Folders", systemImage: "arrow.clockwise")
                        }
                    }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                        .foregroundStyle(.white)
                }
            }
        }
        .sheet(item: $pickerMode) { mode in
            DocumentPicker(mode: mode) { urls in
                Task { await libraryStore.importURLs(urls) }
            }
        }
        .navigationDestination(item: $selectedAlbum) { album in
            AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
        }
        .navigationDestination(item: $selectedArtist) { artist in
            ArtistDetailView(artist: artist, libraryStore: libraryStore, playback: playback)
        }
    }

    private var emptyLocalState: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.house.fill")
                .font(.system(size: 40))
                .foregroundStyle(ReChordTheme.secondaryText)
            Text("No Local Music Yet")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Import folders or FLAC, MP3, and M4A/ALAC files from the Files app. Files stay in place via security-scoped bookmarks.")
                .font(.caption)
                .foregroundStyle(ReChordTheme.secondaryText)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Import Folder") {
                    pickerMode = .folders
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color.white, in: Capsule())

                Button("Import Files") {
                    pickerMode = .audioFiles
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(ReChordTheme.surfaceElevated, in: Capsule())
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 36)
    }
}

// MARK: - Listening History View (Recent & Top Played)

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case recent = "Songs History"
    case top = "Top Songs"

    var id: String { rawValue }
}

struct ListeningHistoryView: View {
    let historyStore: ListeningHistoryStore
    let libraryStore: LibraryStore
    let playback: PlaybackController

    @State private var filter: HistoryFilter = .recent
    @State private var selectedAlbum: AlbumGroup?
    @State private var selectedArtist: ArtistGroup?

    private var displayedEntries: [ListeningHistoryEntry] {
        switch filter {
        case .recent: return ListeningHistoryStore.sortedRecent(historyStore.entries)
        case .top: return ListeningHistoryStore.sortedTop(historyStore.entries)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 6) {
                    ForEach(HistoryFilter.allCases) { item in
                        let active = filter == item
                        Button {
                            filter = item
                        } label: {
                            Text(item.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(active ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(active ? Color.white : ReChordTheme.surfaceElevated, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                if displayedEntries.isEmpty {
                    Text("Songs you play in \(AppBranding.currentDisplayName) will appear here automatically.")
                        .font(.subheadline)
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 48)
                } else {
                    let tracks = displayedEntries.map(\.track)
                    LazyVStack(spacing: 2) {
                        ForEach(Array(displayedEntries.enumerated()), id: \.element.id) { index, entry in
                            let matchedArtist = libraryStore.matchingArtist(for: entry.track)
                            let matchedAlbum = libraryStore.matchingAlbum(for: entry.track)
                            let goToArtist: (() -> Void)? = matchedArtist.map { artist in
                                { selectedArtist = artist }
                            }
                            let goToAlbum: (() -> Void)? = matchedAlbum.map { album in
                                { selectedAlbum = album }
                            }
                            let removeLocal: (() -> Void)? = entry.track.isOnline ? nil : {
                                libraryStore.removeTrack(entry.track)
                            }

                            HStack(spacing: 4) {
                                Button {
                                    if entry.track.isOnline {
                                        playback.playOnlineTrackWithRadio(entry.track)
                                    } else {
                                        playback.play(tracks: tracks, startingAt: index)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        if filter == .top {
                                            Text("\(index + 1)")
                                                .font(.caption.weight(.bold).monospacedDigit())
                                                .foregroundStyle(index < 3 ? ReChordTheme.accentRed : ReChordTheme.secondaryText)
                                                .frame(width: 22, alignment: .trailing)
                                        }
                                        TrackRowView(
                                            track: entry.track,
                                            artwork: libraryStore.artworkImage(for: entry.track.artworkFileName),
                                            isCurrent: playback.currentTrack?.id == entry.track.id
                                        )
                                        if filter == .top {
                                            Text("\(entry.playCount)×")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                        }
                                    }
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)

                                TrackMoreButton(
                                    track: entry.track,
                                    playback: playback,
                                    onGoToArtist: goToArtist,
                                    onGoToAlbum: goToAlbum,
                                    onRemoveFromLibrary: removeLocal
                                )
                            }
                            .padding(.leading, 20)
                            .padding(.trailing, 12)
                            .trackContextMenu(
                                track: entry.track,
                                playback: playback,
                                onGoToArtist: goToArtist,
                                onGoToAlbum: goToAlbum,
                                onRemoveFromLibrary: removeLocal
                            )
                        }
                    }
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !historyStore.entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear", role: .destructive) {
                        historyStore.clear()
                    }
                    .foregroundStyle(.red)
                }
            }
        }
        .navigationDestination(item: $selectedAlbum) { album in
            AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
        }
        .navigationDestination(item: $selectedArtist) { artist in
            ArtistDetailView(artist: artist, libraryStore: libraryStore, playback: playback)
        }
    }
}

// MARK: - Shared Track Row & Album/Artist Details

struct TrackRowView: View {
    let track: Track
    let artwork: UIImage?
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(
                image: artwork,
                remoteURL: track.remoteArtworkURL,
                cornerRadius: 8,
                resolution: .thumbnail
            )
                .frame(width: 48, height: 48)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.black.opacity(0.45))
                        Image(systemName: "waveform")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    TrackDownloadedBadge(track: track)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if track.isHiRes {
                HiResPillBadge()
            } else if track.durationSeconds > 0 {
                Text(TimeFormatting.mmss(track.durationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReChordTheme.secondaryText)
            }
        }
        .contentShape(Rectangle())
    }
}

struct AlbumDetailView: View {
    let album: AlbumGroup
    let libraryStore: LibraryStore
    let playback: PlaybackController

    @State private var selectedArtist: ArtistGroup?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 12) {
                    ArtworkView(image: libraryStore.artworkImage(for: album.artworkFileName), cornerRadius: 16)
                        .frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.6), radius: 22, y: 12)

                    VStack(spacing: 4) {
                        Text(album.title)
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                        Text(album.artist)
                            .font(.subheadline)
                            .foregroundStyle(ReChordTheme.secondaryText)
                        HStack(spacing: 8) {
                            if let year = album.year {
                                Text(String(year))
                            }
                            Text("\(album.tracks.count) tracks")
                            Text(TimeFormatting.mmss(album.totalDurationSeconds))
                        }
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText.opacity(0.85))
                    }

                    HStack(spacing: 12) {
                        Button {
                            playback.playInOrder(tracks: album.tracks, startingAt: 0)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.headline)
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            playback.playShuffled(tracks: album.tracks)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(ReChordTheme.surfaceElevated, in: Capsule())
                                .overlay(Capsule().stroke(ReChordTheme.outline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                }
                .padding(.top, 8)

                LazyVStack(spacing: 0) {
                    ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
                        let matchedArtist = libraryStore.matchingArtist(for: track)
                        let goToArtist: (() -> Void)? = matchedArtist.map { artist in
                            { selectedArtist = artist }
                        }
                        let removeLocal: (() -> Void)? = track.isOnline ? nil : {
                            libraryStore.removeTrack(track)
                        }

                        HStack(spacing: 4) {
                            Button {
                                playback.play(tracks: album.tracks, startingAt: index)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(track.trackNumber.map(String.init) ?? "\(index + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                        .frame(width: 24, alignment: .trailing)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.body)
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(track.qualitySummary)
                                            .font(.caption2)
                                            .foregroundStyle(ReChordTheme.secondaryText)
                                    }

                                    Spacer()

                                    if track.isHiRes {
                                        HiResPillBadge()
                                    }
                                    Text(TimeFormatting.mmss(track.durationSeconds))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            TrackMoreButton(
                                track: track,
                                playback: playback,
                                onGoToArtist: goToArtist,
                                onRemoveFromLibrary: removeLocal
                            )
                        }
                        .padding(.leading, 20)
                        .padding(.trailing, 12)
                        .trackContextMenu(
                            track: track,
                            playback: playback,
                            onGoToArtist: goToArtist,
                            onRemoveFromLibrary: removeLocal
                        )
                    }
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CollectionMoreButton(
                    title: album.title,
                    shareText: "\(album.title) — \(album.artist)",
                    onPlay: {
                        playback.playInOrder(tracks: album.tracks, startingAt: 0)
                    },
                    onShuffle: {
                        playback.playShuffled(tracks: album.tracks)
                    },
                    onPlayNext: {
                        TrackQueueActionHelper.playNext(album.tracks, playback: playback)
                    },
                    onAddToQueue: {
                        TrackQueueActionHelper.addToQueue(album.tracks, playback: playback)
                    }
                )
            }
        }
        .navigationDestination(item: $selectedArtist) { artist in
            ArtistDetailView(artist: artist, libraryStore: libraryStore, playback: playback)
        }
    }
}

struct ArtistDetailView: View {
    let artist: ArtistGroup
    let libraryStore: LibraryStore
    let playback: PlaybackController

    @State private var selectedAlbum: AlbumGroup?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(Array(artist.tracks.enumerated()), id: \.element.id) { index, track in
                    let matchedAlbum = libraryStore.matchingAlbum(for: track)
                    let goToAlbum: (() -> Void)? = matchedAlbum.map { album in
                        { selectedAlbum = album }
                    }
                    let removeLocal: (() -> Void)? = track.isOnline ? nil : {
                        libraryStore.removeTrack(track)
                    }

                    HStack(spacing: 4) {
                        Button {
                            playback.play(tracks: artist.tracks, startingAt: index)
                        } label: {
                            TrackRowView(
                                track: track,
                                artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                isCurrent: playback.currentTrack?.id == track.id
                            )
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)

                        TrackMoreButton(
                            track: track,
                            playback: playback,
                            onGoToAlbum: goToAlbum,
                            onRemoveFromLibrary: removeLocal
                        )
                    }
                    .padding(.leading, 20)
                    .padding(.trailing, 12)
                    .trackContextMenu(
                        track: track,
                        playback: playback,
                        onGoToAlbum: goToAlbum,
                        onRemoveFromLibrary: removeLocal
                    )
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationTitle(artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CollectionMoreButton(
                    title: artist.name,
                    shareText: artist.name,
                    onPlay: {
                        playback.playInOrder(tracks: artist.tracks, startingAt: 0)
                    },
                    onShuffle: {
                        playback.playShuffled(tracks: artist.tracks)
                    },
                    onPlayNext: {
                        TrackQueueActionHelper.playNext(artist.tracks, playback: playback)
                    },
                    onAddToQueue: {
                        TrackQueueActionHelper.addToQueue(artist.tracks, playback: playback)
                    }
                )
            }
        }
        .navigationDestination(item: $selectedAlbum) { album in
            AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
        }
    }
}

private extension LibraryStore {
    func matchingAlbum(for track: Track) -> AlbumGroup? {
        let target = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        return albums.first { $0.title.caseInsensitiveCompare(target) == .orderedSame }
    }

    func matchingArtist(for track: Track) -> ArtistGroup? {
        let target = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        return artists.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
    }
}
