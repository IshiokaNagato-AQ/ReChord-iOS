// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Shared UI components adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/components/SquirclePillShape.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/components/Skeletons.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/components/Common.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/components/PillSegmentedControl.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/player/ThinSlider.kt

import SwiftUI
import UIKit

// MARK: - Squircle Pill Shape

/// Superellipse pill shape (`|x|^n + |y|^n = 1`, `n = 2.1`) matching Android `SquirclePillShape.kt`.
public struct SquirclePillShape: Shape, Sendable {
    public var exponent: CGFloat
    public var quarterSteps: Int

    public init(exponent: CGFloat = 2.1, quarterSteps: Int = 32) {
        self.exponent = max(1.0, exponent)
        self.quarterSteps = max(4, quarterSteps)
    }

    public func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }

        let r = min(rect.width, rect.height) * 0.5
        let halfW = rect.width * 0.5
        let halfH = rect.height * 0.5
        let cx = rect.midX
        let cy = rect.midY
        let straightX = max(0, halfW - r)
        let straightY = max(0, halfH - r)
        let invN = 2.0 / exponent

        var points: [CGPoint] = []
        points.reserveCapacity(quarterSteps * 4 + 4)

        func cornerArc(centerX: CGFloat, centerY: CGFloat, startAngle: CGFloat, endAngle: CGFloat) {
            for step in 0...quarterSteps {
                let t = CGFloat(step) / CGFloat(quarterSteps)
                let angle = startAngle + (endAngle - startAngle) * t
                let cosA = cos(angle)
                let sinA = sin(angle)
                let sx: CGFloat = cosA >= 0 ? 1 : -1
                let sy: CGFloat = sinA >= 0 ? 1 : -1
                let x = centerX + sx * r * pow(abs(cosA), invN)
                let y = centerY + sy * r * pow(abs(sinA), invN)
                points.append(CGPoint(x: x, y: y))
            }
        }

        // Top-right, bottom-right, bottom-left, top-left quadrants
        cornerArc(centerX: cx + straightX, centerY: cy - straightY, startAngle: -.pi / 2, endAngle: 0)
        cornerArc(centerX: cx + straightX, centerY: cy + straightY, startAngle: 0, endAngle: .pi / 2)
        cornerArc(centerX: cx - straightX, centerY: cy + straightY, startAngle: .pi / 2, endAngle: .pi)
        cornerArc(centerX: cx - straightX, centerY: cy - straightY, startAngle: .pi, endAngle: 1.5 * .pi)

        var path = Path()
        if let first = points.first {
            path.move(to: first)
            for pt in points.dropFirst() {
                path.addLine(to: pt)
            }
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Liquid Glass Surface System

/// Visual density tier for ReChord's Liquid Glass chrome surfaces.
/// Always applied strictly to floating chrome and controls — never to album artwork.
public enum ReChordLiquidGlassStyle: String, CaseIterable, Equatable, Sendable {
    /// Standard floating chrome (navigation bar, mini player, glass docks, circle buttons).
    case regular
    /// Slightly higher contrast tint for prominent floating banners and active pills.
    case prominent
    /// Lightest optical glass for compact overlays over artwork or mesh backdrops.
    case clear
}

/// Deterministic optical glass parameters for iOS 17–18 Liquid Glass rendering and unit testing.
public struct ReChordLiquidGlassSpec: Equatable, Sendable {
    public let tintOpacity: Double
    public let topRimOpacity: Double
    public let midRimOpacity: Double
    public let bottomRimOpacity: Double
    public let causticOpacity: Double
    public let rimLineWidth: CGFloat

    public static func resolve(
        style: ReChordLiquidGlassStyle,
        isDark: Bool,
        isAmoled: Bool
    ) -> ReChordLiquidGlassSpec {
        switch (style, isDark) {
        case (.regular, true):
            return ReChordLiquidGlassSpec(
                tintOpacity: isAmoled ? 0.85 : 0.72,
                topRimOpacity: 0.42,
                midRimOpacity: 0.12,
                bottomRimOpacity: 0.24,
                causticOpacity: 0.16,
                rimLineWidth: 0.85
            )
        case (.regular, false):
            return ReChordLiquidGlassSpec(
                tintOpacity: 0.62,
                topRimOpacity: 0.85,
                midRimOpacity: 0.28,
                bottomRimOpacity: 0.50,
                causticOpacity: 0.34,
                rimLineWidth: 0.85
            )
        case (.prominent, true):
            return ReChordLiquidGlassSpec(
                tintOpacity: isAmoled ? 0.92 : 0.82,
                topRimOpacity: 0.48,
                midRimOpacity: 0.15,
                bottomRimOpacity: 0.28,
                causticOpacity: 0.20,
                rimLineWidth: 0.95
            )
        case (.prominent, false):
            return ReChordLiquidGlassSpec(
                tintOpacity: 0.76,
                topRimOpacity: 0.90,
                midRimOpacity: 0.34,
                bottomRimOpacity: 0.55,
                causticOpacity: 0.40,
                rimLineWidth: 0.95
            )
        case (.clear, true):
            return ReChordLiquidGlassSpec(
                tintOpacity: isAmoled ? 0.55 : 0.42,
                topRimOpacity: 0.36,
                midRimOpacity: 0.10,
                bottomRimOpacity: 0.20,
                causticOpacity: 0.13,
                rimLineWidth: 0.75
            )
        case (.clear, false):
            return ReChordLiquidGlassSpec(
                tintOpacity: 0.40,
                topRimOpacity: 0.78,
                midRimOpacity: 0.24,
                bottomRimOpacity: 0.44,
                causticOpacity: 0.28,
                rimLineWidth: 0.75
            )
        }
    }
}

/// Groups adjacent Liquid Glass controls so iOS 26+ renders shared optical refraction and morphing,
/// while passing through cleanly on iOS 17–18 and when `Reduce Blur` is enabled.
public struct ReChordGlassEffectContainer<Content: View>: View {
    let spacing: CGFloat?
    let content: Content

    @Environment(\.rechordReduceBlur) private var reduceBlur

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceBlur {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

public struct ReChordGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let style: ReChordLiquidGlassStyle
    let interactive: Bool
    let tint: Color?

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceBlur) private var reduceBlur

    public init(
        shape: S,
        style: ReChordLiquidGlassStyle = .regular,
        interactive: Bool = false,
        tint: Color? = nil
    ) {
        self.shape = shape
        self.style = style
        self.interactive = interactive
        self.tint = tint
    }

    private var isAmoled: Bool {
        palette.isDark && palette.backgroundHex == 0x000000 && palette.surfaceHex == 0x000000
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if reduceBlur {
            content
                .background {
                    shape.fill(tint ?? palette.surface)
                }
                .overlay {
                    shape
                        .strokeBorder(palette.glassEdge, lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content
                    .glassEffect(resolvedNativeGlass, in: shape)
            } else {
                opticalLiquidGlass(content: content)
            }
            #else
            opticalLiquidGlass(content: content)
            #endif
        }
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var resolvedNativeGlass: Glass {
        var glass: Glass = (style == .clear) ? .clear : .regular
        if let tint {
            glass = glass.tint(tint)
        } else if style == .prominent {
            glass = glass.tint(palette.glassTint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
    #endif

    private func opticalLiquidGlass(content: Content) -> some View {
        let spec = ReChordLiquidGlassSpec.resolve(
            style: style,
            isDark: palette.isDark,
            isAmoled: isAmoled
        )
        let baseMaterial: Material = palette.isDark ? .ultraThinMaterial : .thinMaterial
        let tintColor = tint ?? palette.glassTint

        return content
            .background {
                ZStack {
                    shape.fill(baseMaterial)
                    shape.fill(tintColor.opacity(spec.tintOpacity))
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(spec.causticOpacity), location: 0.0),
                                .init(color: Color.white.opacity(spec.causticOpacity * 0.28), location: 0.22),
                                .init(color: .clear, location: 0.50),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(spec.topRimOpacity), location: 0.0),
                                .init(color: Color.white.opacity(spec.midRimOpacity), location: 0.48),
                                .init(color: Color.white.opacity(spec.bottomRimOpacity), location: 1.0),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: spec.rimLineWidth
                    )
                    .allowsHitTesting(false)
            }
    }
}

public extension View {
    func rechordGlass(
        cornerRadius: CGFloat = ReChordRadius.tile,
        style: ReChordLiquidGlassStyle = .regular,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(
            ReChordGlassSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                style: style,
                interactive: interactive,
                tint: tint
            )
        )
    }

    func rechordGlassCapsule(
        style: ReChordLiquidGlassStyle = .regular,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(
            ReChordGlassSurfaceModifier(
                shape: Capsule(),
                style: style,
                interactive: interactive,
                tint: tint
            )
        )
    }

    func rechordGlassCircle(
        style: ReChordLiquidGlassStyle = .regular,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(
            ReChordGlassSurfaceModifier(
                shape: Circle(),
                style: style,
                interactive: interactive,
                tint: tint
            )
        )
    }
}

// MARK: - Cards

/// Standard surface container card matching Android ReChord's `12pt`–`16pt` surface cards.
public struct ReChordCard<Content: View>: View {
    let cornerRadius: CGFloat
    let content: Content

    @Environment(\.rechordPalette) private var palette

    public init(
        cornerRadius: CGFloat = ReChordRadius.shelfCard,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    public var body: some View {
        content
            .background(
                palette.surfaceContainer,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 0.5)
            )
    }
}

/// Square `150pt` shelf card matching Android `ShelfCard` (`HomeScreen.kt`).
public struct ReChordShelfCard<Artwork: View>: View {
    let title: String
    let subtitle: String?
    let isPinned: Bool
    let width: CGFloat
    let artwork: Artwork

    @Environment(\.rechordPalette) private var palette

    public init(
        title: String,
        subtitle: String? = nil,
        isPinned: Bool = false,
        width: CGFloat = ReChordSpacing.shelfCardWidth,
        @ViewBuilder artwork: () -> Artwork
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isPinned = isPinned
        self.width = width
        self.artwork = artwork()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            artwork
                .frame(width: width, height: width)
                .clipShape(RoundedRectangle(cornerRadius: ReChordRadius.shelfCard, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ReChordRadius.shelfCard, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.onSurfaceVariant)
                    }
                    Text(title)
                        .rechordTypography(ReChordTypography.titleMedium)
                        .foregroundStyle(palette.onSurface)
                        .lineLimit(1)
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .rechordTypography(ReChordTypography.bodyMedium)
                        .foregroundStyle(palette.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Shimmer Skeletons & Lossless Badge

/// Synchronized wall-clock shimmer timing matching Android `ProvideShimmerClock` (`Skeletons.kt`)
/// and `LosslessBadge` (`1400 ms` sweep + `4600 ms` rest).
public enum ReChordShimmerClock {
    /// Returns a synchronized phase in `-1.0 ... 1.0` for skeleton sweeps (`1.4 s` period).
    public static func phase(for timestamp: TimeInterval, period: TimeInterval = 1.4) -> CGFloat {
        guard period > 0, timestamp.isFinite else { return -1.0 }
        let wrapped = timestamp.truncatingRemainder(dividingBy: period)
        let normalized = (wrapped < 0 ? wrapped + period : wrapped) / period
        return CGFloat(normalized * 2.0 - 1.0)
    }

    /// Returns a normalized sweep progress in `0.0 ... 1.0` during the `1.4 s` shimmer sweep,
    /// or `nil` during the `4.6 s` rest interval.
    public static func losslessShimmerProgress(
        for timestamp: TimeInterval,
        sweepDuration: TimeInterval = 1.4,
        restDuration: TimeInterval = 4.6
    ) -> CGFloat? {
        let cycle = sweepDuration + restDuration
        guard cycle > 0, sweepDuration > 0, timestamp.isFinite else { return nil }
        let wrapped = timestamp.truncatingRemainder(dividingBy: cycle)
        let elapsed = wrapped < 0 ? wrapped + cycle : wrapped
        guard elapsed <= sweepDuration else { return nil }
        return CGFloat(elapsed / sweepDuration)
    }
}

/// Shimmer placeholder block (`1400ms` synchronized linear sweep; static flat block when `Reduce Animation` is enabled).
public struct ReChordShimmerBlock: View {
    let width: CGFloat?
    let height: CGFloat
    let cornerRadius: CGFloat

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        width: CGFloat? = nil,
        height: CGFloat,
        cornerRadius: CGFloat = ReChordRadius.skeletonLine
    ) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    private var isStatic: Bool {
        reduceAnimation || systemReduceMotion
    }

    public var body: some View {
        let baseColor = palette.isDark ? ReChordColorTokens.hex(0x1C1C1E) : palette.surfaceVariant
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            if isStatic {
                shape.fill(baseColor)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let phase = ReChordShimmerClock.phase(for: context.date.timeIntervalSinceReferenceDate)
                    shape
                        .fill(baseColor)
                        .overlay {
                            GeometryReader { geo in
                                let bandWidth = max(40, geo.size.width * 0.5)
                                LinearGradient(
                                    colors: [
                                        .clear,
                                        palette.onSurfaceVariant.opacity(0.16),
                                        .clear
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: bandWidth)
                                .offset(x: phase * (geo.size.width + bandWidth))
                            }
                            .clipped()
                        }
                        .clipShape(shape)
                }
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

/// Shimmering audio quality badge (`1400 ms` sweep + `4600 ms` rest) matching Android `LosslessBadge`.
public struct ReChordLosslessBadge: View {
    let label: String
    let systemImage: String
    let isLossless: Bool
    var tint: Color = .white.opacity(0.75)

    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        label: String = "Lossless",
        systemImage: String = "waveform",
        isLossless: Bool = true,
        tint: Color = .white.opacity(0.75)
    ) {
        self.label = label
        self.systemImage = systemImage
        self.isLossless = isLossless
        self.tint = tint
    }

    private var shouldShimmer: Bool {
        isLossless && !reduceAnimation && !systemReduceMotion
    }

    public var body: some View {
        let badgeContent = HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
            Text(label)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)

        if shouldShimmer {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let progress = ReChordShimmerClock.losslessShimmerProgress(
                    for: context.date.timeIntervalSinceReferenceDate
                )
                badgeContent
                    .overlay {
                        if let progress {
                            GeometryReader { geo in
                                let band = max(24, geo.size.width * 0.45)
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.85), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: band)
                                .offset(x: (progress * (geo.size.width + band)) - band)
                            }
                            .mask(badgeContent)
                            .allowsHitTesting(false)
                        }
                    }
            }
        } else {
            badgeContent
        }
    }
}

/// Skeleton row matching `SongRowSkeleton` (`52pt` art + 2 text lines).
public struct ReChordSongRowSkeleton: View {
    public init() {}

    public var body: some View {
        HStack(spacing: 14) {
            ReChordShimmerBlock(width: 52, height: 52, cornerRadius: ReChordRadius.rowThumb)
            VStack(alignment: .leading, spacing: 8) {
                ReChordShimmerBlock(width: 170, height: 14, cornerRadius: ReChordRadius.skeletonLine)
                ReChordShimmerBlock(width: 110, height: 12, cornerRadius: ReChordRadius.skeletonLine)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ReChordSpacing.pageGutter)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}

/// Horizontal shelf skeleton matching `ShelfSkeleton` (`150pt` square cards).
public struct ReChordShelfSkeleton: View {
    let count: Int

    public init(count: Int = 4) {
        self.count = count
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ReChordSpacing.shelfGap) {
                ForEach(0..<count, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 10) {
                        ReChordShimmerBlock(
                            width: ReChordSpacing.shelfCardWidth,
                            height: ReChordSpacing.shelfCardWidth,
                            cornerRadius: ReChordRadius.shelfCard
                        )
                        ReChordShimmerBlock(width: 118, height: 14, cornerRadius: ReChordRadius.skeletonLine)
                        ReChordShimmerBlock(width: 84, height: 12, cornerRadius: ReChordRadius.skeletonLine)
                    }
                }
            }
            .padding(.horizontal, ReChordSpacing.pageGutter)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Buttons

public enum ReChordPillButtonStyle {
    case primary
    case secondary
}

/// Full-capsule action button (e.g., Play / Shuffle) with subtle press feedback and haptics.
public struct ReChordPillButton: View {
    let title: String
    let systemImage: String?
    let style: ReChordPillButtonStyle
    let action: () -> Void

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        _ title: String,
        systemImage: String? = nil,
        style: ReChordPillButtonStyle = .primary,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.style = style
        self.action = action
    }

    public var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                }
                Text(title)
                    .rechordTypography(ReChordTypography.titleMedium)
            }
            .foregroundStyle(style == .primary ? palette.onPrimary : palette.onSurface)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                style == .primary ? palette.primary : palette.surfaceContainerHigh,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(style == .primary ? .clear : palette.outline, lineWidth: 0.8)
            )
        }
        .buttonStyle(ReChordPressScaleButtonStyle(reduceAnimation: reduceAnimation || systemReduceMotion))
        .accessibilityLabel(title)
    }
}

