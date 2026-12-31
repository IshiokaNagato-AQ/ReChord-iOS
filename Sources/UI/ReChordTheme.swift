// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// UI tokens adapted from dabestakoh/ReChord (GPL-3.0):
//   - app/src/main/java/com/music/bitchord/ui/theme/Theme.kt
//   - app/src/main/java/com/music/bitchord/ui/components/LiquidGlass.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/theme/ArtworkPalette.kt

import Observation
import SwiftUI
import UIKit

// MARK: - Theme Mode & Color Tokens

/// User-selectable theme mode matching Android ReChord's `ThemeMode` enum.
public enum ReChordThemeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark
    case amoled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        case .amoled: return "True Black"
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark, .amoled: return .dark
        }
    }
}

/// Complete semantic color palette matching Android ReChord's Dark, True-Black AMOLED, and Light schemes.
public struct ReChordColorTokens: Equatable, Sendable {
    public let isDark: Bool

    // Hex values exposed for deterministic unit tests.
    public let backgroundHex: UInt32
    public let surfaceHex: UInt32
    public let surfaceContainerHex: UInt32
    public let primaryHex: UInt32

    public let primary: Color
    public let onPrimary: Color
    public let primaryContainer: Color
    public let onPrimaryContainer: Color

    public let secondary: Color
    public let onSecondary: Color
    public let secondaryContainer: Color
    public let onSecondaryContainer: Color

    public let tertiary: Color
    public let onTertiary: Color
    public let tertiaryContainer: Color
    public let onTertiaryContainer: Color

    public let background: Color
    public let onBackground: Color
    public let surface: Color
    public let onSurface: Color
    public let surfaceVariant: Color
    public let onSurfaceVariant: Color

    public let surfaceContainerLowest: Color
    public let surfaceContainerLow: Color
    public let surfaceContainer: Color
    public let surfaceContainerHigh: Color
    public let surfaceContainerHighest: Color

    public let outline: Color
    public let accentRed: Color
    public let spotifyGreen: Color
    public let destructiveRed: Color

    public let glassTint: Color
    public let glassContent: Color
    public let glassIndicator: Color
    public let glassEdge: Color
    public let hairline: Color

    public let switchTrackOn: Color
    public let switchTrackOff: Color

