// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Search typeahead adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/SearchScreen.kt

import Foundation
import Observation

/// Origin of a live search text suggestion.
public enum SearchSuggestionSource: String, Equatable, Hashable, Sendable {
    case history
    case localTrack
    case localArtist
    case localAlbum
}

/// A ranked, deduplicated text completion suggestion shown while typing in Search.
public struct SearchTextSuggestion: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let text: String
    public let source: SearchSuggestionSource

    public init(text: String, source: SearchSuggestionSource) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = cleaned
        self.source = source
        self.id = cleaned.lowercased()
    }
}

/// `@MainActor @Observable` store driving live search typeahead while typing.
///
/// Combines matching `SearchHistoryStore` queries, local `LibraryStore` track/artist/album titles,
/// and debounced, read-only online song search results. Stale debounce timers and out-of-order
/// async responses are suppressed via task cancellation and a monotonic generation counter.
@MainActor
@Observable
public final class SearchTypeaheadStore {
    public typealias OnlineSearchProvider = @Sendable (String) async throws -> [Track]

    public private(set) var textSuggestions: [SearchTextSuggestion] = []
    public private(set) var mediaSuggestions: [Track] = []
    public private(set) var isLoadingOnline: Bool = false
    public private(set) var activeQuery: String = ""
    public private(set) var requestGeneration: UInt64 = 0

    private let debounceNanoseconds: UInt64
    private let maxTextSuggestions: Int
    private let maxMediaSuggestions: Int
    private let onlineSearch: OnlineSearchProvider?
    private var pendingTask: Task<Void, Never>?

    public init(
        debounceNanoseconds: UInt64 = 250_000_000,
        maxTextSuggestions: Int = 6,
        maxMediaSuggestions: Int = 5,
        onlineSearch: OnlineSearchProvider? = { query in
            try await YouTubeMusicClient.shared.searchSongs(query: query)
        }
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.maxTextSuggestions = max(1, maxTextSuggestions)
        self.maxMediaSuggestions = max(1, maxMediaSuggestions)
        self.onlineSearch = onlineSearch
    }

    // MARK: - Pure Helpers

    /// Returns `true` only when the trimmed search query is empty so the
    /// `YouTube Music | Local Library` scope switcher collapses while typing.
    nonisolated public static func shouldShowScopeSwitcher(query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Ranks and deduplicates text suggestions case-insensitively:
    /// matching history queries come first, followed by matching local track, artist, and album titles.
    /// Within each group, prefix matches are ordered ahead of substring matches.
    nonisolated public static func rankedTextSuggestions(
        query: String,
        historyQueries: [String],
        localTracks: [Track],
        limit: Int = 6
    ) -> [SearchTextSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let loweredQuery = trimmed.lowercased()
        var seen = Set<String>()
        var results: [SearchTextSuggestion] = []
        results.reserveCapacity(limit)

        func appendIfUnique(_ rawText: String, source: SearchSuggestionSource) {
            guard results.count < limit else { return }
            let candidate = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { return }
            let key = candidate.lowercased()
            guard seen.insert(key).inserted else { return }
            results.append(SearchTextSuggestion(text: candidate, source: source))
        }

        // 1. History matches first (prefix matches ahead of substring matches, preserving recency)
        var historyPrefix: [String] = []
        var historyContains: [String] = []
        for item in historyQueries {
            let candidate = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { continue }
            let lowered = candidate.lowercased()
            if lowered.hasPrefix(loweredQuery) {
                historyPrefix.append(candidate)
            } else if candidate.localizedCaseInsensitiveContains(trimmed) {
                historyContains.append(candidate)
            }
        }
        for item in historyPrefix {
            appendIfUnique(item, source: .history)
        }
        for item in historyContains {
            appendIfUnique(item, source: .history)
        }
        guard results.count < limit else { return results }

        // 2. Local library track, artist, and album matches (prefix matches ahead of substring matches)
        var localPrefix: [(String, SearchSuggestionSource)] = []
        var localContains: [(String, SearchSuggestionSource)] = []

        func considerLocal(_ rawText: String, source: SearchSuggestionSource, excludedPlaceholders: Set<String> = []) {
            let candidate = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { return }
            let lowered = candidate.lowercased()
            guard !excludedPlaceholders.contains(lowered) else { return }
            if lowered.hasPrefix(loweredQuery) {
                localPrefix.append((candidate, source))
            } else if candidate.localizedCaseInsensitiveContains(trimmed) {
                localContains.append((candidate, source))
            }
        }

        for track in localTracks {
            considerLocal(track.title, source: .localTrack)
            considerLocal(track.artist, source: .localArtist, excludedPlaceholders: ["unknown artist"])
            considerLocal(track.album, source: .localAlbum, excludedPlaceholders: ["unknown album", "youtube music"])
        }

        for (text, source) in localPrefix {
            appendIfUnique(text, source: source)
            if results.count >= limit { return results }
        }
        for (text, source) in localContains {
            appendIfUnique(text, source: source)
            if results.count >= limit { return results }
        }

        return results
    }

    /// Synchronously filters local tracks matching the trimmed query, capped cleanly.
    nonisolated public static func matchingLocalTracks(
        query: String,
        localTracks: [Track],
        limit: Int = 5
    ) -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        var matched: [Track] = []
        matched.reserveCapacity(min(limit, localTracks.count))
        for track in localTracks {
            if track.title.localizedCaseInsensitiveContains(trimmed)
                || track.artist.localizedCaseInsensitiveContains(trimmed)
                || track.album.localizedCaseInsensitiveContains(trimmed)
                || (track.albumArtist?.localizedCaseInsensitiveContains(trimmed) ?? false) {
                matched.append(track)
                if matched.count >= limit {
                    break
                }
            }
        }
        return matched
    }

