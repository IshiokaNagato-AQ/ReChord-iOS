// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Radio / Mixes screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/MixesScreen.kt
//   - app/src/main/java/com/music/bitchord/ui/components/SongActionsMenu.kt
//   - app/src/main/java/com/music/bitchord/ui/components/BrowseActionsMenu.kt

import SwiftUI

struct RadioMixesView: View {
    let playback: PlaybackController

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceBlur) private var reduceBlur

    @State private var shelves: [MusicShelf] = []
    @State private var isLoading = false
    @State private var selectedMood: ExploreMoodItem?
    @State private var stationActionTask: Task<Void, Never>?

    private let stationColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ReChordSpacing.shelfBottomPadding) {
                Text("Radio")
                    .rechordTypography(ReChordTypography.displayLarge)
                    .foregroundStyle(palette.onBackground)
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.top, 4)

                // 1. Signature Stations 3-Column Grid (StationGrid in MixesScreen.kt)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Signature Stations")
                        .rechordTypography(ReChordTypography.headlineMedium)
                        .foregroundStyle(palette.onBackground)
                        .padding(.horizontal, ReChordSpacing.pageGutter)

                    LazyVGrid(columns: stationColumns, spacing: 12) {
                        ForEach(RadioStationCatalog.signatureStations) { station in
                            Button {
                                openStation(station)
                            } label: {
                                stationTile(station)
                            }
                            .buttonStyle(.plain)
                            .collectionContextMenu(
                                title: station.title,
                                shareText: "\(station.title) — \(station.subtitle)",
                                onPlay: { performStationAction(station, mode: .play) },
                                onShuffle: { performStationAction(station, mode: .shuffle) },
                                onPlayNext: { performStationAction(station, mode: .playNext) },
                                onAddToQueue: { performStationAction(station, mode: .addToQueue) }
                            )
                        }
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                }

                // 2. Made for You Feature Carousel (240pt wide, 14pt corner)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Made for You")
                        .rechordTypography(ReChordTypography.headlineMedium)
                        .foregroundStyle(palette.onBackground)
                        .padding(.horizontal, ReChordSpacing.pageGutter)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: ReChordSpacing.shelfGap) {
                            ForEach(RadioStationCatalog.madeForYou) { mix in
                                Button {
                                    openStation(mix)
                                } label: {
                                    featureMixCard(mix)
                                }
                                .buttonStyle(.plain)
                                .collectionContextMenu(
                                    title: mix.title,
                                    shareText: "\(mix.title) — \(mix.subtitle)",
                                    onPlay: { performStationAction(mix, mode: .play) },
                                    onShuffle: { performStationAction(mix, mode: .shuffle) },
                                    onPlayNext: { performStationAction(mix, mode: .playNext) },
                                    onAddToQueue: { performStationAction(mix, mode: .addToQueue) }
                                )
                            }
                        }
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                    }
                }

                // 3. Live Mood Mix Shelves
                if isLoading && shelves.isEmpty {
                    ReChordShelfSkeleton(count: 4)
                } else {
                    ForEach(shelves) { shelf in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(shelf.title)
                                .rechordTypography(ReChordTypography.headlineMedium)
                                .foregroundStyle(palette.onBackground)
                                .padding(.horizontal, ReChordSpacing.pageGutter)
                                .collectionContextMenu(
                                    title: shelf.title,
                                    shareText: shelf.title,
                                    onPlay: shelf.tracks.isEmpty ? nil : {
                                        QueuePreferencesStore.shared.activeSourceName = shelf.title
                                        playback.playInOrder(tracks: shelf.tracks, startingAt: 0)
                                    },
                                    onShuffle: shelf.tracks.isEmpty ? nil : {
                                        QueuePreferencesStore.shared.activeSourceName = shelf.title
                                        playback.playShuffled(tracks: shelf.tracks)
                                    },
                                    onPlayNext: shelf.tracks.isEmpty ? nil : {
                                        TrackQueueActionHelper.playNext(shelf.tracks, playback: playback)
                                    },
                                    onAddToQueue: shelf.tracks.isEmpty ? nil : {
                                        TrackQueueActionHelper.addToQueue(shelf.tracks, playback: playback)
                                    }
                                )

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: ReChordSpacing.shelfGap) {
                                    ForEach(Array(shelf.tracks.enumerated()), id: \.element.id) { index, track in
                                        Button {
                                            QueuePreferencesStore.shared.activeSourceName = shelf.title
                                            playback.play(tracks: shelf.tracks, startingAt: index)
                                        } label: {
                                            ReChordShelfCard(title: track.title, subtitle: track.artist) {
                                                ArtworkView(
                                                    image: nil,
                                                    remoteURL: track.remoteArtworkURL,
                                                    cornerRadius: ReChordRadius.shelfCard
                                                )
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .trackContextMenu(track: track, playback: playback)
                                    }
                                }
                                .padding(.horizontal, ReChordSpacing.pageGutter)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
        .background(palette.background.ignoresSafeArea())
        .navigationTitle("Radio")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selectedMood) { mood in
            MoodPlaylistDetailView(mood: mood, playback: playback)
        }
        .refreshable {
            await loadMixes(forceRefresh: true)
        }
        .task {
            if shelves.isEmpty {
                await loadMixes(forceRefresh: false)
            }
        }
        .onDisappear {
            stationActionTask?.cancel()
            stationActionTask = nil
        }
    }

    private func stationTile(_ station: RadioStationItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: ReChordRadius.shelfCard, style: .continuous)
        return ZStack {
            LinearGradient(
                colors: [
                    ReChordColorTokens.hex(station.primaryHex),
                    ReChordColorTokens.hex(station.secondaryHex),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if !reduceBlur {
                Color.black.opacity(0.18)
            } else {
                Color.black.opacity(0.38)
            }

            VStack(spacing: 8) {
                Spacer(minLength: 8)
                ReChordLogoMark(size: 32)
                    .environment(\.rechordPalette, .dark)
                Spacer(minLength: 4)
                Text(station.title)
                    .rechordTypography(ReChordTypography.labelMedium)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 9)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.6))
    }

    private func featureMixCard(_ mix: RadioStationItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: ReChordRadius.settingsCard, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(
                    colors: [
                        ReChordColorTokens.hex(mix.primaryHex),
                        ReChordColorTokens.hex(mix.secondaryHex),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                ReChordLogoMark(size: 52)
                    .environment(\.rechordPalette, .dark)
            }
            .frame(width: 240, height: 150)

            VStack(alignment: .leading, spacing: 4) {
                Text(mix.title)
                    .rechordTypography(ReChordTypography.titleMedium)
                    .foregroundStyle(palette.onSurface)
                    .lineLimit(1)
                Text(mix.subtitle)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .lineLimit(2)
                    .frame(minHeight: 36, alignment: .topLeading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: 240, alignment: .leading)
            .background(palette.surfaceContainer)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hairline, lineWidth: 0.6))
    }

    private func openStation(_ station: RadioStationItem) {
        selectedMood = ExploreMoodItem(
            id: station.id,
            title: station.title,
            subtitle: station.subtitle,
            searchQuery: station.searchQuery,
            stripeHex: station.primaryHex,
            secondaryHex: station.secondaryHex,
            systemImage: "dot.radiowaves.left.and.right"
        )
    }

    private enum StationCollectionAction {
        case play
        case shuffle
        case playNext
        case addToQueue
    }

    private func performStationAction(_ station: RadioStationItem, mode: StationCollectionAction) {
        stationActionTask?.cancel()
        stationActionTask = Task { @MainActor in
            do {
                let tracks = try await YouTubeMusicClient.shared.searchSongs(query: station.searchQuery)
                guard !Task.isCancelled, !tracks.isEmpty else { return }
                switch mode {
                case .play:
                    QueuePreferencesStore.shared.activeSourceName = station.title
                    playback.playInOrder(tracks: tracks, startingAt: 0)
                case .shuffle:
                    QueuePreferencesStore.shared.activeSourceName = station.title
                    playback.playShuffled(tracks: tracks)
                case .playNext:
                    TrackQueueActionHelper.playNext(tracks, playback: playback)
                case .addToQueue:
                    TrackQueueActionHelper.addToQueue(tracks, playback: playback)
                }
            } catch is CancellationError {
                return
            } catch {
                AppLog.log("Radio", "Failed station collection action for \(station.title): \(error.localizedDescription)", level: .error)
            }
        }
    }

    private func loadMixes(forceRefresh: Bool = false) async {
        isLoading = true
        do {
            let fetched = try await YouTubeMusicClient.shared.fetchHomeShelves(forceRefresh: forceRefresh)
            guard !Task.isCancelled else { return }
            shelves = fetched
            AppLog.log("Radio", "Loaded \(shelves.count) radio shelves", level: .debug)
        } catch is CancellationError {
            return
        } catch {
            AppLog.log("Radio", "Failed to load radio shelves: \(error.localizedDescription)", level: .error)
        }
        isLoading = false
    }
}

#Preview("Radio · Dark") {
    NavigationStack {
        RadioMixesView(playback: AppModel().playback)
    }
    .preferredColorScheme(.dark)
}
