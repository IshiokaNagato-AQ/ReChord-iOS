// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

private enum LibrarySection: String, CaseIterable, Identifiable {
    case songs = "Songs"
    case albums = "Albums"
    case artists = "Artists"

    var id: String { rawValue }
}

struct LibraryView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController

    @State private var section: LibrarySection = .songs
    @State private var searchText: String = ""
    @State private var pickerMode: ImportPickerMode?

    private var filteredTracks: [Track] {
        libraryStore.search(query: searchText)
    }

    private var filteredAlbums: [AlbumGroup] {
        LibraryStore.groupAlbums(from: filteredTracks)
    }

    private var filteredArtists: [ArtistGroup] {
        LibraryStore.groupArtists(from: filteredTracks)
    }

    var body: some View {
        NavigationStack {
            Group {
                if libraryStore.tracks.isEmpty && !libraryStore.isScanning {
                    emptyLibraryState
                } else {
                    VStack(spacing: 0) {
                        Picker("Library View", selection: $section) {
                            ForEach(LibrarySection.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.vertical, 8)

                        if libraryStore.isScanning, let status = libraryStore.scanStatus {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal)
                            .padding(.bottom, 6)
                        }

                        if let error = libraryStore.lastError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal)
                                .padding(.bottom, 6)
                        }

                        switch section {
                        case .songs:
                            songsList
                        case .albums:
                            albumsGrid
                        case .artists:
                            artistsList
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .searchable(text: $searchText, prompt: "Songs, albums, artists")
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
                        Label("Import", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $pickerMode) { mode in
                DocumentPicker(mode: mode) { urls in
                    Task { await libraryStore.importURLs(urls) }
                }
            }
        }
    }

    private var emptyLibraryState: some View {
        ContentUnavailableView {
            Label("No Local Music Yet", systemImage: "music.note.house.fill")
        } description: {
            Text("Import a folder or individual FLAC, MP3, or M4A/ALAC tracks from the Files app. Files stay in place via security-scoped bookmarks.")
        } actions: {
            VStack(spacing: 12) {
                Button {
                    pickerMode = .folders
                } label: {
                    Label("Import Music Folder", systemImage: "folder.badge.plus")
                        .frame(minWidth: 210)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    pickerMode = .audioFiles
                } label: {
                    Label("Import Audio Files", systemImage: "doc.badge.plus")
                        .frame(minWidth: 210)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var songsList: some View {
        List {
            ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                Button {
                    playback.play(tracks: filteredTracks, startingAt: index)
                } label: {
                    TrackRowView(
                        track: track,
                        artwork: libraryStore.artworkImage(for: track.artworkFileName),
                        isCurrent: playback.currentTrack?.id == track.id
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        playback.enqueueNext(track)
                    } label: {
                        Label("Play Next", systemImage: "text.insert")
                    }
                    Button(role: .destructive) {
                        libraryStore.removeTrack(track)
                    } label: {
                        Label("Remove from Library", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: playback.currentTrack == nil ? 0 : 76)
        }
    }

    private var albumsGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(filteredAlbums) { album in
                    NavigationLink {
                        AlbumDetailView(album: album, libraryStore: libraryStore, playback: playback)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(image: libraryStore.artworkImage(for: album.artworkFileName), cornerRadius: 12)
                                .aspectRatio(1, contentMode: .fit)
                            Text(album.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(.primary)
                            Text(album.artist)
                                .font(.caption)
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
            .padding(.bottom, playback.currentTrack == nil ? 0 : 76)
        }
    }

    private var artistsList: some View {
        List {
            ForEach(filteredArtists) { artist in
                NavigationLink {
                    ArtistDetailView(artist: artist, libraryStore: libraryStore, playback: playback)
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Color.accentColor.opacity(0.2))
                            .frame(width: 44, height: 44)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artist.name)
                                .font(.body.weight(.medium))
                            Text("\(artist.albumCount) \(artist.albumCount == 1 ? "album" : "albums") · \(artist.tracks.count) \(artist.tracks.count == 1 ? "song" : "songs")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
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

struct TrackRowView: View {
    let track: Track
    let artwork: UIImage?
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(image: artwork, remoteURL: track.remoteArtworkURL, cornerRadius: 8)
                .frame(width: 48, height: 48)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.black.opacity(0.45))
                        Image(systemName: "waveform")
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.accentColor)
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(track.artist)
                        .lineLimit(1)
                    if track.isHiRes {
                        Text("HI-RES")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.22), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(TimeFormatting.mmss(track.durationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(track.format.displayBadge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct AlbumDetailView: View {
    let album: AlbumGroup
    let libraryStore: LibraryStore
    let playback: PlaybackController

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    ArtworkView(image: libraryStore.artworkImage(for: album.artworkFileName), cornerRadius: 16)
                        .frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.4), radius: 18, y: 10)

                    VStack(spacing: 4) {
                        Text(album.title)
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                        Text(album.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            if let year = album.year {
                                Text(String(year))
                            }
                            Text("\(album.tracks.count) tracks")
                            Text(TimeFormatting.mmss(album.totalDurationSeconds))
                        }
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 12) {
                        Button {
                            playback.play(tracks: album.tracks, startingAt: 0)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            if !playback.queue.isShuffled {
                                playback.toggleShuffle()
                            }
                            playback.play(tracks: album.tracks, startingAt: 0)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        playback.play(tracks: album.tracks, startingAt: index)
                    } label: {
                        HStack(spacing: 12) {
                            Text(track.trackNumber.map(String.init) ?? "\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .trailing)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.body)
                                    .foregroundStyle(playback.currentTrack?.id == track.id ? Color.accentColor : .primary)
                                    .lineLimit(1)
                                Text(track.qualitySummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text(TimeFormatting.mmss(track.durationSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: playback.currentTrack == nil ? 0 : 76)
        }
    }
}

struct ArtistDetailView: View {
    let artist: ArtistGroup
    let libraryStore: LibraryStore
    let playback: PlaybackController

    var body: some View {
        List {
            ForEach(Array(artist.tracks.enumerated()), id: \.element.id) { index, track in
                Button {
                    playback.play(tracks: artist.tracks, startingAt: index)
                } label: {
                    TrackRowView(
                        track: track,
                        artwork: libraryStore.artworkImage(for: track.artworkFileName),
                        isCurrent: playback.currentTrack?.id == track.id
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle(artist.name)
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: playback.currentTrack == nil ? 0 : 76)
        }
    }
}
