// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Context menus and action availability adapted from dabestakoh/ReChord (GPL-3.0):
//   - app/src/main/java/com/music/bitchord/ui/components/SongActionsMenu.kt
//   - app/src/main/java/com/music/bitchord/ui/components/BrowseActionsMenu.kt
//   - app/src/main/java/com/music/bitchord/ui/components/IosMenu.kt
//   - app/src/main/java/com/music/bitchord/ui/components/HeldContextMenu.kt

import SwiftUI
import UIKit

// MARK: - Testable Action Availability Models

/// Individual actions supported by `TrackMenuContent` without modifying guarded playback/backend files.
public enum TrackMenuAction: String, CaseIterable, Equatable, Hashable, Sendable {
    case playNext
    case addToQueue
    case toggleLike
    case download
    case startRadio
    case goToArtist
    case goToAlbum
    case share
    case removeFromQueue
    case removeFromLibrary
}

/// Share payload derived from a track without exposing tokens, cookies, or private paths.
public struct TrackSharePayload: Equatable, Sendable {
    public let text: String
    public let url: URL?

    public init(text: String, url: URL? = nil) {
        self.text = text
        self.url = url
    }
}

/// Pure, offline-testable availability resolver for track context menus.
public enum TrackMenuAvailability {
    public static func availableActions(
        for track: Track,
        hasGoToArtist: Bool = false,
        hasGoToAlbum: Bool = false,
        canRemoveFromQueue: Bool = false,
        canRemoveFromLibrary: Bool = false,
        canDownload: Bool = false
    ) -> [TrackMenuAction] {
        var actions: [TrackMenuAction] = [
            .playNext,
            .addToQueue,
            .toggleLike
        ]

        if canDownload,
           let videoId = track.youtubeVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !videoId.isEmpty {
            actions.append(.download)
        }

        if let videoId = track.youtubeVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !videoId.isEmpty {
            actions.append(.startRadio)
        }

        let trimmedArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasGoToArtist, !trimmedArtist.isEmpty, trimmedArtist.lowercased() != "unknown artist" {
            actions.append(.goToArtist)
        }

        let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasGoToAlbum,
           !trimmedAlbum.isEmpty,
           trimmedAlbum.lowercased() != "unknown album",
           trimmedAlbum.lowercased() != "youtube music" {
            actions.append(.goToAlbum)
        }

        if sharePayload(for: track) != nil {
            actions.append(.share)
        }

        if canRemoveFromQueue {
            actions.append(.removeFromQueue)
        }

        if canRemoveFromLibrary, !track.isOnline {
            actions.append(.removeFromLibrary)
        }

        return actions
    }

    public static func sharePayload(for track: Track) -> TrackSharePayload? {
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let summary = artist.isEmpty ? title : "\(title) — \(artist)"
        if let videoId = track.youtubeVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !videoId.isEmpty,
           let url = URL(string: "https://music.youtube.com/watch?v=\(videoId)") {
            return TrackSharePayload(text: summary, url: url)
        }
        return TrackSharePayload(text: summary, url: nil)
    }
}

/// Individual actions supported by `CollectionMenuContent` for albums, playlists, mixes, and stations.
public enum CollectionMenuAction: String, CaseIterable, Equatable, Hashable, Sendable {
    case play
    case shuffle
    case playNext
    case addToQueue
    case downloadAll
    case share
}

/// Pure, offline-testable availability resolver for collection/browse card context menus.
public enum CollectionMenuAvailability {
    public static func availableActions(
        hasPlay: Bool,
        hasShuffle: Bool,
        hasPlayNext: Bool,
        hasAddToQueue: Bool,
        shareText: String?,
        shareURL: URL? = nil,
        hasDownloadAll: Bool = false
    ) -> [CollectionMenuAction] {
        var actions: [CollectionMenuAction] = []
        if hasPlay { actions.append(.play) }
        if hasShuffle { actions.append(.shuffle) }
        if hasPlayNext { actions.append(.playNext) }
        if hasAddToQueue { actions.append(.addToQueue) }
        if hasDownloadAll { actions.append(.downloadAll) }
        let trimmedShare = shareText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedShare.isEmpty || shareURL != nil {
            actions.append(.share)
        }
        return actions
    }
}

