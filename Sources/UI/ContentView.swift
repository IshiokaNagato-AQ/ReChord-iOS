// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    let libraryStore: LibraryStore
    let playback: PlaybackController

    init() {
        let store = LibraryStore()
        self.libraryStore = store
        self.playback = PlaybackController(libraryStore: store)
    }
}

struct ContentView: View {
    @State private var model = AppModel()
    @State private var showingNowPlaying = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView {
                ExploreSearchView(playback: model.playback)
                    .tabItem {
                        Label("Discover", systemImage: "sparkles")
                    }

                SpotifySyncedPlaylistsView(playback: model.playback)
                    .tabItem {
                        Label("Spotify", systemImage: "music.note.house.fill")
                    }

                LibraryView(libraryStore: model.libraryStore, playback: model.playback)
                    .tabItem {
                        Label("Library", systemImage: "music.note.list")
                    }

                QueueView(libraryStore: model.libraryStore, playback: model.playback)
                    .tabItem {
                        Label("Queue", systemImage: "list.bullet")
                    }

                AudioSettingsView(libraryStore: model.libraryStore, playback: model.playback)
                    .tabItem {
                        Label("Audio", systemImage: "hifispeaker.fill")
                    }
            }

            if model.playback.currentTrack != nil {
                MiniPlayerBar(libraryStore: model.libraryStore, playback: model.playback) {
                    showingNowPlaying = true
                }
                .padding(.bottom, 54)
            }
        }
        .sheet(isPresented: $showingNowPlaying) {
            NowPlayingView(libraryStore: model.libraryStore, playback: model.playback)
        }
    }
}

#Preview {
    ContentView()
        .preferredColorScheme(.dark)
}
