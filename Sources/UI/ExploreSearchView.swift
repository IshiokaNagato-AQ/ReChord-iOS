// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct ExploreSearchView: View {
    let playback: PlaybackController

    @State private var searchQuery: String = ""
    @State private var searchResults: [Track] = []
    @State private var isSearching = false
    @State private var searchError: String?

    @State private var shelves: [MusicShelf] = []
    @State private var isLoadingHome = false
    @State private var homeError: String?

    @State private var showingSpotifyImport = false

    private let quickChips = [
        "Top Hits", "OPM Classics", "Lo-Fi Beats", "J-Pop", "R&B Chill", "Acoustic",
    ]

    var body: some View {
        NavigationStack {
            Group {
                if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResultsView
                } else {
                    homeFeedView
                }
            }
            .navigationTitle("Discover")
            .searchable(text: $searchQuery, prompt: "Search YouTube Music songs & artists")
            .onSubmit(of: .search) {
                Task { await runSearch(query: searchQuery) }
            }
            .onChange(of: searchQuery) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResults = []
                    searchError = nil
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSpotifyImport = true
                    } label: {
                        Label("Spotify", systemImage: "link.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $showingSpotifyImport) {
                SpotifyImportSheet(playback: playback)
            }
            .task {
                if shelves.isEmpty {
                    await loadHome()
                }
            }
        }
    }

    // MARK: - Home Shelves

    private var homeFeedView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Quick mood/genre search chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickChips, id: \.self) { chip in
                            Button {
                                searchQuery = chip
                                Task { await runSearch(query: chip) }
                            } label: {
                                Text(chip)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                // Spotify Import banner
                Button {
                    showingSpotifyImport = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.title3)
                            .foregroundStyle(.green)
                            .frame(width: 40, height: 40)
                            .background(.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Import from Spotify")
                                .font(.subheadline.weight(.semibold))
                            Text("Paste a public Spotify link, or connect his Spotify account for liked songs, playlists, and history")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal)

                if isLoadingHome && shelves.isEmpty {
                    HStack {
                        Spacer()
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Loading YouTube Music…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 40)
                        Spacer()
                    }
                } else if let homeError, shelves.isEmpty {
                    ContentUnavailableView {
                        Label("Could Not Load Feed", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(homeError)
                    } actions: {
                        Button("Try Again") {
                            Task { await loadHome() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ForEach(shelves) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(shelf.title)
                                .font(.title3.bold())
                                .padding(.horizontal)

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
                                                .frame(width: 142, height: 142)

                                                Text(track.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .lineLimit(1)
                                                    .foregroundStyle(playback.currentTrack?.youtubeVideoId == track.youtubeVideoId ? Color.accentColor : .primary)

                                                Text(track.artist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 142, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, playback.currentTrack == nil ? 20 : 96)
        }
        .refreshable {
            await loadHome()
        }
    }

    // MARK: - Search Results

    private var searchResultsView: some View {
        Group {
            if isSearching {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Searching YouTube Music…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let searchError {
                ContentUnavailableView(
                    "Search Failed",
                    systemImage: "exclamationmark.triangle",
                    description: Text(searchError)
                )
            } else if searchResults.isEmpty {
                ContentUnavailableView {
                    Label("Press Search to Find Songs", systemImage: "magnifyingglass")
                } description: {
                    Text("Tap the keyboard Search button to query YouTube Music for \"\(searchQuery)\".")
                } actions: {
                    Button("Search Now") {
                        Task { await runSearch(query: searchQuery) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    ForEach(searchResults) { track in
                        Button {
                            playback.playOnlineTrackWithRadio(track)
                        } label: {
                            TrackRowView(
                                track: track,
                                artwork: nil,
                                isCurrent: playback.currentTrack?.youtubeVideoId == track.youtubeVideoId
                            )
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
                .listStyle(.plain)
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: playback.currentTrack == nil ? 0 : 76)
                }
            }
        }
    }

    private func loadHome() async {
        isLoadingHome = true
        homeError = nil
        do {
            shelves = try await YouTubeMusicClient.shared.fetchHomeShelves()
        } catch {
            homeError = error.localizedDescription
        }
        isLoadingHome = false
    }

    private func runSearch(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchError = nil
        do {
            searchResults = try await YouTubeMusicClient.shared.searchSongs(query: trimmed)
        } catch {
            searchError = error.localizedDescription
        }
        isSearching = false
    }
}

// MARK: - Spotify Playlist / Track Import Sheet

struct SpotifyImportSheet: View {
    let playback: PlaybackController
    @Environment(\.dismiss) private var dismiss

    @State private var spotify = SpotifyAccountStore()
    @State private var spotifyPlaylists: [SpotifyPlaylistSummary] = []
    @State private var isLoadingAccountTracks = false
    @State private var clientIDInput = ""
    @State private var showingWebLogin = false

    @State private var urlInput: String = ""
    @State private var isLoading = false
    @State private var isResolvingAll = false
    @State private var resolveProgress: String?
    @State private var errorMessage: String?
    @State private var imported: SpotifyImportResult?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if spotify.isConnected {
                        if let name = spotify.accountName {
                            LabeledContent("Connected", value: name)
                        }
                        Button {
                            Task { await loadLikedTracks() }
                        } label: {
                            Label("Liked Songs", systemImage: "heart.fill")
                        }
                        Button {
                            Task { await loadRecentlyPlayed() }
                        } label: {
                            Label("Recently Played", systemImage: "clock.arrow.circlepath")
                        }
                        Button {
                            Task { await loadTopTracks() }
                        } label: {
                            Label("Top Tracks", systemImage: "chart.bar.fill")
                        }
                        Button {
                            Task { await loadPlaylists() }
                        } label: {
                            Label("Playlists", systemImage: "music.note.list")
                        }
                        if isLoadingAccountTracks {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Loading from Spotify…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button(role: .destructive) {
                            spotify.disconnect()
                            spotifyPlaylists = []
                        } label: {
                            Label("Disconnect Spotify", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } else {
                        Button {
                            showingWebLogin = true
                        } label: {
                            HStack {
                                if spotify.isBusy {
                                    ProgressView().controlSize(.small)
                                }
                                Text(spotify.isBusy ? "Connecting to Spotify…" : "Connect with Spotify Login")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(spotify.isBusy)

                        if spotify.isConfigured {
                            Button("Connect with Client ID") {
                                Task { await spotify.connect() }
                            }
                            .disabled(spotify.isBusy)
                        } else {
                            Text("Alternative: use a free Spotify Client ID instead of the Spotify login page.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Spotify Client ID", text: $clientIDInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Save Client ID") {
                                spotify.saveClientID(clientIDInput)
                                clientIDInput = ""
                            }
                            .disabled(clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    if let spotifyError = spotify.errorMessage {
                        Text(spotifyError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Spotify Account")
                } footer: {
                    Text("Sign in on Spotify's own page to load liked songs, recently played, top tracks, and playlists. If that stops working, connect with a Spotify Client ID instead. Each song is matched on YouTube Music for playback.")
                }

                if !spotifyPlaylists.isEmpty {
                    Section("Spotify Playlists") {
                        ForEach(spotifyPlaylists) { playlist in
                            Button {
                                Task { await loadPlaylist(spotifyPlaylists: playlist) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(.body)
                                            .lineLimit(1)
                                        if playlist.trackCount > 0 {
                                            Text("\(playlist.trackCount) tracks")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if isLoadingAccountTracks {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section {
                    TextField("https://open.spotify.com/playlist/...", text: $urlInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Button {
                        Task { await loadSpotifyLink() }
                    } label: {
                        HStack {
                            if isLoading {
                                ProgressView().controlSize(.small)
                            }
                            Text(isLoading ? "Loading Tracklist…" : "Load Spotify Link")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Public Spotify Link")
                } footer: {
                    Text("Reads public track metadata from Spotify and matches each song on YouTube Music for playback.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if let imported {
                    Section {
                        Button {
                            Task { await resolveAndPlayAll(imported.tracks) }
                        } label: {
                            HStack {
                                if isResolvingAll {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(resolveProgress ?? "Play All (\(imported.tracks.count) tracks)")
                            }
                        }
                        .disabled(isResolvingAll)
                    } header: {
                        Text(imported.collectionTitle)
                    }

                    Section("Tracks") {
                        ForEach(imported.tracks) { ref in
                            Button {
                                Task { await resolveAndPlaySingle(ref) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ref.title)
                                            .font(.body)
                                            .lineLimit(1)
                                        if !ref.artist.isEmpty {
                                            Text(ref.artist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if ref.durationSeconds > 0 {
                                        Text(TimeFormatting.mmss(ref.durationSeconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Spotify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
            .task {
                if spotify.isConnected && spotify.accountName == nil {
                    await spotify.loadAccountName()
                }
            }
            .sheet(isPresented: $showingWebLogin) {
                SpotifyWebLoginSheet { cookie in
                    Task { await spotify.connectWithWebLogin(cookie: cookie) }
                }
            }
        }
    }

    private func loadLikedTracks() async {
        await loadAccountCollection(title: "Liked Songs") { try await spotify.likedTracks() }
    }

    private func loadRecentlyPlayed() async {
        await loadAccountCollection(title: "Recently Played") { try await spotify.recentlyPlayed() }
    }

    private func loadTopTracks() async {
        await loadAccountCollection(title: "Top Tracks") { try await spotify.topTracks() }
    }

    private func loadPlaylists() async {
        isLoadingAccountTracks = true
        errorMessage = nil
        spotify.clearError()
        do {
            spotifyPlaylists = try await spotify.playlists()
            if spotifyPlaylists.isEmpty {
                errorMessage = "No playlists found on this Spotify account."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingAccountTracks = false
    }

    private func loadPlaylist(spotifyPlaylists playlist: SpotifyPlaylistSummary) async {
        await loadAccountCollection(title: playlist.name) { try await spotify.playlistTracks(id: playlist.id) }
    }

    private func loadAccountCollection(title: String, fetch: @escaping () async throws -> [SpotifyTrackReference]) async {
        isLoadingAccountTracks = true
        errorMessage = nil
        spotify.clearError()
        do {
            let tracks = try await fetch()
            if tracks.isEmpty {
                errorMessage = "No tracks found in \(title)."
            } else {
                imported = SpotifyImportResult(collectionTitle: title, tracks: tracks)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingAccountTracks = false
    }

    private func loadSpotifyLink() async {
        isLoading = true
        errorMessage = nil
        do {
            imported = try await YouTubeMusicClient.shared.importSpotify(url: urlInput)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func resolveAndPlaySingle(_ ref: SpotifyTrackReference) async {
        errorMessage = nil
        do {
            let matches = try await YouTubeMusicClient.shared.searchSongs(query: ref.searchQuery)
            guard let best = matches.first else {
                errorMessage = "No YouTube Music match found for \"\(ref.title)\"."
                return
            }
            playback.playOnlineTrackWithRadio(best)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resolveAndPlayAll(_ refs: [SpotifyTrackReference]) async {
        isResolvingAll = true
        errorMessage = nil
        var resolved: [Track] = []
        let limit = min(refs.count, 25)
        for (idx, ref) in refs.prefix(limit).enumerated() {
            resolveProgress = "Matching \(idx + 1) of \(limit)…"
            if let matches = try? await YouTubeMusicClient.shared.searchSongs(query: ref.searchQuery),
               let best = matches.first {
                resolved.append(best)
            }
        }
        isResolvingAll = false
        resolveProgress = nil
        guard !resolved.isEmpty else {
            errorMessage = "Could not match any tracks on YouTube Music."
            return
        }
        playback.play(tracks: resolved, startingAt: 0)
        dismiss()
    }
}
