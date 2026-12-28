// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

/// Injectable YouTube Music search provider wrapping `YouTubeMusicClient` without modifying it.
public protocol YouTubeSearchProviding: Sendable {
    func searchSongs(query: String) async throws -> [Track]
    func searchVideos(query: String) async throws -> [Track]
}

public extension YouTubeSearchProviding {
    func searchVideos(query: String) async throws -> [Track] { [] }
}

public struct LiveYouTubeSearchProvider: YouTubeSearchProviding {
    public init() {}

    public func searchSongs(query: String) async throws -> [Track] {
        try await YouTubeMusicClient.shared.searchSongs(query: query)
    }

    public func searchVideos(query: String) async throws -> [Track] {
        try await YouTubeMusicClient.shared.searchVideos(query: query)
    }
}

/// Wraps YouTube Music search with persistent `SpotifyMatchCache`, duration-proximity scoring,
/// live/remix/sped up/slowed/cover avoidance, and a strict second-chance YouTube Video matcher (`B4`).
public final class SpotifyTrackMatcher: Sendable {
    public static let shared = SpotifyTrackMatcher()

    /// Variant modifiers penalized unless the Spotify track title also contains them.
    public static let avoidedVariantKeywords: [String] = [
        "live",
        "remix",
        "sped up",
        "slowed",
        "cover",
    ]

    /// Strict reject keywords for second-chance YouTube video search (`B4`) unless present in the Spotify title.
    public static let secondChanceRejectKeywords: [String] = [
        "reaction",
        "tutorial",
        "full album",
        "1 hour",
        "loop",
        "slowed",
        "reverb",
        "nightcore",
        "karaoke",
        "instrumental",
        "live",
    ]

    public static let secondChanceDurationToleranceSeconds: Double = 3.0

    public let cache: SpotifyMatchCache
    private let searchProvider: any YouTubeSearchProviding

    public init(
        cache: SpotifyMatchCache = .shared,
        searchProvider: any YouTubeSearchProviding = LiveYouTubeSearchProvider()
    ) {
        self.cache = cache
        self.searchProvider = searchProvider
    }

    /// Resolves a Spotify track to a YouTube Music `Track`, checking `SpotifyMatchCache` first
    /// (including 24h negative misses) and falling back to strict second-chance YouTube Video search (`B4`).
    public func match(_ reference: SpotifyTrackReference) async -> Track? {
        switch cache.lookup(for: reference.id) {
        case .hit(let cached):
            return cached.makeTrack(fallbackReference: reference)
        case .negativeHit:
            AppLog.log("Spotify-Match", "negative cache hit for \"\(reference.title)\" (id=\(reference.id))", level: .debug)
            return nil
        case .miss:
            break
        }

        let query = reference.searchQuery
        guard !query.isEmpty else {
            AppLog.log("Spotify-Match", "Skipping track with empty query (id=\(reference.id))", level: .info)
            return nil
        }

        do {
            let candidates = try await searchProvider.searchSongs(query: query)
            guard !Task.isCancelled else { return nil }

            if let best = Self.pickBestCandidate(for: reference, from: candidates),
               let videoId = best.youtubeVideoId, !videoId.isEmpty {
                let resolvedTrack = Self.buildResolvedTrack(from: best, videoId: videoId, reference: reference)
                cache.store(spotifyTrackId: reference.id, track: resolvedTrack)
                return resolvedTrack
            }

            // B4: Second-chance regular YouTube Video search with strict ±3 s duration, title/artist, and keyword filters.
            let videoCandidates = try await searchProvider.searchVideos(query: query)
            guard !Task.isCancelled else { return nil }

            if let fallback = Self.pickStrictSecondChanceCandidate(for: reference, from: videoCandidates),
               let videoId = fallback.youtubeVideoId, !videoId.isEmpty {
                let resolvedTrack = Self.buildResolvedTrack(from: fallback, videoId: videoId, reference: reference)
                cache.store(spotifyTrackId: reference.id, track: resolvedTrack)
                AppLog.log(
                    "Spotify-Match",
                    "second-chance video match for \"\(reference.title)\" — \"\(reference.artist)\" (videoId=\(videoId))",
                    level: .info
                )
                return resolvedTrack
            }

            cache.storeNegative(spotifyTrackId: reference.id)
            AppLog.log(
                "Spotify-Match",
                "No match for \"\(reference.title)\" — \"\(reference.artist)\" (host=music.youtube.com, songs=\(candidates.count), videos=\(videoCandidates.count))",
                level: .info
            )
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            AppLog.log(
                "Spotify-Match",
                "Search error for \"\(reference.title)\" (host=music.youtube.com): \(error.localizedDescription)",
                level: .error
            )
            return nil
        }
    }

