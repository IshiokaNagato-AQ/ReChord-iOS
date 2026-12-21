// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Radio / Mixes screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/MixesScreen.kt

import SwiftUI

struct RadioMixesView: View {
    let playback: PlaybackController

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceBlur) private var reduceBlur

    @State private var shelves: [MusicShelf] = []
    @State private var isLoading = false
    @State private var selectedMood: ExploreMoodItem?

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

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: ReChordSpacing.shelfGap) {
                                    ForEach(Array(shelf.tracks.enumerated()), id: \.element.id) { index, track in
                                        Button {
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
            await loadMixes()
        }
        .task {
            if shelves.isEmpty {
                await loadMixes()
            }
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

    private func loadMixes() async {
        isLoading = true
        do {
            shelves = try await YouTubeMusicClient.shared.fetchHomeShelves()
            AppLog.log("Radio", "Loaded \(shelves.count) radio shelves", level: .debug)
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
