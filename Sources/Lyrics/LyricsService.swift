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
            LyricsPlusProvider(),
            DeezerLyricsProvider(),
            NetEaseLyricsProvider(),
            UnisonLyricsProvider(),
            BetterLyricsProvider(),
            LRCLIBProvider(),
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

    // MARK: - Priority Fallback & Concurrent Word-Sync Upgrade Engine

    private func resolveAcrossProviders(query: LyricsQuery) async -> LyricsDocument? {
        var bestPlain: LyricsDocument? = parseEmbeddedFallback(from: query)
        var bestLineSynced: LyricsDocument?

        if let embedded = bestPlain, embedded.syncMode.isSynced {
            if embedded.syncMode == .wordSynced {
                return embedded
            }
            bestLineSynced = embedded
            bestPlain = nil
        }

        // Partition into word-sync-capable providers and line/plain fallback providers while preserving order.
        let wordCapable = providers.enumerated().filter { $0.element.supportsWordSync }
        let lineOrPlainOnly = providers.enumerated().filter { !$0.element.supportsWordSync }

        // 1. Try the leading word-capable provider first (fast 1-call path when BiniLyrics already has wordSynced).
        if let primary = wordCapable.first {
            if Task.isCancelled { return nil }
            if let doc = await fetchWithTimeout(provider: primary.element, query: query, timeout: providerTimeoutSeconds),
               !doc.lines.isEmpty {
                if doc.syncMode == .wordSynced {
                    return doc
                }
                if doc.syncMode == .lineSynced {
                    bestLineSynced = doc
                } else if bestPlain == nil {
                    bestPlain = doc
                }
            }

            // 2. If primary missed or only returned lineSynced, race remaining word-capable providers concurrently
            // so a word-synced hit from LyricsPlus / Deezer / NetEase / Unison upgrades over line-only results.
            // When we already hold a valid lineSynced document, use a tighter 2.5 s upgrade budget so the UI
            // never stalls for 8 s waiting on slow mirrors for tracks that have no word-sync anywhere.
            let secondaryWordCapable = Array(wordCapable.dropFirst())
            if !secondaryWordCapable.isEmpty && !Task.isCancelled {
                let upgradeTimeout = bestLineSynced != nil
                    ? min(providerTimeoutSeconds, 2.5)
                    : providerTimeoutSeconds
                let raced = await raceWordCapableProviders(
                    secondaryWordCapable,
                    query: query,
                    timeout: upgradeTimeout
                )
                if Task.isCancelled { return nil }

                if let wordDoc = raced.first(where: { $0.doc.syncMode == .wordSynced })?.doc {
                    return wordDoc
                }
                if bestLineSynced == nil,
                   let lineDoc = raced.first(where: { $0.doc.syncMode == .lineSynced })?.doc {
                    bestLineSynced = lineDoc
                }
                if bestPlain == nil,
                   let plainDoc = raced.first(where: { $0.doc.syncMode == .plain })?.doc {
                    bestPlain = plainDoc
                }
            }
        }

        if let bestLineSynced {
            return bestLineSynced
        }

        // 3. Fallback sequentially through non-word-sync providers (e.g. LRCLIB, YouTube Music).
        for entry in lineOrPlainOnly {
            if Task.isCancelled { return nil }
            let result = await fetchWithTimeout(provider: entry.element, query: query, timeout: providerTimeoutSeconds)
            if Task.isCancelled { return nil }

            guard let doc = result, !doc.lines.isEmpty else { continue }
            if doc.syncMode.isSynced {
                return doc
            }
            if bestPlain == nil {
                bestPlain = doc
            }
        }

        return bestPlain
    }

    private func raceWordCapableProviders(
        _ entries: [(offset: Int, element: any LyricsProvider)],
        query: LyricsQuery,
        timeout: TimeInterval
    ) async -> [(priority: Int, doc: LyricsDocument)] {
        return await withTaskGroup(of: (Int, LyricsDocument?).self) { group in
            for entry in entries {
                let priority = entry.offset
                let provider = entry.element
                group.addTask {
                    let doc = await self.fetchWithTimeout(provider: provider, query: query, timeout: timeout)
                    return (priority, doc)
                }
            }

            var collected: [(priority: Int, doc: LyricsDocument)] = []
            while let (priority, doc) = await group.next() {
                guard let doc, !doc.lines.isEmpty else { continue }
                collected.append((priority: priority, doc: doc))
                if doc.syncMode == .wordSynced {
                    group.cancelAll()
                    break
                }
            }
            return collected.sorted { $0.priority < $1.priority }
        }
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