    private static func buildResolvedTrack(
        from best: Track,
        videoId: String,
        reference: SpotifyTrackReference
    ) -> Track {
        Track(
            relativePath: "ytm://\(videoId)",
            fileName: "\(videoId).m4a",
            format: best.format,
            title: best.title.isEmpty ? reference.title : best.title,
            artist: best.artist.isEmpty ? reference.artist : best.artist,
            album: best.album.isEmpty ? (reference.album ?? "YouTube Music") : best.album,
            durationSeconds: best.durationSeconds > 0 ? best.durationSeconds : reference.durationSeconds,
            sampleRateHz: best.sampleRateHz,
            bitrateKbps: best.bitrateKbps,
            artworkURLString: best.artworkURLString ?? reference.imageURLString,
            youtubeVideoId: videoId,
            isrc: best.isrc ?? reference.isrc
        )
    }

    /// Strict validator for second-chance YouTube Video results (`B4`):
    /// - Duration within ±3.0 s when both durations are known
    /// - Rejects reaction/tutorial/loop/slowed/reverb/nightcore/karaoke/instrumental/live unless in Spotify title
    /// - Requires strong title token overlap AND artist/channel match
    public static func pickStrictSecondChanceCandidate(
        for reference: SpotifyTrackReference,
        from candidates: [Track]
    ) -> Track? {
        let refTitle = normalize(reference.title)
        let refTitleTokens = tokens(refTitle)
        let refArtist = normalize(reference.artist)
        let primaryArtist = primaryArtistToken(from: reference.artist)
        let refArtistTokens = tokens(refArtist)
        guard !refTitleTokens.isEmpty else { return nil }

        let accepted = candidates.filter { candidate in
            guard let vid = candidate.youtubeVideoId, !vid.isEmpty else { return false }

            // 1. Strict ±3.0 s duration window when both durations are known
            if reference.durationSeconds > 0, candidate.durationSeconds > 0 {
                if abs(candidate.durationSeconds - reference.durationSeconds) > secondChanceDurationToleranceSeconds {
                    return false
                }
            }

            // 2. Reject unwanted video variants unless requested by Spotify title
            for keyword in secondChanceRejectKeywords {
                if containsVariantKeyword(keyword, in: candidate.title),
                   !containsVariantKeyword(keyword, in: reference.title) {
                    return false
                }
            }

            // 3. Strong title token overlap (>= 60% of Spotify title tokens, or substring match)
            let candTitle = normalize(candidate.title)
            let candTitleTokens = tokens(candTitle)
            let titleOverlap = refTitleTokens.intersection(candTitleTokens).count
            let titleRatio = Double(titleOverlap) / Double(refTitleTokens.count)
            let titleOK = candTitle.contains(refTitle) || titleRatio >= 0.6
            guard titleOK else { return false }

            // 4. Artist / channel match (when Spotify reference specifies an artist)
            if !refArtist.isEmpty {
                let candArtist = normalize(candidate.artist)
                let candArtistTokens = tokens(candArtist)
                let artistOK = (!primaryArtist.isEmpty && (candArtist.contains(primaryArtist) || candTitle.contains(primaryArtist)))
                    || !refArtistTokens.intersection(candArtistTokens).isEmpty
                    || !refArtistTokens.intersection(candTitleTokens).isEmpty
                guard artistOK else { return false }
            }

            return true
        }

        return pickBestCandidate(for: reference, from: accepted)
    }

    // MARK: - Pure Candidate Ranking (Unit Tested)