    public static func hex(_ value: UInt32, alpha: Double = 1.0) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0,
            opacity: alpha
        )
    }

    /// Standard OLED Dark palette (`DarkColors` in `Theme.kt`).
    public static let dark = ReChordColorTokens(
        isDark: true,
        backgroundHex: 0x000000,
        surfaceHex: 0x0D0D0F,
        surfaceContainerHex: 0x141416,
        primaryHex: 0xFFFFFF,
        primary: hex(0xFFFFFF),
        onPrimary: hex(0x000000),
        primaryContainer: hex(0x2C2C2E),
        onPrimaryContainer: hex(0xFFFFFF),
        secondary: hex(0xD1D1D6),
        onSecondary: hex(0x000000),
        secondaryContainer: hex(0x242426),
        onSecondaryContainer: hex(0xFFFFFF),
        tertiary: hex(0xAEAEB2),
        onTertiary: hex(0x000000),
        tertiaryContainer: hex(0x1C1C1E),
        onTertiaryContainer: hex(0xFFFFFF),
        background: hex(0x000000),
        onBackground: hex(0xFFFFFF),
        surface: hex(0x0D0D0F),
        onSurface: hex(0xFFFFFF),
        surfaceVariant: hex(0x1C1C1E),
        onSurfaceVariant: hex(0x8E8E93),
        surfaceContainerLowest: hex(0x000000),
        surfaceContainerLow: hex(0x0D0D0F),
        surfaceContainer: hex(0x141416),
        surfaceContainerHigh: hex(0x1C1C1E),
        surfaceContainerHighest: hex(0x242426),
        outline: hex(0x2C2C2E),
        accentRed: hex(0xFA2D48),
        spotifyGreen: hex(0x1DB954),
        destructiveRed: hex(0xE35B67),
        glassTint: hex(0x121212, alpha: 0.40),
        glassContent: hex(0xFFFFFF),
        glassIndicator: hex(0xFFFFFF, alpha: 0.14),
        glassEdge: hex(0xFFFFFF, alpha: 0.10),
        hairline: hex(0xFFFFFF, alpha: 0.08),
        switchTrackOn: hex(0x30D158),
        switchTrackOff: hex(0x8E8E93, alpha: 0.36)
    )

    /// True-Black AMOLED palette (`AmoledColors` in `Theme.kt` — all surfaces collapse to `#000000`).
    public static let amoled = ReChordColorTokens(
        isDark: true,
        backgroundHex: 0x000000,
        surfaceHex: 0x000000,
        surfaceContainerHex: 0x000000,
        primaryHex: 0xFFFFFF,
        primary: hex(0xFFFFFF),
        onPrimary: hex(0x000000),
        primaryContainer: hex(0x2C2C2E),
        onPrimaryContainer: hex(0xFFFFFF),
        secondary: hex(0xD1D1D6),
        onSecondary: hex(0x000000),
        secondaryContainer: hex(0x242426),
        onSecondaryContainer: hex(0xFFFFFF),
        tertiary: hex(0xAEAEB2),
        onTertiary: hex(0x000000),
        tertiaryContainer: hex(0x1C1C1E),
        onTertiaryContainer: hex(0xFFFFFF),
        background: hex(0x000000),
        onBackground: hex(0xFFFFFF),
        surface: hex(0x000000),
        onSurface: hex(0xFFFFFF),
        surfaceVariant: hex(0x000000),
        onSurfaceVariant: hex(0x8E8E93),
        surfaceContainerLowest: hex(0x000000),
        surfaceContainerLow: hex(0x000000),
        surfaceContainer: hex(0x000000),
        surfaceContainerHigh: hex(0x000000),
        surfaceContainerHighest: hex(0x000000),
        outline: hex(0x2C2C2E),
        accentRed: hex(0xFA2D48),
        spotifyGreen: hex(0x1DB954),
        destructiveRed: hex(0xE35B67),
        glassTint: hex(0x000000, alpha: 0.55),
        glassContent: hex(0xFFFFFF),
        glassIndicator: hex(0xFFFFFF, alpha: 0.14),
        glassEdge: hex(0xFFFFFF, alpha: 0.12),
        hairline: hex(0xFFFFFF, alpha: 0.10),
        switchTrackOn: hex(0x30D158),
        switchTrackOff: hex(0x8E8E93, alpha: 0.36)
    )

    /// Light palette (`LightColors` in `Theme.kt`).
    public static let light = ReChordColorTokens(
        isDark: false,
        backgroundHex: 0xFFFFFF,
        surfaceHex: 0xF7F7F9,
        surfaceContainerHex: 0xF2F2F7,
        primaryHex: 0x000000,
        primary: hex(0x000000),
        onPrimary: hex(0xFFFFFF),
        primaryContainer: hex(0xE5E5EA),
        onPrimaryContainer: hex(0x000000),
        secondary: hex(0x3A3A3C),
        onSecondary: hex(0xFFFFFF),
        secondaryContainer: hex(0xECECF0),
        onSecondaryContainer: hex(0x000000),
        tertiary: hex(0x636366),
        onTertiary: hex(0xFFFFFF),
        tertiaryContainer: hex(0xF2F2F7),
        onTertiaryContainer: hex(0x000000),
        background: hex(0xFFFFFF),
        onBackground: hex(0x000000),
        surface: hex(0xF7F7F9),
        onSurface: hex(0x000000),
        surfaceVariant: hex(0xF2F2F7),
        onSurfaceVariant: hex(0x6E6E73),
        surfaceContainerLowest: hex(0xFFFFFF),
        surfaceContainerLow: hex(0xF7F7F9),
        surfaceContainer: hex(0xF2F2F7),
        surfaceContainerHigh: hex(0xECECF0),
        surfaceContainerHighest: hex(0xE5E5EA),
        outline: hex(0xE5E5EA),
        accentRed: hex(0xFA2D48),
        spotifyGreen: hex(0x1DB954),
        destructiveRed: hex(0xE35B67),
        glassTint: hex(0xFAFAFA, alpha: 0.40),
        glassContent: hex(0x000000),
        glassIndicator: hex(0xFFFFFF, alpha: 0.50),
        glassEdge: hex(0x000000, alpha: 0.08),
        hairline: hex(0x000000, alpha: 0.08),
        switchTrackOn: hex(0x34C759),
        switchTrackOff: hex(0x8E8E93, alpha: 0.22)
    )

    /// Resolves the active palette for a chosen `ReChordThemeMode` and iOS `ColorScheme`.
    public static func resolved(for mode: ReChordThemeMode, systemColorScheme: ColorScheme) -> ReChordColorTokens {
        switch mode {
        case .dark:
            return .dark
        case .amoled:
            return .amoled
        case .light:
            return .light
        case .system:
            return systemColorScheme == .light ? .light : .dark
        }
    }
}

