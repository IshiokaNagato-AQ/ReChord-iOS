// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Navigation shell adapted from dabestakoh/ReChord (GPL-3.0):
//   - app/src/main/java/com/music/bitchord/ui/app/AppChromeBars.kt
//   - app/src/main/java/com/music/bitchord/ui/components/FloatingBottomBar.kt
//   - app/src/main/java/com/music/bitchord/ui/components/BottomFadeScrim.kt

import Observation
import SwiftUI
import UIKit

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
    let spotifyFrontStore: SpotifyFrontScreenStore
    let spotifyQueue: SpotifyQueueCoordinator
    let lyricsService: LyricsService
    let historyStore: ListeningHistoryStore

    init() {
        let store = LibraryStore()
        let spotifyAccount = SpotifyAccountStore()
        self.libraryStore = store
        self.playback = PlaybackController(libraryStore: store)
        self.spotify = spotifyAccount
        self.spotifyFrontStore = SpotifyFrontScreenStore(
            dataSource: LiveSpotifyShelfDataSource(accountStore: spotifyAccount)
        )
        self.spotifyQueue = SpotifyQueueCoordinator()
        self.lyricsService = LyricsService()
        self.historyStore = ListeningHistoryStore()

        // Wire track transitions directly on PlaybackController so Spotify lookahead
        // and listening history continue running while locked or backgrounded.
        self.playback.onCurrentTrackChanged = { [weak self] track in
            guard let self else { return }
            if let track {
                self.historyStore.recordPlay(track)
            }
            self.spotifyQueue.handleCurrentTrackChanged(
                track,
                sink: PlaybackControllerSink(playback: self.playback)
            )
        }
    }
}

enum NowPlayingPresentation: String, Identifiable, Equatable {
    case player
    case queue

    var id: String { rawValue }

    var startsInQueue: Bool {
        self == .queue
    }
}

enum ContentSheetRoute: Identifiable, Equatable {
    case settings
    case monochromeVerification(MonochromeVerificationRequest)

    var id: String {
        switch self {
        case .settings: return "settings"
        case .monochromeVerification(let req): return "mono-\(req.id.uuidString)"
        }
    }
}

struct ContentView: View {
    @State private var model = AppModel()
    @State private var appearance = AppearanceSettings.shared
    @State private var monochromeSession = MonochromeSessionStore.shared
    @State private var selectedTab: ReChordTab = .home
    @State private var scrollToTopTokens: [ReChordTab: Int] = [:]
    @State private var nowPlayingPresentation: NowPlayingPresentation?
    @State private var activeSheet: ContentSheetRoute?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let palette = appearance.resolvedPalette(systemColorScheme: colorScheme)
        let reduceAnimation = appearance.effectiveReduceAnimation(systemReduceMotion: systemReduceMotion)
        let hasActiveTrack = model.playback.currentTrack != nil

