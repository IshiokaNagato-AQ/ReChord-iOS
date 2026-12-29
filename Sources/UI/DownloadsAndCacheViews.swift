// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

// MARK: - Compact Track Download Button (Now Playing & Rows)

/// Compact one-tap download status button showing Download → Progress Ring → Checkmark.
public struct TrackDownloadStatusButton: View {
    let track: Track
    var foregroundColor: Color = .white
    var discFill: Color? = nil
    var discStroke: Color? = nil
    var size: CGFloat = 34
    var iconSize: CGFloat = 15

    @State private var manager = DownloadManager.shared
    @State private var store = DownloadStore.shared
    @State private var showRemoveConfirm = false

    public init(
        track: Track,
        foregroundColor: Color = .white,
        discFill: Color? = nil,
        discStroke: Color? = nil,
        size: CGFloat = 34,
        iconSize: CGFloat = 15
    ) {
        self.track = track
        self.foregroundColor = foregroundColor
        self.discFill = discFill
        self.discStroke = discStroke
        self.size = size
        self.iconSize = iconSize
    }

    private var status: DownloadTrackStatus {
        guard let videoId = track.youtubeVideoId, !videoId.isEmpty else {
            return .notDownloaded
        }
        // Touch `store.records` so SwiftUI observes completions & deletions cleanly.
        _ = store.records.count
        return manager.status(forVideoId: videoId)
    }

    public var body: some View {
        if let videoId = track.youtubeVideoId, !videoId.isEmpty {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                switch status {
                case .notDownloaded:
                    manager.enqueue(track)
                case .queued, .resolving, .downloading:
                    manager.cancel(videoId: videoId)
                case .paused:
                    manager.resume(videoId: videoId)
                case .failed:
                    manager.retry(videoId: videoId)
                case .downloaded:
                    showRemoveConfirm = true
                }
            } label: {
                ZStack {
                    if let discFill {
                        Circle()
                            .fill(discFill)
                            .overlay(
                                Circle()
                                    .strokeBorder(discStroke ?? .clear, lineWidth: 0.6)
                            )
                    }

                    switch status {
                    case .notDownloaded:
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: iconSize, weight: .semibold))
                            .foregroundStyle(foregroundColor)
                    case .queued, .resolving:
                        ProgressView()
                            .controlSize(.mini)
                            .tint(foregroundColor)
                    case .downloading(let progress):
                        ZStack {
                            Circle()
                                .stroke(foregroundColor.opacity(0.25), lineWidth: 2)
                                .frame(width: iconSize + 6, height: iconSize + 6)
                            Circle()
                                .trim(from: 0, to: max(0.05, progress))
                                .stroke(foregroundColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: iconSize + 6, height: iconSize + 6)
                            Image(systemName: "stop.fill")
                                .font(.system(size: max(6, iconSize * 0.45), weight: .bold))
                                .foregroundStyle(foregroundColor)
                        }
                    case .paused:
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: iconSize, weight: .semibold))
                            .foregroundStyle(.orange)
                    case .failed:
                        Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                            .font(.system(size: iconSize, weight: .semibold))
                            .foregroundStyle(.orange)
                    case .downloaded:
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: iconSize, weight: .semibold))
                            .foregroundStyle(ReChordTheme.spotifyGreen)
                    }
                }
                .frame(width: size, height: size)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityText)
            .accessibilityIdentifier("track_download_status_button")
            .confirmationDialog(
                "Remove \"\(track.title)\" from Downloads?",
                isPresented: $showRemoveConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove Download", role: .destructive) {
                    store.removeDownload(videoId: videoId)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes the offline audio file from your device.")
            }
        }
    }

    private var accessibilityText: String {
        switch status {
        case .notDownloaded: return "Download \(track.title)"
        case .queued, .resolving: return "Cancel queued download for \(track.title)"
        case .downloading(let p): return "Downloading \(Int(p * 100)) percent, tap to cancel"
        case .paused: return "Resume download for \(track.title)"
        case .failed: return "Retry failed download for \(track.title)"
        case .downloaded: return "Downloaded, tap to remove download for \(track.title)"
        }
    }
}

