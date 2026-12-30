// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CoreGraphics
import Foundation

// MARK: - Interpolated 60–120 Hz Playhead Clock

/// Pure value-type playhead extrapolator that turns `PlaybackController`'s 4 Hz ticks into
/// silky 60–120 Hz motion inside `ExpandedLyricsView` without touching audio engine timers.
public struct LyricsPlayheadClock: Equatable, Sendable {
    public static let maxForwardExtrapolationSeconds: Double = 0.6
    public static let seekSnapThresholdSeconds: Double = 0.35

    public let anchorPlaybackTime: Double
    public let anchorDate: Date
    public let isPlaying: Bool
    public let durationSeconds: Double

    public init(
        anchorPlaybackTime: Double = 0,
        anchorDate: Date = Date(),
        isPlaying: Bool = false,
        durationSeconds: Double = 0
    ) {
        self.anchorPlaybackTime = max(0, anchorPlaybackTime)
        self.anchorDate = anchorDate
        self.isPlaying = isPlaying
        self.durationSeconds = max(0, durationSeconds)
    }

    /// Extrapolates current playback position smoothly up to `maxForwardExtrapolationSeconds`.
    public func interpolatedTime(at now: Date) -> Double {
        guard isPlaying else { return anchorPlaybackTime }
        let elapsed = max(0, min(Self.maxForwardExtrapolationSeconds, now.timeIntervalSince(anchorDate)))
        let raw = max(0, anchorPlaybackTime + elapsed)
        if durationSeconds > 0 {
            return min(durationSeconds, raw)
        }
        return raw
    }

    /// Re-anchors the clock whenever playback state, tick position, or seek changes.
    public func synced(
        playbackTime: Double,
        isPlaying: Bool,
        durationSeconds: Double,
        now: Date = Date()
    ) -> LyricsPlayheadClock {
        let clampedTime = max(0, playbackTime)
        let clampedDuration = max(0, durationSeconds)
        let current = interpolatedTime(at: now)
        let didTickAdvance = abs(clampedTime - anchorPlaybackTime) > 0.001

        // Never reset `anchorDate` when both `isPlaying` and `playbackTime` are unchanged;
        // otherwise an audio stall > seekSnapThresholdSeconds would sawtooth-reset to 0..0.6 s.
        if isPlaying == self.isPlaying && !didTickAdvance {
            return LyricsPlayheadClock(
                anchorPlaybackTime: anchorPlaybackTime,
                anchorDate: anchorDate,
                isPlaying: isPlaying,
                durationSeconds: clampedDuration
            )
        }

        let didSeekOrJump = abs(clampedTime - current) > Self.seekSnapThresholdSeconds

        // Absorb tiny 15–40 ms negative timer arrival jitter during steady forward playback
        // so rapid syllables never step slightly backward on 4 Hz ticks.
        if isPlaying == self.isPlaying,
           isPlaying,
           !didSeekOrJump,
           clampedTime >= anchorPlaybackTime,
           current > clampedTime,
           (current - clampedTime) <= 0.04 {
            return LyricsPlayheadClock(
                anchorPlaybackTime: current,
                anchorDate: now,
                isPlaying: isPlaying,
                durationSeconds: clampedDuration
            )
        }

        return LyricsPlayheadClock(
            anchorPlaybackTime: clampedTime,
            anchorDate: now,
            isPlaying: isPlaying,
            durationSeconds: clampedDuration
        )
    }
}

// MARK: - Visual State Value Types

/// Continuous per-word/syllable sweep, micro-lift, and singing bloom state.
public struct LyricsWordVisualState: Equatable, Sendable {
    public let progress: Double
    public let liftPoints: CGFloat
    public let glowIntensity: Double
    public let isActive: Bool

    public init(progress: Double, liftPoints: CGFloat, glowIntensity: Double, isActive: Bool) {
        self.progress = progress
        self.liftPoints = liftPoints
        self.glowIntensity = glowIntensity
        self.isActive = isActive
    }
}

/// Breathing 3-dot instrumental interlude state for intros and mid-song gaps (`>= 4.0 s`).
public struct LyricsInterludeState: Equatable, Sendable {
    /// `nil` for intro gaps before line `0`; otherwise the line index immediately preceding the gap.
    public let anchorAfterLineIndex: Int?
    /// Normalized `0...1` progression across the interlude window.
    public let progress: Double
    /// Individual `0...1` fill activations for the 3 sequential dots.
    public let dotActivations: [Double]

