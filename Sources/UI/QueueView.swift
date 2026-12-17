// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct QueueView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController

    var body: some View {
        NavigationStack {
            Group {
                if playback.queue.activeTracks.isEmpty {
                    ContentUnavailableView(
                        "Queue Is Empty",
                        systemImage: "list.bullet",
                        description: Text("Pick a song or album from Library to start playing.")
                    )
                } else {
                    List {
                        if let current = playback.currentTrack {
                            Section("Now Playing") {
                                TrackRowView(
                                    track: current,
                                    artwork: libraryStore.artworkImage(for: current.artworkFileName),
                                    isCurrent: true
                                )
                            }
                        }

                        if !playback.queue.upNextTracks.isEmpty {
                            let startOffset = (playback.queue.currentIndex ?? 0) + 1
                            Section("Up Next") {
                                ForEach(Array(playback.queue.upNextTracks.enumerated()), id: \.element.id) { offset, track in
                                    let queueIndex = startOffset + offset
                                    Button {
                                        playback.playTrackAtQueueIndex(queueIndex)
                                    } label: {
                                        TrackRowView(
                                            track: track,
                                            artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                            isCurrent: false
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            playback.removeFromQueue(at: queueIndex)
                                        } label: {
                                            Label("Remove", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: playback.currentTrack == nil ? 0 : 76)
                    }
                }
            }
            .navigationTitle("Queue")
            .toolbar {
                if !playback.queue.activeTracks.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear") {
                            playback.stop()
                        }
                    }
                }
            }
        }
    }
}
