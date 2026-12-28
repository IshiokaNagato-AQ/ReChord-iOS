// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Fuzzy lossless track matching adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - flaccore/src/re/muwmix/yuma/flaccore/match/TrackMatcher.kt
//   - flaccore/src/re/muwmix/yuma/flaccore/qobuz/QobuzCandidateMatcher.kt

import Foundation

/// Weighted fuzzy track matcher for lossless catalogs (Monochrome, Relay, HTTP addons).
public enum FlacTrackMatcher {
    public struct Scored: Equatable, Sendable {
        public let track: CatalogTrack
        public let score: Float

        public init(track: CatalogTrack, score: Float) {
            self.track = track
            self.score = score
        }
    }

    public static let minConfidence: Float = 0.68

    private static let versionWords: [String] = [
        "remix", "live", "acoustic", "instrumental", "karaoke", "sped up", "speed up", "slowed",
        "nightcore", "demo", "cover", "edit", "mix", "version", "unplugged", "orchestral",
        "piano", "acapella", "a cappella", "mashup", "reverb", "8d", "lofi", "lo-fi", "stripped",
        "commentary", "interview", "intro", "outro", "skit", "extended", "radio edit",
    ]
    private static let versionPatterns: [NSRegularExpression] = versionWords.compactMap { word in
        try? NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", options: [])
    }

    private static let editionWords: [String] = ["clean", "explicit", "censored", "single", "deluxe"]
    private static let editionPatterns: [NSRegularExpression] = editionWords.compactMap { word in
        try? NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", options: [])
    }

    private static let combiningMarksRegex = try! NSRegularExpression(pattern: #"\p{Mn}+"#, options: [])
    private static let artistSplitRegex = try! NSRegularExpression(
        pattern: #"(?i)\s*(?:,|&|\+|/|×|\bx\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|\band\b)\s*"#,
        options: []
    )
    private static let featExtractRegex = try! NSRegularExpression(
        pattern: #"(?i)[(\[](?:feat|ft|featuring|with)\.?\s+([^)\]]+)[)\]]|\b(?:feat|ft|featuring)\.?\s+(.+)$"#,
        options: []
    )
    private static let featBracketStripRegex = try! NSRegularExpression(
        pattern: #"[(\[](?:feat|ft|featuring|with|prod)\.?\s[^)\]]*[)\]]"#,
        options: []
    )
    private static let dashTagStripRegex = try! NSRegularExpression(
        pattern: #"\s[-–—]\s.*\b(?:remaster(?:ed)?|official|video|audio|lyrics?|visuali[sz]er|mv|m/v|hd|4k|hq|topic)\b.*$"#,
        options: []
    )
    private static let bracketTagStripRegex = try! NSRegularExpression(
        pattern: #"[(\[][^)\]]*\b(?:remaster(?:ed)?|official|video|audio|lyrics?|visuali[sz]er|mv|m/v|explicit|clean|hd|4k|hq|bonus\s+track|deluxe(?:\s+edition)?)\b[^)\]]*[)\]]"#,
        options: []
    )
    private static let trailingFeatStripRegex = try! NSRegularExpression(
        pattern: #"\b(?:feat|ft|featuring)\.?\s.*$"#,
        options: []
    )
    private static let topicSuffixRegex = try! NSRegularExpression(pattern: #"\s*-\s*topic$"#, options: [])
    /// Keep Unicode symbols (`\p{S}`) alongside letters & numbers so stylized artists like "¥$" or "$NOT" tokenize cleanly.
    private static let nonWordSplitRegex = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}\p{S}]+"#, options: [])
    private static let stopWords: Set<String> = ["the", "and", "a", "an"]

    public static func best(query: TrackQuery, candidates: [CatalogTrack]) -> Scored? {
        ranked(query: query, candidates: candidates).first
    }

    public static func ranked(query: TrackQuery, candidates: [CatalogTrack]) -> [Scored] {
        let trimmedIsrc = query.isrc?.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryIsrc = (trimmedIsrc?.isEmpty == false) ? trimmedIsrc : nil

        let scored: [Scored] = candidates.map { song in
            let s: Float
            if let queryIsrc,
               let candIsrc = song.isrc?.trimmingCharacters(in: .whitespacesAndNewlines),
               !candIsrc.isEmpty,
               queryIsrc.caseInsensitiveCompare(candIsrc) == .orderedSame {
                s = 1.0
            } else {
                s = score(query: query, song: song)
            }
            return Scored(track: song, score: s)
        }
        return scored
            .filter { $0.score >= minConfidence }
            .sorted { $0.score > $1.score }
    }