    public init(anchorAfterLineIndex: Int?, progress: Double, dotActivations: [Double]) {
        self.anchorAfterLineIndex = anchorAfterLineIndex
        self.progress = progress
        self.dotActivations = dotActivations
    }
}

/// Per-line opacity, scale, depth-of-field blur, staggered cascade delay, and typography metrics.
public struct LyricsLineVisualState: Equatable, Sendable {
    public let opacity: Double
    public let scale: CGFloat
    public let blurRadius: CGFloat
    public let cascadeDelaySeconds: Double
    public let waveOffsetPoints: CGFloat
    public let baseFontSize: CGFloat

    public init(
        opacity: Double,
        scale: CGFloat,
        blurRadius: CGFloat,
        cascadeDelaySeconds: Double,
        waveOffsetPoints: CGFloat,
        baseFontSize: CGFloat
    ) {
        self.opacity = opacity
        self.scale = scale
        self.blurRadius = blurRadius
        self.cascadeDelaySeconds = cascadeDelaySeconds
        self.waveOffsetPoints = waveOffsetPoints
        self.baseFontSize = baseFontSize
    }
}

/// Indivisible wrapping cluster of one or more `LyricsWord` syllables.
public struct LyricsWordCluster: Identifiable, Equatable, Sendable {
    public let id: Int
    public let words: [LyricsWord]
    public let hasTrailingSpace: Bool

    public init(id: Int, words: [LyricsWord], hasTrailingSpace: Bool) {
        self.id = id
        self.words = words
        self.hasTrailingSpace = hasTrailingSpace
    }
}

// MARK: - Pure Lyrics Motion Engine

/// Pure, deterministic motion & typography calculations for `ExpandedLyricsView`.
public enum LyricsMotionEngine {
    public static let defaultPreScrollLookaheadSeconds: Double = 0.18
    public static let defaultMinimumInterludeGapSeconds: Double = 4.0

    /// Computes feathered gradient stop locations `(litStart, litEnd)` in `0...1` so the soft
    /// edge glides smoothly from the first pixel through 100% completion without stalling early.
    public static func featheredWipeStops(
        progress: Double,
        feather: Double = 0.18
    ) -> (litStart: Double, litEnd: Double) {
        let p = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        let f = max(0.001, feather)
        let rawEnd = p * (1.0 + f)
        let litStart = min(1.0, max(0.0, rawEnd - f))
        let litEnd = min(1.0, max(0.0, rawEnd))
        return (litStart: litStart, litEnd: litEnd)
    }

    /// Computes feathered wipe `progress` (`0...1`), duration-weighted vertical lift, and glow intensity.
    /// Set `isEstimated = true` for character-weighted `lineSynced` fallback sweeps to soften lift & bloom.
    public static func wordVisualState(
        for word: LyricsWord,
        at effectiveTime: Double,
        reduceAnimation: Bool = false,
        isEstimated: Bool = false
    ) -> LyricsWordVisualState {
        let duration = max(0.05, word.endTime - word.startTime)
        let rawProgress = (effectiveTime - word.startTime) / duration
        let progress = rawProgress.isFinite ? min(1.0, max(0.0, rawProgress)) : 0.0
        let isActive = progress > 0.0 && progress < 1.0

        guard !reduceAnimation, isActive else {
            return LyricsWordVisualState(
                progress: progress,
                liftPoints: 0,
                glowIntensity: 0,
                isActive: isActive
            )
        }

        // Fast syllables (<= 0.30 s) stay crisp & calm; sustained notes (>= 0.85 s) bloom expressively.
        let sustainFactor = min(1.0, max(0.0, (duration - 0.30) / 0.55))
        let bell = Foundation.sin(Double.pi * progress)
        let liftScale: Double = isEstimated ? 0.45 : 1.0
        let glowScale: Double = isEstimated ? 0.55 : 1.0
        let liftPoints = CGFloat(bell * (0.6 + sustainFactor * 2.0) * liftScale)
        let glowIntensity = bell * (0.22 + sustainFactor * 0.53) * glowScale

        return LyricsWordVisualState(
            progress: progress,
            liftPoints: liftPoints,
            glowIntensity: glowIntensity,
            isActive: true
        )
    }

