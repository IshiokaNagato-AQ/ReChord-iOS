// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Adapted from dabestakoh/ReChord (GPL-3.0):
//   - LyricsRepository.kt / BetterLyrics.kt / DirectCatalogLyrics.kt / YouTubeLyrics.kt

import Foundation

/// Privacy-scoped lyrics lookup query: sends only title, artist, album, and duration
/// (plus `youtubeVideoId` strictly to the read-only YouTube Music Lyrics client).
public struct LyricsQuery: Equatable, Hashable, Sendable {
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Double
    public let youtubeVideoId: String?
    public let embeddedLyrics: String?

    public init(
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Double = 0,
        youtubeVideoId: String? = nil,
        embeddedLyrics: String? = nil
    ) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.album = (trimmedAlbum?.isEmpty == false) ? trimmedAlbum : nil
        self.durationSeconds = max(0, durationSeconds)
        let trimmedVideoId = youtubeVideoId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.youtubeVideoId = (trimmedVideoId?.isEmpty == false) ? trimmedVideoId : nil
        let trimmedEmbedded = embeddedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.embeddedLyrics = (trimmedEmbedded?.isEmpty == false) ? trimmedEmbedded : nil
    }

    public init(track: Track) {
        self.init(
            title: track.title,
            artist: track.artist,
            album: track.album == "YouTube Music" ? nil : track.album,
            durationSeconds: track.durationSeconds,
            youtubeVideoId: track.youtubeVideoId,
            embeddedLyrics: track.embeddedLyrics
        )
    }

    /// Stable disk-cache key incorporating normalized title, artist, and rounded duration.
    public var cacheKey: String {
        let t = LyricsMatchValidator.normalize(title)
        let a = LyricsMatchValidator.normalize(artist)
        let d = Int(durationSeconds.rounded())
        return "\(t)|\(a)|\(d)"
    }

    /// Stable key for per-song user timing offset persistence.
    public var offsetKey: String {
        let t = LyricsMatchValidator.normalize(title)
        let a = LyricsMatchValidator.normalize(artist)
        return "\(t)|\(a)"
    }
}

/// Word/syllable timing span within a synced lyric line.
public struct LyricsWord: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: Int
    public let startTime: Double
    public let endTime: Double
    public let text: String

    public init(id: Int, startTime: Double, endTime: Double, text: String) {
        self.id = id
        self.startTime = max(0, startTime)
        self.endTime = max(self.startTime, endTime)
        self.text = text
    }
}

/// A single lyric line (word-synced, line-synced, or plain unsynced text).
public struct LyricsLine: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: Int
    public let startTime: Double?
    public let endTime: Double?
    public let text: String
    public let words: [LyricsWord]
    /// `true` for TTML `ttm:role="x-bg"` background/backing vocal lines (split from lead lines, without wrapping in parentheses).
    public let isBackground: Bool
    /// Optional vocalist identifier from TTML `ttm:agent` (e.g. `"v1"`, `"v2"`, `"v1000"`) or LRC voice tag.
    public let agent: String?
    /// `true` for secondary duet vocalists (`v2` / non-primary solo agents) so they align to the trailing (right) edge.
    public let isOppositeAligned: Bool

    /// Backwards-compatible aliases.
    public var isBackingVocal: Bool { isBackground }
    public var alignTrailing: Bool { isOppositeAligned }

    public init(
        id: Int,
        startTime: Double? = nil,
        endTime: Double? = nil,
        text: String,
        words: [LyricsWord] = [],
        isBackground: Bool = false,
        isBackingVocal: Bool? = nil,
        agent: String? = nil,
        isOppositeAligned: Bool = false,
        alignTrailing: Bool? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.words = words
        self.isBackground = isBackingVocal ?? isBackground
        self.agent = agent
        self.isOppositeAligned = alignTrailing ?? isOppositeAligned
    }

    private enum CodingKeys: String, CodingKey {
        case id, startTime, endTime, text, words, isBackground, isBackingVocal, agent, isOppositeAligned, alignTrailing
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int.self, forKey: .id)
        self.startTime = try container.decodeIfPresent(Double.self, forKey: .startTime)
        self.endTime = try container.decodeIfPresent(Double.self, forKey: .endTime)
        self.text = try container.decode(String.self, forKey: .text)
        self.words = try container.decodeIfPresent([LyricsWord].self, forKey: .words) ?? []
        let bg = try container.decodeIfPresent(Bool.self, forKey: .isBackground)
            ?? container.decodeIfPresent(Bool.self, forKey: .isBackingVocal)
            ?? false
        self.isBackground = bg
        self.agent = try container.decodeIfPresent(String.self, forKey: .agent)
        let opp = try container.decodeIfPresent(Bool.self, forKey: .isOppositeAligned)
            ?? container.decodeIfPresent(Bool.self, forKey: .alignTrailing)
            ?? false
        self.isOppositeAligned = opp
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(startTime, forKey: .startTime)
        try container.encodeIfPresent(endTime, forKey: .endTime)
        try container.encode(text, forKey: .text)
        try container.encode(words, forKey: .words)
        try container.encode(isBackground, forKey: .isBackground)
        try container.encodeIfPresent(agent, forKey: .agent)
        try container.encode(isOppositeAligned, forKey: .isOppositeAligned)
    }

    public var isSynced: Bool { startTime != nil }
    public var hasWordTimings: Bool { !words.isEmpty }
}