private struct ReChordPressScaleButtonStyle: ButtonStyle {
    let reduceAnimation: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceAnimation ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(reduceAnimation ? nil : .spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

// MARK: - Chips & Segmented Control

/// Filter / category pill chip matching Android ReChord's capsule chips.
public struct ReChordChip: View {
    let title: String
    let systemImage: String?
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        _ title: String,
        systemImage: String? = nil,
        isSelected: Bool,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .rechordTypography(ReChordTypography.labelMedium)
            }
            .foregroundStyle(isSelected ? palette.onPrimary : palette.onSurface)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                isSelected ? palette.primary : palette.surfaceContainerHigh,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? .clear : palette.hairline, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .animation(reduceAnimation || systemReduceMotion ? nil : .easeInOut(duration: 0.2), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Capsule segmented control matching Android `PillSegmentedControl.kt`.
public struct ReChordSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let titleForOption: (Option) -> String

    @Namespace private var indicatorNamespace
    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        options: [Option],
        selection: Binding<Option>,
        titleForOption: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.titleForOption = titleForOption
    }

    private var disableMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    guard option != selection else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    if disableMotion {
                        selection = option
                    } else {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                            selection = option
                        }
                    }
                } label: {
                    Text(titleForOption(option))
                        .rechordTypography(ReChordTypography.labelMedium)
                        .foregroundStyle(isSelected ? palette.onSurface : palette.onSurfaceVariant)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.primaryContainer)
                                    .matchedGeometryEffect(id: "rechord_segment_indicator", in: indicatorNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(palette.surfaceContainer, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.5))
    }
}

