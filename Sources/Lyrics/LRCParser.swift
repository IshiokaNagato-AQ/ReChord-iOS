// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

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
            guard !bodyRaw.isEmpty else { continue }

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

        var lines: [LyricsLine] = []
        lines.reserveCapacity(parsedEntries.count)
        for (idx, entry) in parsedEntries.enumerated() {
            let nextStart = (idx + 1 < parsedEntries.count) ? parsedEntries[idx + 1].start : nil
            let finalizedWords: [LyricsWord]
            if !entry.words.isEmpty {
                var updated: [LyricsWord] = []
                updated.reserveCapacity(entry.words.count)
                for (wIdx, word) in entry.words.enumerated() {
                    let end: Double
                    if wIdx + 1 < entry.words.count {
                        end = max(word.startTime, entry.words[wIdx + 1].startTime)
                    } else if let nextStart, nextStart > word.startTime {
                        end = nextStart
                    } else {
                        end = word.startTime + 0.8
                    }
                    updated.append(LyricsWord(id: wIdx, startTime: word.startTime, endTime: end, text: word.text))
                }
                finalizedWords = updated
            } else {
                finalizedWords = []
            }

            let lineEnd = finalizedWords.last?.endTime ?? nextStart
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

    private struct BackgroundSegment {
        var start: Double?
        var end: Double?
        var text: String
        var words: [LyricsWord]
    }

    private var inParagraph = false
    private var paragraphStart: Double?
    private var paragraphEnd: Double?
    private var paragraphIsBG = false
    private var paragraphAgent: String?
    private var paragraphText = ""
    private var paragraphWords: [LyricsWord] = []

    private var bgDepth = 0
    private var activeBGStart: Double?
    private var activeBGEnd: Double?
    private var activeBGText = ""
    private var activeBGWords: [LyricsWord] = []
    private var completedBGSegments: [BackgroundSegment] = []

    private var currentWordStart: Double?
    private var currentWordEnd: Double?
    private var currentWordText = ""
    private var currentWordIsInBG = false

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
            let role = attributeDict["ttm:role"] ?? attributeDict["role"] ?? ""
            paragraphIsBG = role.lowercased() == "x-bg"
            let rawAgent = attributeDict["ttm:agent"] ?? attributeDict["agent"]
            let trimmedAgent = rawAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphAgent = (trimmedAgent?.isEmpty == false) ? trimmedAgent : nil
            paragraphText = ""
            paragraphWords = []
            bgDepth = 0
            activeBGStart = nil
            activeBGEnd = nil
            activeBGText = ""
            activeBGWords = []
            completedBGSegments = []
            currentWordStart = nil
            currentWordEnd = nil
            currentWordText = ""
            currentWordIsInBG = false
        } else if local == "span", inParagraph {
            let role = (attributeDict["ttm:role"] ?? attributeDict["role"] ?? "").lowercased()
            let begin = LRCParser.parseTTMLTimestamp(attributeDict["begin"])
            let end = LRCParser.parseTTMLTimestamp(attributeDict["end"])

            if role == "x-bg" && bgDepth == 0 {
                bgDepth = 1
                activeBGStart = begin
                activeBGEnd = end
                activeBGText = ""
                activeBGWords = []
                return
            }

            if bgDepth > 0 {
                bgDepth += 1
            }

            if let begin {
                currentWordStart = begin
                currentWordEnd = end ?? begin
                currentWordText = ""
                currentWordIsInBG = (bgDepth > 0)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph else { return }
        if currentWordStart != nil {
            currentWordText += string
        } else if bgDepth > 0 {
            activeBGText += string
        } else {
            paragraphText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "span", inParagraph {
            if let start = currentWordStart {
                let piece = currentWordText
                let end = max(start, currentWordEnd ?? start)
                if !piece.isEmpty {
                    if currentWordIsInBG {
                        activeBGWords.append(LyricsWord(id: activeBGWords.count, startTime: start, endTime: end, text: piece))
                        activeBGText += piece
                    } else {
                        paragraphWords.append(LyricsWord(id: paragraphWords.count, startTime: start, endTime: end, text: piece))
                        paragraphText += piece
                    }
                }
                currentWordStart = nil
                currentWordEnd = nil
                currentWordText = ""
                currentWordIsInBG = false
            }

            if bgDepth > 0 {
                bgDepth -= 1
                if bgDepth == 0 {
                    let (cleanBG, cleanWords) = Self.stripOuterParentheses(text: activeBGText, words: activeBGWords)
                    if !cleanBG.isEmpty {
                        completedBGSegments.append(BackgroundSegment(
                            start: activeBGStart ?? cleanWords.first?.startTime,
                            end: activeBGEnd ?? cleanWords.last?.endTime,
                            text: cleanBG,
                            words: cleanWords
                        ))
                    }
                    activeBGStart = nil
                    activeBGEnd = nil
                    activeBGText = ""
                    activeBGWords = []
                }
            }
        } else if local == "p", inParagraph {
            inParagraph = false

            let rawMainText = paragraphText
            let rawMainWords = paragraphWords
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

            for seg in completedBGSegments {
                let start = seg.start ?? paragraphStart
                let end = seg.end ?? paragraphEnd
                lines.append(LyricsLine(
                    id: lines.count,
                    startTime: start,
                    endTime: end,
                    text: seg.text,
                    words: seg.words,
                    isBackground: true,
                    agent: paragraphAgent
                ))
            }
        }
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
                updatedWords[lastIdx] = LyricsWord(
                    id: updatedWords[lastIdx].id,
                    startTime: updatedWords[lastIdx].startTime,
                    endTime: updatedWords[lastIdx].endTime,
                    text: lastText
                )
            }
        }

        let nonEmptyWords = updatedWords.enumerated().compactMap { _, w -> LyricsWord? in
            w.text.isEmpty ? nil : w
        }.enumerated().map { idx, w in
            LyricsWord(id: idx, startTime: w.startTime, endTime: w.endTime, text: w.text)
        }

        return (cleaned, nonEmptyWords)
    }
}