    public static func pickBestCandidate(
        for reference: SpotifyTrackReference,
        from candidates: [Track]
    ) -> Track? {
        let playable = candidates.filter { ($0.youtubeVideoId ?? "").isEmpty == false }
        guard !playable.isEmpty else { return nil }

        var bestTrack: Track?
        var bestScore = -Double.infinity
        var bestDurationDelta = Double.infinity

        for candidate in playable {
            let score = scoreCandidate(candidate, for: reference)
            let delta: Double
            if reference.durationSeconds > 0 && candidate.durationSeconds > 0 {
                delta = abs(candidate.durationSeconds - reference.durationSeconds)
            } else {
                delta = Double.infinity
            }

            if score > bestScore || (score == bestScore && delta < bestDurationDelta) {
                bestScore = score
                bestDurationDelta = delta
                bestTrack = candidate
            }
        }
        return bestTrack
    }

    public static func scoreCandidate(_ candidate: Track, for reference: SpotifyTrackReference) -> Double {
        let refTitle = normalize(reference.title)
        let candTitle = normalize(candidate.title)
        let refArtist = normalize(reference.artist)
        let candArtist = normalize(candidate.artist)

        var score = 0.0

        // 1. Title similarity
        if !refTitle.isEmpty && !candTitle.isEmpty {
            if candTitle == refTitle {
                score += 60
            } else if candTitle.contains(refTitle) || refTitle.contains(candTitle) {
                score += 38
            } else {
                let refTokens = tokens(refTitle)
                let candTokens = tokens(candTitle)
                if !refTokens.isEmpty && !candTokens.isEmpty {
                    let overlap = refTokens.intersection(candTokens).count
                    let ratio = Double(overlap) / Double(max(refTokens.count, candTokens.count))
                    score += ratio * 35
                }
            }
        }

        // 2. Artist similarity
        if !refArtist.isEmpty {
            let primaryArtist = primaryArtistToken(from: reference.artist)
            if !candArtist.isEmpty && (candArtist == refArtist || candArtist.contains(primaryArtist) || primaryArtist.contains(candArtist)) {
                score += 35
            } else if candTitle.contains(primaryArtist) {
                score += 18
            } else {
                let refArtistTokens = tokens(refArtist)
                let candArtistTokens = tokens(candArtist)
                if !refArtistTokens.isEmpty && !candArtistTokens.isEmpty {
                    let overlap = refArtistTokens.intersection(candArtistTokens).count
                    if overlap > 0 {
                        score += (Double(overlap) / Double(refArtistTokens.count)) * 28
                    }
                }
            }
        }

        // 3. Duration proximity (strong preference within ~3 seconds)
        if reference.durationSeconds > 0 && candidate.durationSeconds > 0 {
            let delta = abs(candidate.durationSeconds - reference.durationSeconds)
            if delta <= 3.0 {
                score += 45
            } else if delta <= 6.0 {
                score += 20
            } else if delta <= 12.0 {
                score += 5
            } else if delta <= 25.0 {
                score -= 12
            } else if delta <= 60.0 {
                score -= 30
            } else {
                score -= 50
            }
        }

        // 4. Avoid live/remix/sped up/slowed/cover unless the Spotify track title also asks for them
        for keyword in avoidedVariantKeywords {
            let candidateHasVariant = containsVariantKeyword(keyword, in: candidate.title)
            let referenceHasVariant = containsVariantKeyword(keyword, in: reference.title)
            if candidateHasVariant && !referenceHasVariant {
                score -= 90
            }
        }

        return score
    }

    /// Word-boundary-safe variant matcher so `"live"` does not false-positive on `"Alive"` or `"Oliver"`.
    public static func containsVariantKeyword(_ keyword: String, in text: String) -> Bool {
        let normalizedText = normalize(text)
        let normalizedKeyword = normalize(keyword)
        guard !normalizedText.isEmpty, !normalizedKeyword.isEmpty else { return false }

        let paddedText = " \(normalizedText) "
        let paddedKeyword = " \(normalizedKeyword) "
        return paddedText.contains(paddedKeyword)
    }

    public static func normalize(_ raw: String) -> String {
        let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func tokens(_ normalized: String) -> Set<String> {
        Set(normalized.split(separator: " ").map(String.init))
    }

    private static func primaryArtistToken(from rawArtist: String) -> String {
        let first = rawArtist
            .components(separatedBy: CharacterSet(charactersIn: ",&"))
            .first ?? rawArtist
        return normalize(first)
    }
}
