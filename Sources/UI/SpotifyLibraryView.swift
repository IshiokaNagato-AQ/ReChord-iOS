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
                playback: playback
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
}

// MARK: - Spotify Collection Detail View (Non-Blocking Parallel Matching)

struct SpotifyCollectionDetailView: View {
    let route: SpotifyCollectionRoute
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore
    let playback: PlaybackController

    @State private var tracks: [SpotifyTrackReference] = []
    @State private var fallbackLocalTracks: [Track] = []
    @State private var isLoading = false
    @State private var sourceCaption: String?
    @State private var errorMessage: String?
    @State private var isStartingPlayback = false
    @State private var backgroundMatchTask: Task<Void, Never>?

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
        ScrollView {
            VStack(spacing: 18) {
                headerCard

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
                    Text("No songs found yet. Play songs in ReChord or refresh to populate this list.")
                        .font(.subheadline)
                        .foregroundStyle(ReChordTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 28)
                } else if !tracks.isEmpty {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, ref in
                            Button {
                                startPlayback(from: tracks, startingAt: index, shuffle: false)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(image: nil, remoteURL: ref.imageURL, cornerRadius: 8)
                                        .frame(width: 48, height: 48)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ref.title)
                                            .font(.body)
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(ref.artist.isEmpty ? "Spotify" : ref.artist)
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
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(fallbackLocalTracks.enumerated()), id: \.element.id) { index, track in
                            Button {
                                playback.play(tracks: fallbackLocalTracks, startingAt: index)
                            } label: {
                                TrackRowView(
                                    track: track,
                                    artwork: nil,
                                    isCurrent: playback.currentTrack?.id == track.id
                                )
                                .padding(.horizontal, 20)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(ReChordTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadTracks()
        }
        .onDisappear {
            backgroundMatchTask?.cancel()
        }
    }

    private var headerCard: some View {
        VStack(spacing: 12) {
            ArtworkView(image: nil, remoteURL: headerArtworkURL, cornerRadius: 16)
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
                        if isStartingPlayback {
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
                .disabled(totalCount == 0 || isStartingPlayback)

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
                .disabled(totalCount == 0 || isStartingPlayback)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)

            if let errorMessage, totalCount > 0 {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 20)
            }
        }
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
                sourceCaption = "ReChord Listening Top Songs (Spotify REST restricted on web cookie)"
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
                sourceCaption = "ReChord Listening History (Spotify REST restricted on web cookie)"
            }
        }
        isLoading = false
    }

    private func playCollection(shuffle: Bool) {
        if !tracks.isEmpty {
            let ordered = shuffle ? tracks.shuffled() : tracks
            startPlayback(from: ordered, startingAt: 0, shuffle: false)
        } else if !fallbackLocalTracks.isEmpty {
            let ordered = shuffle ? fallbackLocalTracks.shuffled() : fallbackLocalTracks
            playback.play(tracks: ordered, startingAt: 0)
        }
    }

    /// Starts the tapped track immediately, then matches up to 40 following tracks in parallel
    /// (up to 6 concurrent lookups, matching upstream ReChord's `MATCH_PARALLELISM = 6`).
    private func startPlayback(from list: [SpotifyTrackReference], startingAt index: Int, shuffle: Bool) {
        guard list.indices.contains(index) else { return }
        backgroundMatchTask?.cancel()
        isStartingPlayback = true
        errorMessage = nil

        let chosen = list[index]
        let remaining = Array(list.dropFirst(index + 1).prefix(24))
        let tail = shuffle ? remaining.shuffled() : remaining

        backgroundMatchTask = Task {
            do {
                let firstMatches = try await YouTubeMusicClient.shared.searchSongs(query: chosen.searchQuery)
                guard !Task.isCancelled else { return }
                guard let firstTrack = firstMatches.first else {
                    await MainActor.run {
                        isStartingPlayback = false
                        errorMessage = "No YouTube Music match found for \"\(chosen.title)\"."
                    }
                    return
                }

                await MainActor.run {
                    isStartingPlayback = false
                    if tail.isEmpty {
                        playback.playOnlineTrackWithRadio(firstTrack)
                    } else {
                        playback.play(tracks: [firstTrack], startingAt: 0)
                    }
                }

                // Resolve remaining tracks in bounded parallel batches of 6, then enqueue in exact order.
                let batchSize = 6
                var cursor = 0
                var allMatched: [Track] = []
                while cursor < tail.count, !Task.isCancelled {
                    let end = min(cursor + batchSize, tail.count)
                    let slice = Array(tail[cursor..<end])
                    cursor = end

                    let matchedBatch = await withTaskGroup(of: (Int, Track?).self) { group in
                        for (offset, ref) in slice.enumerated() {
                            group.addTask {
                                let found = (try? await YouTubeMusicClient.shared.searchSongs(query: ref.searchQuery))?.first
                                return (offset, found)
                            }
                        }
                        var ordered: [(Int, Track)] = []
                        for await (offset, maybeTrack) in group {
                            if let track = maybeTrack {
                                ordered.append((offset, track))
                            }
                        }
                        return ordered.sorted { $0.0 < $1.0 }.map(\.1)
                    }

                    allMatched.append(contentsOf: matchedBatch)
                }

                guard !Task.isCancelled, !allMatched.isEmpty else { return }
                await MainActor.run {
                    for track in allMatched.reversed() {
                        playback.enqueueNext(track)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isStartingPlayback = false
                    errorMessage = error.localizedDescription
                }
            }
        }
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