    /// Generates character- and punctuation-weighted sweep spans across a `lineSynced` `LyricsLine`
    /// so songs without provider word timings still glide smoothly at 60–120 Hz without crawling
    /// across long instrumental gaps. Returns existing `line.words` unchanged if already present.
    public static func estimatedSweepWords(
        for line: LyricsLine,
        nextLineStartTime: Double? = nil
    ) -> [LyricsWord] {
        if !line.words.isEmpty {
            return line.words
        }
        guard let start = line.startTime else { return [] }
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let tokens = tokenizeForEstimatedSweep(trimmed)
        guard !tokens.isEmpty else { return [] }

        var totalLatin = 0
        var totalCJK = 0
        for scalar in trimmed.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            if isCJKOrKanaOrHangul(scalar) {
                totalCJK += 1
            } else {
                totalLatin += 1
            }
        }
        let effectiveCharLength = Double(totalLatin) + Double(totalCJK) * 1.8
        let naturalDuration = max(1.8, min(8.5, effectiveCharLength * 0.19 + 1.1))

        let sweepDuration: Double
        if let end = line.endTime, end > start {
            let rawSpan = end - start
            let isExplicitEnd = (nextLineStartTime == nil) || abs(end - nextLineStartTime!) > 0.05
            if isExplicitEnd {
                // Trust explicit TTML / empty-marker end times (including overlapping duet/x-bg
                // lines where end > nextStart) without overshooting ultra-short ad-lib lines.
                sweepDuration = max(0.05, min(rawSpan, max(naturalDuration * 1.65, 9.0)))
            } else {
                // Implicit endTime == nextStart (standard LRC): cap naturally so instrumental gaps don't crawl.
                let available = rawSpan > 0.35 ? (rawSpan - 0.15) : rawSpan
                sweepDuration = max(0.05, min(available, naturalDuration))
            }
        } else if let nextStart = nextLineStartTime, nextStart > start {
            let rawSpan = nextStart - start
            let available = rawSpan > 0.35 ? (rawSpan - 0.15) : rawSpan
            sweepDuration = max(0.05, min(available, naturalDuration))
        } else {
            sweepDuration = naturalDuration
        }

        let totalWeight = max(0.001, tokens.reduce(0.0) { $0 + $1.weight })
        var cursor = start
        let finalEnd = start + sweepDuration
        var words: [LyricsWord] = []
        words.reserveCapacity(tokens.count)

