// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

public struct SpotifySyncedPlaylistsView: View {
    let playback: PlaybackController

    @State private var isConnected = SpotifyAuthService.shared.isAuthenticated
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var playlists: [SpotifyPlaylist] = []
    @State private var selectedPlaylist: SpotifyPlaylist?
    @State private var showingDetail = false

    public init(playback: PlaybackController) {
        self.playback = playback
    }

    public var body: some View {
        NavigationStack {
            Group {
                if !isConnected {
                    VStack(spacing: 20) {
                        Image(systemName: "music.note.house.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.green)

                        Text("Connect Your Spotify Account")
                            .font(.title2.bold())

                        Text("Link your Spotify account to automatically sync and stream your private & public playlists via ReChord.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)

                        Button {
                            linkAccount()
                        } label: {
                            Label("Link Spotify Account", systemImage: "link")
                                .font(.headline)
                                .frame(maxWidth: 240)
                                .padding()
                                .background(.green, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 10)

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.horizontal)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Syncing Spotify Playlists…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Connected to Spotify")
                                        .font(.headline)
                                    Text("Playlists automatically synced")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Disconnect", role: .destructive) {
                                    SpotifyAuthService.shared.signOut()
                                    isConnected = false
                                    playlists = []
                                }
                                .font(.caption.weight(.medium))
                            }
                            .padding(.vertical, 4)
                        }

                        Section("Your Playlists (\(playlists.count))") {
                            ForEach(playlists) { playlist in
                                Button {
                                    selectedPlaylist = playlist
                                    showingDetail = true
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(
                                            image: playlist.artworkImage,
                                            remoteURL: playlist.artworkURLString.flatMap(URL.init(string:)),
                                            cornerRadius: 8
                                        )
                                        .frame(width: 52, height: 52)

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(playlist.name)
                                                .font(.body.weight(.semibold))
                                                .lineLimit(1)
                                                .foregroundStyle(.primary)

                                            Text("\(playlist.trackCount) tracks · By \(playlist.owner)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await syncPlaylists()
                    }
                }
            }
            .navigationTitle("Spotify Sync")
            .sheet(isPresented: $showingDetail) {
                if let playlist = selectedPlaylist {
                    SpotifyPlaylistDetailView(playlist: playlist, playback: playback)
                }
            }
            .task {
                if isConnected {
                    await syncPlaylists()
                }
            }
        }
    }

    private func linkAccount() {
        errorMessage = nil
        // Simulate linking / auth URL generation
        if let authURL = SpotifyAuthService.shared.makeAuthorizationURL(state: UUID().uuidString) {
            errorMessage = "Open in Safari to link: \n\(authURL.absoluteString)"
            // For testing / demo convenience if client ID is default:
            if SpotifyAuthService.clientId == "YOUR_SPOTIFY_CLIENT_ID" {
                errorMessage = "Please configure your Spotify Client ID in SpotifyAuthService.swift, or use public link import."
            }
        }
    }

    private func syncPlaylists() async {
        isLoading = true
        errorMessage = nil
        do {
            playlists = try await SpotifyAPIClient.shared.fetchUserPlaylists()
            isConnected = true
        } catch {
            errorMessage = error.localizedDescription
            if case SpotifyAPIError.unauthorized = error {
                isConnected = false
            }
        }
        isLoading = false
    }
}