/// Synchronization fidelity of a resolved `LyricsDocument`.
public enum LyricsSyncMode: String, Codable, Equatable, Sendable {
    case wordSynced
    case lineSynced
    case plain

    public var priorityRank: Int {
        switch self {
        case .wordSynced: return 3
        case .lineSynced: return 2
        case .plain: return 1
        }
    }

    public var isSynced: Bool {
        self != .plain
    }
}

/// Resolved lyrics payload from a provider (or cache).
public struct LyricsDocument: Codable, Equatable, Sendable {
    public let provider: String
    public let syncMode: LyricsSyncMode
    public let lines: [LyricsLine]
    public let offsetSeconds: Double
    public let fetchedAt: Date

    public init(
        provider: String,
        syncMode: LyricsSyncMode,
        lines: [LyricsLine],
        offsetSeconds: Double = 0,
        fetchedAt: Date = Date()
    ) {
        self.provider = provider
        self.syncMode = syncMode
        self.lines = lines
        self.offsetSeconds = offsetSeconds
        self.fetchedAt = fetchedAt
    }

    /// Returns the active synced line index at `playbackTime`, applying document + user offsets.
    public func activeLineIndex(at playbackTime: Double, userOffsetSeconds: Double = 0) -> Int? {
        guard syncMode.isSynced, !lines.isEmpty else { return nil }
        let effective = playbackTime + offsetSeconds + userOffsetSeconds
        var active: Int?
        for (idx, line) in lines.enumerated() {
            guard let start = line.startTime else { continue }
            if effective >= start {
                active = idx
            } else {
                break
            }
        }
        return active
    }

    /// Returns the active word index within a word-synced line at `playbackTime`.
    public func activeWordIndex(
        in line: LyricsLine,
        at playbackTime: Double,
        userOffsetSeconds: Double = 0
    ) -> Int? {
        guard syncMode == .wordSynced, !line.words.isEmpty else { return nil }
        let effective = playbackTime + offsetSeconds + userOffsetSeconds
        var active: Int?
        for (idx, word) in line.words.enumerated() {
            if effective >= word.startTime {
                active = idx
            } else {
                break
            }
        }
        return active
    }

    /// Returns all concurrently active line indices at `playbackTime`, supporting simultaneous
    /// overlapping lead, duet (`v1`/`v2`), and `x-bg` backing vocal lines.
    public func activeLineIndices(at playbackTime: Double, userOffsetSeconds: Double = 0) -> Set<Int> {
        guard syncMode.isSynced, !lines.isEmpty else { return [] }
        let effective = playbackTime + offsetSeconds + userOffsetSeconds
        var active: Set<Int> = []

        for (idx, line) in lines.enumerated() {
            guard let start = line.startTime else { continue }
            if effective < start { break }

            let endBoundary = resolvedEndTime(forLineAt: idx, startTime: start)
            if effective < endBoundary {
                active.insert(idx)
            }
        }

        if !active.isEmpty {
            return active
        }
        if let fallback = activeLineIndex(at: playbackTime, userOffsetSeconds: userOffsetSeconds) {
            return [fallback]
        }
        return []
    }

    /// Returns the primary scroll-focus line index, applying pre-scroll `lookaheadSeconds` and
    /// preserving lead-vocal precedence over mid-phrase overlapping `x-bg` backing vocals.
    public func focalLineIndex(
        at playbackTime: Double,
        userOffsetSeconds: Double = 0,
        lookaheadSeconds: Double = LyricsMotionEngine.defaultPreScrollLookaheadSeconds
    ) -> Int? {
        guard syncMode.isSynced, !lines.isEmpty else { return nil }
        let probeTime = playbackTime + max(0, lookaheadSeconds)
        let active = activeLineIndices(at: probeTime, userOffsetSeconds: userOffsetSeconds)
        if !active.isEmpty {
            // Prefer the newest concurrently active lead vocal over overlapping x-bg lines.
            if let lead = active.filter({ !lines[$0].isBackground }).max() {
                return lead
            }
            return active.max()
        }
        return activeLineIndex(at: probeTime, userOffsetSeconds: userOffsetSeconds)
    }

