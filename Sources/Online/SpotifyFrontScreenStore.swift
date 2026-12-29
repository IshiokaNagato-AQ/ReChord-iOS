// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Home tab content source switch (persisted in `UserDefaults`).
public enum HomeContentSource: String, CaseIterable, Identifiable, Sendable {
    case spotify = "spotify"
    case youtubeMusic = "youtube"
    case mixed = "mixed"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .spotify: return "Spotify"
        case .youtubeMusic: return "YouTube Music"
        case .mixed: return "Mixed"
        }
    }
}

/// Ordered Spotify shelves displayed on the Home front screen.
public enum SpotifyShelfKind: String, CaseIterable, Identifiable, Sendable {
    case likedSongs
    case yourPlaylists
    case madeForYou
    case yourTopSongs
    case listeningHistory

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .likedSongs: return "Liked Songs"
        case .yourPlaylists: return "Your Playlists"
        case .madeForYou: return "Made for you"
        case .yourTopSongs: return "Your Top Songs"
        case .listeningHistory: return "Listening History"
        }
    }
}

/// Independent loading state for each front-screen shelf.
public enum ShelfLoadState<Value: Equatable>: Equatable {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    public var value: Value? {
        if case .loaded(let v) = self { return v }
        return nil
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var errorMessage: String? {
        if case .failed(let msg) = self { return msg }
        return nil
    }
}

/// Unified slot descriptor for interleaving Spotify and YouTube shelves in Mixed mode.
public enum HomeFeedSlot: Equatable, Identifiable, Sendable {
    case spotify(SpotifyShelfKind)
    case youtube(String)

    public var id: String {
        switch self {
        case .spotify(let kind): return "sp:\(kind.rawValue)"
        case .youtube(let shelfId): return "yt:\(shelfId)"
        }
    }
}

/// Identifies Spotify personalized mix playlists by exact case-insensitive name matching.
/// Used because ReChord-iOS's existing Pathfinder/REST queries do not include a Spotify Home feed query.
public enum SpotifyMixMatcher {
    public static let recognizedMixNames: Set<String> = [
        "daily mix 1",
        "daily mix 2",
        "daily mix 3",
        "daily mix 4",
        "daily mix 5",
        "daily mix 6",
        "discover weekly",
        "release radar",
        "on repeat",
        "repeat rewind",
    ]

    public static func isMadeForYouMixName(_ name: String) -> Bool {
        let normalized = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return recognizedMixNames.contains(normalized)
    }

    public static func madeForYouPlaylists(from playlists: [SpotifyPlaylistSummary]) -> [SpotifyPlaylistSummary] {
        playlists.filter { isMadeForYouMixName($0.name) }
    }
}

/// Injectable data source wrapping the shared `SpotifyAccountStore` for unit testing & previews.
@MainActor
public protocol SpotifyShelfDataSource: AnyObject {
    func fetchLikedTracks() async throws -> [SpotifyTrackReference]
    func fetchPlaylists() async throws -> [SpotifyPlaylistSummary]
    func fetchTopTracks() async throws -> [SpotifyTrackReference]
    func fetchRecentlyPlayed() async throws -> [SpotifyTrackReference]
}

@MainActor
public final class LiveSpotifyShelfDataSource: SpotifyShelfDataSource {
    private let accountStore: SpotifyAccountStore

    public init(accountStore: SpotifyAccountStore) {
        self.accountStore = accountStore
    }

    public func fetchLikedTracks() async throws -> [SpotifyTrackReference] {
        try await accountStore.likedTracks()
    }

    public func fetchPlaylists() async throws -> [SpotifyPlaylistSummary] {
        try await accountStore.playlists()
    }

    public func fetchTopTracks() async throws -> [SpotifyTrackReference] {
        try await accountStore.topTracks()
    }

    public func fetchRecentlyPlayed() async throws -> [SpotifyTrackReference] {
        try await accountStore.recentlyPlayed()
    }
}

/// Manages lazy, independent, session-cached Spotify front-screen & Library shelves plus
/// the persisted `Spotify | YouTube Music | Mixed` Home source switch.
@MainActor
@Observable
public final class SpotifyFrontScreenStore {
    public static let sourceDefaultsKey = "rechord.home.contentSource"
    public static let rateLimitUntilDefaultsKey = "rechord.spotify.rateLimitUntil"
    public static let rateLimitStrikesDefaultsKey = "rechord.spotify.rateLimitStrikes"
    public static let maxRateLimitCooldownSeconds: TimeInterval = 900 // 15 minutes

