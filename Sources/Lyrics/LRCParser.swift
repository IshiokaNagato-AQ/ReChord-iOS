// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// TTML parser adapted from dabestakoh/ReChord (GPL-3.0):
//   - shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/lyrics/TtmlLyrics.kt

import Foundation

/// Pure parsers for Standard LRC, Enhanced LRC (`<mm:ss.xx>`), NetEase YRC, BetterLyrics TTML,
/// and plain-text lyrics.
public enum LRCParser {

    // MARK: - Standard & Enhanced LRC

    /// Parses standard `[mm:ss.xx]`, multi-timestamp lines, `[offset:]`, and enhanced `<mm:ss.xx>` word tags.
    public static func parseLRC(_ raw: String, provider: String) -> LyricsDocument? {
        let normalizedNewlines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalizedNewlines.components(separatedBy: "\n")

        var offsetSeconds: Double = 0
        var parsedEntries: [(start: Double, text: String, words: [LyricsWord], agent: String?)] = []
        var emptyEndTimestamps: [Double] = []
        var hasAnyWordTimings = false

        let lineTagPattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        let offsetTagPattern = #"^\[offset:\s*([+-]?\d+)\s*\]$"#
        let metadataTagPattern = #"^\[[a-zA-Z]{2,}:.*\]$"#
        let voicePrefixPattern = #"^(v\d+)\s*:\s*(.+)$"#

        guard let lineTagRegex = try? NSRegularExpression(pattern: lineTagPattern),
              let offsetRegex = try? NSRegularExpression(pattern: offsetTagPattern, options: [.caseInsensitive]),
              let metadataRegex = try? NSRegularExpression(pattern: metadataTagPattern),
              let voicePrefixRegex = try? NSRegularExpression(pattern: voicePrefixPattern, options: [.caseInsensitive])
        else {
            return parsePlain(raw, provider: provider)
        }

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let fullNSRange = NSRange(trimmed.startIndex..., in: trimmed)
            if let offsetMatch = offsetRegex.firstMatch(in: trimmed, range: fullNSRange),
               let msRange = Range(offsetMatch.range(at: 1), in: trimmed),
               let ms = Double(trimmed[msRange]) {
                offsetSeconds = ms / 1000.0
                continue
            }

            let matches = lineTagRegex.matches(in: trimmed, range: fullNSRange)
            if matches.isEmpty {
                // Skip non-timestamp LRC metadata tags like [ar:...], [ti:...], [al:...]
                if metadataRegex.firstMatch(in: trimmed, range: fullNSRange) != nil {
                    continue
                }
                continue
            }

            // Collect all timestamps on this line (supports multi-timestamp chorus lines)
            var timestamps: [Double] = []
            var lastMatchEnd = trimmed.startIndex
            for match in matches {
                if let ts = extractTimestamp(from: trimmed, match: match) {
                    timestamps.append(ts)
                }
                if let range = Range(match.range, in: trimmed), range.upperBound > lastMatchEnd {
                    lastMatchEnd = range.upperBound
                }
            }

            var bodyRaw = String(trimmed[lastMatchEnd...]).trimmingCharacters(in: .whitespaces)
            guard !bodyRaw.isEmpty else {
                // Preserve blank timestamp markers (e.g. `[01:15.20]`) as explicit end-of-line caps
                // so mid-song instrumental interludes can trigger without guessing fake end times.
                emptyEndTimestamps.append(contentsOf: timestamps)
                continue
            }

            var lineAgent: String?
            let bodyNSRange = NSRange(bodyRaw.startIndex..., in: bodyRaw)
            if let voiceMatch = voicePrefixRegex.firstMatch(in: bodyRaw, range: bodyNSRange),
               let agentRange = Range(voiceMatch.range(at: 1), in: bodyRaw),
               let remainderRange = Range(voiceMatch.range(at: 2), in: bodyRaw) {
                lineAgent = String(bodyRaw[agentRange]).lowercased()
                bodyRaw = String(bodyRaw[remainderRange]).trimmingCharacters(in: .whitespaces)
            }

            let (cleanText, words) = parseEnhancedWords(from: bodyRaw, fallbackStart: timestamps.first ?? 0)
            guard !cleanText.isEmpty else { continue }

            if !words.isEmpty {
                hasAnyWordTimings = true
            }

            for ts in timestamps {
                let shiftedWords: [LyricsWord]
                if !words.isEmpty, let firstTs = timestamps.first, abs(ts - firstTs) > 0.001 {
                    let delta = ts - firstTs
                    shiftedWords = words.map {
                        LyricsWord(id: $0.id, startTime: $0.startTime + delta, endTime: $0.endTime + delta, text: $0.text)
                    }
                } else {
                    shiftedWords = words
                }
                parsedEntries.append((start: ts, text: cleanText, words: shiftedWords, agent: lineAgent))
            }
        }