        ZStack(alignment: .bottom) {
            palette.background.ignoresSafeArea()

            // Main tab host (keeps each tab's NavigationStack & scroll state alive).
            ZStack {
                HomeFeedView(
                    playback: model.playback,
                    libraryStore: model.libraryStore,
                    spotify: model.spotify,
                    spotifyFrontStore: model.spotifyFrontStore,
                    spotifyQueue: model.spotifyQueue,
                    historyStore: model.historyStore,
                    onOpenSettings: { activeSheet = .settings },
                    scrollToTopToken: scrollToTopTokens[.home, default: 0]
                )
                .opacity(selectedTab == .home ? 1 : 0)
                .allowsHitTesting(selectedTab == .home)
                .accessibilityHidden(selectedTab != .home)

                ExploreCatalogView(
                    playback: model.playback,
                    spotify: model.spotify,
                    historyStore: model.historyStore,
                    onOpenSettings: { activeSheet = .settings },
                    scrollToTopToken: scrollToTopTokens[.explore, default: 0]
                )
                .opacity(selectedTab == .explore ? 1 : 0)
                .allowsHitTesting(selectedTab == .explore)
                .accessibilityHidden(selectedTab != .explore)

                LibraryView(
                    libraryStore: model.libraryStore,
                    playback: model.playback,
                    spotify: model.spotify,
                    spotifyFrontStore: model.spotifyFrontStore,
                    spotifyQueue: model.spotifyQueue,
                    historyStore: model.historyStore,
                    onOpenSettings: { activeSheet = .settings },
                    scrollToTopToken: scrollToTopTokens[.library, default: 0]
                )
                .opacity(selectedTab == .library ? 1 : 0)
                .allowsHitTesting(selectedTab == .library)
                .accessibilityHidden(selectedTab != .library)

                SearchCatalogView(
                    playback: model.playback,
                    libraryStore: model.libraryStore,
                    onOpenSettings: { activeSheet = .settings },
                    scrollToTopToken: scrollToTopTokens[.search, default: 0]
                )
                .opacity(selectedTab == .search ? 1 : 0)
                .allowsHitTesting(selectedTab == .search)
                .accessibilityHidden(selectedTab != .search)
            }
            .animation(reduceAnimation ? nil : .easeInOut(duration: 0.14), value: selectedTab)

            // Bottom fade/blur backdrop + floating glass Mini Player + floating glass Bottom Bar.
            ZStack(alignment: .bottom) {
                BottomChromeBackdrop(hasMiniPlayer: hasActiveTrack)

                VStack(spacing: 8) {
                    if hasActiveTrack {
                        MiniPlayerBar(
                            libraryStore: model.libraryStore,
                            playback: model.playback,
                            onTap: {
                                nowPlayingPresentation = .player
                            },
                            onOpenQueue: {
                                nowPlayingPresentation = .queue
                            }
                        )
                        .transition(reduceAnimation ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }

                    FloatingGlassNavBar(selectedTab: $selectedTab) { reselectedTab in
                        scrollToTopTokens[reselectedTab, default: 0] += 1
                    }
                }
                .padding(.bottom, 6)
                .animation(reduceAnimation ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: hasActiveTrack)
            }
        }
        .tint(palette.primary)
        .onChange(of: model.spotify.isConnected) { _, isConnected in
            if !isConnected {
                model.spotifyFrontStore.resetSessionCache()
            } else {
                Task {
                    await model.spotifyFrontStore.loadAllIfNeeded(isConnected: true)
                }
            }
        }
        .environment(\.rechordPalette, palette)
        .environment(\.rechordReduceAnimation, reduceAnimation)
        .environment(\.rechordReduceBlur, appearance.reduceBlur)
        .onChange(of: monochromeSession.pendingVerificationRequest) { _, request in
            guard let request else { return }
            if nowPlayingPresentation != nil {
                return
            }
            if activeSheet == nil {
                activeSheet = .monochromeVerification(request)
            } else {
                monochromeSession.cancelUnpresentedVerificationRequest(id: request.id)
            }
        }
        .fullScreenCover(item: $nowPlayingPresentation) { presentation in
            NowPlayingView(
                libraryStore: model.libraryStore,
                playback: model.playback,
                lyricsService: model.lyricsService,
                initialShowQueue: presentation.startsInQueue
            )
            .environment(\.rechordPalette, palette)
            .environment(\.rechordReduceAnimation, reduceAnimation)
            .environment(\.rechordReduceBlur, appearance.reduceBlur)
        }
        .sheet(item: $activeSheet) { route in
            switch route {
            case .settings:
                AudioSettingsView(
                    libraryStore: model.libraryStore,
                    playback: model.playback,
                    spotify: model.spotify
                )
                .environment(\.rechordPalette, palette)
                .environment(\.rechordReduceAnimation, reduceAnimation)
                .environment(\.rechordReduceBlur, appearance.reduceBlur)
                .preferredColorScheme(appearance.themeMode.preferredColorScheme)
            case .monochromeVerification:
                MonochromeWebCheckSheet(sessionStore: monochromeSession) { ok in
                    monochromeSession.completeInteractiveVerification(succeeded: ok)
                }
                .environment(\.rechordPalette, palette)
                .preferredColorScheme(appearance.themeMode.preferredColorScheme)
            }
        }
    }
}

