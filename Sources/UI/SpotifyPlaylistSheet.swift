// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct SpotifyPlaylistSheet: View {
    let playback: PlaybackController
    @Environment(\.dismiss) private var dismiss
    @State private var loadingPlaylists = false
    @State private var spotifyAuthError: String?
    @State private var spotifyPlaylists: [SpotifyPlaylist] = []
    @State private var showingPlaylistDetail: SpotifyPlaylist?

    var body: some View {
        NavigationStack {
            Group {
                if loadingPlaylists {
                    ProgressView("Loading your playlists...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = spotifyAuthError {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                            .foregroundColor(.orange)

                        Text(error)
                            .font(.title2)
                            .foregroundStyle(.primary)

                        Button("Reconnect Spotify") {
                            showingSpotifyConnection = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else if spotifyPlaylists.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "music.note.list")
                            .font(.title)
                            .foregroundStyle(.secondary)

                        Text("No playlists found")
                            .font(.title3)

                        Button("Connect Spotify") {
                            showingSpotifyConnection = true
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                } else {
                    List(spotifyPlaylists) { playlist in
                        Button {
                            Task { await loadPlaylistTracks(playlist) }
                        } label: {
                            HStack {
                                ArtworkView(
                                    image: playlist.artworkImage,
                                    remoteURL: playlist.artworkURLString.flatMap(URL.init(string:)),
                                    cornerRadius: 8
                                )
                                .frame(width: 44, height: 44)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(playlist.name)
                                        .font(.body.weight(.semibold))
                                        .lineLimit(1)

                                    Text("\(playlist.trackCount) tracks · \(playlist.owner)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("My Playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(item: $showingPlaylistDetail) { playlist in
                SpotifyPlaylistDetailView(playlist: playlist, playback: playback)
            }
            .task {
                await loadPlaylists()
            }
        }
    }

    @State private var showingSpotifyConnection = false

    private func loadPlaylists() async {
        loadingPlaylists = true
        spotifyAuthError = nil
        do {
            spotifyPlaylists = try await SpotifyAPIClient.shared.fetchUserPlaylists()
        } catch {
            spotifyAuthError = error.localizedDescription
        }
        loadingPlaylists = false
    }

    private func loadPlaylistTracks(_ playlist: SpotifyPlaylist) async {
        loadingPlaylists = true
        do {
            let tracks = try await SpotifyAPIClient.shared.fetchAllPlaylistTracks(playlistId: playlist.id)
            let playlistDetail = SpotifyPlaylistDetail(
                id: playlist.id,
                name: playlist.name,
                tracks: tracks
            )
            showingPlaylistDetail = nil
            showingPlaylistDetail = playlistDetail
        } catch {
            spotifyAuthError = error.localizedDescription
        }
        loadingPlaylists = false
    }
}

struct SpotifyPlaylistSheet_Previews: PreviewProvider {
    static var previews: some View {
        SpotifyPlaylistSheet(playback: MockPlaybackController())
    }
}