// MARK: - Thin Slider

/// Thumb-less hairline capsule slider (`7pt` idle → `12pt` active) matching Android `ThinSlider.kt`.
public struct ReChordThinSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var idleHeight: CGFloat = 7
    var activeHeight: CGFloat = 12
    var tint: Color? = nil
    var accessibilityLabelText: String = "Playback Position"
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isDragging = false
    @Environment(\.rechordPalette) private var palette
    @Environment(\.rechordReduceAnimation) private var reduceAnimation
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        value: Binding<Double>,
        in range: ClosedRange<Double> = 0...1,
        idleHeight: CGFloat = 7,
        activeHeight: CGFloat = 12,
        tint: Color? = nil,
        accessibilityLabel: String = "Playback Position",
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self._value = value
        self.range = range
        self.idleHeight = idleHeight
        self.activeHeight = activeHeight
        self.tint = tint
        self.accessibilityLabelText = accessibilityLabel
        self.onEditingChanged = onEditingChanged
    }

    private var normalizedFraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    private var barHeight: CGFloat {
        isDragging ? activeHeight : idleHeight
    }

    /// Pure step calculation for VoiceOver increment/decrement actions (`NEW-03`).
    public static func adjustedValue(
        current: Double,
        in range: ClosedRange<Double>,
        increment: Bool,
        stepFraction: Double = 0.05
    ) -> Double {
        let step = max(0, (range.upperBound - range.lowerBound) * stepFraction)
        let candidate = increment ? (current + step) : (current - step)
        return min(range.upperBound, max(range.lowerBound, candidate))
    }

    /// Commits a VoiceOver adjustment while firing `onEditingChanged(true)` and `onEditingChanged(false)`
    /// so scrubbing consumers (such as `NowPlayingView`) perform the seek (`NEW-03` / `BUG-31`).
    public static func applyAccessibilityAdjustment(
        current: Double,
        in range: ClosedRange<Double>,
        increment: Bool,
        setValue: (Double) -> Void,
        onEditingChanged: (Bool) -> Void
    ) {
        let updated = adjustedValue(current: current, in: range, increment: increment)
        onEditingChanged(true)
        setValue(updated)
        onEditingChanged(false)
    }

    public var body: some View {
        let activeColor = (tint ?? palette.primary).opacity(0.92)
        let trackColor = (tint ?? palette.primary).opacity(0.26)
        let disableMotion = reduceAnimation || systemReduceMotion

        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let fillWidth = width * normalizedFraction

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: barHeight)

                Capsule()
                    .fill(activeColor)
                    .frame(width: max(barHeight, fillWidth), height: barHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let fraction = min(1, max(0, Double(gesture.location.x / width)))
                        let span = range.upperBound - range.lowerBound
                        value = range.lowerBound + fraction * span
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .animation(disableMotion ? nil : .spring(response: 0.30, dampingFraction: 0.50), value: isDragging)
        }
        .frame(height: activeHeight + 22)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue("\(Int((normalizedFraction * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                Self.applyAccessibilityAdjustment(
                    current: value,
                    in: range,
                    increment: true,
                    setValue: { value = $0 },
                    onEditingChanged: onEditingChanged
                )
            case .decrement:
                Self.applyAccessibilityAdjustment(
                    current: value,
                    in: range,
                    increment: false,
                    setValue: { value = $0 },
                    onEditingChanged: onEditingChanged
                )
            @unknown default:
                break
            }
        }
    }
}

