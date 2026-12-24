// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

/// Navigation destination for Phase 2.5 Spotify front-screen & Library "See all" actions.
enum SpotifyFrontDestination: Hashable {
    case connect
    case collection(SpotifyCollectionRoute)
    case allPlaylists(title: String, playlists: [SpotifyPlaylistSummary])
}

// MARK: - Home Source Switch (`Spotify | YouTube Music | Mixed`)

struct HomeSourceSwitchBar: View {
    let selection: HomeContentSource
    let onSelect: (HomeContentSource) -> Void

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation

    var body: some View {
        HStack(spacing: 4) {
            ForEach(HomeContentSource.allCases) { option in
                let isSelected = selection == option
                Button {
                    guard selection != option else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    if reduceAnimation {
                        onSelect(option)
                    } else {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            onSelect(option)
                        }
                    }
                } label: {
                    Text(option.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                        .background {
                            if isSelected {
                                Capsule().fill(Color.white)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("home_source_\(option.rawValue)")
            }
        }
        .padding(4)
        .background(ReChordTheme.surfaceElevated, in: Capsule())
        .overlay(Capsule().stroke(ReChordTheme.hairline, lineWidth: 0.8))
        .padding(.horizontal, 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home_source_switch")
    }
}

// MARK: - Compact "Connect Spotify" Card

struct ConnectSpotifyBannerCard: View {
    let onConnect: () -> Void

    var body: some View {
        Button(action: onConnect) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(ReChordTheme.spotifyGreen)
                        .frame(width: 40, height: 40)
                    Image(systemName: "music.note.list")
                        .font(.subheadline.bold())
                        .foregroundStyle(.black)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect Spotify")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Make Spotify your front page — Liked Songs, Playlists, Mixes & Top Songs")
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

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
        .accessibilityIdentifier("connect_spotify_card")
    }
}

// MARK: - Spotify Front-Screen Shelves

struct SpotifyHomeShelfSection: View {
    let kind: SpotifyShelfKind
    let frontStore: SpotifyFrontScreenStore
    let spotifyQueue: SpotifyQueueCoordinator
    let playback: PlaybackController
    var historyStore: ListeningHistoryStore? = nil
    var spotify: SpotifyAccountStore? = nil
    let onSeeAll: (SpotifyFrontDestination) -> Void

    var body: some View {
        switch kind {
        case .likedSongs:
            trackShelf(
                title: likedSongsTitle,
                state: frontStore.likedSongsState,
                fallbackLocalTracks: [],
                seeAllDestination: .collection(.likedSongs),
                onRetry: { Task { await frontStore.loadLikedSongs(force: true) } }
            )
        case .yourPlaylists:
            playlistShelf(
                title: "Your Playlists",
                state: frontStore.playlistsState,
                seeAllDestination: { playlists in
                    .allPlaylists(title: "Your Playlists", playlists: playlists)
                },
                onRetry: { Task { await frontStore.loadPlaylists(force: true) } }
            )
        case .madeForYou:
            let mixes = frontStore.madeForYouPlaylists
            if !mixes.isEmpty {
                loadedPlaylistShelf(
                    title: "Made for you",
                    playlists: mixes,
                    seeAllDestination: .allPlaylists(title: "Made for you", playlists: mixes)
                )
            }
        case .yourTopSongs:
            trackShelf(
                title: "Your Top Songs",
                state: frontStore.topSongsState,
                fallbackLocalTracks: historyStore?.topTracks ?? [],
                seeAllDestination: .collection(.topSongs),
                onRetry: { Task { await frontStore.loadTopSongs(force: true) } }
            )
        case .listeningHistory:
            trackShelf(
                title: "Listening History",
                state: frontStore.listeningHistoryState,
                fallbackLocalTracks: historyStore?.recentTracks ?? [],
                seeAllDestination: .collection(.songsHistory),
                onRetry: { Task { await frontStore.loadListeningHistory(force: true) } }
            )
        }
    }

    private var likedSongsTitle: String {
        if let tracks = frontStore.likedSongsState.value, !tracks.isEmpty {
            return "Liked Songs (\(tracks.count))"
        }
        return "Liked Songs"
    }

    @ViewBuilder
    private func shelfHeader(title: String, seeAllAction: (() -> Void)?) -> some View {
        HStack {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
            Spacer()
            if let seeAllAction {
                Button("See all", action: seeAllAction)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ReChordTheme.secondaryText)
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func trackShelf(
        title: String,
        state: ShelfLoadState<[SpotifyTrackReference]>,
        fallbackLocalTracks: [Track],
        seeAllDestination: SpotifyFrontDestination,
        onRetry: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            shelfHeader(title: title) {
                onSeeAll(seeAllDestination)
            }

            switch state {
            case .idle, .loading:
                ReChordShelfSkeleton(count: 4)
            case .failed(let message):
                if !fallbackLocalTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("From ReChord History · \(message)")
                                .font(.caption)
                                .foregroundStyle(ReChordTheme.secondaryText)
                                .lineLimit(1)
                            Spacer()
                            Button("Retry", action: onRetry)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 20)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(Array(fallbackLocalTracks.prefix(16).enumerated()), id: \.element.id) { index, track in
                                    Button {
                                        if track.isOnline {
                                            playback.play(tracks: fallbackLocalTracks, startingAt: index)
                                        } else {
                                            playback.play(tracks: fallbackLocalTracks, startingAt: index)
                                        }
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
                                    .trackContextMenu(
                                        track: track,
                                        playback: playback
                                    )
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                } else {
                    shelfRetryCard(message: message, onRetry: onRetry)
                }
            case .loaded(let tracks):
                if tracks.isEmpty {
                    shelfEmptyNote("No tracks yet")
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(Array(tracks.prefix(16).enumerated()), id: \.element.id) { index, ref in
                                let unavailable = spotifyQueue.isUnavailable(ref.id)
                                let isMatching = spotifyQueue.matchingTrackId == ref.id
                                Button {
                                    Task {
                                        let sink = PlaybackControllerSink(playback: playback)
                                        await spotifyQueue.playList(tracks, startingAt: index, shuffle: false, sink: sink)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ZStack {
                                            ArtworkView(image: nil, remoteURL: ref.imageURL, cornerRadius: 12)
                                                .frame(width: 144, height: 144)
                                            if isMatching {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(.black.opacity(0.45))
                                                ProgressView().tint(.white)
                                            }
                                        }
                                        Text(ref.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(unavailable ? ReChordTheme.secondaryText : .white)
                                            .lineLimit(1)
                                        Text(unavailable ? "Unavailable" : (ref.artist.isEmpty ? "Spotify" : ref.artist))
                                            .font(.caption)
                                            .foregroundStyle(ReChordTheme.secondaryText)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 144, alignment: .leading)
                                    .opacity(unavailable ? 0.45 : 1.0)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    SpotifyTrackMenuContent(
                                        reference: ref,
                                        playback: playback,
                                        spotifyQueue: spotifyQueue,
                                        onPlay: {
                                            Task {
                                                let sink = PlaybackControllerSink(playback: playback)
                                                await spotifyQueue.playList(tracks, startingAt: index, shuffle: false, sink: sink)
                                            }
                                        }
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func playlistShelf(
        title: String,
        state: ShelfLoadState<[SpotifyPlaylistSummary]>,
        seeAllDestination: @escaping ([SpotifyPlaylistSummary]) -> SpotifyFrontDestination,
        onRetry: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state {
            case .idle, .loading:
                shelfHeader(title: title, seeAllAction: nil)
                ReChordShelfSkeleton(count: 4)
            case .failed(let message):
                shelfHeader(title: title, seeAllAction: nil)
                shelfRetryCard(message: message, onRetry: onRetry)
            case .loaded(let playlists):
                if playlists.isEmpty {
                    shelfHeader(title: title, seeAllAction: nil)
                    shelfEmptyNote("No playlists found")
                } else {
                    loadedPlaylistShelf(
                        title: title,
                        playlists: playlists,
                        seeAllDestination: seeAllDestination(playlists)
                    )
                }
            }
        }
    }

    private func loadedPlaylistShelf(
        title: String,
        playlists: [SpotifyPlaylistSummary],
        seeAllDestination: SpotifyFrontDestination
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            shelfHeader(title: title) {
                onSeeAll(seeAllDestination)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(playlists.prefix(16)) { playlist in
                        Button {
                            onSeeAll(.collection(.playlist(playlist)))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(image: nil, remoteURL: playlist.imageURL, cornerRadius: 12)
                                    .frame(width: 144, height: 144)
                                Text(playlist.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(playlistSubtitle(playlist))
                                    .font(.caption)
                                    .foregroundStyle(ReChordTheme.secondaryText)
                                    .lineLimit(1)
                            }
                            .frame(width: 144, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .collectionContextMenu(
                            title: playlist.name,
                            shareText: SpotifyActionMenuHelper.shareText(for: playlist),
                            shareURL: SpotifyActionMenuHelper.shareURL(for: playlist),
                            onPlay: spotify == nil ? nil : {
                                Task {
                                    guard let store = spotify,
                                          let tracks = try? await store.playlistTracks(id: playlist.id),
                                          !tracks.isEmpty else { return }
                                    let sink = PlaybackControllerSink(playback: playback)
                                    await spotifyQueue.playList(tracks, startingAt: 0, shuffle: false, sink: sink)
                                }
                            },
                            onShuffle: spotify == nil ? nil : {
                                Task {
                                    guard let store = spotify,
                                          let tracks = try? await store.playlistTracks(id: playlist.id),
                                          !tracks.isEmpty else { return }
                                    let sink = PlaybackControllerSink(playback: playback)
                                    await spotifyQueue.playList(tracks, startingAt: 0, shuffle: true, sink: sink)
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func playlistSubtitle(_ playlist: SpotifyPlaylistSummary) -> String {
        if let owner = playlist.owner, !owner.isEmpty, playlist.trackCount > 0 {
            return "\(owner) · \(playlist.trackCount) songs"
        }
        if playlist.trackCount > 0 {
            return "\(playlist.trackCount) songs"
        }
        return playlist.owner ?? "Spotify Playlist"
    }

    private func shelfRetryCard(message: String, onRetry: @escaping () -> Void) -> some View {
        Button(action: onRetry) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.clockwise.circle")
                    .font(.headline)
                    .foregroundStyle(ReChordTheme.secondaryText)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text("Retry")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white, in: Capsule())
            }
            .padding(14)
            .background(ReChordTheme.surfaceContainer, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(ReChordTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    private func shelfEmptyNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(ReChordTheme.secondaryText)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
    }
}

// MARK: - Full Playlists List ("See all" destination for Your Playlists / Made for you)

struct SpotifyPlaylistsListView: View {
    let title: String
    let playlists: [SpotifyPlaylistSummary]
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore
    let playback: PlaybackController
    let spotifyQueue: SpotifyQueueCoordinator

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(playlists) { playlist in
                    NavigationLink {
                        SpotifyCollectionDetailView(
                            route: .playlist(playlist),
                            spotify: spotify,
                            historyStore: historyStore,
                            playback: playback,
                            spotifyQueue: spotifyQueue
                        )
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(image: nil, remoteURL: playlist.imageURL, cornerRadius: 10)
                                .frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(playlist.trackCount > 0 ? "\(playlist.trackCount) songs" : (playlist.owner ?? "Playlist"))
                                    .font(.caption)
                                    .foregroundStyle(ReChordTheme.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReChordTheme.secondaryText.opacity(0.6))
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .collectionContextMenu(
                        title: playlist.name,
                        shareText: SpotifyActionMenuHelper.shareText(for: playlist),
                        shareURL: SpotifyActionMenuHelper.shareURL(for: playlist),
                        onPlay: {
                            Task {
                                guard let tracks = try? await spotify.playlistTracks(id: playlist.id), !tracks.isEmpty else { return }
                                let sink = PlaybackControllerSink(playback: playback)
                                await spotifyQueue.playList(tracks, startingAt: 0, shuffle: false, sink: sink)
                            }
                        },
                        onShuffle: {
                            Task {
                                guard let tracks = try? await spotify.playlistTracks(id: playlist.id), !tracks.isEmpty else { return }
                                let sink = PlaybackControllerSink(playback: playback)
                                await spotifyQueue.playList(tracks, startingAt: 0, shuffle: true, sink: sink)
                            }
                        }
                    )
                }
            }
            .padding(.top, 8)
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Previews (Connected, Not Connected, Loading, Failed, and Source-Switch States)

@MainActor
private final class PreviewSpotifyShelfDataSource: SpotifyShelfDataSource {
    func fetchLikedTracks() async throws -> [SpotifyTrackReference] { PreviewSpotifyMocks.liked }
    func fetchPlaylists() async throws -> [SpotifyPlaylistSummary] { PreviewSpotifyMocks.playlists }
    func fetchTopTracks() async throws -> [SpotifyTrackReference] { PreviewSpotifyMocks.topSongs }
    func fetchRecentlyPlayed() async throws -> [SpotifyTrackReference] { PreviewSpotifyMocks.history }
}

private enum PreviewSpotifyMocks {
    static let liked: [SpotifyTrackReference] = [
        SpotifyTrackReference(id: "sp-1", title: "Midnight City", artist: "M83", durationSeconds: 243),
        SpotifyTrackReference(id: "sp-2", title: "Nights", artist: "Frank Ocean", durationSeconds: 307),
        SpotifyTrackReference(id: "sp-3", title: "Motion Picture Soundtrack", artist: "Radiohead", durationSeconds: 200),
    ]
    static let playlists: [SpotifyPlaylistSummary] = [
        SpotifyPlaylistSummary(id: "pl-1", name: "Daily Mix 1", trackCount: 50, owner: "Spotify"),
        SpotifyPlaylistSummary(id: "pl-2", name: "Discover Weekly", trackCount: 30, owner: "Spotify"),
        SpotifyPlaylistSummary(id: "pl-3", name: "Late Night Drive", trackCount: 42, owner: "You"),
    ]
    static let topSongs: [SpotifyTrackReference] = [
        SpotifyTrackReference(id: "sp-4", title: "Digital Love", artist: "Daft Punk", durationSeconds: 301),
        SpotifyTrackReference(id: "sp-5", title: "Redbone", artist: "Childish Gambino", durationSeconds: 326),
    ]
    static let history: [SpotifyTrackReference] = [
        SpotifyTrackReference(id: "sp-6", title: "Dreams", artist: "Fleetwood Mac", durationSeconds: 257),
        SpotifyTrackReference(id: "sp-7", title: "Pyramids", artist: "Frank Ocean", durationSeconds: 592),
    ]

    @MainActor
    static func makeStore(
        liked: ShelfLoadState<[SpotifyTrackReference]> = .loaded(liked),
        playlists: ShelfLoadState<[SpotifyPlaylistSummary]> = .loaded(playlists),
        topSongs: ShelfLoadState<[SpotifyTrackReference]> = .loaded(topSongs),
        history: ShelfLoadState<[SpotifyTrackReference]> = .loaded(history),
        source: HomeContentSource? = .spotify
    ) -> SpotifyFrontScreenStore {
        let suite = UserDefaults(suiteName: "rechord.preview.\(UUID().uuidString)") ?? .standard
        let store = SpotifyFrontScreenStore(dataSource: PreviewSpotifyShelfDataSource(), defaults: suite)
        store.applyPreviewState(
            likedSongs: liked,
            playlists: playlists,
            topSongs: topSongs,
            listeningHistory: history,
            sourceOverride: source
        )
        return store
    }
}

#Preview("Phase 2.5 · Connected (Spotify Source)") {
    let frontStore = PreviewSpotifyMocks.makeStore(source: .spotify)
    let playback = PlaybackController(libraryStore: LibraryStore())
    let queue = SpotifyQueueCoordinator()
    ScrollView {
        VStack(alignment: .leading, spacing: 24) {
            HomeSourceSwitchBar(selection: .spotify, onSelect: { _ in })
            ForEach(frontStore.visibleSpotifyShelves) { kind in
                SpotifyHomeShelfSection(
                    kind: kind,
                    frontStore: frontStore,
                    spotifyQueue: queue,
                    playback: playback,
                    onSeeAll: { _ in }
                )
            }
        }
        .padding(.vertical, 16)
    }
    .background(ReChordTheme.background.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Phase 2.5 · Not Connected") {
    ScrollView {
        VStack(alignment: .leading, spacing: 20) {
            ConnectSpotifyBannerCard(onConnect: {})
            Text("YouTube Music feed appears below when Spotify is not connected.")
                .font(.caption)
                .foregroundStyle(ReChordTheme.secondaryText)
                .padding(.horizontal, 20)
        }
        .padding(.vertical, 16)
    }
    .background(ReChordTheme.background.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Phase 2.5 · Loading Shimmers") {
    let frontStore = PreviewSpotifyMocks.makeStore(
        liked: .loading,
        playlists: .loading,
        topSongs: .loading,
        history: .loading,
        source: .spotify
    )
    let playback = PlaybackController(libraryStore: LibraryStore())
    let queue = SpotifyQueueCoordinator()
    ScrollView {
        VStack(alignment: .leading, spacing: 24) {
            HomeSourceSwitchBar(selection: .spotify, onSelect: { _ in })
            ForEach(frontStore.visibleSpotifyShelves) { kind in
                SpotifyHomeShelfSection(
                    kind: kind,
                    frontStore: frontStore,
                    spotifyQueue: queue,
                    playback: playback,
                    onSeeAll: { _ in }
                )
            }
        }
        .padding(.vertical, 16)
    }
    .background(ReChordTheme.background.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Phase 2.5 · Independent Shelf Failure") {
    let frontStore = PreviewSpotifyMocks.makeStore(
        liked: .loaded(PreviewSpotifyMocks.liked),
        playlists: .failed("Couldn't load, tap to retry"),
        topSongs: .failed("Couldn't load, tap to retry"),
        history: .loaded(PreviewSpotifyMocks.history),
        source: .spotify
    )
    let playback = PlaybackController(libraryStore: LibraryStore())
    let queue = SpotifyQueueCoordinator()
    ScrollView {
        VStack(alignment: .leading, spacing: 24) {
            HomeSourceSwitchBar(selection: .spotify, onSelect: { _ in })
            ForEach(frontStore.visibleSpotifyShelves) { kind in
                SpotifyHomeShelfSection(
                    kind: kind,
                    frontStore: frontStore,
                    spotifyQueue: queue,
                    playback: playback,
                    onSeeAll: { _ in }
                )
            }
        }
        .padding(.vertical, 16)
    }
    .background(ReChordTheme.background.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Phase 2.5 · Source Switch: YouTube Music") {
    VStack(alignment: .leading, spacing: 20) {
        HomeSourceSwitchBar(selection: .youtubeMusic, onSelect: { _ in })
        Text("YouTube Music Featured, Recents, and Shelves")
            .font(.subheadline)
            .foregroundStyle(ReChordTheme.secondaryText)
            .padding(.horizontal, 20)
        Spacer()
    }
    .padding(.top, 16)
    .background(ReChordTheme.background.ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("Phase 2.5 · Source Switch: Mixed") {
    let frontStore = PreviewSpotifyMocks.makeStore(source: .mixed)
    let playback = PlaybackController(libraryStore: LibraryStore())
    let queue = SpotifyQueueCoordinator()
    ScrollView {
        VStack(alignment: .leading, spacing: 24) {
            HomeSourceSwitchBar(selection: .mixed, onSelect: { _ in })
            SpotifyHomeShelfSection(
                kind: .likedSongs,
                frontStore: frontStore,
                spotifyQueue: queue,
                playback: playback,
                onSeeAll: { _ in }
            )
            Text("Interleaved YouTube Music Shelf")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
            SpotifyHomeShelfSection(
                kind: .yourPlaylists,
                frontStore: frontStore,
                spotifyQueue: queue,
                playback: playback,
                onSeeAll: { _ in }
            )
        }
        .padding(.vertical, 16)
    }
    .background(ReChordTheme.background.ignoresSafeArea())
    .preferredColorScheme(.dark)
}