// MARK: - Typography Scale

/// Optical SF Pro text style matching Android `BitChordTypography` (`Theme.kt`).
public struct ReChordTextStyle: Sendable {
    public let size: CGFloat
    public let weight: Font.Weight
    public let tracking: CGFloat
    public let relativeTo: Font.TextStyle

    public init(size: CGFloat, weight: Font.Weight, tracking: CGFloat, relativeTo: Font.TextStyle) {
        self.size = size
        self.weight = weight
        self.tracking = tracking
        self.relativeTo = relativeTo
    }

    public var font: Font {
        .system(size: size, weight: weight, design: .default)
    }
}

public enum ReChordTypography {
    public static let displayLarge = ReChordTextStyle(size: 34, weight: .bold, tracking: -0.5, relativeTo: .largeTitle)
    public static let headlineLarge = ReChordTextStyle(size: 30, weight: .bold, tracking: -0.4, relativeTo: .title)
    public static let headlineMedium = ReChordTextStyle(size: 22, weight: .semibold, tracking: -0.25, relativeTo: .title2)
    public static let titleLarge = ReChordTextStyle(size: 20, weight: .semibold, tracking: -0.2, relativeTo: .title3)
    public static let titleMedium = ReChordTextStyle(size: 16, weight: .medium, tracking: 0.05, relativeTo: .headline)
    public static let bodyLarge = ReChordTextStyle(size: 16, weight: .regular, tracking: 0.2, relativeTo: .body)
    public static let bodyMedium = ReChordTextStyle(size: 14, weight: .regular, tracking: 0.3, relativeTo: .subheadline)
    public static let labelMedium = ReChordTextStyle(size: 12, weight: .medium, tracking: 0.25, relativeTo: .caption)
    public static let labelSmall = ReChordTextStyle(size: 11, weight: .medium, tracking: 0.3, relativeTo: .caption2)
    public static let tabLabel = ReChordTextStyle(size: 10, weight: .medium, tracking: 0.5, relativeTo: .caption2)
}

public extension View {
    func rechordTypography(_ style: ReChordTextStyle) -> some View {
        self
            .font(style.font)
            .tracking(style.tracking)
    }
}

// MARK: - Shapes, Corner Radii & Spacing

public enum ReChordRadius {
    public static let menu: CGFloat = 30
    public static let drawer: CGFloat = 26
    public static let banner: CGFloat = 22
    public static let contextCard: CGFloat = 20
    public static let moodCard: CGFloat = 18
    public static let tile: CGFloat = 16
    public static let settingsCard: CGFloat = 14
    public static let shelfCard: CGFloat = 12
    public static let searchField: CGFloat = 11
    public static let topResult: CGFloat = 10
    public static let rowThumb: CGFloat = 8
    public static let compactThumb: CGFloat = 7
    public static let queueThumb: CGFloat = 6
    public static let glassThumb: CGFloat = 5.7
    public static let skeletonLine: CGFloat = 4
}

public enum ReChordSpacing {
    public static let pageGutter: CGFloat = 16
    public static let navBarGutter: CGFloat = 19
    public static let inlineGutter: CGFloat = 28
    public static let playerGutter: CGFloat = 30
    public static let shelfCardWidth: CGFloat = 150
    public static let videoCardWidth: CGFloat = 248
    public static let shelfGap: CGFloat = 14
    public static let shelfBottomPadding: CGFloat = 26
    public static let topBarHeight: CGFloat = 52
    public static let topControlSize: CGFloat = 44
    public static let miniPlayerHeight: CGFloat = 56
    public static let glassMiniPlayerHeight: CGFloat = 48
    public static let tabBarExpandedHeight: CGFloat = 62
    public static let tabBarInlineHeight: CGFloat = 48
}