        guard !parsedEntries.isEmpty else {
            return parsePlain(raw, provider: provider)
        }

        parsedEntries.sort { $0.start < $1.start }
        emptyEndTimestamps.sort()

        var lines: [LyricsLine] = []
        lines.reserveCapacity(parsedEntries.count)
        for (idx, entry) in parsedEntries.enumerated() {
            let nextStart = (idx + 1 < parsedEntries.count) ? parsedEntries[idx + 1].start : nil
            let explicitEmptyCap = emptyEndTimestamps.first { ts in
                ts > entry.start && (nextStart == nil || ts < nextStart!)
            }
            let upperBound = explicitEmptyCap ?? nextStart
            let finalizedWords: [LyricsWord]
            if !entry.words.isEmpty {
                var updated: [LyricsWord] = []
                updated.reserveCapacity(entry.words.count)
                for (wIdx, word) in entry.words.enumerated() {
                    let end: Double
                    if wIdx + 1 < entry.words.count {
                        end = max(word.startTime, entry.words[wIdx + 1].startTime)
                    } else if let upperBound, upperBound > word.startTime {
                        end = upperBound
                    } else {
                        end = word.startTime + 0.8
                    }
                    updated.append(LyricsWord(id: wIdx, startTime: word.startTime, endTime: end, text: word.text))
                }
                finalizedWords = updated
            } else {
                finalizedWords = []
            }

            let lineEnd = finalizedWords.last?.endTime ?? upperBound
            lines.append(LyricsLine(
                id: idx,
                startTime: entry.start,
                endTime: lineEnd,
                text: entry.text,
                words: finalizedWords,
                isBackingVocal: false,
                agent: entry.agent
            ))
        }