// MARK: - Non-Invasive Queue Action Helpers

/// Routes track and collection queue mutations through existing public `PlaybackController`
/// and `PlaybackQueueSync` APIs without touching guarded playback files.
@MainActor
public enum TrackQueueActionHelper {
    public static func playNext(
        _ track: Track,
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared
    ) {
        preferences.userQueuedTrackIds.insert(track.id)
        playback.enqueueNext(track)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public static func addToQueue(
        _ track: Track,
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared
    ) {
        preferences.userQueuedTrackIds.insert(track.id)
        if playback.currentTrack == nil {
            playback.enqueueNext(track)
        } else {
            PlaybackQueueSync.replaceUpNext(on: playback, with: playback.queue.upNextTracks + [track])
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public static func playNext(
        _ tracks: [Track],
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared
    ) {
        guard !tracks.isEmpty else { return }
        if playback.currentTrack == nil {
            playback.play(tracks: tracks, startingAt: 0)
            return
        }
        for track in tracks.reversed() {
            preferences.userQueuedTrackIds.insert(track.id)
            playback.enqueueNext(track)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public static func addToQueue(
        _ tracks: [Track],
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared
    ) {
        guard !tracks.isEmpty else { return }
        if playback.currentTrack == nil {
            playback.play(tracks: tracks, startingAt: 0)
            return
        }
        for track in tracks {
            preferences.userQueuedTrackIds.insert(track.id)
        }
        PlaybackQueueSync.replaceUpNext(on: playback, with: playback.queue.upNextTracks + tracks)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - Track Context Menu & More Button

/// Shared SwiftUI menu body for any `Track` row or card.
public struct TrackMenuContent: View {
    let track: Track
    let playback: PlaybackController
    let preferences: QueuePreferencesStore
    let onGoToArtist: (() -> Void)?
    let onGoToAlbum: (() -> Void)?
    let onRemoveFromQueue: (() -> Void)?
    let onRemoveFromLibrary: (() -> Void)?

    public init(
        track: Track,
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared,
        onGoToArtist: (() -> Void)? = nil,
        onGoToAlbum: (() -> Void)? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromLibrary: (() -> Void)? = nil
    ) {
        self.track = track
        self.playback = playback
        self.preferences = preferences
        self.onGoToArtist = onGoToArtist
        self.onGoToAlbum = onGoToAlbum
        self.onRemoveFromQueue = onRemoveFromQueue
        self.onRemoveFromLibrary = onRemoveFromLibrary
    }

    private var availableActions: [TrackMenuAction] {
        TrackMenuAvailability.availableActions(
            for: track,
            hasGoToArtist: onGoToArtist != nil,
            hasGoToAlbum: onGoToAlbum != nil,
            canRemoveFromQueue: onRemoveFromQueue != nil,
            canRemoveFromLibrary: onRemoveFromLibrary != nil,
            canDownload: track.isOnline && !(track.youtubeVideoId?.isEmpty ?? true)
        )
    }

    public var body: some View {
        let actions = availableActions
        let isLiked = preferences.isLiked(track)
        let payload = TrackMenuAvailability.sharePayload(for: track)

        if actions.contains(.playNext) {
            Button {
                TrackQueueActionHelper.playNext(track, playback: playback, preferences: preferences)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
        }

        if actions.contains(.addToQueue) {
            Button {
                TrackQueueActionHelper.addToQueue(track, playback: playback, preferences: preferences)
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
        }

        if actions.contains(.toggleLike) {
            Button {
                preferences.toggleLike(track)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Label(isLiked ? "Unlike" : "Like", systemImage: isLiked ? "heart.slash" : "heart")
            }
        }

        if actions.contains(.download), let videoId = track.youtubeVideoId, !videoId.isEmpty {
            let dlStatus = DownloadManager.shared.status(forVideoId: videoId)
            switch dlStatus {
            case .notDownloaded:
                Button {
                    DownloadManager.shared.enqueue(track)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            case .queued, .resolving:
                Button(role: .destructive) {
                    DownloadManager.shared.cancel(videoId: videoId)
                } label: {
                    Label("Cancel Download", systemImage: "xmark.circle")
                }
            case .downloading(let progress):
                Button(role: .destructive) {
                    DownloadManager.shared.cancel(videoId: videoId)
                } label: {
                    Label("Downloading \(Int(progress * 100))% · Cancel", systemImage: "xmark.circle")
                }
            case .paused:
                Button {
                    DownloadManager.shared.resume(videoId: videoId)
                } label: {
                    Label("Resume Download", systemImage: "play.circle")
                }
            case .failed:
                Button {
                    DownloadManager.shared.retry(videoId: videoId)
                } label: {
                    Label("Retry Download", systemImage: "arrow.clockwise")
                }
            case .downloaded:
                Button(role: .destructive) {
                    DownloadStore.shared.removeDownload(videoId: videoId)
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            }
        }

        if actions.contains(.startRadio) {
            Button {
                preferences.activeSourceName = "Radio · \(track.title)"
                playback.playOnlineTrackWithRadio(track)
            } label: {
                Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
            }
        }

        if actions.contains(.goToArtist), let onGoToArtist {
            Button {
                onGoToArtist()
            } label: {
                Label("Go to Artist", systemImage: "person.wave.2")
            }
        }

        if actions.contains(.goToAlbum), let onGoToAlbum {
            Button {
                onGoToAlbum()
            } label: {
                Label("Go to Album", systemImage: "square.stack")
            }
        }

        if actions.contains(.share), let payload {
            if let url = payload.url {
                ShareLink(item: url, subject: Text(track.title), message: Text(payload.text)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            } else {
                ShareLink(item: payload.text) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }

        if actions.contains(.removeFromQueue) || actions.contains(.removeFromLibrary) {
            Divider()
        }

        if actions.contains(.removeFromQueue), let onRemoveFromQueue {
            Button(role: .destructive) {
                onRemoveFromQueue()
            } label: {
                Label("Remove from Queue", systemImage: "minus.circle")
            }
        }

        if actions.contains(.removeFromLibrary), let onRemoveFromLibrary {
            Button(role: .destructive) {
                onRemoveFromLibrary()
            } label: {
                Label("Remove from Library", systemImage: "trash")
            }
        }
    }
}

/// Consistent interactive `⋯` / `⋮` menu button for track rows.
public struct TrackMoreButton: View {
    let track: Track
    let playback: PlaybackController
    let preferences: QueuePreferencesStore
    let onGoToArtist: (() -> Void)?
    let onGoToAlbum: (() -> Void)?
    let onRemoveFromQueue: (() -> Void)?
    let onRemoveFromLibrary: (() -> Void)?

    @Environment(\.rechordPalette) private var palette

    public init(
        track: Track,
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared,
        onGoToArtist: (() -> Void)? = nil,
        onGoToAlbum: (() -> Void)? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromLibrary: (() -> Void)? = nil
    ) {
        self.track = track
        self.playback = playback
        self.preferences = preferences
        self.onGoToArtist = onGoToArtist
        self.onGoToAlbum = onGoToAlbum
        self.onRemoveFromQueue = onRemoveFromQueue
        self.onRemoveFromLibrary = onRemoveFromLibrary
    }

    public var body: some View {
        Menu {
            TrackMenuContent(
                track: track,
                playback: playback,
                preferences: preferences,
                onGoToArtist: onGoToArtist,
                onGoToAlbum: onGoToAlbum,
                onRemoveFromQueue: onRemoveFromQueue,
                onRemoveFromLibrary: onRemoveFromLibrary
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.onSurfaceVariant)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More options for \(track.title)")
    }
}

// MARK: - Collection / Browse Context Menu & More Button

/// Shared SwiftUI menu body for albums, playlists, mixes, and stations.
public struct CollectionMenuContent: View {
    let title: String
    let shareText: String?
    let shareURL: URL?
    let onPlay: (() -> Void)?
    let onShuffle: (() -> Void)?
    let onPlayNext: (() -> Void)?
    let onAddToQueue: (() -> Void)?
    let onDownloadAll: (() -> Void)?

    public init(
        title: String,
        shareText: String? = nil,
        shareURL: URL? = nil,
        onPlay: (() -> Void)? = nil,
        onShuffle: (() -> Void)? = nil,
        onPlayNext: (() -> Void)? = nil,
        onAddToQueue: (() -> Void)? = nil,
        onDownloadAll: (() -> Void)? = nil
    ) {
        self.title = title
        self.shareText = shareText
        self.shareURL = shareURL
        self.onPlay = onPlay
        self.onShuffle = onShuffle
        self.onPlayNext = onPlayNext
        self.onAddToQueue = onAddToQueue
        self.onDownloadAll = onDownloadAll
    }

    private var availableActions: [CollectionMenuAction] {
        CollectionMenuAvailability.availableActions(
            hasPlay: onPlay != nil,
            hasShuffle: onShuffle != nil,
            hasPlayNext: onPlayNext != nil,
            hasAddToQueue: onAddToQueue != nil,
            shareText: shareText,
            shareURL: shareURL,
            hasDownloadAll: onDownloadAll != nil
        )
    }

    public var body: some View {
        let actions = availableActions

        if actions.contains(.play), let onPlay {
            Button {
                onPlay()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
        }

        if actions.contains(.shuffle), let onShuffle {
            Button {
                onShuffle()
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
        }

        if actions.contains(.playNext), let onPlayNext {
            Button {
                onPlayNext()
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
        }

        if actions.contains(.addToQueue), let onAddToQueue {
            Button {
                onAddToQueue()
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
        }

        if actions.contains(.downloadAll), let onDownloadAll {
            Button {
                onDownloadAll()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Label("Download All", systemImage: "arrow.down.circle")
            }
        }

        if actions.contains(.share) {
            if let shareURL {
                ShareLink(item: shareURL, subject: Text(title)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            } else if let shareText, !shareText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ShareLink(item: shareText) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}

/// Consistent interactive `⋯` menu button for collection cards and rows.
public struct CollectionMoreButton: View {
    let title: String
    let shareText: String?
    let shareURL: URL?
    let onPlay: (() -> Void)?
    let onShuffle: (() -> Void)?
    let onPlayNext: (() -> Void)?
    let onAddToQueue: (() -> Void)?
    let onDownloadAll: (() -> Void)?

    @Environment(\.rechordPalette) private var palette

    public init(
        title: String,
        shareText: String? = nil,
        shareURL: URL? = nil,
        onPlay: (() -> Void)? = nil,
        onShuffle: (() -> Void)? = nil,
        onPlayNext: (() -> Void)? = nil,
        onAddToQueue: (() -> Void)? = nil,
        onDownloadAll: (() -> Void)? = nil
    ) {
        self.title = title
        self.shareText = shareText
        self.shareURL = shareURL
        self.onPlay = onPlay
        self.onShuffle = onShuffle
        self.onPlayNext = onPlayNext
        self.onAddToQueue = onAddToQueue
        self.onDownloadAll = onDownloadAll
    }

    public var body: some View {
        Menu {
            CollectionMenuContent(
                title: title,
                shareText: shareText,
                shareURL: shareURL,
                onPlay: onPlay,
                onShuffle: onShuffle,
                onPlayNext: onPlayNext,
                onAddToQueue: onAddToQueue,
                onDownloadAll: onDownloadAll
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.onSurfaceVariant)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More options for \(title)")
    }
}

// MARK: - View Modifiers

public extension View {
    /// Attaches the shared ReChord track `.contextMenu` to any row or card.
    func trackContextMenu(
        track: Track,
        playback: PlaybackController,
        preferences: QueuePreferencesStore = .shared,
        onGoToArtist: (() -> Void)? = nil,
        onGoToAlbum: (() -> Void)? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromLibrary: (() -> Void)? = nil
    ) -> some View {
        contextMenu {
            TrackMenuContent(
                track: track,
                playback: playback,
                preferences: preferences,
                onGoToArtist: onGoToArtist,
                onGoToAlbum: onGoToAlbum,
                onRemoveFromQueue: onRemoveFromQueue,
                onRemoveFromLibrary: onRemoveFromLibrary
            )
        }
    }

    /// Attaches the shared ReChord collection/browse `.contextMenu` to any album, playlist, or mix card.
    func collectionContextMenu(
        title: String,
        shareText: String? = nil,
        shareURL: URL? = nil,
        onPlay: (() -> Void)? = nil,
        onShuffle: (() -> Void)? = nil,
        onPlayNext: (() -> Void)? = nil,
        onAddToQueue: (() -> Void)? = nil,
        onDownloadAll: (() -> Void)? = nil
    ) -> some View {
        contextMenu {
            CollectionMenuContent(
                title: title,
                shareText: shareText,
                shareURL: shareURL,
                onPlay: onPlay,
                onShuffle: onShuffle,
                onPlayNext: onPlayNext,
                onAddToQueue: onAddToQueue,
                onDownloadAll: onDownloadAll
            )
        }
    }
}

// MARK: - Previews

#Preview("Track & Collection Menus — Dark") {
    TrackActionMenusPreviewHost(mode: .dark)
}

#Preview("Track & Collection Menus — True Black") {
    TrackActionMenusPreviewHost(mode: .amoled)
}

#Preview("Track & Collection Menus — Light") {
    TrackActionMenusPreviewHost(mode: .light)
}

private struct TrackActionMenusPreviewHost: View {
    let mode: ReChordThemeMode

    private let library = LibraryStore()
    private let sampleTrack = Track(
        relativePath: "yt/dQw4w9WgXcQ",
        fileName: "dQw4w9WgXcQ.m4a",
        format: .m4a,
        title: "Nightcall",
        artist: "Kavinsky",
        album: "OutRun",
        durationSeconds: 258,
        youtubeVideoId: "dQw4w9WgXcQ"
    )

    var body: some View {
        let palette = ReChordColorTokens.resolved(for: mode, systemColorScheme: mode == .light ? .light : .dark)
        let playback = PlaybackController(libraryStore: library)

        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sampleTrack.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.onSurface)
                    Text(sampleTrack.artist)
                        .font(.caption)
                        .foregroundStyle(palette.onSurfaceVariant)
                }
                Spacer()
                TrackMoreButton(
                    track: sampleTrack,
                    playback: playback,
                    onGoToArtist: {},
                    onGoToAlbum: {}
                )
            }
            .padding(14)
            .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 14))
            .trackContextMenu(
                track: sampleTrack,
                playback: playback,
                onGoToArtist: {},
                onGoToAlbum: {}
            )

            HStack {
                Text("OutRun (Album)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.onSurface)
                Spacer()
                CollectionMoreButton(
                    title: "OutRun",
                    shareText: "OutRun — Kavinsky",
                    onPlay: {},
                    onShuffle: {},
                    onPlayNext: {},
                    onAddToQueue: {}
                )
            }
            .padding(14)
            .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 14))
            .collectionContextMenu(
                title: "OutRun",
                shareText: "OutRun — Kavinsky",
                onPlay: {},
                onShuffle: {},
                onPlayNext: {},
                onAddToQueue: {}
            )
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .environment(\.rechordPalette, palette)
    }
}