// MARK: - App Branding (In-App Custom App Name)

/// Resolves and validates the user-customizable in-app display name.
/// Note: iOS locks the Home Screen icon label (`CFBundleDisplayName`) inside the signed app bundle at build time;
/// this custom name updates every visible in-app surface immediately at runtime.
public enum AppBranding {
    public static let customAppNameKey = "rechord.appearance.customAppName"
    public static let maxAppNameLength = 32

    public static var bundleDefaultName: String {
        if let display = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return display
        }
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "ReChord"
    }

    /// Clean default in-app name derived from the built bundle (`ReChord Preview` normalizes to `ReChord`,
    /// while custom-named IPA builds like `iPayn't` keep their exact name automatically).
    public static var defaultInAppName: String {
        let raw = bundleDefaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw == "ReChord Preview" {
            return "ReChord"
        }
        return raw
    }

    /// Trims whitespace/control characters and clamps length to `maxAppNameLength`. Returns `nil` if empty.
    public static func sanitizedCustomName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
            .map(String.init)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxAppNameLength {
            return String(cleaned.prefix(maxAppNameLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    public static func resolvedDisplayName(
        customName: String?,
        fallback: String = bundleDefaultName
    ) -> String {
        sanitizedCustomName(customName) ?? fallback
    }

    /// Thread-safe lookup of the active display name for non-MainActor callers (e.g. `NowPlayingOriginCaption`).
    public static func currentDisplayName(
        defaults: UserDefaults = .standard,
        fallback: String = defaultInAppName
    ) -> String {
        resolvedDisplayName(
            customName: defaults.string(forKey: customAppNameKey),
            fallback: fallback
        )
    }

    public static var currentDisplayName: String {
        currentDisplayName(defaults: .standard, fallback: defaultInAppName)
    }
}

// MARK: - Persisted Appearance Preferences

/// UserDefaults-backed theme, branding, and performance settings (`Reduce Animation`, `Reduce Blur`, `App Name`).
@Observable
public final class AppearanceSettings: @unchecked Sendable {
    public static let shared = AppearanceSettings()

    public static let themeModeKey = "rechord.themeMode"
    public static let reduceAnimationKey = "rechord.reduceAnimation"
    public static let reduceBlurKey = "rechord.reduceBlur"
    public static let customAppNameKey = AppBranding.customAppNameKey

    private let defaults: UserDefaults

    public var themeMode: ReChordThemeMode {
        didSet {
            defaults.set(themeMode.rawValue, forKey: Self.themeModeKey)
        }
    }

    public var reduceAnimation: Bool {
        didSet {
            defaults.set(reduceAnimation, forKey: Self.reduceAnimationKey)
        }
    }

    public var reduceBlur: Bool {
        didSet {
            defaults.set(reduceBlur, forKey: Self.reduceBlurKey)
        }
    }

    public var customAppName: String {
        didSet {
            if let sanitized = AppBranding.sanitizedCustomName(customAppName) {
                defaults.set(sanitized, forKey: Self.customAppNameKey)
            } else {
                defaults.removeObject(forKey: Self.customAppNameKey)
            }
        }
    }

    public var hasCustomAppName: Bool {
        AppBranding.sanitizedCustomName(customAppName) != nil
    }

    public var effectiveAppName: String {
        AppBranding.resolvedDisplayName(customName: customAppName, fallback: AppBranding.defaultInAppName)
    }

    public func resetAppName() {
        customAppName = ""
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.themeModeKey),
           let parsed = ReChordThemeMode(rawValue: raw) {
            self.themeMode = parsed
        } else {
            self.themeMode = .dark
        }
        self.reduceAnimation = defaults.bool(forKey: Self.reduceAnimationKey)
        self.reduceBlur = defaults.bool(forKey: Self.reduceBlurKey)
        self.customAppName = AppBranding.sanitizedCustomName(defaults.string(forKey: Self.customAppNameKey)) ?? ""
    }

    /// Combines the in-app Reduce Animation toggle with iOS's system Reduce Motion setting.
    public func effectiveReduceAnimation(systemReduceMotion: Bool) -> Bool {
        reduceAnimation || systemReduceMotion
    }

    public func resolvedPalette(systemColorScheme: ColorScheme) -> ReChordColorTokens {
        ReChordColorTokens.resolved(for: themeMode, systemColorScheme: systemColorScheme)
    }
}

// MARK: - SwiftUI Environment Keys

private struct ReChordPaletteKey: EnvironmentKey {
    static let defaultValue: ReChordColorTokens = .dark
}

private struct ReChordReduceAnimationKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct ReChordReduceBlurKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var rechordPalette: ReChordColorTokens {
        get { self[ReChordPaletteKey.self] }
        set { self[ReChordPaletteKey.self] = newValue }
    }

    var rechordReduceAnimation: Bool {
        get { self[ReChordReduceAnimationKey.self] }
        set { self[ReChordReduceAnimationKey.self] = newValue }
    }

    var rechordReduceBlur: Bool {
        get { self[ReChordReduceBlurKey.self] }
        set { self[ReChordReduceBlurKey.self] = newValue }
    }
}