/// Bottom fade and optional progressive blur scrim behind the floating tab bar and mini-player,
/// matching Android `BottomFadeScrim.kt` (`180pt` / `254pt`) and respecting `Reduce Blur`.
private struct BottomChromeBackdrop: View {
    let hasMiniPlayer: Bool

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceBlur) private var reduceBlur

    var body: some View {
        let height: CGFloat = hasMiniPlayer ? 254 : 180

        ZStack(alignment: .bottom) {
            if !reduceBlur {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .clear, location: 0.28),
                                .init(color: .black.opacity(0.65), location: 0.58),
                                .init(color: .black, location: 0.82),
                                .init(color: .black, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }

            LinearGradient(
                stops: [
                    .init(color: palette.background.opacity(0.0), location: 0.0),
                    .init(color: palette.background.opacity(0.12), location: 0.25),
                    .init(color: palette.background.opacity(0.48), location: 0.52),
                    .init(color: palette.background.opacity(0.84), location: 0.76),
                    .init(color: palette.background.opacity(0.98), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .ignoresSafeArea(edges: .bottom)
    }
}

/// Floating Liquid Glass pill navigation bar (`Home`, `Explore`, `Library`) paired with a
/// detached circular glass `Search` button — matching upstream `FloatingBottomBar.kt`.
private struct FloatingGlassNavBar: View {
    @Binding var selectedTab: ReChordTab
    var onReselectTab: (ReChordTab) -> Void = { _ in }
    @Namespace private var pillNamespace

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation

    var body: some View {
        ReChordGlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(ReChordTab.pillTabs) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            if selectedTab == tab {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onReselectTab(tab)
                                return
                            }
                            UISelectionFeedbackGenerator().selectionChanged()
                            if reduceAnimation {
                                selectedTab = tab
                            } else {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                                    selectedTab = tab
                                }
                            }
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: tab.systemImage)
                                    .font(.system(size: 19, weight: .semibold))
                                    .scaleEffect(isSelected && !reduceAnimation ? 1.06 : 1.0)
                                    .frame(width: 24, height: 22, alignment: .center)

                                Text(tab.title)
                                    .rechordTypography(ReChordTypography.tabLabel)
                                    .lineLimit(1)
                                    .frame(height: 13, alignment: .center)
                            }
                            .foregroundStyle(isSelected ? palette.glassContent : palette.glassContent.opacity(0.62))
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(palette.glassIndicator)
                                        .matchedGeometryEffect(id: "rechordActivePill", in: pillNamespace)
                                }
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.title)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("tab_\(tab.title.lowercased())")
                    }
                }
                .padding(4)
                .rechordGlassCapsule(style: .regular, interactive: true)
                .shadow(color: .black.opacity(palette.isDark ? 0.50 : 0.14), radius: 16, y: 8)

                ReChordGlassCircleButton(
                    systemImage: "magnifyingglass",
                    label: "Search",
                    size: 58,
                    iconSize: 20,
                    isActive: selectedTab == .search
                ) {
                    if selectedTab == .search {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onReselectTab(.search)
                        return
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                    if reduceAnimation {
                        selectedTab = .search
                    } else {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                            selectedTab = .search
                        }
                    }
                }
                .accessibilityIdentifier("tab_search")
            }
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, ReChordSpacing.navBarGutter)
    }
}

#Preview("Navigation Shell · Dark") {
    ContentView()
        .preferredColorScheme(.dark)
}

#Preview("Navigation Shell · Light") {
    ContentView()
        .preferredColorScheme(.light)
}
