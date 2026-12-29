// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

/// Destination descriptor for pushing any Spotify collection (Liked Songs, Top Songs,
/// Songs History, a user Playlist, or an imported Public Link) into `SpotifyCollectionDetailView`.
enum SpotifyCollectionRoute: Hashable {
    case likedSongs
    case topSongs
    case songsHistory
    case playlist(SpotifyPlaylistSummary)
    case publicImport(title: String, tracks: [SpotifyTrackReference])
}

/// Dedicated Spotify Library screen matching upstream `dabestakoh/ReChord`'s `SpotifyLibraryScreen`,
/// extended with Recent Playlists, Liked Songs, Top Songs, Songs History, Public Link Import,
/// and `sp_dc` cookie fallback.
struct SpotifyLibraryView: View {
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore
    let playback: PlaybackController
    var spotifyQueue: SpotifyQueueCoordinator? = nil

    @State private var fallbackQueue = SpotifyQueueCoordinator()
    @State private var playlists: [SpotifyPlaylistSummary] = []
    @State private var recentPlaylists: [SpotifyPlaylistSummary] = []
    @State private var isLoadingPlaylists = false
    @State private var loadError: String?

    @State private var showingWebLogin = false
    @State private var showingCookieSheet = false
    @State private var showingClientIDSheet = false
    @State private var showingPublicLinkSheet = false
    @State private var pushedRoute: SpotifyCollectionRoute?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerView

                if !spotify.isConnected {
                    signedOutSection
                } else {
                    connectedSection
                }