    public static func score(query: TrackQuery, song: CatalogTrack) -> Float {
        let qTitle = core(query.title)
        let sTitle = core(song.title)
        let title = titleSimilarity(qTitle, sTitle)
        if title < 0.52 { return 0 }

        let queryArtists = extractArtists(rawArtists: [query.artist], rawTitle: query.title)
        let songArtists = extractArtists(rawArtists: [song.artist], rawTitle: song.title)
        let artist = artistSimilarity(queryArtists, songArtists)
        if artist < 0.45 { return 0 }

        let duration = durationScore(wantMs: query.durationMs, haveMs: song.durationMs)
        let album = albumBonus(wantAlbum: query.album, haveAlbum: song.album)

        let qRaw = foldText(query.title)
        let sRaw = foldText(song.title)
        let versionMismatch = versionPatterns.reduce(0) { acc, regex in
            let qHas = matches(regex, in: qRaw)
            let sHas = matches(regex, in: sRaw)
            return acc + (qHas != sHas ? 1 : 0)
        }
        let editionMismatch = editionPatterns.reduce(0) { acc, regex in
            let qHas = matches(regex, in: qRaw)
            let sHas = matches(regex, in: sRaw)
            return acc + (qHas != sHas ? 1 : 0)
        }

        let penalty = 0.24 * Float(versionMismatch) + 0.04 * Float(editionMismatch)
        let base = 0.48 * title + 0.30 * artist + 0.18 * duration + 0.04 * album
        return min(1.0, max(0.0, base - penalty))
    }

    public static func core(_ title: String) -> String {
        var t = foldText(title)
        t = replace(featBracketStripRegex, in: t, with: " ")
        t = replace(dashTagStripRegex, in: t, with: " ")
        t = replace(bracketTagStripRegex, in: t, with: " ")
        t = replace(trailingFeatStripRegex, in: t, with: " ")
        return words(t).joined(separator: " ")
    }

