// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Search screen adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/SearchScreen.kt

import SwiftUI
import UIKit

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
    @State private var lastSubmittedQuery: String = ""
    @State private var history = SearchHistoryStore.shared
    @State private var typeahead = SearchTypeaheadStore()
    @State private var activeSearchTask: Task<Void, Never>?
    @State private var searchGeneration: UInt64 = 0

    private let quickSuggestions = ["Stars Align", "Lo-Fi Chill", "OPM Acoustic", "City Pop", "Wuthering Waves OST"]

    private var showScopeSwitcher: Bool {
        SearchTypeaheadStore.shouldShowScopeSwitcher(query: query)
    }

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
                        submitSearch()
                    }

                    if !query.isEmpty {
                        Button {
                            clearSearch()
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

                // Scope switcher (YouTube Music | Local Library) — auto-hides while typing
                if showScopeSwitcher {
                    ReChordSegmentedControl(
                        options: SearchScope.allCases,
                        selection: $scope
                    ) { $0.rawValue }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                    .transition(reduceAnimation ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                if scope == .local {
                    localSearchBody
                } else {
                    onlineSearchBody
                }
            }
            .animation(reduceAnimation ? nil : .easeInOut(duration: 0.2), value: showScopeSwitcher)
            .background(palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: query) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != lastSubmittedQuery {
                    onlineResults = []
                    searchError = nil
                    activeFilter = .all
                    typeahead.updateQuery(
                        newValue,
                        historyQueries: history.queries,
                        localTracks: libraryStore.tracks,
                        includeOnline: scope == .online
                    )
                }
            }
            .onChange(of: scope) { _, newScope in
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    typeahead.updateQuery(
                        query,
                        historyQueries: history.queries,
                        localTracks: libraryStore.tracks,
                        includeOnline: newScope == .online
                    )
                }
            }
            .onDisappear {
                activeSearchTask?.cancel()
                activeSearchTask = nil
                typeahead.cancel()
            }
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
                            HStack(spacing: 8) {
                                Button {
                                    playback.play(tracks: localMatches, startingAt: idx)
                                } label: {
                                    searchTrackRow(
                                        track: track,
                                        artwork: libraryStore.artworkImage(for: track.artworkFileName),
                                        isCurrent: playback.currentTrack?.id == track.id
                                    )
                                }
                                .buttonStyle(.plain)

                                TrackMoreButton(
                                    track: track,
                                    playback: playback,
                                    onGoToArtist: { navigateToArtist(track.artist) },
                                    onGoToAlbum: { navigateToAlbum(track.album) }
                                )
                            }
                            .padding(.horizontal, ReChordSpacing.pageGutter)
                            .padding(.vertical, 6)
                            .trackContextMenu(
                                track: track,
                                playback: playback,
                                onGoToArtist: { navigateToArtist(track.artist) },
                                onGoToAlbum: { navigateToAlbum(track.album) }
                            )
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
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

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
                    submitSearch()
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
        } else if !trimmedQuery.isEmpty {
            typeaheadSearchBody(trimmedQuery: trimmedQuery)
        } else {
            emptySearchBody
        }
    }

    // MARK: - Live Typeahead Body

    private func typeaheadSearchBody(trimmedQuery: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !typeahead.textSuggestions.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(typeahead.textSuggestions) { suggestion in
                            HStack(spacing: 8) {
                                Button {
                                    query = suggestion.text
                                    submitSearch()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: suggestionIcon(for: suggestion.source))
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(palette.onSurfaceVariant)
                                            .frame(width: 20)
                                        Text(suggestion.text)
                                            .rechordTypography(ReChordTypography.bodyLarge)
                                            .foregroundStyle(palette.onSurface)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    query = suggestion.text
                                } label: {
                                    Image(systemName: "arrow.up.left")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.onSurfaceVariant)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Fill search with \(suggestion.text)")
                            }
                            .padding(.horizontal, ReChordSpacing.pageGutter)
                        }
                    }
                }

                ReChordPillButton("Search YouTube Music for \"\(trimmedQuery)\"", systemImage: "magnifyingglass", style: .primary) {
                    submitSearch()
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
                .padding(.top, 2)

                if !typeahead.mediaSuggestions.isEmpty {
                    Text("Instant Matches")
                        .rechordTypography(ReChordTypography.labelMedium)
                        .foregroundStyle(palette.onSurfaceVariant)
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                        .padding(.top, 6)

                    LazyVStack(spacing: 2) {
                        ForEach(Array(typeahead.mediaSuggestions.enumerated()), id: \.element.id) { idx, track in
                            HStack(spacing: 8) {
                                Button {
                                    if track.isOnline {
                                        playback.playOnlineTrackWithRadio(track)
                                    } else {
                                        playback.play(tracks: typeahead.mediaSuggestions, startingAt: idx)
                                    }
                                } label: {
                                    searchTrackRow(
                                        track: track,
                                        artwork: track.isOnline ? nil : libraryStore.artworkImage(for: track.artworkFileName),
                                        isCurrent: isCurrentTrack(track)
                                    )
                                }
                                .buttonStyle(.plain)

                                TrackMoreButton(
                                    track: track,
                                    playback: playback,
                                    onGoToArtist: { navigateToArtist(track.artist) },
                                    onGoToAlbum: { navigateToAlbum(track.album) }
                                )
                            }
                            .padding(.horizontal, ReChordSpacing.pageGutter)
                            .padding(.vertical, 6)
                            .trackContextMenu(
                                track: track,
                                playback: playback,
                                onGoToArtist: { navigateToArtist(track.artist) },
                                onGoToAlbum: { navigateToAlbum(track.album) }
                            )
                        }
                    }
                } else if typeahead.isLoadingOnline {
                    VStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { _ in
                            ReChordSongRowSkeleton()
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
    }

    private func suggestionIcon(for source: SearchSuggestionSource) -> String {
        switch source {
        case .history: return "clock.arrow.circlepath"
        case .localTrack: return "music.note"
        case .localArtist: return "person.wave.2"
        case .localAlbum: return "square.stack"
        }
    }

    // MARK: - Search Result Sections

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

                    TrackMoreButton(
                        track: track,
                        playback: playback,
                        onGoToArtist: { navigateToArtist(track.artist) },
                        onGoToAlbum: { navigateToAlbum(track.album) }
                    )
                }

                HStack(spacing: 10) {
                    ReChordPillButton("Play", systemImage: "play.fill", style: .primary) {
                        playback.playOnlineTrackWithRadio(track)
                    }
                    .frame(height: 42)
                    ReChordPillButton("Play Next", systemImage: "text.insert", style: .secondary) {
                        TrackQueueActionHelper.playNext(track, playback: playback)
                    }
                    .frame(height: 42)
                }
            }
            .padding(14)
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .trackContextMenu(
            track: track,
            playback: playback,
            onGoToArtist: { navigateToArtist(track.artist) },
            onGoToAlbum: { navigateToAlbum(track.album) }
        )
    }

    private func songsResultSection(_ tracks: [Track]) -> some View {
        LazyVStack(spacing: 2) {
            ForEach(tracks) { track in
                HStack(spacing: 8) {
                    Button {
                        playback.playOnlineTrackWithRadio(track)
                    } label: {
                        searchTrackRow(
                            track: track,
                            artwork: nil,
                            isCurrent: isCurrentTrack(track)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("search_result_row")

                    TrackMoreButton(
                        track: track,
                        playback: playback,
                        onGoToArtist: { navigateToArtist(track.artist) },
                        onGoToAlbum: { navigateToAlbum(track.album) }
                    )
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
                .padding(.vertical, 6)
                .trackContextMenu(
                    track: track,
                    playback: playback,
                    onGoToArtist: { navigateToArtist(track.artist) },
                    onGoToAlbum: { navigateToAlbum(track.album) }
                )
            }
        }
    }

    private func artistsResultSection(_ groups: [SearchResultGrouping.ArtistGroup]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(groups) { group in
                HStack(spacing: 8) {
                    Button {
                        playback.play(tracks: group.tracks, startingAt: 0)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(
                                image: nil,
                                remoteURL: group.tracks.first?.remoteArtworkURL,
                                cornerRadius: 26,
                                resolution: .thumbnail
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
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    CollectionMoreButton(
                        title: group.artist,
                        shareText: group.artist,
                        onPlay: { playback.playInOrder(tracks: group.tracks, startingAt: 0) },
                        onShuffle: { playback.playShuffled(tracks: group.tracks) },
                        onPlayNext: { TrackQueueActionHelper.playNext(group.tracks, playback: playback) },
                        onAddToQueue: { TrackQueueActionHelper.addToQueue(group.tracks, playback: playback) },
                        onDownloadAll: { DownloadManager.shared.enqueueBulk(group.tracks) }
                    )
                }
                .padding(.horizontal, ReChordSpacing.pageGutter)
                .padding(.vertical, 4)
                .collectionContextMenu(
                    title: group.artist,
                    shareText: group.artist,
                    onPlay: { playback.playInOrder(tracks: group.tracks, startingAt: 0) },
                    onShuffle: { playback.playShuffled(tracks: group.tracks) },
                    onPlayNext: { TrackQueueActionHelper.playNext(group.tracks, playback: playback) },
                    onAddToQueue: { TrackQueueActionHelper.addToQueue(group.tracks, playback: playback) },
                    onDownloadAll: { DownloadManager.shared.enqueueBulk(group.tracks) }
                )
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
                        let shareText = "\(group.album) — \(group.artist)"
                        HStack(spacing: 8) {
                            Button {
                                playback.play(tracks: group.tracks, startingAt: 0)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(
                                        image: nil,
                                        remoteURL: group.tracks.first?.remoteArtworkURL,
                                        cornerRadius: ReChordRadius.rowThumb,
                                        resolution: .thumbnail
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
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            CollectionMoreButton(
                                title: group.album,
                                shareText: shareText,
                                onPlay: { playback.playInOrder(tracks: group.tracks, startingAt: 0) },
                                onShuffle: { playback.playShuffled(tracks: group.tracks) },
                                onPlayNext: { TrackQueueActionHelper.playNext(group.tracks, playback: playback) },
                                onAddToQueue: { TrackQueueActionHelper.addToQueue(group.tracks, playback: playback) },
                                onDownloadAll: { DownloadManager.shared.enqueueBulk(group.tracks) }
                            )
                        }
                        .padding(.horizontal, ReChordSpacing.pageGutter)
                        .padding(.vertical, 4)
                        .collectionContextMenu(
                            title: group.album,
                            shareText: shareText,
                            onPlay: { playback.playInOrder(tracks: group.tracks, startingAt: 0) },
                            onShuffle: { playback.playShuffled(tracks: group.tracks) },
                            onPlayNext: { TrackQueueActionHelper.playNext(group.tracks, playback: playback) },
                            onAddToQueue: { TrackQueueActionHelper.addToQueue(group.tracks, playback: playback) },
                            onDownloadAll: { DownloadManager.shared.enqueueBulk(group.tracks) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Empty / Idle Search Body

    private var emptySearchBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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
                        HStack(spacing: 8) {
                            Button {
                                query = term
                                submitSearch()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(palette.onSurfaceVariant)
                                    Text(term)
                                        .rechordTypography(ReChordTypography.bodyLarge)
                                        .foregroundStyle(palette.onSurface)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                query = term
                            } label: {
                                Image(systemName: "arrow.up.left")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.onSurfaceVariant)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Fill search with \(term)")

                            Button {
                                history.remove(term)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.onSurfaceVariant)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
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
                    HStack(spacing: 8) {
                        Button {
                            query = term
                            submitSearch()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(palette.onSurfaceVariant)
                                Text(term)
                                    .rechordTypography(ReChordTypography.bodyLarge)
                                    .foregroundStyle(palette.onSurface)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            query = term
                        } label: {
                            Image(systemName: "arrow.up.left")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.onSurfaceVariant)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fill search with \(term)")
                    }
                    .padding(.horizontal, ReChordSpacing.pageGutter)
                }
            }
            .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil))
        }
    }

    // MARK: - Palette-Aware Track Row

    private func searchTrackRow(track: Track, artwork: UIImage?, isCurrent: Bool) -> some View {
        HStack(spacing: 12) {
            ArtworkView(
                image: artwork,
                remoteURL: track.remoteArtworkURL,
                cornerRadius: ReChordRadius.rowThumb,
                resolution: .thumbnail
            )
                .frame(width: 48, height: 48)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: ReChordRadius.rowThumb, style: .continuous)
                            .fill(.black.opacity(0.45))
                        Image(systemName: "waveform")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .rechordTypography(ReChordTypography.titleMedium)
                    .fontWeight(isCurrent ? .semibold : .medium)
                    .foregroundStyle(palette.onSurface)
                    .lineLimit(1)
                Text(track.artist)
                    .rechordTypography(ReChordTypography.bodyMedium)
                    .foregroundStyle(palette.onSurfaceVariant)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if track.isHiRes {
                HiResPillBadge()
            } else if track.durationSeconds > 0 {
                Text(TimeFormatting.mmss(track.durationSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.onSurfaceVariant)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: - Actions

    private func isCurrentTrack(_ track: Track) -> Bool {
        if let videoId = track.youtubeVideoId, !videoId.isEmpty {
            return playback.currentTrack?.youtubeVideoId == videoId
        }
        return playback.currentTrack?.id == track.id
    }

    private func clearSearch() {
        activeSearchTask?.cancel()
        activeSearchTask = nil
        searchGeneration &+= 1
        query = ""
        lastSubmittedQuery = ""
        onlineResults = []
        isSearching = false
        searchError = nil
        activeFilter = .all
        typeahead.clear()
    }

    private func navigateToArtist(_ artist: String) {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        if scope == .online {
            submitSearch(preferredFilter: .artists)
        }
    }

    private func navigateToAlbum(_ album: String) {
        let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        if scope == .online {
            submitSearch(preferredFilter: .albums)
        }
    }

    private func submitSearch(preferredFilter: SearchFilterKind = .all) {
        activeSearchTask?.cancel()
        activeSearchTask = Task {
            await runSearch(preferredFilter: preferredFilter)
        }
    }

    private func runSearch(preferredFilter: SearchFilterKind = .all) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        typeahead.cancel()
        searchGeneration &+= 1
        let gen = searchGeneration
        lastSubmittedQuery = trimmed
        history.record(trimmed)
        isSearching = true
        searchError = nil
        activeFilter = preferredFilter
        do {
            let fetched = try await YouTubeMusicClient.shared.searchSongs(query: trimmed)
            guard !Task.isCancelled, searchGeneration == gen else { return }
            onlineResults = fetched
            AppLog.log("Search", "Found \(onlineResults.count) results", level: .debug)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, searchGeneration == gen else { return }
            searchError = error.localizedDescription
            AppLog.log("Search", "Search failed: \(error.localizedDescription)", level: .error)
        }
        if searchGeneration == gen {
            isSearching = false
        }
    }
}

// MARK: - Previews

#Preview("Search · Dark") {
    SearchCatalogPreviewHost(mode: .dark)
}

#Preview("Search · True Black") {
    SearchCatalogPreviewHost(mode: .amoled)
}

#Preview("Search · Light") {
    SearchCatalogPreviewHost(mode: .light)
}

private struct SearchCatalogPreviewHost: View {
    let mode: ReChordThemeMode

    var body: some View {
        let palette = ReChordColorTokens.resolved(for: mode, systemColorScheme: mode == .light ? .light : .dark)
        let model = AppModel()
        SearchCatalogView(
            playback: model.playback,
            libraryStore: model.libraryStore,
            onOpenSettings: {}
        )
        .environment(\.rechordPalette, palette)
        .preferredColorScheme(mode == .light ? .light : .dark)
    }
}
