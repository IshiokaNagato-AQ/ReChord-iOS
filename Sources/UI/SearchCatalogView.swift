// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Search screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/SearchScreen.kt

import SwiftUI

private enum SearchScope: String, CaseIterable, Identifiable {
    case online = "YouTube Music"
    case local = "Local Library"

    var id: String { rawValue }
}

struct SearchCatalogView: View {
    let playback: PlaybackController
    let libraryStore: LibraryStore
    let onOpenSettings: () -> Void
    var scrollToTopToken: Int = 0

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation

    @State private var query: String = ""
    @State private var scope: SearchScope = .online
    @State private var activeFilter: SearchFilterKind = .all
    @State private var onlineResults: [Track] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var history = SearchHistoryStore.shared

    private let quickSuggestions = ["Stars Align", "Lo-Fi Chill", "OPM Acoustic", "City Pop", "Wuthering Waves OST"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // Header
                HStack {
                    Text("Search")
                        .rechordTypography(ReChordTypography.displayLarge)
                        .foregroundStyle(palette.onBackground)
                    Spacer()
                    ReChordGlassCircleButton(
                        systemImage: "person.crop.circle.fill",
                        label: "Settings",
                        size: 40,
                        iconSize: 19,
                        action: onOpenSettings
                    )
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
                .padding(.top, 8)

                // Squircle pill search field (SquirclePillShape.kt)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.onSurfaceVariant)
                    TextField(
                        scope == .online ? "Search songs, artists…" : "Search local library…",
                        text: $query
                    )
                    .foregroundStyle(palette.onSurface)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("search_text_field")
                    .onSubmit {
                        Task { await runSearch() }
                    }

                    if !query.isEmpty {
                        Button {
                            query = ""
                            onlineResults = []
                            searchError = nil
                            activeFilter = .all
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.onSurfaceVariant)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(palette.surfaceContainerHigh, in: SquirclePillShape())
                .overlay(SquirclePillShape().stroke(palette.hairline, lineWidth: 0.8))
                .padding(.horizontal, ReChordSpacing.pageGutter)

                // Scope switcher (YouTube Music | Local Library)
                ReChordSegmentedControl(
                    options: SearchScope.allCases,
                    selection: $scope
                ) { $0.rawValue }
                .padding(.horizontal, ReChordSpacing.pageGutter)

                if scope == .local {
                    localSearchBody
                } else {
                    onlineSearchBody
                }
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Local Library Search

    @ViewBuilder
    private var localSearchBody: some View {
        let localMatches = libraryStore.search(query: query)
        if localMatches.isEmpty {
            Spacer()
            Text(libraryStore.tracks.isEmpty ? "No local tracks imported yet." : "No matching local tracks.")
                .rechordTypography(ReChordTypography.bodyMedium)
                .foregroundStyle(palette.onSurfaceVariant)
            Spacer()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        Color.clear.frame(height: 0).id("rechord_scroll_top")
                        ForEach(Array(localMatches.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            playback.play(tracks: localMatches, startingAt: idx)
                        } label: {
                            TrackRowView(
                                track: track,
                                artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                isCurrent: playback.currentTrack?.id == track.id
                            )
                            .padding(.horizontal, ReChordSpacing.pageGutter)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    if reduceAnimation {
                        proxy.scrollTo("rechord_scroll_top", anchor: .top)
                    } else {
                        withAnimation(.easeOut(duration: 0.45)) {
                            proxy.scrollTo("rechord_scroll_top", anchor: .top)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Online Search

    @ViewBuilder
    private var onlineSearchBody: some View {
        if isSearching {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(0..<7, id: \.self) { _ in
                        ReChordSongRowSkeleton()
                    }
                }
                .padding(.top, 6)
            }
        } else if let searchError {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(palette.onSurfaceVariant)
                Text(searchError)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                ReChordPillButton("Retry", style: .primary) {
                    Task { await runSearch() }
                }
                .frame(maxWidth: 140)
            }
            .padding(.horizontal, 24)
            Spacer()
        } else if !onlineResults.isEmpty {
            // Filter pills (All, Songs, Artists, Albums)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SearchFilterKind.allCases) { filter in
                        ReChordChip(filter.rawValue, isSelected: activeFilter == filter) {
                            activeFilter = filter
                        }
                    }
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Color.clear.frame(height: 0).id("rechord_scroll_top")
                        switch activeFilter {
                    case .all:
                        if let top = SearchResultGrouping.topResult(from: onlineResults) {
                            topResultCard(top)
                        }
                        songsResultSection(onlineResults)
                    case .songs:
                        songsResultSection(onlineResults)
                    case .artists:
                        artistsResultSection(SearchResultGrouping.artistGroups(from: onlineResults))
                    case .albums:
                        albumsResultSection(SearchResultGrouping.albumGroups(from: onlineResults))
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    if reduceAnimation {
                        proxy.scrollTo("rechord_scroll_top", anchor: .top)
                    } else {
                        withAnimation(.easeOut(duration: 0.45)) {
                            proxy.scrollTo("rechord_scroll_top", anchor: .top)
                        }
                    }
                }
            }
        } else {
            emptySearchBody
        }
    }

    private func topResultCard(_ track: Track) -> some View {
        ReChordCard(cornerRadius: ReChordRadius.topResult) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ArtworkView(
                        image: nil,
                        remoteURL: track.remoteArtworkURL,
                        cornerRadius: ReChordRadius.topResult
                    )
                    .frame(width: 72, height: 72)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("TOP RESULT")
                            .rechordTypography(ReChordTypography.labelSmall)
                            .foregroundStyle(palette.onSurfaceVariant)
                        Text(track.title)
                            .rechordTypography(ReChordTypography.titleLarge)
                            .foregroundStyle(palette.onSurface)
                            .lineLimit(2)
                        Text(track.artist)
                            .rechordTypography(ReChordTypography.bodyMedium)
                            .foregroundStyle(palette.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 10) {
                    ReChordPillButton("Play", systemImage: "play.fill", style: .primary) {
                        playback.playOnlineTrackWithRadio(track)
                    }
                    .frame(height: 42)
                    ReChordPillButton("Play Next", systemImage: "text.insert", style: .secondary) {
                        playback.enqueueNext(track)
                    }
                    .frame(height: 42)
                }
            }
            .padding(14)
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
    }

    private func songsResultSection(_ tracks: [Track]) -> some View {
        LazyVStack(spacing: 2) {
            ForEach(tracks) { track in
                Button {
                    playback.playOnlineTrackWithRadio(track)
                } label: {
                    TrackRowView(
                        track: track,
                        artwork: nil,
                        isCurrent: playback.currentTrack?.youtubeVideoId == track.youtubeVideoId
                    )
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search_result_row")
                .contextMenu {
                    Button {
                        playback.enqueueNext(track)
                    } label: {
                        Label("Play Next", systemImage: "text.insert")
                    }
                }
            }
        }
    }

    private func artistsResultSection(_ groups: [SearchResultGrouping.ArtistGroup]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(groups) { group in
                Button {
                    if let first = group.tracks.first {
                        playback.play(tracks: group.tracks, startingAt: 0)
                        _ = first
                    }
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(
                            image: nil,
                            remoteURL: group.tracks.first?.remoteArtworkURL,
                            cornerRadius: 26
                        )
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.artist)
                                .rechordTypography(ReChordTypography.titleMedium)
                                .foregroundStyle(palette.onSurface)
                                .lineLimit(1)
                            Text("\(group.tracks.count) \(group.tracks.count == 1 ? "song" : "songs")")
                                .rechordTypography(ReChordTypography.bodyMedium)
                                .foregroundStyle(palette.onSurfaceVariant)
                        }
                        Spacer()
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func albumsResultSection(_ groups: [SearchResultGrouping.AlbumGroup]) -> some View {
        Group {
            if groups.isEmpty {
                Text("No album metadata in these search results.")
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.top, 12)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(groups) { group in
                        Button {
                            playback.play(tracks: group.tracks, startingAt: 0)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(
                                    image: nil,
                                    remoteURL: group.tracks.first?.remoteArtworkURL,
                                    cornerRadius: ReChordRadius.rowThumb
                                )
                                .frame(width: 52, height: 52)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.album)
                                        .rechordTypography(ReChordTypography.titleMedium)
                                        .foregroundStyle(palette.onSurface)
                                        .lineLimit(1)
                                    Text("\(group.artist) · \(group.tracks.count) tracks")
                                        .rechordTypography(ReChordTypography.bodyMedium)
                                        .foregroundStyle(palette.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, ReChordSpacing.pageGutter)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var emptySearchBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReChordPillButton("Search YouTube Music for \"\(query)\"", systemImage: "magnifyingglass", style: .primary) {
                        Task { await runSearch() }
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                }

                if !history.queries.isEmpty {
                    HStack {
                        Text("Recent searches")
                            .rechordTypography(ReChordTypography.headlineMedium)
                            .foregroundStyle(palette.onBackground)
                        Spacer()
                        Button("Clear") {
                            history.clear()
                        }
                        .rechordTypography(ReChordTypography.labelMedium)
                        .foregroundStyle(palette.primary)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.top, 6)

                    ForEach(history.queries, id: \.self) { term in
                        HStack(spacing: 12) {
                            Button {
                                query = term
                                Task { await runSearch() }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(palette.onSurfaceVariant)
                                    Text(term)
                                        .rechordTypography(ReChordTypography.bodyLarge)
                                        .foregroundStyle(palette.onSurface)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                history.remove(term)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.onSurfaceVariant)
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(term)")
                        }
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                        .padding(.vertical, 4)
                    }
                }

                Text("Quick Searches")
                    .rechordTypography(ReChordTypography.labelMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .padding(.top, 8)

                ForEach(quickSuggestions, id: \.self) { term in
                    Button {
                        query = term
                        Task { await runSearch() }
                    } label: {
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(palette.onSurfaceVariant)
                            Text(term)
                                .rechordTypography(ReChordTypography.bodyLarge)
                                .foregroundStyle(palette.onSurface)
                            Spacer()
                            Image(systemName: "arrow.up.left")
                                .font(.caption)
                                .foregroundStyle(palette.onSurfaceVariant)
                        }
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.record(trimmed)
        isSearching = true
        searchError = nil
        activeFilter = .all
        do {
            onlineResults = try await YouTubeMusicClient.shared.searchSongs(query: trimmed)
            AppLog.log("Search", "Found \(onlineResults.count) results", level: .debug)
        } catch {
            searchError = error.localizedDescription
            AppLog.log("Search", "Search failed: \(error.localizedDescription)", level: .error)
        }
        isSearching = false
    }
}

#Preview("Search · Dark") {
    let model = AppModel()
    SearchCatalogView(
        playback: model.playback,
        libraryStore: model.libraryStore,
        onOpenSettings: {}
    )
    .preferredColorScheme(.dark)
}
