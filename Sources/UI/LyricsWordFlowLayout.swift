// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

// MARK: - Zero-Reflow Wrapping Karaoke Flow Layout

/// Custom SwiftUI `Layout` that wraps indivisible word/syllable clusters cleanly with leading
/// or trailing alignment (supporting TTML duet/backing alignment and CJK/Latin mixed scripts)
/// without ever shifting bounds during karaoke sweep, glow, or micro-lift animations.
struct LyricsWordFlowLayout: Layout {
    var alignment: HorizontalAlignment = .leading
    var lineSpacing: CGFloat = 6

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let measuredWidth = rows.map(\.width).max() ?? 0
        let finiteProposedWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let resolvedWidth = finiteProposedWidth ?? measuredWidth
        return CGSize(width: resolvedWidth, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in rows {
            let startX: CGFloat
            switch alignment {
            case .trailing:
                startX = bounds.maxX - row.width
            case .center:
                startX = bounds.minX + (bounds.width - row.width) * 0.5
            default:
                startX = bounds.minX
            }

            var x = startX
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width
            }
            y += row.height + lineSpacing
        }
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let natural = subviews[index].sizeThatFits(.unspecified)
            let size: CGSize
            if maxWidth.isFinite, maxWidth > 0, natural.width > maxWidth {
                // Safety net: constrain any unusually long single token so it wraps instead of clipping.
                size = subviews[index].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            } else {
                size = natural
            }

            if !current.items.isEmpty, maxWidth.isFinite, current.width + size.width > maxWidth + 0.5 {
                rows.append(current)
                current = Row()
            }

            current.items.append((index: index, size: size))
            current.width += size.width
            current.height = max(current.height, size.height)
        }

        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

// MARK: - Word-Synced Karaoke Line & Token Views

/// Renders a word-synced `LyricsLine` using `LyricsWordFlowLayout` with feathered left-to-right
/// syllable wipes, duration-weighted micro-lift, and soft singing bloom on active lines.
struct KaraokeLineTextView: View {
    let line: LyricsLine
    let precomputedClusters: [LyricsWordCluster]?
    let isActiveLine: Bool
    let effectiveTime: Double
    let fontSize: CGFloat
    let primaryColor: Color
    let glowTint: Color
    let reduceAnimation: Bool
    let isEstimated: Bool

    init(
        line: LyricsLine,
        precomputedClusters: [LyricsWordCluster]? = nil,
        isActiveLine: Bool,
        effectiveTime: Double,
        fontSize: CGFloat,
        primaryColor: Color,
        glowTint: Color,
        reduceAnimation: Bool,
        isEstimated: Bool = false
    ) {
        self.line = line
        self.precomputedClusters = precomputedClusters
        self.isActiveLine = isActiveLine
        self.effectiveTime = effectiveTime
        self.fontSize = fontSize
        self.primaryColor = primaryColor
        self.glowTint = glowTint
        self.reduceAnimation = reduceAnimation
        self.isEstimated = isEstimated
    }

    var body: some View {
        let clusters = precomputedClusters ?? LyricsMotionEngine.groupWordClusters(line.words)
        let weight: Font.Weight = line.isBackground ? .bold : .heavy
        let flowAlignment: HorizontalAlignment = line.isOppositeAligned ? .trailing : .leading

        LyricsWordFlowLayout(
            alignment: flowAlignment,
            lineSpacing: line.isBackground ? 4 : 6
        ) {
            ForEach(clusters) { cluster in
                let isLastCluster = cluster.id == clusters.last?.id
                HStack(spacing: 0) {
                    ForEach(cluster.words) { word in
                        let isLastWordOfLine = isLastCluster && word.id == cluster.words.last?.id
                        let displayText = (line.isOppositeAligned && isLastWordOfLine)
                            ? Self.trimmingTrailingSpaces(word.text)
                            : word.text
                        let visual = isActiveLine
                            ? LyricsMotionEngine.wordVisualState(
                                for: word,
                                at: effectiveTime,
                                reduceAnimation: reduceAnimation,
                                isEstimated: isEstimated
                            )
                            : LyricsWordVisualState(progress: 0, liftPoints: 0, glowIntensity: 0, isActive: false)

                        KaraokeWordTokenView(
                            text: displayText,
                            visualState: visual,
                            isActiveLine: isActiveLine,
                            fontSize: fontSize,
                            weight: weight,
                            primaryColor: primaryColor,
                            glowTint: glowTint,
                            reduceAnimation: reduceAnimation
                        )
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }

    private static func trimmingTrailingSpaces(_ text: String) -> String {
        var result = text
        while let last = result.last, last.isWhitespace {
            result.removeLast()
        }
        return result
    }
}

/// Renders one word/syllable token with feathered gradient wipe, optional soft glow, and zero-reflow lift.
struct KaraokeWordTokenView: View {
    let text: String
    let visualState: LyricsWordVisualState
    let isActiveLine: Bool
    let fontSize: CGFloat
    let weight: Font.Weight
    let primaryColor: Color
    let glowTint: Color
    let reduceAnimation: Bool

    var body: some View {
        if !isActiveLine {
            Text(text)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(primaryColor)
        } else {
            let progress = visualState.progress
            let stops = LyricsMotionEngine.featheredWipeStops(progress: progress)
            let litStart = CGFloat(stops.litStart)
            let litEnd = CGFloat(stops.litEnd)
            let showGlow = !reduceAnimation && visualState.glowIntensity > 0.02

            Text(text)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(primaryColor.opacity(0.36))
                .overlay {
                    if progress > 0.001 {
                        Text(text)
                            .font(.system(size: fontSize, weight: weight))
                            .foregroundStyle(primaryColor)
                            .mask {
                                if progress >= 0.999 {
                                    Color.white
                                } else {
                                    LinearGradient(
                                        stops: [
                                            .init(color: .white, location: 0.0),
                                            .init(color: .white, location: litStart),
                                            .init(color: .clear, location: litEnd),
                                            .init(color: .clear, location: 1.0),
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                }
                            }
                    }
                }
                .shadow(
                    color: showGlow ? glowTint.opacity(visualState.glowIntensity * 0.55) : .clear,
                    radius: showGlow ? 8 : 0
                )
                .offset(y: reduceAnimation ? 0 : -visualState.liftPoints)
        }
    }
}

// MARK: - Breathing 3-Dot Instrumental Interlude Indicator

/// Renders a breathing 3-dot vocal countdown (`• • •`) during intros and long instrumental gaps (`>= 4 s`).
struct InstrumentalInterludeView: View {
    let interlude: LyricsInterludeState
    let alignment: HorizontalAlignment
    let tint: Color
    let reduceAnimation: Bool

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { index in
                let activation = index < interlude.dotActivations.count ? interlude.dotActivations[index] : 0
                let opacity = 0.24 + 0.76 * activation
                let scale: CGFloat = reduceAnimation ? 1.0 : (0.86 + 0.28 * CGFloat(activation))
                let showGlow = !reduceAnimation && activation > 0.15

                Circle()
                    .fill(tint.opacity(opacity))
                    .frame(width: 8, height: 8)
                    .scaleEffect(scale)
                    .shadow(
                        color: showGlow ? tint.opacity(activation * 0.42) : .clear,
                        radius: showGlow ? 6 : 0
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Instrumental interlude")
    }
}