        return LyricsDocument(
            provider: provider,
            syncMode: hasAnyWordTimings ? .wordSynced : .lineSynced,
            lines: applyDuetAlignment(to: lines),
            offsetSeconds: offsetSeconds
        )
    }

    // MARK: - NetEase YRC Word-Synced Parser

    /// Parses NetEase `yrc` format: `[lineStartMs,lineDurMs](wordStartMs,wordDurMs,0)text...`
    public static func parseYRC(_ raw: String, provider: String = "NetEase") -> LyricsDocument? {
        let normalizedNewlines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalizedNewlines.components(separatedBy: "\n")

        let lineHeaderPattern = #"^\[(\d+),(\d+)\](.+)$"#
        let wordPattern = #"\((\d+),(\d+),\d+\)([^\(]*)"#

        guard let lineRegex = try? NSRegularExpression(pattern: lineHeaderPattern),
              let wordRegex = try? NSRegularExpression(pattern: wordPattern)
        else {
            return nil
        }

        var lines: [LyricsLine] = []
        var anyWords = false

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("{") else { continue }

            let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
            guard let headerMatch = lineRegex.firstMatch(in: trimmed, range: nsRange),
                  let startRange = Range(headerMatch.range(at: 1), in: trimmed),
                  let durRange = Range(headerMatch.range(at: 2), in: trimmed),
                  let bodyRange = Range(headerMatch.range(at: 3), in: trimmed),
                  let startMs = Double(trimmed[startRange]),
                  let durMs = Double(trimmed[durRange])
            else {
                continue
            }

            let body = String(trimmed[bodyRange])
            let bodyNSRange = NSRange(body.startIndex..., in: body)
            let wordMatches = wordRegex.matches(in: body, range: bodyNSRange)

            var words: [LyricsWord] = []
            var fullText = ""
            for (wIdx, match) in wordMatches.enumerated() {
                guard let wStartRange = Range(match.range(at: 1), in: body),
                      let wDurRange = Range(match.range(at: 2), in: body),
                      let wTextRange = Range(match.range(at: 3), in: body),
                      let wStartMs = Double(body[wStartRange]),
                      let wDurMs = Double(body[wDurRange])
                else {
                    continue
                }
                let piece = String(body[wTextRange])
                fullText += piece
                if !piece.isEmpty {
                    let s = wStartMs / 1000.0
                    let e = (wStartMs + max(0, wDurMs)) / 1000.0
                    words.append(LyricsWord(id: wIdx, startTime: s, endTime: e, text: piece))
                }
            }

            let cleanText = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanText.isEmpty else { continue }
            if !words.isEmpty { anyWords = true }

            let startSec = startMs / 1000.0
            let endSec = (startMs + max(0, durMs)) / 1000.0
            lines.append(LyricsLine(
                id: lines.count,
                startTime: startSec,
                endTime: endSec,
                text: cleanText,
                words: words,
                isBackingVocal: false
            ))
        }

        guard !lines.isEmpty else { return nil }
        lines.sort { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
        let reindexed = lines.enumerated().map { idx, line in
            LyricsLine(
                id: idx,
                startTime: line.startTime,
                endTime: line.endTime,
                text: line.text,
                words: line.words,
                isBackingVocal: line.isBackingVocal
            )
        }
        return LyricsDocument(
            provider: provider,
            syncMode: anyWords ? .wordSynced : .lineSynced,
            lines: reindexed
        )
    }

    // MARK: - BetterLyrics TTML Parser

    /// Parses TTML XML (`<p begin="..." end="...">` + nested word `<span>`s and `x-bg` backing vocals).
    public static func parseTTML(_ xml: String, provider: String = "BetterLyrics") -> LyricsDocument? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let delegate = TTMLXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), !delegate.lines.isEmpty else { return nil }

        let hasWordTimings = delegate.lines.contains { !$0.words.isEmpty }
        let hasLineTimings = delegate.lines.contains { $0.startTime != nil }
        let mode: LyricsSyncMode = hasWordTimings ? .wordSynced : (hasLineTimings ? .lineSynced : .plain)

        let sorted: [LyricsLine]
        if mode.isSynced {
            sorted = delegate.lines.sorted { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
        } else {
            sorted = delegate.lines
        }

        let reindexed = sorted.enumerated().map { idx, line in
            LyricsLine(
                id: idx,
                startTime: line.startTime,
                endTime: line.endTime,
                text: line.text,
                words: line.words,
                isBackground: line.isBackground,
                agent: line.agent
            )
        }
        return LyricsDocument(provider: provider, syncMode: mode, lines: applyDuetAlignment(to: reindexed))
    }

    // MARK: - Duet / Multi-Voice Alignment

    /// Resolves left vs right (opposite) duet alignment from TTML `ttm:agent` or LRC `v1:`/`v2:` tags.
    /// Solo songs (0 or 1 distinct non-group vocalist) stay left-aligned; duet songs align the secondary
    /// vocalist (`v2` or non-primary solo agents) to the trailing edge while keeping group/chorus (`v1000`) leading.
    public static func applyDuetAlignment(to lines: [LyricsLine]) -> [LyricsLine] {
        let groupMarkers: Set<String> = ["v1000", "v2000", "all", "both", "chorus", "group"]

        var orderedSoloAgents: [String] = []
        for line in lines {
            guard let raw = line.agent?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !raw.isEmpty,
                  !groupMarkers.contains(raw)
            else { continue }
            if !orderedSoloAgents.contains(raw) {
                orderedSoloAgents.append(raw)
            }
        }

        guard orderedSoloAgents.count >= 2 else { return lines }

        // Prefer "v1" as primary (leading) vocalist when present; otherwise first seen agent.
        let primaryAgent = orderedSoloAgents.contains("v1") ? "v1" : orderedSoloAgents[0]
        var oppositeAgents: Set<String> = []
        var nonPrimaryIndex = 0
        for agent in orderedSoloAgents where agent != primaryAgent {
            if agent == "v2" || nonPrimaryIndex % 2 == 0 {
                oppositeAgents.insert(agent)
            }
            nonPrimaryIndex += 1
        }

        return lines.map { line in
            let normalized = line.agent?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let isOpposite = !normalized.isEmpty && oppositeAgents.contains(normalized)
            return LyricsLine(
                id: line.id,
                startTime: line.startTime,
                endTime: line.endTime,
                text: line.text,
                words: line.words,
                isBackground: line.isBackground,
                agent: line.agent,
                isOppositeAligned: isOpposite
            )
        }
    }

    // MARK: - Plain Text Fallback

    public static func parsePlain(_ raw: String, provider: String) -> LyricsDocument? {
        let normalizedNewlines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalizedNewlines.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        // Trim leading/trailing blank lines while preserving internal stanza breaks cleanly.
        var lines: [LyricsLine] = []
        for text in rawLines where !text.isEmpty {
            lines.append(LyricsLine(id: lines.count, startTime: nil, endTime: nil, text: text))
        }
        guard !lines.isEmpty else { return nil }
        return LyricsDocument(provider: provider, syncMode: .plain, lines: lines)
    }

    // MARK: - Timestamp Helpers

    fileprivate static func parseTTMLTimestamp(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasSuffix("ms"), let ms = Double(trimmed.dropLast(2)) {
            return max(0, ms / 1000.0)
        }
        if trimmed.hasSuffix("s"), let secs = Double(trimmed.dropLast()) {
            return max(0, secs)
        }
        let parts = trimmed.split(separator: ":")
        if parts.count == 3,
           let h = Double(parts[0]),
           let m = Double(parts[1]),
           let s = Double(parts[2]) {
            return max(0, h * 3600 + m * 60 + s)
        }
        if parts.count == 2,
           let m = Double(parts[0]),
           let s = Double(parts[1]) {
            return max(0, m * 60 + s)
        }
        if let secs = Double(trimmed) {
            return max(0, secs)
        }
        return nil
    }

    private static func extractTimestamp(from text: String, match: NSTextCheckingResult) -> Double? {
        guard let minRange = Range(match.range(at: 1), in: text),
              let secRange = Range(match.range(at: 2), in: text),
              let minutes = Double(text[minRange]),
              let seconds = Double(text[secRange])
        else {
            return nil
        }

        var fraction: Double = 0
        if match.range(at: 3).location != NSNotFound,
           let fracRange = Range(match.range(at: 3), in: text) {
            let fracStr = String(text[fracRange])
            if let fracVal = Double(fracStr) {
                switch fracStr.count {
                case 1: fraction = fracVal / 10.0
                case 2: fraction = fracVal / 100.0
                default: fraction = fracVal / 1000.0
                }
            }
        }
        return max(0, minutes * 60.0 + seconds + fraction)
    }

    private static func parseEnhancedWords(from body: String, fallbackStart: Double) -> (String, [LyricsWord]) {
        let wordTagPattern = #"<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>"#
        guard let regex = try? NSRegularExpression(pattern: wordTagPattern) else {
            return (body, [])
        }
        let nsRange = NSRange(body.startIndex..., in: body)
        let matches = regex.matches(in: body, range: nsRange)
        guard !matches.isEmpty else {
            return (body, [])
        }

        var words: [LyricsWord] = []
        var rebuilt = ""

        // Capture any prefix text before the first <mm:ss.xx> tag
        if let firstRange = Range(matches[0].range, in: body), firstRange.lowerBound > body.startIndex {
            let prefix = String(body[..<firstRange.lowerBound])
            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                words.append(LyricsWord(id: 0, startTime: fallbackStart, endTime: fallbackStart, text: prefix))
                rebuilt += prefix
            }
        }

        for (index, match) in matches.enumerated() {
            guard let tagRange = Range(match.range, in: body),
                  let start = extractTimestamp(from: body, match: match)
            else {
                continue
            }
            let textStart = tagRange.upperBound
            let textEnd: String.Index
            if index + 1 < matches.count, let nextRange = Range(matches[index + 1].range, in: body) {
                textEnd = nextRange.lowerBound
            } else {
                textEnd = body.endIndex
            }
            let segment = String(body[textStart..<textEnd])
            if !segment.isEmpty {
                words.append(LyricsWord(id: words.count, startTime: start, endTime: start, text: segment))
                rebuilt += segment
            }
        }

        return (rebuilt.trimmingCharacters(in: .whitespacesAndNewlines), words)
    }
}