    private func resolvedEndTime(forLineAt index: Int, startTime: Double) -> Double {
        let line = lines[index]
        if let explicitEnd = line.endTime, explicitEnd > startTime {
            return explicitEnd
        }
        if let lastWordEnd = line.words.last?.endTime, lastWordEnd > startTime {
            return lastWordEnd
        }
        for nextIdx in (index + 1)..<lines.count {
            if let nextStart = lines[nextIdx].startTime, nextStart > startTime {
                return nextStart
            }
        }
        return Double.infinity
    }
}

/// Four Expanded Lyrics animation styles matching Android `PlayerLyrics.kt`.
public enum LyricsAnimationStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case motion = "Motion"
    case lift = "Lift"
    case wave = "Wave"
    case plain = "Plain"

    public var id: String { rawValue }
    public var displayName: String { rawValue }
}

/// Validates provider search candidates to reject wrong-song matches
/// (`±3 s` duration tolerance + normalized title & artist verification).
public enum LyricsMatchValidator {
    public static let durationToleranceSeconds: Double = 3.0

    public static func isAcceptableMatch(
        query: LyricsQuery,
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: Double?
    ) -> Bool {
        // 1. Duration tolerance (±3 s when both durations are known)
        if query.durationSeconds > 0, let candDur = candidateDuration, candDur > 0 {
            if abs(candDur - query.durationSeconds) > durationToleranceSeconds {
                return false
            }
        }

        // 2. Normalized title match
        let qTitle = normalizeTitleForComparison(query.title)
        let cTitle = normalizeTitleForComparison(candidateTitle)
        guard !qTitle.isEmpty, !cTitle.isEmpty else { return false }

        let titleMatches: Bool
        if qTitle == cTitle || qTitle.contains(cTitle) || cTitle.contains(qTitle) {
            titleMatches = true
        } else {
            let qTokens = tokenSet(qTitle)
            let cTokens = tokenSet(cTitle)
            let overlap = qTokens.intersection(cTokens).count
            let denom = max(1, min(qTokens.count, cTokens.count))
            titleMatches = (Double(overlap) / Double(denom)) >= 0.6
        }
        guard titleMatches else { return false }

        // 3. Normalized artist match (when query provides an artist)
        let qArtist = normalize(query.artist)
        guard !qArtist.isEmpty else { return true }
        let cArtist = normalize(candidateArtist)
        guard !cArtist.isEmpty else { return false }

        let primaryQueryArtist = primaryArtist(from: query.artist)
        if cArtist == qArtist
            || cArtist.contains(primaryQueryArtist)
            || primaryQueryArtist.contains(cArtist)
            || qArtist.contains(cArtist)
        {
            return true
        }

        let qArtistTokens = tokenSet(qArtist)
        let cArtistTokens = tokenSet(cArtist)
        return !qArtistTokens.intersection(cArtistTokens).isEmpty
    }

    public static func normalize(_ raw: String) -> String {
        let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    public static func normalizeTitleForComparison(_ raw: String) -> String {
        // Strip common trailing bracketed qualifiers like "(Remastered 2011)" or "[Official Audio]"
        let stripped = raw
            .replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(remaster|official|audio|video|lyric|feat\.?|ft\.?|version|edit)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
        let norm = normalize(stripped)
        return norm.isEmpty ? normalize(raw) : norm
    }

    private static func primaryArtist(from raw: String) -> String {
        let first = raw.components(separatedBy: CharacterSet(charactersIn: ",&")).first ?? raw
        return normalize(first)
    }

    private static func tokenSet(_ normalized: String) -> Set<String> {
        Set(normalized.split(separator: " ").map(String.init))
    }
}

/// Romanizes non-Latin scripts (Japanese, Korean, Chinese, Cyrillic, etc.) via `StringTransform.toLatin`.
public enum LyricsRomanizer {
    public static func romanizeIfNonLatin(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, containsNonLatinScript(trimmed) else { return nil }
        guard let transformed = trimmed.applyingTransform(.toLatin, reverse: false) else {
            return nil
        }
        let cleaned = transformed
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.caseInsensitiveCompare(trimmed) != .orderedSame else {
            return nil
        }
        return cleaned
    }

    public static func containsNonLatinScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Ignore ASCII, Latin-1 Supplement, Latin Extended A/B, punctuation, whitespace, symbols.
            if v <= 0x024F { continue }
            if (0x1E00...0x1EFF).contains(v) { continue } // Latin Extended Additional
            if CharacterSet.letters.contains(scalar) {
                return true
            }
        }
        return false
    }
}