// MARK: - Legacy Static Tokens (Backwards Compatibility)

/// Static OLED Dark tokens kept for backwards compatibility with views being migrated in Phases 2–10.
enum ReChordTheme {
    static let background = ReChordColorTokens.dark.background
    static let surface = ReChordColorTokens.dark.surface
    static let surfaceContainer = ReChordColorTokens.dark.surfaceContainer
    static let surfaceElevated = ReChordColorTokens.dark.surfaceContainerHigh
    static let surfaceHigh = ReChordColorTokens.dark.surfaceContainerHighest
    static let outline = ReChordColorTokens.dark.outline
    static let secondaryText = ReChordColorTokens.dark.onSurfaceVariant
    static let accentRed = ReChordColorTokens.dark.accentRed
    static let spotifyGreen = ReChordColorTokens.dark.spotifyGreen

    static let glassEdge = Color.white.opacity(0.14)
    static let hairline = Color.white.opacity(0.08)

    /// Bottom padding required for scrollable pages so content clears the floating
    /// bottom bar (+ optional Mini Player pill) and home indicator without overlap.
    static func bottomScrollClearance(hasActiveTrack: Bool) -> CGFloat {
        hasActiveTrack ? 216 : 144
    }
}

/// Crisp vector monogram matching ReChord's top-left brand emblem on Home.
struct ReChordLogoMark: View {
    var size: CGFloat = 28
    @Environment(\.rechordPalette) private var palette

    var body: some View {
        ZStack {
            Circle()
                .stroke(palette.primary, lineWidth: size * 0.085)
                .frame(width: size, height: size)
            Circle()
                .trim(from: 0.08, to: 0.72)
                .stroke(palette.primary.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.065, lineCap: .round))
                .frame(width: size * 0.66, height: size * 0.66)
                .rotationEffect(.degrees(-28))
            HStack(spacing: size * 0.06) {
                Capsule().fill(palette.primary).frame(width: size * 0.07, height: size * 0.22)
                Capsule().fill(palette.primary).frame(width: size * 0.07, height: size * 0.34)
                Capsule().fill(palette.primary).frame(width: size * 0.07, height: size * 0.20)
            }
        }
        .accessibilityLabel(AppearanceSettings.shared.effectiveAppName)
    }
}

/// Circular translucent Liquid Glass button used in top bars and detached Search.
struct ReChordGlassCircleButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 42
    var iconSize: CGFloat = 17
    var isActive: Bool = false
    let action: () -> Void

    @Environment(\.rechordPalette) private var palette

    var body: some View {
        Button(action: action) {
            Group {
                if isActive {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(palette.onPrimary)
                        .frame(width: size, height: size)
                        .background(Circle().fill(palette.primary))
                        .overlay(
                            Circle()
                                .stroke(palette.glassEdge, lineWidth: 0.8)
                        )
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(palette.glassContent)
                        .frame(width: size, height: size)
                        .rechordGlassCircle(style: .regular, interactive: true)
                }
            }
            .shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.14), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Outlined pill badge matching upstream ReChord's `Hi-Res` badge on track rows.
struct HiResPillBadge: View {
    @Environment(\.rechordPalette) private var palette

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "waveform")
                .font(.system(size: 8.5, weight: .bold))
            Text("Hi-Res")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(palette.onSurface.opacity(0.88))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(palette.onSurface.opacity(0.06), in: Capsule())
        .overlay(
            Capsule().stroke(palette.onSurface.opacity(0.28), lineWidth: 0.8)
        )
        .accessibilityLabel("Hi-Res Audio")
    }
}