    public static func foldText(_ text: String) -> String {
        let nfkd = text.decomposedStringWithCompatibilityMapping
        let noMarks = replace(combiningMarksRegex, in: nfkd, with: "")
        return noMarks
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func titleSimilarity(_ a: String, _ b: String) -> Float {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        let f1 = tokenF1(a, b)
        let dice = bigramDice(a, b)
        let edit = levenshteinSimilarity(a, b)
        let containment: Float
        if a.count >= 4 && b.count >= 4 && (a.contains(b) || b.contains(a)) {
            containment = Float(min(a.count, b.count)) / Float(max(a.count, b.count)) * 0.94
        } else {
            containment = 0
        }
        return max(max(0.55 * f1 + 0.25 * dice + 0.20 * edit, containment), 0.7 * dice + 0.3 * edit)
    }

    public static func artistSimilarity(_ queryArtists: [String], _ candidateArtists: [String]) -> Float {
        guard !queryArtists.isEmpty, !candidateArtists.isEmpty else { return 0 }
        let leadQ = queryArtists[0]
        let bestLead = candidateArtists.map { singleArtistSimilarity(leadQ, $0) }.max() ?? 0
        if queryArtists.count == 1 { return bestLead }
        let others = queryArtists.dropFirst().map { qa in
            candidateArtists.map { singleArtistSimilarity(qa, $0) }.max() ?? 0
        }
        let avgOthers = others.reduce(0, +) / Float(others.count)
        return min(1.0, max(0.0, 0.72 * bestLead + 0.28 * avgOthers))
    }

    private static func singleArtistSimilarity(_ a: String, _ b: String) -> Float {
        let wa = words(foldText(a))
        let wb = words(foldText(b))
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        let joinedA = wa.joined(separator: " ")
        let joinedB = wb.joined(separator: " ")
        if joinedA == joinedB { return 1 }
        let setA = Set(wa)
        let setB = Set(wb)
        let overlap = setA.intersection(setB).count
        let recallA = Float(overlap) / Float(setA.count)
        let recallB = Float(overlap) / Float(setB.count)
        let f1 = (recallA + recallB == 0) ? 0 : (2 * recallA * recallB / (recallA + recallB))
        let edit = levenshteinSimilarity(joinedA, joinedB)
        return max(f1, edit * 0.92)
    }

    private static func extractArtists(rawArtists: [String], rawTitle: String) -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        func addPart(_ part: String) {
            let norm = words(part).joined(separator: " ")
            if !norm.isEmpty && seen.insert(norm).inserted {
                ordered.append(norm)
            }
        }

        for a in rawArtists {
            let cleaned = replace(topicSuffixRegex, in: foldText(a), with: "")
            for part in split(cleaned, by: artistSplitRegex) {
                addPart(part)
            }
        }
        let foldedTitle = foldText(rawTitle)
        let nsRange = NSRange(foldedTitle.startIndex..., in: foldedTitle)
        for match in featExtractRegex.matches(in: foldedTitle, range: nsRange) {
            let g1 = match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: foldedTitle).map { String(foldedTitle[$0]) } ?? ""
                : ""
            let g2 = match.range(at: 2).location != NSNotFound
                ? Range(match.range(at: 2), in: foldedTitle).map { String(foldedTitle[$0]) } ?? ""
                : ""
            let featured = g1.trimmingCharacters(in: .whitespaces).isEmpty ? g2 : g1
            for part in split(featured, by: artistSplitRegex) {
                addPart(part)
            }
        }
        return ordered
    }

    private static func durationScore(wantMs: Int64?, haveMs: Int64?) -> Float {
        guard let wantMs, let haveMs, wantMs > 0, haveMs > 0 else { return 0.65 }
        let diffSec = Double(abs(wantMs - haveMs)) / 1000.0
        if diffSec <= 2.5 { return 1.0 }
        if diffSec >= 25.0 { return 0.0 }
        let shifted = diffSec - 2.5
        return Float(exp(-(shifted * shifted) / (2.0 * 7.5 * 7.5)))
    }

    private static func albumBonus(wantAlbum: String?, haveAlbum: String?) -> Float {
        guard let wantAlbum = wantAlbum?.trimmingCharacters(in: .whitespacesAndNewlines), !wantAlbum.isEmpty,
              let haveAlbum = haveAlbum?.trimmingCharacters(in: .whitespacesAndNewlines), !haveAlbum.isEmpty
        else {
            return 0.5
        }
        let a = core(wantAlbum)
        let b = core(haveAlbum)
        if a.isEmpty || b.isEmpty { return 0.5 }
        return titleSimilarity(a, b)
    }

    private static func words(_ text: String) -> [String] {
        split(text, by: nonWordSplitRegex).filter { !$0.isEmpty && !stopWords.contains($0) }
    }

    private static func tokenF1(_ a: String, _ b: String) -> Float {
        let wa = Set(a.split(separator: " ").map(String.init))
        let wb = Set(b.split(separator: " ").map(String.init))
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        let shared = Float(wa.intersection(wb).count)
        return (2.0 * shared) / Float(wa.count + wb.count)
    }

    private static func bigramDice(_ a: String, _ b: String) -> Float {
        let ca = Array(a.replacingOccurrences(of: " ", with: ""))
        let cb = Array(b.replacingOccurrences(of: " ", with: ""))
        if ca.count < 2 || cb.count < 2 {
            return ca == cb ? 1.0 : 0.0
        }
        var ba: [String: Int] = [:]
        for i in 0..<(ca.count - 1) {
            let g = String([ca[i], ca[i + 1]])
            ba[g, default: 0] += 1
        }
        var shared = 0
        var totalB = 0
        for i in 0..<(cb.count - 1) {
            let g = String([cb[i], cb[i + 1]])
            totalB += 1
            if let left = ba[g], left > 0 {
                shared += 1
                ba[g] = left - 1
            }
        }
        let totalA = ca.count - 1
        return Float(2 * shared) / Float(totalA + totalB)
    }

    private static func levenshteinSimilarity(_ a: String, _ b: String) -> Float {
        let sa = Array(a)
        let sb = Array(b)
        let maxLen = max(sa.count, sb.count)
        if maxLen == 0 { return 1.0 }
        if maxLen > 120 { return 0.0 }
        var prev = Array(0...sb.count)
        var curr = Array(repeating: 0, count: sb.count + 1)
        for i in 1...sa.count {
            curr[0] = i
            let ca = sa[i - 1]
            for j in 1...sb.count {
                let cost = (ca == sb[j - 1]) ? 0 : 1
                curr[j] = min(min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return min(1.0, max(0.0, 1.0 - Float(prev[sb.count]) / Float(maxLen)))
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func split(_ text: String, by regex: NSRegularExpression) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        if matches.isEmpty { return [text] }
        var parts: [String] = []
        var cursor = text.startIndex
        for m in matches {
            if let r = Range(m.range, in: text) {
                parts.append(String(text[cursor..<r.lowerBound]))
                cursor = r.upperBound
            }
        }
        parts.append(String(text[cursor...]))
        return parts
    }
}

/// Confidence scorer for Qobuz catalog candidates (adapted from YumaPlayer `QobuzCandidateMatcher.kt`).
public enum QobuzCandidateMatcher {
    public static let minConfidence: Float = 0.50

    private static let parensRegex = try! NSRegularExpression(pattern: #"\([^)]*\)"#, options: [])
    private static let bracketsRegex = try! NSRegularExpression(pattern: #"\[[^\]]*\]"#, options: [])
    private static let featRegex = try! NSRegularExpression(pattern: #"(?i)\b(feat\.?|ft\.?|featuring)\b.*"#, options: [])
    private static let apostropheRegex = try! NSRegularExpression(pattern: #"['’`]"#, options: [])
    private static let keepAlphaNumSymRegex = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}\p{S}\s]"#, options: [])
    private static let multiSpaceRegex = try! NSRegularExpression(pattern: #"\s+"#, options: [])

    public static func confidence(
        query: TrackQuery,
        candTitle: String,
        candArtist: String,
        candIsrc: String?,
        candDurationSec: Int,
        candStreamable: Bool
    ) -> Float {
        guard candStreamable else { return 0 }

        if let queryIsrc = query.isrc?.trimmingCharacters(in: .whitespacesAndNewlines), !queryIsrc.isEmpty,
           let candidateIsrc = candIsrc?.trimmingCharacters(in: .whitespacesAndNewlines), !candidateIsrc.isEmpty,
           queryIsrc.caseInsensitiveCompare(candidateIsrc) == .orderedSame {
            return 0.95
        }

        let titleSim = jaccard(normalize(query.title), normalize(candTitle))
        let artistSim = artistSimilarity(normalize(query.artist), normalize(candArtist))

        let durationFactor: Float = {
            guard let queryMs = query.durationMs, queryMs > 0, candDurationSec > 0 else { return 1.0 }
            let candidateMs = Int64(candDurationSec) * 1000
            let drift = Double(abs(queryMs - candidateMs)) / Double(queryMs)
            if drift < 0.05 { return 1.0 }
            if drift < 0.10 { return 0.85 }
            if drift < 0.20 { return 0.60 }
            return 0.30
        }()

        return titleSim * artistSim * durationFactor
    }

    public static func normalize(_ s: String) -> String {
        var text = s.lowercased()
        text = replace(parensRegex, in: text, with: " ")
        text = replace(bracketsRegex, in: text, with: " ")
        text = replace(featRegex, in: text, with: " ")
        text = replace(apostropheRegex, in: text, with: "")
        text = replace(keepAlphaNumSymRegex, in: text, with: " ")
        text = replace(multiSpaceRegex, in: text, with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func jaccard(_ a: String, _ b: String) -> Float {
        let setA = Set(a.split(separator: " ").map(String.init))
        let setB = Set(b.split(separator: " ").map(String.init))
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }
        let inter = Float(setA.intersection(setB).count)
        let union = Float(setA.union(setB).count)
        return inter / union
    }

    public static func artistSimilarity(_ a: String, _ b: String) -> Float {
        let setA = Set(a.split(separator: " ").map(String.init))
        let setB = Set(b.split(separator: " ").map(String.init))
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }

        let inter = setA.intersection(setB)
        let union = setA.union(setB)
        let jaccardScore = Float(inter.count) / Float(union.count)

        let smallerSize = min(setA.count, setB.count)
        let smallerFullyCovered = inter.count == smallerSize
        let hasDistinctiveOverlap = inter.contains { token in
            token.count > 3 || token.contains { ch in !ch.isLetter && !ch.isNumber }
        }

        let coverageScore: Float = (smallerFullyCovered && hasDistinctiveOverlap) ? 1.0 : 0.0
        return max(jaccardScore, coverageScore)
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
