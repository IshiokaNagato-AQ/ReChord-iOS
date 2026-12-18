// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct SpotifyPlaylistDetailView: View {
    let playlist: SpotifyPlaylist
    let playback: PlaybackController
    let isLikedSongs: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var loadingTracks = false
    @State private var tracks: [SpotifyTrackReference] = []
    @State private var error: String?
    @State private var resolvingTrackID: String?
    @State private var isPlayingAll = false
    @State private var progressText: String?

    init(playlist: SpotifyPlaylist, playback: PlaybackController, isLikedSongs: Bool = false) {
        self.playlist = playlist
        self.playback = playback
        self.isLikedSongs = isLikedSongs
    }

    var body: some View {
        NavigationStack {
            Group {
                if loadingTracks && tracks.isEmpty {
                    ProgressView("Loading tracks...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error, tracks.isEmpty {
                    ContentUnavailableView {
                        Label("Could Not Load Tracks", systemImage: "exclamationmark.triangle")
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

                                if !playlist.owner.isEmpty {
                                    Text("Owner: \(playlist.owner)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 8)

                            Button {
                                Task { await playAll() }
                            } label: {
                                HStack(spacing: 8) {
                                    if isPlayingAll {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "play.fill")
                                    }
                                    Text(progressText ?? "Play All (\(tracks.count) tracks)")
                                        .font(.body.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isPlayingAll || tracks.isEmpty)

                            if let error, !tracks.isEmpty {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }

                        Section("Tracks") {
                            ForEach(tracks) { track in
                                HStack(spacing: 12) {
                                    ArtworkView(
                                        image: nil,
                                        remoteURL: (track.artworkURLString ?? playlist.artworkURLString).flatMap(URL.init(string:)),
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

                                    if resolvingTrackID == track.id {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Button {
                                            Task { await play(track) }
                                        } label: {
                                            Image(systemName: "play.fill")
                                                .foregroundStyle(Color.accentColor)
                                                .frame(width: 36, height: 36)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isPlayingAll)
                                    }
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
    }

    // MARK: - Loading

    private func loadTracks() async {
        loadingTracks = true
        error = nil
        do {
            if isLikedSongs {
                tracks = try await SpotifyAPIClient.shared.fetchAllSavedTracks()
            } else {
                tracks = try await SpotifyAPIClient.shared.fetchAllPlaylistTracks(playlistId: playlist.id)
            }
        } catch {
            self.error = error.localizedDescription
        }
        loadingTracks = false
    }

    // MARK: - Playback via YouTube Music Matching

    private func play(_ ref: SpotifyTrackReference) async {
        guard resolvingTrackID == nil, !isPlayingAll else { return }
        resolvingTrackID = ref.id
        error = nil
        do {
            let track = try await resolveToOnlineTrack(ref)
            playback.playOnlineTrackWithRadio(track)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        resolvingTrackID = nil
    }

    private func playAll() async {
        guard !isPlayingAll else { return }
        isPlayingAll = true
        error = nil
        let limit = min(tracks.count, 50)
        var resolved: [Track] = []
        for (index, ref) in tracks.prefix(limit).enumerated() {
            progressText = "Matching \(index + 1) of \(limit)…"
            if let track = try? await resolveToOnlineTrack(ref) {
                resolved.append(track)
            }
        }
        progressText = nil
        isPlayingAll = false
        guard !resolved.isEmpty else {
            error = "Could not match any tracks on YouTube Music."
            return
        }
        playback.play(tracks: resolved, startingAt: 0)
        dismiss()
    }

    private func resolveToOnlineTrack(_ ref: SpotifyTrackReference) async throws -> Track {
        let candidates = try await YouTubeMusicClient.shared.searchSongs(query: ref.searchQuery)
        guard let best = bestMatch(for: ref, in: candidates), let videoId = best.youtubeVideoId else {
            DiagnosticLog.shared.log("Spotify-Match", "No YouTube Music match for \"\(ref.title)\" by \(ref.artist)")
            throw SpotifyMatchError.noMatch(ref.title)
        }
        DiagnosticLog.shared.log("Spotify-Match", "\"\(ref.title)\" → \(videoId) (\"\(best.title)\")")
        return Track(
            bookmarkData: Data(),
            relativePath: "spotify://\(playlist.id)/\(ref.id)",
            fileName: "\(videoId).m4a",
            format: .m4a,
            title: best.title,
            artist: best.artist,
            album: playlist.name,
            durationSeconds: best.durationSeconds > 0 ? best.durationSeconds : ref.durationSeconds,
            artworkURLString: best.artworkURLString ?? ref.artworkURLString ?? playlist.artworkURLString,
            youtubeVideoId: videoId
        )
    }

    private func bestMatch(for ref: SpotifyTrackReference, in candidates: [Track]) -> Track? {
        guard !candidates.isEmpty else { return nil }
        return candidates.max { lhs, rhs in
            matchScore(ref: ref, candidate: lhs) < matchScore(ref: ref, candidate: rhs)
        }
    }

    private func matchScore(ref: SpotifyTrackReference, candidate: Track) -> Int {
        let refTitle = normalized(ref.title)
        let candTitle = normalized(candidate.title)
        let refArtist = normalized(ref.artist)
        let candArtist = normalized(candidate.artist)
        var score = 0

        if !refTitle.isEmpty {
            if candTitle == refTitle {
                score += 4
            } else if candTitle.contains(refTitle) || refTitle.contains(candTitle) {
                score += 2
            } else {
                let words = Set(refTitle.split(separator: " "))
                let candWords = Set(candTitle.split(separator: " "))
                if !words.isDisjoint(with: candWords) {
                    score += 1
                }
            }
        }

        if !refArtist.isEmpty {
            if candArtist.contains(refArtist) || refArtist.contains(candArtist) {
                score += 2
            } else {
                let words = Set(refArtist.split(separator: " "))
                let candWords = Set(candArtist.split(separator: " "))
                if !words.isDisjoint(with: candWords) {
                    score += 1
                }
            }
        }
        return score
    }

    private func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

enum SpotifyMatchError: Error, LocalizedError {
    case noMatch(String)

    var errorDescription: String? {
        switch self {
        case .noMatch(let title):
            return "No YouTube Music match found for \"\(title)\"."
        }
    }
}