    public private(set) var likedSongsState: ShelfLoadState<[SpotifyTrackReference]> = .idle
    public private(set) var playlistsState: ShelfLoadState<[SpotifyPlaylistSummary]> = .idle
    public private(set) var topSongsState: ShelfLoadState<[SpotifyTrackReference]> = .idle
    public private(set) var listeningHistoryState: ShelfLoadState<[SpotifyTrackReference]> = .idle

    /// Explicitly chosen Home source, or `nil` if the user has not overridden the automatic default.
    public private(set) var savedSourceOverride: HomeContentSource?
    public private(set) var rateLimitedUntil: [SpotifyShelfKind: Date] = [:]
    private var rateLimitStrikes: [SpotifyShelfKind: Int] = [:]

    private let dataSource: any SpotifyShelfDataSource
    private let defaults: UserDefaults
    private let rateLimitCooldownSeconds: TimeInterval
    private let networkSnapshotProvider: @Sendable () -> NetworkPathSnapshot

    public init(
        dataSource: any SpotifyShelfDataSource,
        defaults: UserDefaults = .standard,
        rateLimitCooldownSeconds: TimeInterval = 60,
        networkSnapshotProvider: @escaping @Sendable () -> NetworkPathSnapshot = { NetworkPathMonitor.shared.snapshot }
    ) {
        self.dataSource = dataSource
        self.defaults = defaults
        self.rateLimitCooldownSeconds = max(1, rateLimitCooldownSeconds)
        self.networkSnapshotProvider = networkSnapshotProvider
        if let raw = defaults.string(forKey: Self.sourceDefaultsKey),
           let parsed = HomeContentSource(rawValue: raw) {
            self.savedSourceOverride = parsed
        }
        loadPersistedRateLimits()
    }

    public func isRateLimited(_ kind: SpotifyShelfKind, now: Date = Date()) -> Bool {
        guard let until = rateLimitedUntil[kind] else { return false }
        return now < until
    }

    /// Default = `.spotify` when connected, `.youtubeMusic` when not; remembers user's last choice.
    public func effectiveHomeSource(isConnected: Bool) -> HomeContentSource {
        guard isConnected else { return .youtubeMusic }
        return savedSourceOverride ?? .spotify
    }

    public func setHomeSource(_ source: HomeContentSource) {
        savedSourceOverride = source
        defaults.set(source.rawValue, forKey: Self.sourceDefaultsKey)
        AppLog.log("Spotify-UI", "Home source switched to \(source.title)", level: .debug)
    }

    /// Matched "Made for you" mixes derived from the user's loaded playlists (hidden when empty).
    public var madeForYouPlaylists: [SpotifyPlaylistSummary] {
        guard let playlists = playlistsState.value else { return [] }
        return SpotifyMixMatcher.madeForYouPlaylists(from: playlists)
    }

    /// Exact ordered Spotify shelves for Home. Omits `.madeForYou` completely when none match.
    public var visibleSpotifyShelves: [SpotifyShelfKind] {
        var result: [SpotifyShelfKind] = [.likedSongs, .yourPlaylists]
        if !madeForYouPlaylists.isEmpty {
            result.append(.madeForYou)
        }
        result.append(.yourTopSongs)
        result.append(.listeningHistory)
        return result
    }

    /// Interleaves Spotify shelves and YouTube shelf IDs, always starting with Spotify.
    nonisolated public static func interleave(
        spotifyShelves: [SpotifyShelfKind],
        youtubeShelfIds: [String]
    ) -> [HomeFeedSlot] {
        var slots: [HomeFeedSlot] = []
        let count = max(spotifyShelves.count, youtubeShelfIds.count)
        for index in 0..<count {
            if index < spotifyShelves.count {
                slots.append(.spotify(spotifyShelves[index]))
            }
            if index < youtubeShelfIds.count {
                slots.append(.youtube(youtubeShelfIds[index]))
            }
        }
        return slots
    }

    /// Lazily loads all four independent Spotify shelves concurrently if they are `.idle`.
    public func loadAllIfNeeded(isConnected: Bool, force: Bool = false) async {
        guard isConnected else {
            resetSessionCache()
            return
        }
        guard !networkSnapshotProvider().isOffline else {
            AppLog.log("Spotify-UI", "Skipping Spotify shelf refresh while offline", level: .debug)
            return
        }

        async let a: Void = loadLikedSongs(force: force)
        async let b: Void = loadPlaylists(force: force)
        async let c: Void = loadTopSongs(force: force)
        async let d: Void = loadListeningHistory(force: force)
        _ = await (a, b, c, d)
    }