private final class TTMLXMLParserDelegate: NSObject, XMLParserDelegate {
    var lines: [LyricsLine] = []

    private final class TTMLNode {
        enum Kind {
            case element(role: String, begin: Double?, end: Double?)
            case text(String)
        }

        let kind: Kind
        var children: [TTMLNode] = []

        init(kind: Kind) {
            self.kind = kind
        }

        var hasTimedChild: Bool {
            for child in children {
                if case let .element(role, begin, _) = child.kind {
                    if TTMLXMLParserDelegate.skippedRoles.contains(role) { continue }
                    if begin != nil || child.hasTimedChild {
                        return true
                    }
                }
            }
            return false
        }

        func plainText() -> String {
            switch kind {
            case .text(let s):
                return s
            case .element(let role, _, _):
                if TTMLXMLParserDelegate.skippedRoles.contains(role) {
                    return ""
                }
                return children.map { $0.plainText() }.joined()
            }
        }
    }

    private enum TTMLPiece {
        case text(String)
        case timed(text: String, start: Double, end: Double)
    }

    private struct BackgroundSegment {
        var start: Double?
        var end: Double?
        var pieces: [TTMLPiece]
    }

    /// Roles that carry alternate renderings (translations / romanizations) rather than sung words.
    private static let skippedRoles: Set<String> = ["x-translation", "x-roman"]

