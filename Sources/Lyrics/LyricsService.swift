// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Adapted from dabestakoh/ReChord (GPL-3.0): LyricsRepository.kt

import Foundation
import Observation

/// Load state exposed to `ExpandedLyricsView` and Now Playing lyric strips.
public enum LyricsLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded(LyricsDocument)
    case notFound
}

/// Orchestrates multi-provider lyrics lookup with priority fallback, synced-over-plain preference,
/// 8-second per-provider timeout, disk + ~24h negative caching, track-change cancellation,
/// per-song `0.1 s` offset adjustment, romanization toggle, and animation style preference.
@MainActor
@Observable
public final class LyricsService {
    public private(set) var state: LyricsLoadState = .idle
    public private(set) var currentQuery: LyricsQuery?
    public private(set) var currentOffsetSeconds: Double = 0

    public var romanizationEnabled: Bool {
        didSet { preferences.romanizationEnabled = romanizationEnabled }
    }

    public var animationStyle: LyricsAnimationStyle {
        didSet { preferences.animationStyle = animationStyle }
    }

    private let providers: [any LyricsProvider]
    private let cache: LyricsCache
    private let preferences: LyricsPreferencesStore
    private let providerTimeoutSeconds: TimeInterval

    private var activeTask: Task<Void, Never>?
    private var activeGeneration: UInt64 = 0

    public init(
        providers: [any LyricsProvider] = [
            BiniLyricsProvider(),
            BetterLyricsProvider(),
            LRCLIBProvider(),
            NetEaseLyricsProvider(),
            YouTubeMusicLyricsProvider(),
        ],
        cache: LyricsCache = .shared,
        preferences: LyricsPreferencesStore = .shared,
        providerTimeoutSeconds: TimeInterval = 8.0
    ) {
        self.providers = providers
        self.cache = cache
        self.preferences = preferences
        self.providerTimeoutSeconds = max(0.2, providerTimeoutSeconds)
        self.romanizationEnabled = preferences.romanizationEnabled
        self.animationStyle = preferences.animationStyle
    }

    public var currentDocument: LyricsDocument? {
        if case .loaded(let doc) = state { return doc }
        return nil
    }

    /// Loads lyrics for `track`, cancelling any prior in-flight request immediately.
    public func load(for track: Track?, forceRefresh: Bool = false) async {
        guard let track else {
            cancel()
            currentQuery = nil
            currentOffsetSeconds = 0
            state = .idle
            return
        }
        await load(query: LyricsQuery(track: track), forceRefresh: forceRefresh)
    }

    /// Loads lyrics for `query`, cancelling any prior in-flight request immediately.
    public func load(query: LyricsQuery, forceRefresh: Bool = false) async {
        activeTask?.cancel()
        activeTask = nil

        activeGeneration &+= 1
        let gen = activeGeneration
        currentQuery = query
        currentOffsetSeconds = preferences.offsetSeconds(for: query.offsetKey)

        guard !query.title.isEmpty else {
            state = .notFound
            return
        }

        // 1. Disk/memory cache check (positive + ~24h negative cache)
        if !forceRefresh {
            switch cache.lookup(for: query.cacheKey) {
            case .hit(let cached):
                state = .loaded(cached)
                return
            case .negativeHit:
                if let embedded = parseEmbeddedFallback(from: query) {
                    state = .loaded(embedded)
                } else {
                    state = .notFound
                }
                return
            case .miss:
                break
            }
        }

        state = .loading

        let task = Task { [weak self] in
            guard let self else { return }
            let resolved = await self.resolveAcrossProviders(query: query)
            guard !Task.isCancelled, self.activeGeneration == gen else { return }

            if let doc = resolved {
                self.cache.storePositive(doc, for: query.cacheKey)
                self.state = .loaded(doc)
                AppLog.log("Lyrics", "Resolved from \(doc.provider) (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .info)
            } else {
                self.cache.storeNegative(for: query.cacheKey)
                self.state = .notFound
                AppLog.log("Lyrics", "No lyrics found across \(self.providers.count) providers", level: .info)
            }
        }
        activeTask = task
        await task.value
    }

    public func cancel() {
        activeTask?.cancel()
        activeTask = nil
        activeGeneration &+= 1
    }

    /// Adjusts the current song's timing offset in `0.1 s` increments.
    public func adjustOffset(by deltaSeconds: Double) {
        guard let key = currentQuery?.offsetKey else { return }
        currentOffsetSeconds = preferences.adjustOffset(for: key, by: deltaSeconds)
    }

    /// Resets the current song's timing offset back to `0.0 s`.
    public func resetOffset() {
        guard let key = currentQuery?.offsetKey else { return }
        preferences.resetOffset(for: key)
        currentOffsetSeconds = 0
    }

    /// Injects a deterministic preview state without triggering network requests.
    public func applyPreviewState(
        _ previewState: LyricsLoadState,
        query: LyricsQuery? = nil,
        offsetSeconds: Double = 0
    ) {
        cancel()
        self.currentQuery = query
        self.currentOffsetSeconds = offsetSeconds
        self.state = previewState
    }

    // MARK: - Priority Fallback Engine

    private func resolveAcrossProviders(query: LyricsQuery) async -> LyricsDocument? {
        var bestPlain: LyricsDocument? = parseEmbeddedFallback(from: query)

        // If local embedded tags already contain synced LRC, prefer it immediately only if no online word-synced exists,
        // or keep as immediate fallback if online providers miss.
        var bestSyncedFallback: LyricsDocument?
        if let embedded = bestPlain, embedded.syncMode.isSynced {
            bestSyncedFallback = embedded
            bestPlain = nil
        }

        for provider in providers {
            if Task.isCancelled { return nil }
            let result = await fetchWithTimeout(provider: provider, query: query, timeout: providerTimeoutSeconds)
            if Task.isCancelled { return nil }

            guard let doc = result, !doc.lines.isEmpty else { continue }

            // Prefer synced over plain: return immediately on word-synced or line-synced hit.
            if doc.syncMode.isSynced {
                return doc
            }
            if bestPlain == nil {
                bestPlain = doc
            }
        }

        return bestSyncedFallback ?? bestPlain
    }

    private func parseEmbeddedFallback(from query: LyricsQuery) -> LyricsDocument? {
        guard let raw = query.embeddedLyrics, !raw.isEmpty else { return nil }
        return LRCParser.parseLRC(raw, provider: "Embedded Tags")
    }

    nonisolated private func fetchWithTimeout(
        provider: any LyricsProvider,
        query: LyricsQuery,
        timeout: TimeInterval
    ) async -> LyricsDocument? {
        await withTaskGroup(of: LyricsDocument?.self) { group in
            group.addTask {
                do {
                    return try await provider.fetchLyrics(for: query)
                } catch {
                    if !Task.isCancelled {
                        AppLog.log("Lyrics", "\(provider.name) error: \((error as NSError).domain) \((error as NSError).code)", level: .debug)
                    }
                    return nil
                }
            }
            group.addTask {
                let ns = UInt64(max(0.1, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
