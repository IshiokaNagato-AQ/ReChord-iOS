// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

/// Design tokens matching upstream ReChord (dabestakoh/ReChord) OLED Liquid Glass theme.
enum ReChordTheme {
    static let background = Color.black
    static let surface = Color(red: 0.051, green: 0.051, blue: 0.059)          // #0D0D0F
    static let surfaceContainer = Color(red: 0.078, green: 0.078, blue: 0.086) // #141416
    static let surfaceElevated = Color(red: 0.110, green: 0.110, blue: 0.118)  // #1C1C1E
    static let surfaceHigh = Color(red: 0.141, green: 0.141, blue: 0.149)      // #242426
    static let outline = Color(red: 0.173, green: 0.173, blue: 0.180)          // #2C2C2E
    static let secondaryText = Color(red: 0.557, green: 0.557, blue: 0.576)    // #8E8E93
    static let accentRed = Color(red: 0.980, green: 0.176, blue: 0.282)        // #FA2D48
    static let spotifyGreen = Color(red: 0.114, green: 0.725, blue: 0.329)     // #1DB954

    static let glassEdge = Color.white.opacity(0.14)
    static let hairline = Color.white.opacity(0.08)

    /// Bottom padding required for scrollable pages so content clears the floating
    /// bottom bar (+ optional Mini Player pill).
    static func bottomScrollClearance(hasActiveTrack: Bool) -> CGFloat {
        hasActiveTrack ? 170 : 104
    }
}

/// Crisp vector monogram matching ReChord's top-left brand emblem on Home.
struct ReChordLogoMark: View {
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white, lineWidth: size * 0.085)
                .frame(width: size, height: size)
            Circle()
                .trim(from: 0.08, to: 0.72)
                .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.065, lineCap: .round))
                .frame(width: size * 0.66, height: size * 0.66)
                .rotationEffect(.degrees(-28))
            HStack(spacing: size * 0.06) {
                Capsule().fill(.white).frame(width: size * 0.07, height: size * 0.22)
                Capsule().fill(.white).frame(width: size * 0.07, height: size * 0.34)
                Capsule().fill(.white).frame(width: size * 0.07, height: size * 0.20)
            }
        }
        .accessibilityLabel("ReChord")
    }
}

/// Circular translucent glass button used in top bars and detached Search.
struct ReChordGlassCircleButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 42
    var iconSize: CGFloat = 17
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isActive ? Color.black : Color.white)
                .frame(width: size, height: size)
                .background {
                    if isActive {
                        Circle().fill(Color.white)
                    } else {
                        Circle()
                            .fill(.ultraThinMaterial)
                            .overlay(Circle().fill(Color.black.opacity(0.35)))
                    }
                }
                .overlay(
                    Circle()
                        .stroke(ReChordTheme.glassEdge, lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Outlined pill badge matching upstream ReChord's `Hi-Res` badge on track rows.
struct HiResPillBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "waveform")
                .font(.system(size: 8.5, weight: .bold))
            Text("Hi-Res")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.88))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.white.opacity(0.06), in: Capsule())
        .overlay(
            Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.8)
        )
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

        // Deepen background tones so white controls and text always retain strong contrast.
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

        // Brighten the extracted vibrant hue for title/scrubber/transport highlights.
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