/// Subtle badge rendered next to track metadata when a track is permanently saved on device.
struct TrackDownloadedBadge: View {
    let track: Track
    @State private var store = DownloadStore.shared

    var body: some View {
        if let videoId = track.youtubeVideoId, !videoId.isEmpty, store.isDownloaded(videoId: videoId) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ReChordTheme.spotifyGreen)
                .accessibilityLabel("Downloaded")
        }
    }
}

// MARK: - Reusable Multiselect Floating Bar

struct MultiSelectActionBar: View {
    let selectedCount: Int
    let primaryTitle: String
    let primaryIcon: String
    let primaryAction: () -> Void
    var secondaryTitle: String? = nil
    var secondaryIcon: String? = nil
    var secondaryRole: ButtonRole? = nil
    var secondaryAction: (() -> Void)? = nil

    @Environment(\.rechordPalette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            Button(action: primaryAction) {
                HStack(spacing: 6) {
                    Image(systemName: primaryIcon)
                    Text("\(primaryTitle) (\(selectedCount))")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedCount == 0)
            .opacity(selectedCount == 0 ? 0.45 : 1)

            if let secondaryTitle, let secondaryIcon, let secondaryAction {
                Button(role: secondaryRole, action: secondaryAction) {
                    HStack(spacing: 5) {
                        Image(systemName: secondaryIcon)
                        Text(secondaryTitle)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(secondaryRole == .destructive ? .red : .white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(palette.surfaceContainerHigh, in: Capsule())
                    .overlay(Capsule().stroke(palette.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(selectedCount == 0)
                .opacity(selectedCount == 0 ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.glassEdge, lineWidth: 0.7)
        )
        .padding(.horizontal, 16)
    }
}

// MARK: - Library → Downloads Screen (Dedicated Permanent Offline Music)

struct DownloadsView: View {
    let playback: PlaybackController

    @State private var store = DownloadStore.shared
    @State private var manager = DownloadManager.shared
    @State private var prefs = DownloadPreferencesStore.shared
    @State private var sortOrder: DownloadSortOrder = .recent
    @State private var searchText: String = ""
    @State private var isSelecting = false
    @State private var selectedVideoIds: Set<String> = []
    @State private var showDeleteAllConfirm = false
    @State private var showDeleteSelectedConfirm = false
    @Environment(\.rechordPalette) private var palette

    private var displayedRecords: [DownloadedTrackRecord] {
        store.sortedRecords(by: sortOrder, query: searchText)
    }

    private var summary: DownloadStorageSummary {
        store.storageSummary()
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    storageSummaryCard

                    if !manager.activeItems.isEmpty || manager.spotifyBatchResolvingCount > 0 {
                        activeDownloadsSection
                    }

                    if !store.records.isEmpty {
                        downloadedControlsRow
                    }

                    if displayedRecords.isEmpty && manager.activeItems.isEmpty {
                        emptyStateCard
                    } else if displayedRecords.isEmpty {
                        Text("No downloaded songs match \"\(searchText)\".")
                            .font(.subheadline)
                            .foregroundStyle(ReChordTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    } else {
                        downloadedListSection
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil) + (isSelecting ? 84 : 0))
            }
            .background(palette.background.ignoresSafeArea())

            if isSelecting {
                MultiSelectActionBar(
                    selectedCount: selectedVideoIds.count,
                    primaryTitle: "Play Selected",
                    primaryIcon: "play.fill",
                    primaryAction: playSelected,
                    secondaryTitle: "Delete",
                    secondaryIcon: "trash",
                    secondaryRole: .destructive,
                    secondaryAction: { showDeleteSelectedConfirm = true }
                )
                .padding(.bottom, playback.currentTrack != nil ? 128 : 20)
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: "Search downloaded songs")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !displayedRecords.isEmpty {
                    if isSelecting {
                        Button(selectedVideoIds.count == displayedRecords.count ? "Deselect All" : "Select All") {
                            if selectedVideoIds.count == displayedRecords.count {
                                selectedVideoIds.removeAll()
                            } else {
                                selectedVideoIds = Set(displayedRecords.map(\.videoId))
                            }
                        }
                        Button("Done") {
                            isSelecting = false
                            selectedVideoIds.removeAll()
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button("Select") {
                            isSelecting = true
                            selectedVideoIds.removeAll()
                        }
                        .accessibilityIdentifier("downloads_select_button")

                        Menu {
                            Picker("Sort By", selection: $sortOrder) {
                                ForEach(DownloadSortOrder.allCases) { order in
                                    Text(order.displayName).tag(order)
                                }
                            }
                            Divider()
                            Button(role: .destructive) {
                                showDeleteAllConfirm = true
                            } label: {
                                Label("Delete All Downloads", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
        }
        .onAppear {
            store.reconcileWithDisk()
            manager.upgradeLowResArtworkIfNeeded()
        }
        .confirmationDialog(
            "Delete all \(store.records.count) downloaded songs?",
            isPresented: $showDeleteAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete All Downloads", role: .destructive) {
                store.removeAllDownloads()
                isSelecting = false
                selectedVideoIds.removeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved audio files from your device. Your temporary Song Cache is unaffected.")
        }
        .confirmationDialog(
            "Delete \(selectedVideoIds.count) selected downloads?",
            isPresented: $showDeleteSelectedConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Selected", role: .destructive) {
                store.removeDownloads(videoIds: selectedVideoIds)
                selectedVideoIds.removeAll()
                if store.records.isEmpty {
                    isSelecting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var storageSummaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Offline Downloads")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(summary.formattedSummary)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReChordTheme.spotifyGreen)
                    if let breakdown = summary.formatBreakdownText {
                        Text(breakdown)
                            .font(.caption)
                            .foregroundStyle(ReChordTheme.secondaryText)
                    }
                }
                Spacer()
                Text(prefs.quality.shortName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.surfaceContainerHigh, in: Capsule())
            }

            Text("Saved in Files → On My iPhone → \(AppBranding.currentDisplayName) → Downloads. Never cleared by Song Cache.")
                .font(.caption2)
                .foregroundStyle(ReChordTheme.secondaryText)

            if !displayedRecords.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        let tracks = displayedRecords.map(\.track)
                        QueuePreferencesStore.shared.activeSourceName = "Downloads"
                        playback.playInOrder(tracks: tracks, startingAt: 0)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text("Play All").font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        let tracks = displayedRecords.map(\.track)
                        QueuePreferencesStore.shared.activeSourceName = "Downloads"
                        playback.playShuffled(tracks: tracks)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "shuffle")
                            Text("Shuffle").font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(palette.surfaceContainerHigh, in: Capsule())
                        .overlay(Capsule().stroke(palette.outline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.outline.opacity(0.6), lineWidth: 0.7)
        )
        .padding(.horizontal, 16)
    }

    private var activeDownloadsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Active Queue (\(manager.activeItems.count))")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                Spacer()
                Button("Cancel All", role: .destructive) {
                    manager.cancelAll()
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 20)

            if manager.spotifyBatchResolvingCount > 0 {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text("Matching Spotify tracks for download (\(manager.spotifyBatchResolvingCount) remaining)…")
                        .font(.caption)
                        .foregroundStyle(ReChordTheme.secondaryText)
                }
                .padding(.horizontal, 20)
            }

            VStack(spacing: 8) {
                ForEach(manager.activeItems) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(statusLine(for: item.state, artist: item.track.artist))
                                    .font(.caption)
                                    .foregroundStyle(isFailed(item.state) ? .orange : ReChordTheme.secondaryText)
                                    .lineLimit(2)
                            }
                            Spacer()
                            activeControls(for: item)
                        }

                        if case .downloading(let progress, _, _) = item.state {
                            ProgressView(value: progress)
                                .tint(ReChordTheme.spotifyGreen)
                        } else if case .resolving = item.state {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(palette.primary)
                        }
                    }
                    .padding(12)
                    .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    @ViewBuilder
    private func activeControls(for item: ActiveDownloadItem) -> some View {
        HStack(spacing: 8) {
            switch item.state {
            case .queued, .resolving, .downloading:
                Button {
                    manager.pause(videoId: item.id)
                } label: {
                    Image(systemName: "pause.circle")
                        .font(.title3)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            case .paused:
                Button {
                    manager.resume(videoId: item.id)
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ReChordTheme.spotifyGreen)
                }
                .buttonStyle(.plain)
            case .failed:
                Button {
                    manager.retry(videoId: item.id)
                } label: {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }

            Button {
                manager.cancel(videoId: item.id)
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.title3)
                    .foregroundStyle(ReChordTheme.secondaryText)
            }
            .buttonStyle(.plain)
        }
    }

    private func isFailed(_ state: DownloadTaskState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func statusLine(for state: DownloadTaskState, artist: String) -> String {
        switch state {
        case .queued:
            return "\(artist) · Queued"
        case .resolving:
            return "\(artist) · Resolving stream…"
        case .downloading(let progress, let received, let total):
            let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            if let total, total > 0 {
                let tot = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                return "\(Int(progress * 100))% · \(got) / \(tot)"
            }
            return "Downloading · \(got)"
        case .paused:
            return "\(artist) · Paused"
        case .failed(let msg):
            return msg
        }
    }

    private var downloadedControlsRow: some View {
        HStack {
            Text("\(displayedRecords.count) \(displayedRecords.count == 1 ? "Song" : "Songs")")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReChordTheme.secondaryText)
            Spacer()
            Menu {
                ForEach(DownloadSortOrder.allCases) { order in
                    Button {
                        sortOrder = order
                    } label: {
                        if order == sortOrder {
                            Label(order.displayName, systemImage: "checkmark")
                        } else {
                            Text(order.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text(sortOrder.displayName)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.surfaceContainerHigh, in: Capsule())
            }
        }
        .padding(.horizontal, 20)
    }

    private var downloadedListSection: some View {
        LazyVStack(spacing: 2) {
            ForEach(Array(displayedRecords.enumerated()), id: \.element.id) { index, record in
                let isSelected = selectedVideoIds.contains(record.videoId)
                let isCurrent = playback.currentTrack?.youtubeVideoId == record.videoId
                let art = store.artworkImage(for: record)

                HStack(spacing: 10) {
                    if isSelecting {
                        Button {
                            toggleSelection(record.videoId)
                        } label: {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? ReChordTheme.spotifyGreen : ReChordTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        if isSelecting {
                            toggleSelection(record.videoId)
                        } else {
                            let tracks = displayedRecords.map(\.track)
                            QueuePreferencesStore.shared.activeSourceName = "Downloads"
                            playback.play(tracks: tracks, startingAt: index)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(
                                image: art,
                                remoteURL: art == nil ? record.track.remoteArtworkURL : nil,
                                cornerRadius: 8,
                                resolution: .thumbnail
                            )
                            .frame(width: 48, height: 48)
                            .overlay {
                                if isCurrent {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(.black.opacity(0.45))
                                    Image(systemName: "waveform")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.white)
                                }
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.track.title)
                                    .font(.body.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(record.track.artist)
                                        .font(.caption)
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                        .lineLimit(1)
                                    Text("·")
                                        .font(.caption)
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                    Text(record.formatBadge)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(record.isLossless ? ReChordTheme.spotifyGreen : ReChordTheme.secondaryText)
                                }
                            }

                            Spacer(minLength: 6)

                            Text(ByteCountFormatter.string(fromByteCount: record.fileSizeBytes, countStyle: .file))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ReChordTheme.secondaryText)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if !isSelecting {
                        TrackMoreButton(track: record.track, playback: playback)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 12)
                .trackContextMenu(track: record.track, playback: playback)
            }
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 40))
                .foregroundStyle(ReChordTheme.secondaryText)
            Text("No Downloaded Songs Yet")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Tap the download button on Now Playing, use ••• on any song, bulk-download a playlist/album, or promote songs from Library → Cached Songs.")
                .font(.caption)
                .foregroundStyle(ReChordTheme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private func toggleSelection(_ videoId: String) {
        if selectedVideoIds.contains(videoId) {
            selectedVideoIds.remove(videoId)
        } else {
            selectedVideoIds.insert(videoId)
        }
    }

    private func playSelected() {
        let selectedTracks = displayedRecords
            .filter { selectedVideoIds.contains($0.videoId) }
            .map(\.track)
        guard !selectedTracks.isEmpty else { return }
        QueuePreferencesStore.shared.activeSourceName = "Downloads"
        playback.play(tracks: selectedTracks, startingAt: 0)
        isSelecting = false
        selectedVideoIds.removeAll()
    }
}

// MARK: - Library → Cached Songs Screen (Separate Temporary Cache + Promote to Downloads)

struct CachedSongsView: View {
    let historyStore: ListeningHistoryStore
    let playback: PlaybackController

    @State private var entries: [AudioDiskCacheEntryIndex] = []
    @State private var usage: AudioDiskCacheUsage?
    @State private var isLoading = true
    @State private var isPromoting = false
    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var statusBanner: String?
    @State private var showClearConfirm = false
    @State private var downloadStore = DownloadStore.shared
    @State private var downloadManager = DownloadManager.shared
    @Environment(\.rechordPalette) private var palette

    private var historyByVideoId: [String: Track] {
        var map: [String: Track] = [:]
        for item in historyStore.entries {
            if let vid = item.track.youtubeVideoId, !vid.isEmpty, map[vid] == nil {
                map[vid] = item.track
            }
        }
        return map
    }

    private var fullyCachedEntries: [AudioDiskCacheEntryIndex] {
        entries.filter(\.isFullyCached)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    cacheHeaderCard

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReChordTheme.spotifyGreen)
                            .padding(.horizontal, 20)
                    }

                    if isLoading {
                        ProgressView("Reading Song Cache…")
                            .tint(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else if entries.isEmpty {
                        emptyCacheState
                    } else {
                        cacheEntriesList
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, ReChordTheme.bottomScrollClearance(hasActiveTrack: playback.currentTrack != nil) + (isSelecting ? 84 : 0))
            }
            .background(palette.background.ignoresSafeArea())

            if isSelecting {
                MultiSelectActionBar(
                    selectedCount: selectedKeys.count,
                    primaryTitle: "Save to Downloads",
                    primaryIcon: "arrow.down.circle.fill",
                    primaryAction: {
                        Task { await promoteSelected() }
                    },
                    secondaryTitle: "Remove",
                    secondaryIcon: "trash",
                    secondaryRole: .destructive,
                    secondaryAction: {
                        Task { await removeSelectedFromCache() }
                    }
                )
                .padding(.bottom, playback.currentTrack != nil ? 128 : 20)
            }
        }
        .navigationTitle("Cached Songs")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !entries.isEmpty {
                    if isSelecting {
                        Button(selectedKeys.count == entries.count ? "Deselect All" : "Select All") {
                            if selectedKeys.count == entries.count {
                                selectedKeys.removeAll()
                            } else {
                                selectedKeys = Set(entries.map(\.key))
                            }
                        }
                        Button("Done") {
                            isSelecting = false
                            selectedKeys.removeAll()
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button("Select") {
                            isSelecting = true
                            selectedKeys.removeAll()
                        }
                        .accessibilityIdentifier("cached_songs_select_button")
                    }
                }
            }
        }
        .task {
            await reloadCache()
        }
        .confirmationDialog(
            "Clear temporary Song Cache?",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Song Cache", role: .destructive) {
                Task {
                    await AudioDiskCache.shared.clearAll(preservingActive: true)
                    StreamUrlCache.shared.clear()
                    selectedKeys.removeAll()
                    isSelecting = false
                    await reloadCache()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Preserves the currently playing track and never deletes your permanent Downloads.")
        }
    }

    private var cacheHeaderCard: some View {
        let totalSize = ByteCountFormatter.string(fromByteCount: usage?.totalBytes ?? 0, countStyle: .file)
        let fullCount = usage?.fullyCachedCount ?? 0
        let incompleteCount = usage?.incompleteEntryCount ?? 0
        let capText: String = {
            let cap = usage?.capMB ?? AudioDiskCache.shared.capMB
            if cap == AudioDiskCache.unlimitedCapMB { return "Unlimited" }
            if cap <= 0 { return "Off" }
            if cap >= 1024 && cap % 1024 == 0 { return "\(cap / 1024) GB" }
            return "\(cap) MB"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Temporary Song Cache")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("\(totalSize) · \(fullCount) complete\(incompleteCount > 0 ? " · \(incompleteCount) partial" : "")")
                        .font(.subheadline)
                        .foregroundStyle(.cyan)
                }
                Spacer()
                Text("Cap: \(capText)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.surfaceContainerHigh, in: Capsule())
            }

            Text("Automatically cached during streaming. Promote cached tracks to permanent Downloads with zero extra data — duplicate cache copies are removed automatically.")
                .font(.caption2)
                .foregroundStyle(ReChordTheme.secondaryText)

            HStack(spacing: 10) {
                Button {
                    Task { await promoteAllCached() }
                } label: {
                    HStack(spacing: 6) {
                        if isPromoting {
                            ProgressView().controlSize(.mini).tint(.black)
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                        }
                        Text("Download All Cached (\(fullyCachedEntries.count))")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(fullyCachedEntries.isEmpty || isPromoting)
                .opacity(fullyCachedEntries.isEmpty ? 0.45 : 1)
                .accessibilityIdentifier("cached_download_all_button")

                if incompleteCount > 0 {
                    Button {
                        Task {
                            let removed = await AudioDiskCache.shared.purgeIncompleteEntries(preservingActive: true)
                            statusBanner = "Removed \(removed) incomplete cache \(removed == 1 ? "stub" : "stubs")."
                            await reloadCache()
                        }
                    } label: {
                        Text("Purge Partial")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(palette.surfaceContainerHigh, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if !entries.isEmpty {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Text("Clear")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(palette.surfaceContainerHigh, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.outline.opacity(0.6), lineWidth: 0.7)
        )
        .padding(.horizontal, 16)
    }

    private var cacheEntriesList: some View {
        let historyMap = historyByVideoId
        return LazyVStack(spacing: 2) {
            ForEach(entries, id: \.key) { entry in
                let track = resolvedTrack(for: entry, historyMap: historyMap)
                let isSelected = selectedKeys.contains(entry.key)
                let isAlreadyDownloaded = downloadStore.isDownloaded(videoId: entry.videoId)
                let pct = entry.totalLength > 0 ? Int(min(100, (Double(entry.cachedBytes) / Double(entry.totalLength)) * 100)) : 0
                let isLossless = entry.source == AudioDiskCache.flacSource || entry.mimeType.lowercased().contains("flac")

                HStack(spacing: 10) {
                    if isSelecting {
                        Button {
                            toggleKey(entry.key)
                        } label: {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? .cyan : ReChordTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        if isSelecting {
                            toggleKey(entry.key)
                        } else {
                            QueuePreferencesStore.shared.activeSourceName = "Cached Songs"
                            playback.play(tracks: [track], startingAt: 0)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(
                                image: nil,
                                remoteURL: track.remoteArtworkURL,
                                cornerRadius: 8,
                                resolution: .thumbnail
                            )
                            .frame(width: 46, height: 46)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(.body)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                        .lineLimit(1)
                                    Text("·")
                                        .font(.caption)
                                        .foregroundStyle(ReChordTheme.secondaryText)
                                    Text(isLossless ? "FLAC" : "AAC")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(isLossless ? ReChordTheme.spotifyGreen : .cyan)
                                    Text(entry.isFullyCached ? "Complete" : "\(pct)%")
                                        .font(.caption2)
                                        .foregroundStyle(entry.isFullyCached ? ReChordTheme.secondaryText : .orange)
                                }
                            }
                            Spacer(minLength: 6)
                            Text(ByteCountFormatter.string(fromByteCount: entry.cachedBytes, countStyle: .file))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ReChordTheme.secondaryText)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if !isSelecting {
                        Button {
                            Task {
                                if entry.isFullyCached {
                                    let ok = await downloadManager.promoteCachedEntry(entry, track: track)
                                    if ok {
                                        statusBanner = "Moved \"\(track.title)\" to Downloads (0 bytes redownloaded)."
                                    }
                                    await reloadCache()
                                } else {
                                    downloadManager.enqueue(track)
                                    statusBanner = "Queued \"\(track.title)\" for full download."
                                }
                            }
                        } label: {
                            Image(systemName: isAlreadyDownloaded ? "checkmark.circle.fill" : "arrow.down.circle")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isAlreadyDownloaded ? ReChordTheme.spotifyGreen : .white)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save \(track.title) to Downloads")
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 12)
                .contextMenu {
                    Button {
                        Task {
                            if entry.isFullyCached {
                                _ = await downloadManager.promoteCachedEntry(entry, track: track)
                                await reloadCache()
                            } else {
                                downloadManager.enqueue(track)
                            }
                        }
                    } label: {
                        Label("Save to Downloads", systemImage: "arrow.down.circle")
                    }
                    Button(role: .destructive) {
                        Task {
                            await AudioDiskCache.shared.removeEntry(key: entry.key)
                            await reloadCache()
                        }
                    } label: {
                        Label("Remove from Cache", systemImage: "trash")
                    }
                }
            }
        }
    }

    private var emptyCacheState: some View {
        VStack(spacing: 12) {
            Image(systemName: "internaldrive")
                .font(.system(size: 38))
                .foregroundStyle(ReChordTheme.secondaryText)
            Text("Song Cache Is Empty")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Songs you stream are cached here automatically for instant replay. You can promote any cached song into permanent Downloads with zero extra data.")
                .font(.caption)
                .foregroundStyle(ReChordTheme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private func resolvedTrack(for entry: AudioDiskCacheEntryIndex, historyMap: [String: Track]) -> Track {
        if let known = historyMap[entry.videoId] {
            return known
        }
        let isFLAC = entry.source == AudioDiskCache.flacSource || entry.mimeType.lowercased().contains("flac")
        let title = (entry.trackTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Cached Track (\(entry.videoId))"
        let artist = (entry.trackArtist?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? entry.losslessOrigin
            ?? "YouTube Music"
        let album = (entry.trackAlbum?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Cached"
        return Track(
            relativePath: "yt/\(entry.videoId)",
            fileName: "\(entry.videoId).\(isFLAC ? "flac" : "m4a")",
            format: isFLAC ? .flac : .m4a,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: entry.durationSeconds ?? 0,
            sampleRateHz: entry.sampleRateHz,
            bitDepth: entry.bitDepth,
            bitrateKbps: entry.bitrateKbps,
            artworkURLString: entry.trackArtworkURLString,
            youtubeVideoId: entry.videoId
        )
    }

    private func reloadCache() async {
        isLoading = entries.isEmpty
        async let fetchedEntries = AudioDiskCache.shared.allEntries()
        async let fetchedUsage = AudioDiskCache.shared.usageReport()
        entries = await fetchedEntries
        usage = await fetchedUsage
        isLoading = false
    }

    private func toggleKey(_ key: String) {
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
        } else {
            selectedKeys.insert(key)
        }
    }

    private func promoteAllCached() async {
        guard !fullyCachedEntries.isEmpty else { return }
        isPromoting = true
        let map = historyByVideoId
        let items = fullyCachedEntries.map { entry in
            (entry: entry, track: resolvedTrack(for: entry, historyMap: map))
        }
        let moved = await downloadManager.promoteCachedEntries(items)
        isPromoting = false
        statusBanner = moved > 0
            ? "Moved \(moved) cached \(moved == 1 ? "song" : "songs") to permanent Downloads."
            : "All cached songs were already downloaded."
        await reloadCache()
    }

    private func promoteSelected() async {
        let map = historyByVideoId
        let chosen = entries.filter { selectedKeys.contains($0.key) }
        var promoted = 0
        var queued = 0
        for entry in chosen {
            let track = resolvedTrack(for: entry, historyMap: map)
            if entry.isFullyCached {
                if await downloadManager.promoteCachedEntry(entry, track: track) {
                    promoted += 1
                }
            } else {
                downloadManager.enqueue(track)
                queued += 1
            }
        }
        selectedKeys.removeAll()
        isSelecting = false
        if promoted > 0 && queued > 0 {
            statusBanner = "Moved \(promoted) complete to Downloads and queued \(queued) partial."
        } else if promoted > 0 {
            statusBanner = "Moved \(promoted) cached \(promoted == 1 ? "song" : "songs") to Downloads."
        } else if queued > 0 {
            statusBanner = "Queued \(queued) \(queued == 1 ? "song" : "songs") for full download."
        }
        await reloadCache()
    }

    private func removeSelectedFromCache() async {
        let keys = selectedKeys
        for key in keys {
            await AudioDiskCache.shared.removeEntry(key: key)
        }
        selectedKeys.removeAll()
        isSelecting = false
        await reloadCache()
    }
}