    public func loadLikedSongs(force: Bool = false) async {
        if !force {
            if case .loaded = likedSongsState { return }
            if case .loading = likedSongsState { return }
        }
        likedSongsState = .loading
        do {
            let tracks = try await dataSource.fetchLikedTracks()
            likedSongsState = .loaded(tracks)
            AppLog.log("Spotify-UI", "Loaded Liked Songs shelf (\(tracks.count) tracks)", level: .debug)
        } catch {
            likedSongsState = .failed("Couldn't load, tap to retry")
            AppLog.log("Spotify-UI", "Liked Songs shelf failed: \(Self.safeErrorTag(error))", level: .error)
        }
    }

    public func loadPlaylists(force: Bool = false) async {
        if !force {
            if case .loaded = playlistsState { return }
            if case .loading = playlistsState { return }
        }
        playlistsState = .loading
        do {
            let items = try await dataSource.fetchPlaylists()
            playlistsState = .loaded(items)
            let mixCount = SpotifyMixMatcher.madeForYouPlaylists(from: items).count
            AppLog.log("Spotify-UI", "Loaded Playlists shelf (\(items.count) playlists, \(mixCount) mixes)", level: .debug)
        } catch {
            playlistsState = .failed("Couldn't load, tap to retry")
            AppLog.log("Spotify-UI", "Playlists shelf failed: \(Self.safeErrorTag(error))", level: .error)
        }
    }

    public func loadTopSongs(force: Bool = false, now: Date = Date()) async {
        if !force {
            if case .loaded = topSongsState { return }
            if case .loading = topSongsState { return }
            if isRateLimited(.yourTopSongs, now: now) {
                if case .idle = topSongsState {
                    topSongsState = .failed("Spotify Web API rate-limited (429)")
                }
                return
            }
        } else if isRateLimited(.yourTopSongs, now: now) {
            AppLog.log("Spotify-UI", "Skipping Top Songs retry while Spotify 429 cooldown is active", level: .debug)
            return
        }
        topSongsState = .loading
        do {
            let tracks = try await dataSource.fetchTopTracks()
            clearRateLimit(for: .yourTopSongs)
            topSongsState = .loaded(tracks)
            AppLog.log("Spotify-UI", "Loaded Top Songs shelf (\(tracks.count) tracks)", level: .debug)
        } catch {
            if Self.isHTTP429(error) {
                let cooldown = recordRateLimit(for: .yourTopSongs, error: error, now: now)
                topSongsState = .failed("Spotify Web API rate-limited (429)")
                AppLog.log("Spotify-UI", "Top Songs shelf rate-limited (cooldown=\(Int(cooldown))s)", level: .debug)
            } else {
                topSongsState = .failed("Couldn't load, tap to retry")
            }
            AppLog.log("Spotify-UI", "Top Songs shelf failed: \(Self.safeErrorTag(error))", level: .error)
        }
    }

    public func loadListeningHistory(force: Bool = false, now: Date = Date()) async {
        if !force {
            if case .loaded = listeningHistoryState { return }
            if case .loading = listeningHistoryState { return }
            if isRateLimited(.listeningHistory, now: now) {
                if case .idle = listeningHistoryState {
                    listeningHistoryState = .failed("Spotify Web API rate-limited (429)")
                }
                return
            }
        } else if isRateLimited(.listeningHistory, now: now) {
            AppLog.log("Spotify-UI", "Skipping Listening History retry while Spotify 429 cooldown is active", level: .debug)
            return
        }
        listeningHistoryState = .loading
        do {
            let tracks = try await dataSource.fetchRecentlyPlayed()
            clearRateLimit(for: .listeningHistory)
            listeningHistoryState = .loaded(tracks)
            AppLog.log("Spotify-UI", "Loaded Listening History shelf (\(tracks.count) tracks)", level: .debug)
        } catch {
            if Self.isHTTP429(error) {
                let cooldown = recordRateLimit(for: .listeningHistory, error: error, now: now)
                listeningHistoryState = .failed("Spotify Web API rate-limited (429)")
                AppLog.log("Spotify-UI", "Listening History shelf rate-limited (cooldown=\(Int(cooldown))s)", level: .debug)
            } else {
                listeningHistoryState = .failed("Couldn't load, tap to retry")
            }
            AppLog.log("Spotify-UI", "Listening History shelf failed: \(Self.safeErrorTag(error))", level: .error)
        }
    }

    public func resetSessionCache() {
        likedSongsState = .idle
        playlistsState = .idle
        topSongsState = .idle
        listeningHistoryState = .idle
        rateLimitedUntil.removeAll()
        rateLimitStrikes.removeAll()
        defaults.removeObject(forKey: Self.rateLimitUntilDefaultsKey)
        defaults.removeObject(forKey: Self.rateLimitStrikesDefaultsKey)
    }