/// Extracted ambient color palette used to tint Now Playing's mesh gradient backdrop.
struct ArtworkMeshPalette: Equatable, Sendable {
    let top: Color
    let middle: Color
    let bottom: Color
    let accent: Color

    static let fallback = ArtworkMeshPalette(
        top: Color(red: 0.14, green: 0.16, blue: 0.22),
        middle: Color(red: 0.08, green: 0.09, blue: 0.13),
        bottom: Color(red: 0.04, green: 0.04, blue: 0.06),
        accent: Color(red: 0.72, green: 0.84, blue: 0.96)
    )

    static func extract(from image: UIImage) -> ArtworkMeshPalette {
        guard let cgImage = image.cgImage else { return .fallback }
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .fallback
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var topR = 0.0, topG = 0.0, topB = 0.0, topCount = 0.0
        var botR = 0.0, botG = 0.0, botB = 0.0, botCount = 0.0
        var vibrantR = 0.0, vibrantG = 0.0, vibrantB = 0.0, bestSat = -1.0

        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * 4
                let r = Double(pixels[offset]) / 255.0
                let g = Double(pixels[offset + 1]) / 255.0
                let b = Double(pixels[offset + 2]) / 255.0
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0.0

                if y < size / 2 {
                    topR += r; topG += g; topB += b; topCount += 1
                } else {
                    botR += r; botG += g; botB += b; botCount += 1
                }

                let score = sat * maxC
                if score > bestSat && maxC > 0.25 {
                    bestSat = score
                    vibrantR = r; vibrantG = g; vibrantB = b
                }
            }
        }

        let avgTopR = topCount > 0 ? topR / topCount : 0.14
        let avgTopG = topCount > 0 ? topG / topCount : 0.16
        let avgTopB = topCount > 0 ? topB / topCount : 0.22

        let avgBotR = botCount > 0 ? botR / botCount : 0.06
        let avgBotG = botCount > 0 ? botG / botCount : 0.07
        let avgBotB = botCount > 0 ? botB / botCount : 0.10

        let topColor = Color(
            red: max(0.06, min(0.38, avgTopR * 0.52)),
            green: max(0.06, min(0.38, avgTopG * 0.52)),
            blue: max(0.08, min(0.42, avgTopB * 0.52))
        )
        let midColor = Color(
            red: max(0.05, min(0.30, (avgTopR + avgBotR) * 0.22)),
            green: max(0.05, min(0.30, (avgTopG + avgBotG) * 0.22)),
            blue: max(0.06, min(0.34, (avgTopB + avgBotB) * 0.22))
        )
        let botColor = Color(
            red: max(0.03, min(0.20, avgBotR * 0.34)),
            green: max(0.03, min(0.20, avgBotG * 0.34)),
            blue: max(0.04, min(0.24, avgBotB * 0.34))
        )

        let accentColor: Color
        if bestSat > 0.18 {
            accentColor = Color(
                red: min(1.0, vibrantR * 0.65 + 0.35),
                green: min(1.0, vibrantG * 0.65 + 0.35),
                blue: min(1.0, vibrantB * 0.65 + 0.35)
            )
        } else {
            accentColor = Color.white
        }

        return ArtworkMeshPalette(top: topColor, middle: midColor, bottom: botColor, accent: accentColor)
    }
}

extension TimeFormatting {
    static func hoursMinutes(_ totalSeconds: Double) -> String {
        guard totalSeconds.isFinite, totalSeconds > 0 else { return "0m" }
        let totalMins = Int((totalSeconds / 60.0).rounded())
        let hours = totalMins / 60
        let mins = totalMins % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(max(1, mins))m"
    }
}