// MARK: - SwiftUI Previews

private enum PreviewSegmentOption: String, CaseIterable, Identifiable {
    case familiar = "Familiar"
    case discovery = "Discovery"
    var id: String { rawValue }
}

private struct SharedComponentsPreviewHost: View {
    let mode: ReChordThemeMode
    var reduceAnimation: Bool = false
    var reduceBlur: Bool = false

    @State private var segment: PreviewSegmentOption = .familiar
    @State private var sliderValue: Double = 0.62

    var body: some View {
        let palette = ReChordColorTokens.resolved(for: mode, systemColorScheme: mode == .light ? .light : .dark)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    ReChordLogoMark(size: 30)
                    Text("Design System · \(mode.displayName)")
                        .rechordTypography(ReChordTypography.headlineMedium)
                        .foregroundStyle(palette.onBackground)
                    Spacer()
                    ReChordGlassCircleButton(systemImage: "gearshape.fill", label: "Settings") {}
                }

                HStack(spacing: 12) {
                    ReChordPillButton("Play", systemImage: "play.fill", style: .primary) {}
                    ReChordPillButton("Shuffle", systemImage: "shuffle", style: .secondary) {}
                }

                HStack(spacing: 8) {
                    ReChordChip("Songs", isSelected: true) {}
                    ReChordChip("Hi-Res", systemImage: "waveform", isSelected: false) {}
                    ReChordChip("Albums", isSelected: false) {}
                }