    private var inParagraph = false
    private var paragraphStart: Double?
    private var paragraphEnd: Double?
    private var paragraphIsBG = false
    private var paragraphAgent: String?
    private var elementStack: [TTMLNode] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "p" {
            inParagraph = true
            paragraphStart = LRCParser.parseTTMLTimestamp(attributeDict["begin"])
            paragraphEnd = LRCParser.parseTTMLTimestamp(attributeDict["end"])
            let role = Self.attributeValue(in: attributeDict, qualified: "ttm:role").lowercased()
            paragraphIsBG = role == "x-bg"
            let rawAgent = Self.attributeValue(in: attributeDict, qualified: "ttm:agent")
            paragraphAgent = rawAgent.isEmpty ? nil : rawAgent
            elementStack = [TTMLNode(kind: .element(role: role, begin: paragraphStart, end: paragraphEnd))]
        } else if inParagraph {
            if local == "br" {
                appendText(" ")
                elementStack.append(TTMLNode(kind: .element(role: "", begin: nil, end: nil)))
                return
            }
            let role = Self.attributeValue(in: attributeDict, qualified: "ttm:role").lowercased()
            let begin = LRCParser.parseTTMLTimestamp(attributeDict["begin"])
            let end = LRCParser.parseTTMLTimestamp(attributeDict["end"])
            let node = TTMLNode(kind: .element(role: role, begin: begin, end: end))
            elementStack.last?.children.append(node)
            elementStack.append(node)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph, !string.isEmpty else { return }
        appendText(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard inParagraph else { return }
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "p" {
            inParagraph = false
            guard let root = elementStack.first else {
                elementStack.removeAll()
                return
            }
            elementStack.removeAll()

            var leadPieces: [TTMLPiece] = []
            var bgSegments: [BackgroundSegment] = []

            if paragraphIsBG {
                Self.collectPlain(children: root.children, into: &leadPieces)
            } else {
                Self.collect(children: root.children, into: &leadPieces, bgSegments: &bgSegments)
            }

            let (rawMainText, rawMainWords) = Self.buildTextAndWords(from: leadPieces)
            let (cleanedMain, cleanedWords): (String, [LyricsWord]) = paragraphIsBG
                ? Self.stripOuterParentheses(text: rawMainText, words: rawMainWords)
                : (Self.normalizeSpaces(rawMainText), rawMainWords)

            if !cleanedMain.isEmpty {
                let start = paragraphStart ?? cleanedWords.first?.startTime
                let end = paragraphEnd ?? cleanedWords.last?.endTime
                lines.append(LyricsLine(
                    id: lines.count,
                    startTime: start,
                    endTime: end,
                    text: cleanedMain,
                    words: cleanedWords,
                    isBackground: paragraphIsBG,
                    agent: paragraphAgent
                ))
            }

            for seg in bgSegments {
                let (rawBGText, rawBGWords) = Self.buildTextAndWords(from: seg.pieces)
                let (cleanBG, cleanBGWords) = Self.stripOuterParentheses(text: rawBGText, words: rawBGWords)
                if !cleanBG.isEmpty {
                    let start = seg.start ?? cleanBGWords.first?.startTime ?? paragraphStart
                    let end = seg.end ?? cleanBGWords.last?.endTime ?? paragraphEnd
                    lines.append(LyricsLine(
                        id: lines.count,
                        startTime: start,
                        endTime: end,
                        text: cleanBG,
                        words: cleanBGWords,
                        isBackground: true,
                        agent: paragraphAgent
                    ))
                }
            }
        } else if elementStack.count > 1 {
            elementStack.removeLast()
        }
    }

    private func appendText(_ string: String) {
        guard let current = elementStack.last else { return }
        if let last = current.children.last, case .text(let existing) = last.kind {
            current.children[current.children.count - 1] = TTMLNode(kind: .text(existing + string))
        } else {
            current.children.append(TTMLNode(kind: .text(string)))
        }
    }

    private static func attributeValue(in dict: [String: String], qualified: String) -> String {
        if let exact = dict[qualified]?.trimmingCharacters(in: .whitespacesAndNewlines), !exact.isEmpty {
            return exact
        }
        let local = qualified.components(separatedBy: ":").last ?? qualified
        if let plain = dict[local]?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return plain
        }
        let suffix = ":\(local)"
        for (key, value) in dict where key.hasSuffix(suffix) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    private static func collect(
        children: [TTMLNode],
        into out: inout [TTMLPiece],
        bgSegments: inout [BackgroundSegment]
    ) {
        for child in children {
            switch child.kind {
            case .text(let s):
                if !s.isEmpty {
                    out.append(.text(s))
                }
            case .element(let role, let begin, let end):
                if skippedRoles.contains(role) {
                    continue
                }
                if role == "x-bg" {
                    var bgPieces: [TTMLPiece] = []
                    if let begin, !child.hasTimedChild {
                        let raw = child.plainText()
                        if !raw.isEmpty {
                            bgPieces.append(.timed(text: raw, start: begin, end: max(begin, end ?? begin)))
                        }
                    } else {
                        collectPlain(children: child.children, into: &bgPieces)
                    }
                    if !bgPieces.isEmpty {
                        bgSegments.append(BackgroundSegment(start: begin, end: end, pieces: bgPieces))
                    }
                } else if let begin, !child.hasTimedChild {
                    let raw = child.plainText()
                    if !raw.isEmpty {
                        out.append(.timed(text: raw, start: begin, end: max(begin, end ?? begin)))
                    }
                } else {
                    collect(children: child.children, into: &out, bgSegments: &bgSegments)
                }
            }
        }
    }

    private static func collectPlain(children: [TTMLNode], into out: inout [TTMLPiece]) {
        for child in children {
            switch child.kind {
            case .text(let s):
                if !s.isEmpty {
                    out.append(.text(s))
                }
            case .element(let role, let begin, let end):
                if skippedRoles.contains(role) {
                    continue
                }
                if let begin, !child.hasTimedChild {
                    let raw = child.plainText()
                    if !raw.isEmpty {
                        out.append(.timed(text: raw, start: begin, end: max(begin, end ?? begin)))
                    }
                } else {
                    collectPlain(children: child.children, into: &out)
                }
            }
        }
    }

    /// Reconstructs display text and word/syllable spans from flattened TTML pieces.
    /// Whitespace between `<span>` elements (or inside a span edge) inserts a single trailing space
    /// on the preceding `LyricsWord`, while adjacent syllable spans without separating whitespace
    /// stay joined seamlessly (e.g. `<span>Dis</span><span>appointed</span> <span>peo</span><span>ple</span>`).
    private static func buildTextAndWords(from pieces: [TTMLPiece]) -> (String, [LyricsWord]) {
        let hasTimed = pieces.contains {
            if case .timed = $0 { return true }
            return false
        }

        guard hasTimed else {
            let combined = pieces.reduce(into: "") { acc, piece in
                if case .text(let s) = piece { acc += s }
            }
            return (normalizeSpaces(combined), [])
        }

        var words: [LyricsWord] = []
        var pendingSpace = false
        var pendingPrefix = ""
        var pendingPrefixNeedsSpace = false

        func appendSpaceToLastWord() {
            guard let last = words.last, !last.text.hasSuffix(" ") else { return }
            words[words.count - 1] = LyricsWord(
                id: last.id,
                startTime: last.startTime,
                endTime: last.endTime,
                text: last.text + " "
            )
        }

        for piece in pieces {
            switch piece {
            case .text(let raw):
                let hasLeadingWS = raw.first?.isWhitespace == true
                let hasTrailingWS = raw.last?.isWhitespace == true
                let core = normalizeSpaces(raw)
                if core.isEmpty {
                    if !words.isEmpty {
                        pendingSpace = true
                    } else if !pendingPrefix.isEmpty {
                        pendingPrefixNeedsSpace = true
                    }
                } else if words.isEmpty {
                    if !pendingPrefix.isEmpty && (pendingPrefixNeedsSpace || hasLeadingWS) {
                        pendingPrefix += " "
                    }
                    pendingPrefix += core
                    pendingPrefixNeedsSpace = hasTrailingWS
                } else {
                    let sep = (pendingSpace || hasLeadingWS) ? " " : ""
                    let last = words[words.count - 1]
                    words[words.count - 1] = LyricsWord(
                        id: last.id,
                        startTime: last.startTime,
                        endTime: last.endTime,
                        text: last.text + sep + core
                    )
                    pendingSpace = hasTrailingWS
                }

            case .timed(let raw, let start, let end):
                let hasLeadingWS = raw.first?.isWhitespace == true
                let hasTrailingWS = raw.last?.isWhitespace == true
                let core = normalizeSpaces(raw)
                if core.isEmpty {
                    if !words.isEmpty {
                        pendingSpace = true
                    } else if !pendingPrefix.isEmpty {
                        pendingPrefixNeedsSpace = true
                    }
                    continue
                }

                if !words.isEmpty && (pendingSpace || hasLeadingWS) {
                    appendSpaceToLastWord()
                }

                let wordText: String
                if !pendingPrefix.isEmpty {
                    let sep = (pendingPrefixNeedsSpace || hasLeadingWS) ? " " : ""
                    wordText = pendingPrefix + sep + core
                    pendingPrefix = ""
                    pendingPrefixNeedsSpace = false
                } else {
                    wordText = core
                }

                words.append(LyricsWord(id: words.count, startTime: start, endTime: end, text: wordText))
                pendingSpace = hasTrailingWS
            }
        }

        let joined = normalizeSpaces(words.map(\.text).joined())
        return (joined, words)
    }

    private static func normalizeSpaces(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes wrapping `(...)` or `（...）` commonly included by Apple Music TTML around `x-bg` spans.
    private static func stripOuterParentheses(text: String, words: [LyricsWord]) -> (String, [LyricsWord]) {
        var cleaned = normalizeSpaces(text)
        let hadASCIIParens = cleaned.hasPrefix("(") && cleaned.hasSuffix(")") && cleaned.count >= 2
        let hadFullwidthParens = cleaned.hasPrefix("（") && cleaned.hasSuffix("）") && cleaned.count >= 2
        if hadASCIIParens || hadFullwidthParens {
            cleaned = normalizeSpaces(String(cleaned.dropFirst().dropLast()))
        }

        guard !words.isEmpty, (hadASCIIParens || hadFullwidthParens) else {
            return (cleaned, words)
        }

        let openChar: Character = hadASCIIParens ? "(" : "（"
        let closeChar: Character = hadASCIIParens ? ")" : "）"
        var updatedWords = words

        if let firstIdx = updatedWords.firstIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
            var firstText = updatedWords[firstIdx].text
            if let openPos = firstText.firstIndex(of: openChar) {
                firstText.remove(at: openPos)
                while firstText.first?.isWhitespace == true {
                    firstText.removeFirst()
                }
                updatedWords[firstIdx] = LyricsWord(
                    id: updatedWords[firstIdx].id,
                    startTime: updatedWords[firstIdx].startTime,
                    endTime: updatedWords[firstIdx].endTime,
                    text: firstText
                )
            }
        }

        if let lastIdx = updatedWords.lastIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
            var lastText = updatedWords[lastIdx].text
            if let closePos = lastText.lastIndex(of: closeChar) {
                lastText.remove(at: closePos)
                while lastText.last?.isWhitespace == true {
                    lastText.removeLast()
                }
                updatedWords[lastIdx] = LyricsWord(
                    id: updatedWords[lastIdx].id,
                    startTime: updatedWords[lastIdx].startTime,
                    endTime: updatedWords[lastIdx].endTime,
                    text: lastText
                )
            }
        }

        let nonEmptyWords = updatedWords.compactMap { w -> LyricsWord? in
            w.text.isEmpty ? nil : w
        }.enumerated().map { idx, w in
            LyricsWord(id: idx, startTime: w.startTime, endTime: w.endTime, text: w.text)
        }

        return (cleaned, nonEmptyWords)
    }
}