    @discardableResult
    private func recordRateLimit(for kind: SpotifyShelfKind, error: Error, now: Date) -> TimeInterval {
        let strikes = (rateLimitStrikes[kind] ?? 0) + 1
        rateLimitStrikes[kind] = strikes
        let parsed = Self.parseRetryAfter(from: error)
        let cooldown: TimeInterval
        if strikes == 1 {
            cooldown = parsed ?? rateLimitCooldownSeconds
        } else {
            let exponential = rateLimitCooldownSeconds * pow(2.0, Double(min(strikes - 1, 4)))
            cooldown = min(Self.maxRateLimitCooldownSeconds, max(parsed ?? 0, exponential))
        }
        rateLimitedUntil[kind] = now.addingTimeInterval(cooldown)
        persistRateLimits()
        return cooldown
    }

    private func clearRateLimit(for kind: SpotifyShelfKind) {
        let hadState = rateLimitedUntil.removeValue(forKey: kind) != nil || rateLimitStrikes.removeValue(forKey: kind) != nil
        if hadState {
            persistRateLimits()
        }
    }

    private func loadPersistedRateLimits() {
        let now = Date()
        if let rawUntil = defaults.dictionary(forKey: Self.rateLimitUntilDefaultsKey) as? [String: TimeInterval] {
            for (rawKey, ts) in rawUntil {
                guard let kind = SpotifyShelfKind(rawValue: rawKey) else { continue }
                let date = Date(timeIntervalSince1970: ts)
                if date > now {
                    rateLimitedUntil[kind] = date
                }
            }
        }
        if let rawStrikes = defaults.dictionary(forKey: Self.rateLimitStrikesDefaultsKey) as? [String: Int] {
            for (rawKey, count) in rawStrikes {
                guard let kind = SpotifyShelfKind(rawValue: rawKey), count > 0, rateLimitedUntil[kind] != nil else { continue }
                rateLimitStrikes[kind] = count
            }
        }
    }

    private func persistRateLimits() {
        var untilDict: [String: TimeInterval] = [:]
        for (kind, date) in rateLimitedUntil {
            untilDict[kind.rawValue] = date.timeIntervalSince1970
        }
        var strikesDict: [String: Int] = [:]
        for (kind, count) in rateLimitStrikes where count > 0 {
            strikesDict[kind.rawValue] = count
        }
        if untilDict.isEmpty {
            defaults.removeObject(forKey: Self.rateLimitUntilDefaultsKey)
        } else {
            defaults.set(untilDict, forKey: Self.rateLimitUntilDefaultsKey)
        }
        if strikesDict.isEmpty {
            defaults.removeObject(forKey: Self.rateLimitStrikesDefaultsKey)
        } else {
            defaults.set(strikesDict, forKey: Self.rateLimitStrikesDefaultsKey)
        }
    }

    /// Injects deterministic preview states without touching network or Keychain.
    public func applyPreviewState(
        likedSongs: ShelfLoadState<[SpotifyTrackReference]>,
        playlists: ShelfLoadState<[SpotifyPlaylistSummary]>,
        topSongs: ShelfLoadState<[SpotifyTrackReference]>,
        listeningHistory: ShelfLoadState<[SpotifyTrackReference]>,
        sourceOverride: HomeContentSource? = nil
    ) {
        self.likedSongsState = likedSongs
        self.playlistsState = playlists
        self.topSongsState = topSongs
        self.listeningHistoryState = listeningHistory
        self.savedSourceOverride = sourceOverride
    }

    private static func isHTTP429(_ error: Error) -> Bool {
        if case SpotifyAccountError.http(let status, _) = error {
            return status == 429
        }
        return false
    }

    private static func parseRetryAfter(from error: Error) -> TimeInterval? {
        guard case SpotifyAccountError.http(429, let message) = error,
              let range = message.range(of: "retry-after=")
        else {
            return nil
        }
        let raw = message[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let seconds = TimeInterval(raw), seconds > 0 else { return nil }
        return min(max(seconds, 5), 300)
    }

    private static func safeErrorTag(_ error: Error) -> String {
        if let sp = error as? SpotifyAccountError {
            switch sp {
            case .notConfigured: return "notConfigured"
            case .cancelled: return "cancelled"
            case .invalidCallback: return "invalidCallback"
            case .notConnected: return "notConnected"
            case .http(let status, _): return "http-\(status)"
            case .invalidResponse: return "invalidResponse"
            case .webLoginTimeout: return "webLoginTimeout"
            case .webLoginFailed: return "webLoginFailed"
            case .webSessionExpired: return "webSessionExpired"
            }
        }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }
}