                ReChordSegmentedControl(
                    options: PreviewSegmentOption.allCases,
                    selection: $segment
                ) { $0.rawValue }

                ReChordThinSlider(value: $sliderValue, in: 0...1)

                ReChordCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Glass & Card Surface")
                                .rechordTypography(ReChordTypography.titleMedium)
                                .foregroundStyle(palette.onSurface)
                            Text("Reduce Blur: \(reduceBlur ? "On" : "Off") · Reduce Animation: \(reduceAnimation ? "On" : "Off")")
                                .rechordTypography(ReChordTypography.bodyMedium)
                                .foregroundStyle(palette.onSurfaceVariant)
                        }
                        Spacer()
                        HiResPillBadge()
                    }
                    .padding(14)
                }

                ReChordSongRowSkeleton()
                ReChordShelfSkeleton(count: 3)
            }
            .padding(ReChordSpacing.pageGutter)
        }
        .background(palette.background.ignoresSafeArea())
        .environment(\.rechordPalette, palette)
        .environment(\.rechordReduceAnimation, reduceAnimation)
        .environment(\.rechordReduceBlur, reduceBlur)
        .preferredColorScheme(mode.preferredColorScheme)
    }
}

#Preview("Dark Mode") {
    SharedComponentsPreviewHost(mode: .dark)
}

#Preview("True-Black AMOLED") {
    SharedComponentsPreviewHost(mode: .amoled)
}

#Preview("Light Mode") {
    SharedComponentsPreviewHost(mode: .light)
}

#Preview("Reduced Motion & Blur") {
    SharedComponentsPreviewHost(mode: .dark, reduceAnimation: true, reduceBlur: true)
}