                publicLinkCard
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushedRoute) { route in
            SpotifyCollectionDetailView(
                route: route,
                spotify: spotify,
                historyStore: historyStore,
                playback: playback,
                spotifyQueue: spotifyQueue ?? fallbackQueue
            )
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showingPublicLinkSheet = true
                    } label: {
                        Label("Import Public Link…", systemImage: "link.badge.plus")
                    }
                    Button {
                        showingCookieSheet = true
                    } label: {
                        Label("Paste sp_dc Token…", systemImage: "key.fill")
                    }
                    if spotify.isConnected {
                        Button {
                            Task { await loadLibraryData(force: true) }
                        } label: {
                            Label("Refresh Spotify", systemImage: "arrow.clockwise")
                        }
                        Divider()
                        Button(role: .destructive) {
                            spotify.disconnect()
                            playlists = []
                            recentPlaylists = []
                            loadError = nil
                        } label: {
                            Label("Disconnect Spotify", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } else {
                        Button {
                            showingClientIDSheet = true
                        } label: {
                            Label("Connect with Client ID…", systemImage: "person.badge.key")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Spotify Options")
            }
        }
        .refreshable {
            if spotify.isConnected {
                await loadLibraryData(force: true)
            }
        }
        .task {
            if spotify.isConnected {
                if spotify.accountName == nil {
                    await spotify.loadAccountName()
                }
                if playlists.isEmpty {
                    await loadLibraryData(force: false)
                }
            }
        }
        .sheet(isPresented: $showingWebLogin) {
            SpotifyWebLoginSheet { cookie in
                Task {
                    await spotify.connectWithWebLogin(cookie: cookie)
                    if spotify.isConnected {
                        await loadLibraryData(force: true)
                    }
                }
            }
        }
        .sheet(isPresented: $showingCookieSheet) {
            SpotifyCookiePasteSheet(spotify: spotify) {
                Task {
                    if spotify.isConnected {
                        await loadLibraryData(force: true)
                    }
                }
            }
        }
        .sheet(isPresented: $showingClientIDSheet) {
            SpotifyClientIDSheet(spotify: spotify) {
                Task {
                    if spotify.isConnected {
                        await loadLibraryData(force: true)
                    }
                }
            }
        }
        .sheet(isPresented: $showingPublicLinkSheet) {
            SpotifyPublicLinkSheet { result in
                pushedRoute = .publicImport(title: result.collectionTitle, tracks: result.tracks)
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(ReChordTheme.spotifyGreen)
                    .frame(width: 38, height: 38)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.black)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Spotify")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.white)
                if let name = spotify.accountName, spotify.isConnected {
                    Text(name)
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: - Signed Out

    private var signedOutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sign in to browse your Liked Songs, Top Songs, Songs History, Recent Playlists, and full Spotify playlists. Tracks are matched and streamed via YouTube Music.")
                .font(.subheadline)
                .foregroundStyle(ReChordTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                showingWebLogin = true
            } label: {
                HStack(spacing: 8) {
                    if spotify.isBusy {
                        ProgressView().tint(.black)
                    }
                    Text(spotify.isBusy ? "Connecting to Spotify…" : "Connect with Spotify Login")
                        .font(.headline)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(spotify.isBusy)

            HStack(spacing: 10) {
                Button {
                    showingCookieSheet = true
                } label: {
                    Text("Use sp_dc Token")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(ReChordTheme.surfaceElevated, in: Capsule())
                        .overlay(Capsule().stroke(ReChordTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    showingClientIDSheet = true
                } label: {
                    Text("Client ID")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(ReChordTheme.surfaceElevated, in: Capsule())
                        .overlay(Capsule().stroke(ReChordTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Text("Tip: Google sign-in is blocked inside iOS embedded browsers. If your Spotify account uses Google, enter your Gmail address directly to sign in with Spotify's 6-digit email code.")
                .font(.caption)
                .foregroundStyle(ReChordTheme.secondaryText)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ReChordTheme.surfaceContainer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let err = spotify.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Connected Spotify Library

    private var connectedSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let err = spotify.errorMessage ?? loadError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 20)
            }

            // Quick Collections (Apple Music / ReChord link rows)
            VStack(spacing: 0) {
                collectionRow(
                    title: "Liked Songs",
                    subtitle: "Your saved Spotify tracks",
                    imageURL: URL(string: SpotifyWebSupport.likedCoverURL),
                    fallbackIcon: "heart.fill",
                    fallbackTint: Color(red: 0.45, green: 0.35, blue: 0.96)
                ) {
                    pushedRoute = .likedSongs
                }
                .collectionContextMenu(
                    title: "Liked Songs",
                    shareText: "Liked Songs — Spotify",
                    onPlay: { playSpotifyRoute(.likedSongs, shuffle: false) },
                    onShuffle: { playSpotifyRoute(.likedSongs, shuffle: true) }
                )
                rowDivider
                collectionRow(
                    title: "Top Songs",
                    subtitle: "Most listened tracks",
                    imageURL: nil,
                    fallbackIcon: "chart.bar.fill",
                    fallbackTint: ReChordTheme.accentRed
                ) {
                    pushedRoute = .topSongs
                }
                .collectionContextMenu(
                    title: "Top Songs",
                    shareText: "Top Songs — Spotify",
                    onPlay: { playSpotifyRoute(.topSongs, shuffle: false) },
                    onShuffle: { playSpotifyRoute(.topSongs, shuffle: true) }
                )
                rowDivider
                collectionRow(
                    title: "Songs History",
                    subtitle: "Recently played songs",
                    imageURL: nil,
                    fallbackIcon: "clock.arrow.circlepath",
                    fallbackTint: ReChordTheme.spotifyGreen
                ) {
                    pushedRoute = .songsHistory
                }
                .collectionContextMenu(
                    title: "Songs History",
                    shareText: "Songs History — Spotify",
                    onPlay: { playSpotifyRoute(.songsHistory, shuffle: false) },
                    onShuffle: { playSpotifyRoute(.songsHistory, shuffle: true) }
                )
            }
            .background(ReChordTheme.surfaceContainer, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(ReChordTheme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 20)

            // Recent Playlists horizontal carousel
            if !recentPlaylists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Recent Playlists")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(recentPlaylists.prefix(12)) { playlist in
                                Button {
                                    pushedRoute = .playlist(playlist)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ArtworkView(image: nil, remoteURL: playlist.imageURL, cornerRadius: 12)
                                            .frame(width: 136, height: 136)
                                        Text(playlist.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if let owner = playlist.owner, !owner.isEmpty {
                                            Text(owner)
                                                .font(.caption)
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(width: 136, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .collectionContextMenu(
                                    title: playlist.name,
                                    shareText: SpotifyActionMenuHelper.shareText(for: playlist),
                                    shareURL: SpotifyActionMenuHelper.shareURL(for: playlist),
                                    onPlay: { playSpotifyRoute(.playlist(playlist), shuffle: false) },
                                    onShuffle: { playSpotifyRoute(.playlist(playlist), shuffle: true) }
                                )
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }

            // All Playlists list (matching upstream SpotifyLibraryScreen.kt)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Playlists")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                    Spacer()
                    if isLoadingPlaylists {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                }
                .padding(.horizontal, 20)

                if isLoadingPlaylists && playlists.isEmpty {
                    HStack {
                        Spacer()
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text("Loading Spotify library…")
                                .font(.caption)
                                .foregroundStyle(ReChordTheme.secondaryText)
                        }
                        .padding(.vertical, 28)
                        Spacer()
                    }
                } else if playlists.isEmpty {
                    Text("No playlists loaded yet. Pull down to refresh.")
                        .font(.subheadline)
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .padding(.horizontal, 20)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(playlists) { playlist in
                            Button {
                                pushedRoute = .playlist(playlist)
                            } label: {
                                HStack(spacing: 14) {
                                    ArtworkView(image: nil, remoteURL: playlist.imageURL, cornerRadius: 8)
                                        .frame(width: 52, height: 52)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(playlist.name)
                                            .font(.body)
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        let sub = playlistSubtitle(playlist)
                                        if !sub.isEmpty {
                                            Text(sub)
                                                .font(.subheadline)
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                                .lineLimit(1)
                                        }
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
                                onPlay: { playSpotifyRoute(.playlist(playlist), shuffle: false) },
                                onShuffle: { playSpotifyRoute(.playlist(playlist), shuffle: true) }
                            )
                        }
                    }
                }
            }
        }
    }

    private var publicLinkCard: some View {
        Button {
            showingPublicLinkSheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "link.badge.plus")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(ReChordTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Public Spotify Link")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Paste any open.spotify.com track, album, or playlist URL")
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReChordTheme.secondaryText)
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

    private func collectionRow(
        title: String,
        subtitle: String,
        imageURL: URL?,
        fallbackIcon: String,
        fallbackTint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if let imageURL {
                    ArtworkView(image: nil, remoteURL: imageURL, cornerRadius: 8)
                        .frame(width: 46, height: 46)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(fallbackTint.opacity(0.22))
                            .frame(width: 46, height: 46)
                        Image(systemName: fallbackIcon)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(fallbackTint)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReChordTheme.secondaryText.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(ReChordTheme.hairline)
            .frame(height: 0.5)
            .padding(.leading, 74)
    }

    private func playlistSubtitle(_ playlist: SpotifyPlaylistSummary) -> String {
        var parts: [String] = []
        if let owner = playlist.owner, !owner.isEmpty {
            parts.append(owner)
        }
        if playlist.trackCount > 0 {
            parts.append("\(playlist.trackCount) tracks")
        }
        return parts.joined(separator: " · ")
    }

    private func loadLibraryData(force: Bool) async {
        guard !isLoadingPlaylists else { return }
        isLoadingPlaylists = true
        loadError = nil
        do {
            let loadedPlaylists = try await spotify.playlists()
            playlists = loadedPlaylists
            if let loadedRecents = try? await spotify.recentPlaylists(), !loadedRecents.isEmpty {
                recentPlaylists = loadedRecents
            } else {
                recentPlaylists = Array(loadedPlaylists.prefix(10))
            }
        } catch {
            loadError = error.localizedDescription
        }
        isLoadingPlaylists = false
    }

    private func playSpotifyRoute(_ route: SpotifyCollectionRoute, shuffle: Bool) {
        let queue = spotifyQueue ?? fallbackQueue
        Task {
            let loaded: [SpotifyTrackReference]
            switch route {
            case .likedSongs:
                loaded = (try? await spotify.likedTracks()) ?? []
            case .topSongs:
                loaded = (try? await spotify.topTracks()) ?? []
            case .songsHistory:
                loaded = (try? await spotify.recentlyPlayed()) ?? []
            case .playlist(let playlist):
                loaded = (try? await spotify.playlistTracks(id: playlist.id)) ?? []
            case .publicImport(_, let tracks):
                loaded = tracks
            }
            guard !loaded.isEmpty else { return }
            let sink = PlaybackControllerSink(playback: playback)
            await queue.playList(loaded, startingAt: 0, shuffle: shuffle, sink: sink)
        }
    }
}

// MARK: - Spotify Collection Detail View (Non-Blocking Parallel Matching)

struct SpotifyCollectionDetailView: View {
    let route: SpotifyCollectionRoute
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore
    let playback: PlaybackController
    var spotifyQueue: SpotifyQueueCoordinator? = nil

    @State private var fallbackQueue = SpotifyQueueCoordinator()
    @State private var tracks: [SpotifyTrackReference] = []
    @State private var fallbackLocalTracks: [Track] = []
    @State private var isLoading = false
    @State private var sourceCaption: String?
    @State private var errorMessage: String?
    @State private var isSelecting = false
    @State private var selectedRefIds: Set<String> = []
    @State private var selectedLocalTrackIds: Set<UUID> = []
    @State private var downloadNotice: String?

    private var activeQueue: SpotifyQueueCoordinator {
        spotifyQueue ?? fallbackQueue
    }

    private var titleText: String {
        switch route {
        case .likedSongs: return "Liked Songs"
        case .topSongs: return "Top Songs"
        case .songsHistory: return "Songs History"
        case .playlist(let p): return p.name
        case .publicImport(let title, _): return title
        }
    }

    private var subtitleText: String {
        switch route {
        case .likedSongs: return "Spotify Library"
        case .topSongs: return sourceCaption ?? "Most Played"
        case .songsHistory: return sourceCaption ?? "Recently Played"
        case .playlist(let p): return p.owner ?? "Spotify Playlist"
        case .publicImport: return "Imported from Spotify"
        }
    }

    private var headerArtworkURL: URL? {
        switch route {
        case .likedSongs:
            return URL(string: SpotifyWebSupport.likedCoverURL)
        case .playlist(let p):
            return p.imageURL ?? tracks.first?.imageURL
        case .topSongs, .songsHistory, .publicImport:
            return tracks.first?.imageURL ?? fallbackLocalTracks.first?.remoteArtworkURL
        }
    }

    private var totalCount: Int {
        !tracks.isEmpty ? tracks.count : fallbackLocalTracks.count
    }

    private var totalDuration: Double {
        if !tracks.isEmpty {
            return tracks.reduce(0) { $0 + $1.durationSeconds }
        }
        return fallbackLocalTracks.reduce(0) { $0 + $1.durationSeconds }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
        ScrollView {
            VStack(spacing: 18) {
                headerCard

                if let downloadNotice {
                    Text(downloadNotice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReChordTheme.spotifyGreen)
                        .padding(.horizontal, 20)
                }

                if isLoading {
                    ProgressView("Loading tracks…")
                        .tint(.white)
                        .padding(.vertical, 36)
                } else if let errorMessage, totalCount == 0 {
                    VStack(spacing: 10) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                        Button("Try Again") {
                            Task { await loadTracks() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 24)
                } else if totalCount == 0 {
                    Text("No songs found yet. Play songs in \(AppBranding.currentDisplayName) or refresh to populate this list.")
                        .font(.subheadline)
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 28)
                } else if !tracks.isEmpty {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, ref in
                            let unavailable = activeQueue.isUnavailable(ref.id)
                            let isMatching = activeQueue.matchingTrackId == ref.id
                            let isSelected = selectedRefIds.contains(ref.id)
                            HStack(spacing: 8) {
                                if isSelecting {
                                    Button {
                                        if isSelected {
                                            selectedRefIds.remove(ref.id)
                                        } else {
                                            selectedRefIds.insert(ref.id)
                                        }
                                    } label: {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(isSelected ? ReChordTheme.spotifyGreen : ReChordTheme.secondaryText)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    if isSelecting {
                                        if isSelected {
                                            selectedRefIds.remove(ref.id)
                                        } else {
                                            selectedRefIds.insert(ref.id)
                                        }
                                    } else {
                                        startPlayback(from: tracks, startingAt: index, shuffle: false)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            ArtworkView(
                                                image: nil,
                                                remoteURL: ref.imageURL,
                                                cornerRadius: 8,
                                                resolution: .thumbnail
                                            )
                                                .frame(width: 48, height: 48)
                                            if isMatching {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(.black.opacity(0.45))
                                                ProgressView().controlSize(.small).tint(.white)
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(ref.title)
                                                .font(.body)
                                                .foregroundStyle(unavailable ? ReChordTheme.secondaryText : .white)
                                                .lineLimit(1)
                                            Text(unavailable ? "Unavailable on YouTube Music" : (ref.artist.isEmpty ? "Spotify" : ref.artist))
                                                .font(.caption)
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 8)
                                        if ref.durationSeconds > 0 {
                                            Text(TimeFormatting.mmss(ref.durationSeconds))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(ReChordTheme.secondaryText)
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                SpotifyTrackMoreButton(
                                    reference: ref,
                                    playback: playback,
                                    spotifyQueue: activeQueue,
                                    onPlay: {
                                        startPlayback(from: tracks, startingAt: index, shuffle: false)
                                    }
                                )
                            }
                            .padding(.leading, 20)
                            .padding(.trailing, 12)
                            .opacity(unavailable ? 0.45 : 1.0)
                            .contextMenu {
                                SpotifyTrackMenuContent(
                                    reference: ref,
                                    playback: playback,
                                    spotifyQueue: activeQueue,
                                    onPlay: {
                                        startPlayback(from: tracks, startingAt: index, shuffle: false)
                                    }
                                )
                            }
                        }
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(fallbackLocalTracks.enumerated()), id: \.element.id) { index, track in
                            let isSelected = selectedLocalTrackIds.contains(track.id)
                            HStack(spacing: 8) {
                                if isSelecting {
                                    Button {
                                        if isSelected {
                                            selectedLocalTrackIds.remove(track.id)
                                        } else {
                                            selectedLocalTrackIds.insert(track.id)
                                        }
                                    } label: {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(isSelected ? ReChordTheme.spotifyGreen : ReChordTheme.secondaryText)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    if isSelecting {
                                        if isSelected {
                                            selectedLocalTrackIds.remove(track.id)
                                        } else {
                                            selectedLocalTrackIds.insert(track.id)
                                        }
                                    } else {
                                        playback.play(tracks: fallbackLocalTracks, startingAt: index)
                                    }
                                } label: {
                                    TrackRowView(
                                        track: track,
                                        artwork: nil,
                                        isCurrent: playback.currentTrack?.id == track.id
                                    )
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)

                                TrackMoreButton(
                                    track: track,
                                    playback: playback
                                )
                            }
                            .padding(.leading, 20)
                            .padding(.trailing, 12)
                            .trackContextMenu(
                                track: track,
                                playback: playback
                            )
                        }
                    }
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil) + (isSelecting ? 84 : 0))
        }
        .background(ReChordTheme.background.ignoresSafeArea())

        if isSelecting {
            let count = !tracks.isEmpty ? selectedRefIds.count : selectedLocalTrackIds.count
            MultiSelectActionBar(
                selectedCount: count,
                primaryTitle: "Download Selected",
                primaryIcon: "arrow.down.circle.fill",
                primaryAction: downloadSelectedTracks
            )
            .padding(.bottom, playback.currentTrack != nil ? 128 : 20)
        }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if totalCount > 0 {
                    if isSelecting {
                        Button(isAllSelected ? "Deselect All" : "Select All") {
                            toggleSelectAll()
                        }
                        Button("Done") {
                            isSelecting = false
                            selectedRefIds.removeAll()
                            selectedLocalTrackIds.removeAll()
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button("Select") {
                            isSelecting = true
                            selectedRefIds.removeAll()
                            selectedLocalTrackIds.removeAll()
                        }
                    }
                }
                if !isSelecting {
                    CollectionMoreButton(
                        title: titleText,
                        shareText: collectionShareText,
                        shareURL: collectionShareURL,
                        onPlay: totalCount > 0 ? { playCollection(shuffle: false) } : nil,
                        onShuffle: totalCount > 0 ? { playCollection(shuffle: true) } : nil,
                        onPlayNext: (tracks.isEmpty && !fallbackLocalTracks.isEmpty) ? {
                            TrackQueueActionHelper.playNext(fallbackLocalTracks, playback: playback)
                        } : nil,
                        onAddToQueue: (tracks.isEmpty && !fallbackLocalTracks.isEmpty) ? {
                            TrackQueueActionHelper.addToQueue(fallbackLocalTracks, playback: playback)
                        } : nil,
                        onDownloadAll: totalCount > 0 ? { downloadAllTracks() } : nil
                    )
                }
            }
        }
        .task {
            await loadTracks()
        }
    }

    private var collectionShareText: String {
        if case .playlist(let playlist) = route {
            return SpotifyActionMenuHelper.shareText(for: playlist)
        }
        return "\(titleText) — \(subtitleText)"
    }

    private var collectionShareURL: URL? {
        if case .playlist(let playlist) = route {
            return SpotifyActionMenuHelper.shareURL(for: playlist)
        }
        return nil
    }

    private var headerCard: some View {
        VStack(spacing: 12) {
            ArtworkView(
                image: nil,
                remoteURL: headerArtworkURL,
                cornerRadius: 16,
                resolution: .hero
            )
                .frame(width: 210, height: 210)
                .shadow(color: .black.opacity(0.6), radius: 22, y: 12)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text(titleText)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(subtitleText)
                    .font(.subheadline)
                    .foregroundStyle(ReChordTheme.secondaryText)
                if totalCount > 0 {
                    Text("\(totalCount) Tracks · \(TimeFormatting.hoursMinutes(totalDuration))")
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText.opacity(0.85))
                }
            }
            .padding(.horizontal, 20)

            HStack(spacing: 12) {
                Button {
                    playCollection(shuffle: false)
                } label: {
                    HStack(spacing: 6) {
                        if activeQueue.isStartingPlayback {
                            ProgressView().controlSize(.small).tint(.black)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text("Play")
                            .font(.headline)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(totalCount == 0 || activeQueue.isStartingPlayback)

                Button {
                    playCollection(shuffle: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                        Text("Shuffle")
                            .font(.headline)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(ReChordTheme.surfaceElevated, in: Capsule())
                    .overlay(Capsule().stroke(ReChordTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(totalCount == 0 || activeQueue.isStartingPlayback)

                Button {
                    downloadAllTracks()
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(ReChordTheme.surfaceElevated, in: Circle())
                        .overlay(Circle().stroke(ReChordTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(totalCount == 0)
                .accessibilityLabel("Download all tracks in \(titleText)")
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)

            if let displayError = activeQueue.lastErrorMessage ?? errorMessage, totalCount > 0 {
                Text(displayError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 20)
            }
        }
    }

    private var isAllSelected: Bool {
        if !tracks.isEmpty {
            return !tracks.isEmpty && selectedRefIds.count == tracks.count
        }
        return !fallbackLocalTracks.isEmpty && selectedLocalTrackIds.count == fallbackLocalTracks.count
    }

    private func toggleSelectAll() {
        if !tracks.isEmpty {
            if selectedRefIds.count == tracks.count {
                selectedRefIds.removeAll()
            } else {
                selectedRefIds = Set(tracks.map(\.id))
            }
        } else {
            if selectedLocalTrackIds.count == fallbackLocalTracks.count {
                selectedLocalTrackIds.removeAll()
            } else {
                selectedLocalTrackIds = Set(fallbackLocalTracks.map(\.id))
            }
        }
    }

    private func downloadAllTracks() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !tracks.isEmpty {
            DownloadManager.shared.enqueueSpotifyReferences(tracks)
            downloadNotice = "Queued \(tracks.count) tracks for download (check Library → Downloads)."
        } else if !fallbackLocalTracks.isEmpty {
            let queued = DownloadManager.shared.enqueueBulk(fallbackLocalTracks)
            downloadNotice = queued > 0
                ? "Queued \(queued) tracks for download."
                : "All tracks are already downloaded."
        }
    }

    private func downloadSelectedTracks() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !tracks.isEmpty {
            let chosen = tracks.filter { selectedRefIds.contains($0.id) }
            guard !chosen.isEmpty else { return }
            DownloadManager.shared.enqueueSpotifyReferences(chosen)
            downloadNotice = "Queued \(chosen.count) selected \(chosen.count == 1 ? "track" : "tracks") for download."
        } else {
            let chosen = fallbackLocalTracks.filter { selectedLocalTrackIds.contains($0.id) }
            guard !chosen.isEmpty else { return }
            let queued = DownloadManager.shared.enqueueBulk(chosen)
            downloadNotice = queued > 0
                ? "Queued \(queued) selected \(queued == 1 ? "track" : "tracks") for download."
                : "Selected tracks are already downloaded."
        }
        isSelecting = false
        selectedRefIds.removeAll()
        selectedLocalTrackIds.removeAll()
    }

    private func loadTracks() async {
        isLoading = true
        errorMessage = nil
        sourceCaption = nil
        switch route {
        case .likedSongs:
            do {
                tracks = try await spotify.likedTracks()
            } catch {
                errorMessage = error.localizedDescription
            }
        case .playlist(let playlist):
            do {
                tracks = try await spotify.playlistTracks(id: playlist.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        case .publicImport(_, let preloaded):
            tracks = preloaded
        case .topSongs:
            do {
                let fetched = try await spotify.topTracks()
                if !fetched.isEmpty {
                    tracks = fetched
                    sourceCaption = "From Spotify"
                } else {
                    fallbackLocalTracks = historyStore.topTracks
                    sourceCaption = "On-Device Listening Top Songs"
                }
            } catch {
                fallbackLocalTracks = historyStore.topTracks
                sourceCaption = "\(AppBranding.currentDisplayName) Listening Top Songs (Spotify REST restricted on web cookie)"
            }
        case .songsHistory:
            do {
                let fetched = try await spotify.recentlyPlayed()
                if !fetched.isEmpty {
                    tracks = fetched
                    sourceCaption = "From Spotify"
                } else {
                    fallbackLocalTracks = historyStore.recentTracks
                    sourceCaption = "On-Device Songs History"
                }
            } catch {
                fallbackLocalTracks = historyStore.recentTracks
                sourceCaption = "\(AppBranding.currentDisplayName) Listening History (Spotify REST restricted on web cookie)"
            }
        }
        isLoading = false
    }

    private func playCollection(shuffle: Bool) {
        if !tracks.isEmpty {
            startPlayback(from: tracks, startingAt: 0, shuffle: shuffle)
        } else if !fallbackLocalTracks.isEmpty {
            let ordered = shuffle ? fallbackLocalTracks.shuffled() : fallbackLocalTracks
            playback.play(tracks: ordered, startingAt: 0)
        }
    }

    /// Plays the tapped Spotify list in exact order via `SpotifyQueueCoordinator` (pre-matching the
    /// next 2 tracks while current plays; never falls back to YouTube radio unless user taps "Start radio").
    private func startPlayback(from list: [SpotifyTrackReference], startingAt index: Int, shuffle: Bool) {
        guard list.indices.contains(index) else { return }
        errorMessage = nil
        Task {
            let sink = PlaybackControllerSink(playback: playback)
            await activeQueue.playList(list, startingAt: index, shuffle: shuffle, sink: sink)
        }
    }
}

// MARK: - Shared Spotify Context Menu Helpers

enum SpotifyActionMenuHelper {
    static func shareText(for playlist: SpotifyPlaylistSummary) -> String {
        if let owner = playlist.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty {
            return "\(playlist.name) — \(owner)"
        }
        return playlist.name
    }

    static func shareURL(for playlist: SpotifyPlaylistSummary) -> URL? {
        guard let cleanId = sanitizedSpotifyId(playlist.id, prefix: "spotify:playlist:") else {
            return nil
        }
        return URL(string: "https://open.spotify.com/playlist/\(cleanId)")
    }

    static func shareText(for reference: SpotifyTrackReference) -> String {
        let artist = reference.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? reference.title : "\(reference.title) — \(artist)"
    }

    static func shareURL(for reference: SpotifyTrackReference) -> URL? {
        guard let cleanId = sanitizedSpotifyId(reference.id, prefix: "spotify:track:") else {
            return nil
        }
        return URL(string: "https://open.spotify.com/track/\(cleanId)")
    }

    private static func sanitizedSpotifyId(_ raw: String, prefix: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        guard value.count >= 10,
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        return value
    }
}

struct SpotifyTrackMenuContent: View {
    let reference: SpotifyTrackReference
    let playback: PlaybackController
    let spotifyQueue: SpotifyQueueCoordinator
    var onPlay: (() -> Void)? = nil

    var body: some View {
        if let onPlay {
            Button {
                onPlay()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
        }

        Button {
            Task {
                if let matched = await SpotifyTrackMatcher.shared.match(reference) {
                    TrackQueueActionHelper.playNext(matched, playback: playback)
                }
            }
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }

        Button {
            Task {
                if let matched = await SpotifyTrackMatcher.shared.match(reference) {
                    TrackQueueActionHelper.addToQueue(matched, playback: playback)
                }
            }
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }

        Button {
            Task {
                if let matched = await SpotifyTrackMatcher.shared.match(reference) {
                    DownloadManager.shared.enqueue(matched)
                }
            }
        } label: {
            Label("Download", systemImage: "arrow.down.circle")
        }

        Button {
            Task {
                let sink = PlaybackControllerSink(playback: playback)
                await spotifyQueue.startRadio(for: reference, sink: sink)
            }
        } label: {
            Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
        }

        let text = SpotifyActionMenuHelper.shareText(for: reference)
        if let url = SpotifyActionMenuHelper.shareURL(for: reference) {
            ShareLink(item: url, subject: Text(reference.title), message: Text(text)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } else {
            ShareLink(item: text) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }
}

struct SpotifyTrackMoreButton: View {
    let reference: SpotifyTrackReference
    let playback: PlaybackController
    let spotifyQueue: SpotifyQueueCoordinator
    var onPlay: (() -> Void)? = nil

    @Environment(\.rechordPalette) private var palette

    var body: some View {
        Menu {
            SpotifyTrackMenuContent(
                reference: reference,
                playback: playback,
                spotifyQueue: spotifyQueue,
                onPlay: onPlay
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.onSurfaceVariant)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More options for \(reference.title)")
    }
}

// MARK: - Helper Sheets (sp_dc Token, Client ID, Public Link)

private struct SpotifyCookiePasteSheet: View {
    let spotify: SpotifyAccountStore
    let onConnected: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cookieInput = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Paste sp_dc value…", text: $cookieInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Spotify sp_dc Cookie")
                } footer: {
                    Text("If you sign into Spotify with Google in Safari or a desktop browser, copy the `sp_dc` cookie from open.spotify.com and paste it here.")
                }

                if let err = spotify.errorMessage {
                    Section {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    }
                }

                Section {
                    Button {
                        Task {
                            await spotify.connectWithPastedCookie(cookieInput)
                            if spotify.isConnected {
                                onConnected()
                                dismiss()
                            }
                        }
                    } label: {
                        HStack {
                            if spotify.isBusy { ProgressView().controlSize(.small) }
                            Text(spotify.isBusy ? "Verifying Token…" : "Connect with sp_dc Token")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(spotify.isBusy || cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Use sp_dc Token")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

private struct SpotifyClientIDSheet: View {
    let spotify: SpotifyAccountStore
    let onConnected: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var clientIDInput = ""

    var body: some View {
        NavigationStack {
            Form {
                if spotify.isConfigured {
                    Section {
                        Button {
                            Task {
                                await spotify.connect()
                                if spotify.isConnected {
                                    onConnected()
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack {
                                if spotify.isBusy { ProgressView().controlSize(.small) }
                                Text("Connect with Client ID")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .disabled(spotify.isBusy)
                    }
                } else {
                    Section {
                        TextField("Spotify Client ID", text: $clientIDInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save Client ID") {
                            spotify.saveClientID(clientIDInput)
                            clientIDInput = ""
                        }
                        .disabled(clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } header: {
                        Text("Spotify Developer Client ID")
                    } footer: {
                        Text("Optional alternative to web login. Add `rechord://spotify-callback` as a Redirect URI in the Spotify Developer Dashboard.")
                    }
                }

                if let err = spotify.errorMessage {
                    Section {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Spotify Client ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

private struct SpotifyPublicLinkSheet: View {
    let onLoaded: (SpotifyImportResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var urlInput = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://open.spotify.com/playlist/...", text: $urlInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button {
                        Task { await fetch() }
                    } label: {
                        HStack {
                            if isLoading { ProgressView().controlSize(.small) }
                            Text(isLoading ? "Loading Tracklist…" : "Load Spotify Link")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isLoading || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Public Spotify Link")
                } footer: {
                    Text("Reads public track metadata from Spotify and matches each song on YouTube Music for playback.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Import Spotify Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func fetch() async {
        isLoading = true
        errorMessage = nil
        do {
            let result = try await YouTubeMusicClient.shared.importSpotify(url: urlInput)
            onLoaded(result)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Previews

#Preview("Spotify Track Actions — Dark") {
    SpotifyTrackActionMenuPreviewHost(mode: .dark)
}

#Preview("Spotify Track Actions — True Black") {
    SpotifyTrackActionMenuPreviewHost(mode: .amoled)
}

#Preview("Spotify Track Actions — Light") {
    SpotifyTrackActionMenuPreviewHost(mode: .light)
}

private struct SpotifyTrackActionMenuPreviewHost: View {
    let mode: ReChordThemeMode

    private let library = LibraryStore()
    private let sampleRef = SpotifyTrackReference(
        id: "4cOdK2wGLETKBW3PvgPWqT",
        title: "Midnight City",
        artist: "M83",
        album: "Hurry Up, We're Dreaming",
        durationSeconds: 243
    )

    var body: some View {
        let palette = ReChordColorTokens.resolved(for: mode, systemColorScheme: mode == .light ? .light : .dark)
        let playback = PlaybackController(libraryStore: library)
        let queue = SpotifyQueueCoordinator()

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(sampleRef.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.onSurface)
                Text(sampleRef.artist)
                    .font(.caption)
                    .foregroundStyle(palette.onSurfaceVariant)
            }
            Spacer()
            SpotifyTrackMoreButton(
                reference: sampleRef,
                playback: playback,
                spotifyQueue: queue,
                onPlay: {}
            )
        }
        .padding(14)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            SpotifyTrackMenuContent(
                reference: sampleRef,
                playback: playback,
                spotifyQueue: queue,
                onPlay: {}
            )
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .environment(\.rechordPalette, palette)
    }
}
