// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Observation
import SwiftUI

enum ReChordTab: Int, CaseIterable, Identifiable {
    case home = 0
    case explore = 1
    case library = 2
    case search = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .explore: return "Explore"
        case .library: return "Library"
        case .search: return "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house.fill"
        case .explore: return "square.grid.2x2.fill"
        case .library: return "square.stack.fill"
        case .search: return "magnifyingglass"
        }
    }

    static let pillTabs: [ReChordTab] = [.home, .explore, .library]
}

@MainActor
@Observable
final class AppModel {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    let spotify: SpotifyAccountStore
    let historyStore: ListeningHistoryStore

    init() {
        let store = LibraryStore()
        self.libraryStore = store
        self.playback = PlaybackController(libraryStore: store)
        self.spotify = SpotifyAccountStore()
        self.historyStore = ListeningHistoryStore()
    }
}

struct ContentView: View {
    @State private var model = AppModel()
    @State private var appearance = AppearanceSettings.shared
    @State private var selectedTab: ReChordTab = .home
    @State private var showingNowPlaying = false
    @State private var showingSettings = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let palette = appearance.resolvedPalette(systemColorScheme: colorScheme)
        let reduceAnimation = appearance.effectiveReduceAnimation(systemReduceMotion: systemReduceMotion)

        ZStack(alignment: .bottom) {
            palette.background.ignoresSafeArea()

            // Main tab host (keeps each tab's NavigationStack state alive).
            ZStack {
                HomeFeedView(
                    playback: model.playback,
                    libraryStore: model.libraryStore,
                    spotify: model.spotify,
                    historyStore: model.historyStore,
                    onOpenSettings: { showingSettings = true }
                )
                .opacity(selectedTab == .home ? 1 : 0)
                .allowsHitTesting(selectedTab == .home)

                ExploreCatalogView(
                    playback: model.playback,
                    spotify: model.spotify,
                    historyStore: model.historyStore,
                    onOpenSettings: { showingSettings = true }
                )
                .opacity(selectedTab == .explore ? 1 : 0)
                .allowsHitTesting(selectedTab == .explore)

                LibraryView(
                    libraryStore: model.libraryStore,
                    playback: model.playback,
                    spotify: model.spotify,
                    historyStore: model.historyStore,
                    onOpenSettings: { showingSettings = true }
                )
                .opacity(selectedTab == .library ? 1 : 0)
                .allowsHitTesting(selectedTab == .library)

                SearchCatalogView(
                    playback: model.playback,
                    libraryStore: model.libraryStore,
                    onOpenSettings: { showingSettings = true }
                )
                .opacity(selectedTab == .search ? 1 : 0)
                .allowsHitTesting(selectedTab == .search)
            }

            // Bottom fade scrim + floating glass Mini Player + floating glass Bottom Bar
            // matching upstream dabestakoh/ReChord.
            VStack(spacing: 10) {
                if model.playback.currentTrack != nil {
                    MiniPlayerBar(libraryStore: model.libraryStore, playback: model.playback) {
                        showingNowPlaying = true
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                FloatingGlassNavBar(selectedTab: $selectedTab)
            }
            .padding(.bottom, 6)
            .background(alignment: .bottom) {
                LinearGradient(
                    colors: [
                        Color.black.opacity(0),
                        Color.black.opacity(0.72),
                        Color.black.opacity(0.95),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: model.playback.currentTrack == nil ? 110 : 172)
                .allowsHitTesting(false)
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .tint(.white)
        .onChange(of: model.playback.currentTrack?.id) { _, _ in
            if let track = model.playback.currentTrack {
                model.historyStore.recordPlay(track)
            }
        }
        .environment(\.rechordPalette, palette)
        .environment(\.rechordReduceAnimation, reduceAnimation)
        .environment(\.rechordReduceBlur, appearance.reduceBlur)
        .fullScreenCover(isPresented: $showingNowPlaying) {
            NowPlayingView(libraryStore: model.libraryStore, playback: model.playback)
        }
        .sheet(isPresented: $showingSettings) {
            AudioSettingsView(
                libraryStore: model.libraryStore,
                playback: model.playback,
                spotify: model.spotify
            )
            .preferredColorScheme(.dark)
        }
    }
}

/// Floating Liquid Glass pill navigation bar (`Home`, `Explore`, `Library`) paired with a
/// detached circular glass `Search` button — matching upstream `FloatingBottomBar.kt`.
private struct FloatingGlassNavBar: View {
    @Binding var selectedTab: ReChordTab
    @Namespace private var pillNamespace

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(ReChordTab.pillTabs) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 19, weight: .semibold))
                                .scaleEffect(isSelected ? 1.06 : 1.0)
                            Text(tab.title)
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.3)
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.62))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.white.opacity(0.16))
                                    .matchedGeometryEffect(id: "rechordActivePill", in: pillNamespace)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .accessibilityIdentifier("tab_\(tab.title.lowercased())")
                }
            }
            .padding(4)
            .background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Color.black.opacity(0.42)))
            }
            .overlay(
                Capsule()
                    .stroke(ReChordTheme.glassEdge, lineWidth: 0.85)
            )
            .shadow(color: .black.opacity(0.55), radius: 16, y: 8)

            ReChordGlassCircleButton(
                systemImage: "magnifyingglass",
                label: "Search",
                size: 54,
                iconSize: 20,
                isActive: selectedTab == .search
            ) {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    selectedTab = .search
                }
            }
            .accessibilityIdentifier("tab_search")
        }
        .padding(.horizontal, 18)
    }
}

#Preview {
    ContentView()
        .preferredColorScheme(.dark)
}
