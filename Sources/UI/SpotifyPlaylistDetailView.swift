// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct SpotifyPlaylistDetailView: View {
    let playlist: SpotifyPlaylist
    let playback: PlaybackController
    @Environment(\.dismiss) private var dismiss
    @State private var loadingTracks = false
    @State private var tracks: [SpotifyTrackReference] = []
    @State private var error: String?

    var body: some View {
        Group {
            if loadingTracks && tracks.isEmpty {
                ProgressView("Loading tracks...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error, tracks.isEmpty {
                ContentUnavailableView {
                    Label("Could Not Load Playlist", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") {
                        Task { await loadTracks() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.name)
                                .font(.title2.weight(.semibold))

                            if let description = playlist.description, !description.isEmpty {
                                Text(description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if let owner = playlist.owner {
                                Text("Owner: \(owner)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 8)
                    }

                    Section {
                        ForEach(tracks) { track in
                            HStack {
                                ArtworkView(
                                    image: track.artworkImage,
                                    remoteURL: track.artworkURLString.flatMap(URL.init(string:)),
                                    cornerRadius: 6
                                )
                                .frame(width: 44, height: 44)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                        .font(.body)
                                        .lineLimit(1)

                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)

                                    if track.durationSeconds > 0 {
                                        Text(TimeFormatting.mmss(track.durationSeconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Spacer()

                                Button {
                                    let matches = tracks.filter { $0.id == track.id }
                                    if let match = matches.first {
                                        let ytTrack = makeYTTrack(from: track)
                                        playback.playOnlineTrackWithRadio(ytTrack)
                                        dismiss()
                                    }
                                } label: {
                                    Image(systemName: "play.fill")
                                        .foregroundStyle(.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Close") { dismiss() }
            }
        }
        .task {
            await loadTracks()
        }
    }

    private func loadTracks() async {
        loadingTracks = true
        error = nil
        do {
            tracks = try await SpotifyAPIClient.shared.fetchAllPlaylistTracks(playlistId: playlist.id)
        } catch {
            self.error = error.localizedDescription
        }
        loadingTracks = false
    }

    private func makeYTTrack(from ref: SpotifyTrackReference) -> Track {
        Track(
            bookmarkData: Data(),
            relativePath: "spotify://\(playlist.id)/\(ref.id)",
            fileName: "\(ref.id).m4a",
            format: .m4a,
            title: ref.title,
            artist: ref.artist,
            album: playlist.name,
            durationSeconds: ref.durationSeconds,
            artworkURLString: playlist.artworkURLString,
            youtubeVideoId: nil
        )
    }
}

struct SpotifyPlaylistDetailView_Previews: PreviewProvider {
    static var previews: some View {
        SpotifyPlaylistDetailView(
            playlist: MockPlaylist(),
            playback: MockPlaybackController()
        )
    }
}

struct MockPlaylist: SpotifyPlaylist {
    let id = UUID()
    let name = "Sample Playlist"
    let description = "Sample description"
    let trackCount = 5
    let owner = "Me"
    let isCollaborative = false
    let artworkURLString = "https://example.com/artwork.jpg"
    let artworkImage: UIImage? { nil }
}