    // MARK: - Live Query Updates

    /// Updates suggestions for the latest typed query, cancelling any stale debounce or in-flight request.
    public func updateQuery(
        _ rawQuery: String,
        historyQueries: [String],
        localTracks: [Track],
        includeOnline: Bool = true
    ) {
        pendingTask?.cancel()
        pendingTask = nil
        requestGeneration &+= 1
        let generation = requestGeneration

        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        activeQuery = trimmed

        guard !trimmed.isEmpty else {
            textSuggestions = []
            mediaSuggestions = []
            isLoadingOnline = false
            return
        }

        textSuggestions = Self.rankedTextSuggestions(
            query: trimmed,
            historyQueries: historyQueries,
            localTracks: localTracks,
            limit: maxTextSuggestions
        )

        let localMedia = Self.matchingLocalTracks(
            query: trimmed,
            localTracks: localTracks,
            limit: maxMediaSuggestions
        )
        mediaSuggestions = localMedia

        guard includeOnline, let onlineSearch else {
            isLoadingOnline = false
            return
        }

        isLoadingOnline = true
        let delay = debounceNanoseconds
        let mediaCap = maxMediaSuggestions

        pendingTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard let self, !Task.isCancelled, self.requestGeneration == generation else {
                return
            }

            do {
                let onlineTracks = try await onlineSearch(trimmed)
                guard !Task.isCancelled, self.requestGeneration == generation else {
                    return
                }
                self.mediaSuggestions = Array(onlineTracks.prefix(mediaCap))
                self.isLoadingOnline = false
            } catch {
                guard !Task.isCancelled, self.requestGeneration == generation else {
                    return
                }
                self.isLoadingOnline = false
            }
        }
    }

    /// Cancels any pending debounce or in-flight online request without clearing current suggestions
    /// (used when the user explicitly submits a search or leaves the screen).
    public func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        requestGeneration &+= 1
        isLoadingOnline = false
    }

    /// Cancels any pending request and clears all typeahead suggestions.
    public func clear() {
        pendingTask?.cancel()
        pendingTask = nil
        requestGeneration &+= 1
        activeQuery = ""
        textSuggestions = []
        mediaSuggestions = []
        isLoadingOnline = false
    }
}