        for (idx, token) in tokens.enumerated() {
            let nextCursor = (idx == tokens.count - 1)
                ? finalEnd
                : min(finalEnd, cursor + sweepDuration * (token.weight / totalWeight))
            words.append(LyricsWord(id: idx, startTime: cursor, endTime: nextCursor, text: token.text))
            cursor = nextCursor
        }
        return words
    }

    /// Detects intro or mid-song instrumental breaks (`>= minimumGapSeconds`) without fabricating fake end times.
    public static func interludeState(
        in document: LyricsDocument,
        at playbackTime: Double,
        userOffsetSeconds: Double = 0,
        minimumGapSeconds: Double = defaultMinimumInterludeGapSeconds
    ) -> LyricsInterludeState? {
        guard document.syncMode.isSynced, !document.lines.isEmpty else { return nil }
        let effective = playbackTime + document.offsetSeconds + userOffsetSeconds
        let minGap = max(1.0, minimumGapSeconds)

        // 1. Intro gap before first lyric line (works on all synced formats, including standard LRCLIB LRC).
        if let firstStart = document.lines[0].startTime,
           firstStart >= minGap,
           effective >= 0,
           effective < firstStart - 0.25 {
            let window = max(0.1, firstStart - 0.25)
            let progress = min(1.0, max(0.0, effective / window))
            return LyricsInterludeState(
                anchorAfterLineIndex: nil,
                progress: progress,
                dotActivations: dotActivations(for: progress)
            )
        }

        // 2. Mid-song instrumental break between lines with an explicit end boundary < nextStart.
        var maxKnownEndSoFar: Double = 0
        for idx in 0..<(document.lines.count - 1) {
            let line = document.lines[idx]
            guard let start = line.startTime else { continue }
            let explicitEnd = line.endTime ?? line.words.last?.endTime
            if let explicitEnd {
                maxKnownEndSoFar = max(maxKnownEndSoFar, explicitEnd)
            } else {
                maxKnownEndSoFar = max(maxKnownEndSoFar, start)
            }

            guard let nextStart = document.lines[idx + 1].startTime,
                  let end = explicitEnd,
                  end >= start,
                  nextStart > end
            else {
                continue
            }

            let effectiveEnd = max(end, maxKnownEndSoFar)
            guard nextStart - effectiveEnd >= minGap else { continue }

            let windowStart = effectiveEnd + 0.35
            let windowEnd = nextStart - 0.25
            guard windowEnd > windowStart, effective >= windowStart, effective < windowEnd else {
                continue
            }

            let progress = min(1.0, max(0.0, (effective - windowStart) / (windowEnd - windowStart)))
            return LyricsInterludeState(
                anchorAfterLineIndex: idx,
                progress: progress,
                dotActivations: dotActivations(for: progress)
            )
        }

        return nil
    }

    /// Computes opacity, scale, distance blur, cascade delay, and fixed role font size for one lyric line.
    public static func lineVisualState(
        style: LyricsAnimationStyle,
        lineIndex: Int,
        focalIndex: Int?,
        isActive: Bool,
        isBackground: Bool,
        isManualScrolling: Bool,
        isSynced: Bool,
        reduceAnimation: Bool,
        reduceBlur: Bool
    ) -> LyricsLineVisualState {
        let effectiveStyle: LyricsAnimationStyle = reduceAnimation ? .plain : style
        let distance = focalIndex.map { abs(lineIndex - $0) } ?? 0
        let relativeOffset = focalIndex.map { lineIndex - $0 } ?? 0

        // Fixed typography per vocal role prevents any mid-song layout reflow during duet/backing overlap.
        let baseFontSize: CGFloat = isBackground ? 21 : (isSynced ? 30 : 26)

        let opacity: Double = {
            if !isSynced {
                return isBackground ? 0.72 : 0.92
            }
            if isActive {
                return isBackground ? 0.82 : 1.0
            }
            if isManualScrolling {
                return isBackground ? 0.46 : 0.62
            }
            switch effectiveStyle {
            case .motion:
                return isBackground ? 0.28 : max(0.22, 0.44 - Double(min(distance, 4)) * 0.055)
            case .lift:
                return isBackground ? 0.30 : 0.42
            case .wave:
                return isBackground ? 0.30 : max(0.24, 0.52 - Double(min(distance, 5)) * 0.055)
            case .plain:
                return isBackground ? 0.36 : 0.46
            }
        }()

        let scale: CGFloat = {
            guard isSynced, !reduceAnimation else { return 1.0 }
            if isActive {
                if isBackground { return 1.0 }
                switch effectiveStyle {
                case .motion: return 1.03
                case .lift: return 1.02
                case .wave: return 1.04
                case .plain: return 1.0
                }
            }
            switch effectiveStyle {
            case .motion: return 0.97
            case .wave: return distance == 1 ? 1.0 : 0.97
            case .lift, .plain: return 1.0
            }
        }()

        let blurRadius: CGFloat = {
            guard isSynced, !isActive, !isManualScrolling, !reduceAnimation, !reduceBlur else {
                return 0
            }
            switch effectiveStyle {
            case .motion:
                return min(4.8, CGFloat(distance) * 1.15)
            case .wave:
                return min(3.2, CGFloat(distance) * 0.80)
            case .lift, .plain:
                return 0
            }
        }()

        let supportsCascade = isSynced && !reduceAnimation && !isManualScrolling
            && (effectiveStyle == .motion || effectiveStyle == .wave)
        let cascadeSteps = (supportsCascade && relativeOffset > 0) ? min(relativeOffset, 5) : 0
        let cascadeDelaySeconds = Double(cascadeSteps) * 0.028
        let waveOffsetPoints = CGFloat(cascadeSteps) * 6.0

        return LyricsLineVisualState(
            opacity: opacity,
            scale: scale,
            blurRadius: blurRadius,
            cascadeDelaySeconds: cascadeDelaySeconds,
            waveOffsetPoints: waveOffsetPoints,
            baseFontSize: baseFontSize
        )
    }

    /// Groups multi-syllable Latin words into indivisible wrapping clusters while allowing clean
    /// breaks between CJK/Kana/Hangul tokens and keeping closing punctuation attached.
    public static func groupWordClusters(_ words: [LyricsWord]) -> [LyricsWordCluster] {
        var clusters: [LyricsWordCluster] = []
        var currentWords: [LyricsWord] = []

        func flushCluster() {
            guard !currentWords.isEmpty else { return }
            let trailing = currentWords.last?.text.last?.isWhitespace ?? false
            clusters.append(LyricsWordCluster(
                id: clusters.count,
                words: currentWords,
                hasTrailingSpace: trailing
            ))
            currentWords.removeAll(keepingCapacity: true)
        }

        for word in words {
            guard !word.text.isEmpty else { continue }

            guard let previous = currentWords.last else {
                currentWords.append(word)
                continue
            }

            let prevEndsWithSpace = previous.text.last?.isWhitespace ?? false
            let currStartsWithSpace = word.text.first?.isWhitespace ?? false

            if !prevEndsWithSpace && startsWithClosingPunctuation(word.text) {
                currentWords.append(word)
                continue
            }

            if prevEndsWithSpace || currStartsWithSpace {
                flushCluster()
                currentWords.append(word)
                continue
            }

            let prevLast = previous.text.unicodeScalars.last
            let currFirst = word.text.unicodeScalars.first
            if isCJKOrKanaOrHangul(prevLast) || isCJKOrKanaOrHangul(currFirst) {
                flushCluster()
                currentWords.append(word)
            } else {
                currentWords.append(word)
            }
        }

        flushCluster()
        return clusters
    }

    // MARK: - Private Helpers

    private static func tokenizeForEstimatedSweep(_ text: String) -> [(text: String, weight: Double)] {
        var rawTokens: [String] = []
        var buffer = ""

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            rawTokens.append(buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        for char in text {
            if char.isWhitespace {
                if !buffer.isEmpty {
                    buffer.append(" ")
                    flushBuffer()
                } else if let last = rawTokens.last, !(last.last?.isWhitespace ?? false) {
                    rawTokens[rawTokens.count - 1] = last + " "
                }
                continue
            }

            let firstScalar = char.unicodeScalars.first
            if isCJKOrKanaOrHangul(firstScalar) {
                flushBuffer()
                rawTokens.append(String(char))
                continue
            }

            if let firstScalar,
               closingPunctuationScalars.contains(firstScalar),
               buffer.isEmpty,
               let last = rawTokens.last,
               !(last.last?.isWhitespace ?? false) {
                rawTokens[rawTokens.count - 1] = last + String(char)
                continue
            }

            buffer.append(char)
        }
        flushBuffer()

        return rawTokens.map { token in
            var latin = 0
            var cjk = 0
            var lastNonSpace: Unicode.Scalar?
            for scalar in token.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                lastNonSpace = scalar
                if isCJKOrKanaOrHangul(scalar) {
                    cjk += 1
                } else {
                    latin += 1
                }
            }
            var weight = max(1.4, Double(latin) + Double(cjk) * 1.8)
            if let last = lastNonSpace {
                switch last {
                case ",", "、", ";", ":":
                    weight += 1.5
                case ".", "!", "?", "。", "！", "？", "…":
                    weight += 2.0
                default:
                    break
                }
            }
            return (text: token, weight: weight)
        }
    }

    private static func dotActivations(for progress: Double) -> [Double] {
        (0..<3).map { index in
            let start = Double(index) / 3.0
            return min(1.0, max(0.0, (progress - start) * 3.0))
        }
    }

    private static let closingPunctuationScalars: Set<Unicode.Scalar> = Set(
        "。、」』）！？，．】》〉…,.!?;:)]}\"”’'".unicodeScalars
    )

    private static func startsWithClosingPunctuation(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        return closingPunctuationScalars.contains(first)
    }

    private static func isCJKOrKanaOrHangul(_ scalar: Unicode.Scalar?) -> Bool {
        guard let v = scalar?.value else { return false }
        switch v {
        case 0x3040...0x309F, // Hiragana
             0x30A0...0x30FF, // Katakana
             0x31F0...0x31FF, // Katakana Phonetic Extensions
             0x3400...0x4DBF, // CJK Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xAC00...0xD7AF, // Hangul Syllables
             0x1100...0x11FF: // Hangul Jamo
            return true
        default:
            return false
        }
    }
}
