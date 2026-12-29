// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

/// Target sizing tier for remote artwork so list rows do not decode unscaled `=s0` hero images (`NEW-04`).
public enum ArtworkResolutionTier: String, Equatable, Sendable {
    /// Small rows, Queue items, Mini Player (`40–64 pt`): `=w256-h256-l90-rj`, Spotify `300px`, YT `mqdefault`.
    case thumbnail
    /// Medium shelf/grid cards (`120–180 pt`): `=w544-h544-l90-rj`, Spotify `640px`, YT `hqdefault`.
    case card
    /// Full-bleed Now Playing and detail hero headers: `=s0`, Spotify `640px`, YT `maxresdefault`.
    case hero
}

/// Pure, offline-testable artwork URL resolver that picks CDN sizing appropriate for the display tier.
public enum ArtworkURLResolver {
    public static func highResURL(from url: URL) -> URL {
        resolvedURL(from: url, tier: .hero)
    }

    /// Ordered, deduplicated artwork fetch candidates from highest resolution down to the original URL.
    /// Ensures YouTube thumbnails without a 1280px `maxresdefault.jpg` fall back to `sddefault.jpg` / `hqdefault.jpg`
    /// instead of failing or sticking with tiny `60px`/`120px` search thumbnails.
    public static func downloadCandidateURLs(from url: URL) -> [URL] {
        var candidates: [URL] = []
        func appendUnique(_ candidate: URL) {
            if !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }

        appendUnique(resolvedURL(from: url, tier: .hero))

        if let host = url.host?.lowercased(), host == "i.ytimg.com" || host == "img.youtube.com" {
            let raw = url.absoluteString
            let baseWithoutQuery = raw.split(separator: "?", maxSplits: 1).first.map(String.init) ?? raw
            for suffix in ["/maxresdefault.jpg", "/hqdefault.jpg", "/mqdefault.jpg", "/sddefault.jpg", "/default.jpg"] {
                if baseWithoutQuery.hasSuffix(suffix),
                   let sd = URL(string: baseWithoutQuery.replacingOccurrences(of: suffix, with: "/sddefault.jpg")) {
                    appendUnique(sd)
                    break
                }
            }
        }

        appendUnique(resolvedURL(from: url, tier: .card))
        appendUnique(url)
        return candidates
    }

    public static func resolvedURL(from url: URL, tier: ArtworkResolutionTier) -> URL {
        guard let host = url.host?.lowercased() else { return url }
        let raw = url.absoluteString

        // Google / YouTube Music CDN (`lh3.googleusercontent.com`, `yt3.ggpht.com`, etc.)
        if host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com") {
            let targetSuffix: String
            switch tier {
            case .thumbnail: targetSuffix = "w256-h256-l90-rj"
            case .card: targetSuffix = "w544-h544-l90-rj"
            case .hero: targetSuffix = "s0"
            }
            if let eqRange = raw.range(of: "=", options: .backwards) {
                let suffix = String(raw[eqRange.upperBound...])
                let isSizingParam = suffix.hasPrefix("w") || suffix.hasPrefix("s") || suffix.hasPrefix("h")
                if isSizingParam, suffix != targetSuffix,
                   let upgraded = URL(string: String(raw[..<eqRange.lowerBound]) + "=\(targetSuffix)") {
                    return upgraded
                }
            }
            return url
        }

        // Spotify CDN (`i.scdn.co`, `mosaic.scdn.co`)
        if host == "i.scdn.co" {
            let targetCode = (tier == .thumbnail) ? "ab67616d00001e02" : "ab67616d0000b273"
            let upgradedString = raw
                .replacingOccurrences(of: "ab67616d00004851", with: targetCode)
                .replacingOccurrences(of: "ab67616d00001e02", with: targetCode)
                .replacingOccurrences(of: "ab67616d0000b273", with: targetCode)
            if upgradedString != raw, let upgraded = URL(string: upgradedString) {
                return upgraded
            }
            return url
        }
        if host == "mosaic.scdn.co" {
            let targetDim = (tier == .thumbnail) ? "300" : "640"
            let upgradedString = raw
                .replacingOccurrences(of: "mosaic.scdn.co/60/", with: "mosaic.scdn.co/\(targetDim)/")
                .replacingOccurrences(of: "mosaic.scdn.co/300/", with: "mosaic.scdn.co/\(targetDim)/")
                .replacingOccurrences(of: "mosaic.scdn.co/640/", with: "mosaic.scdn.co/\(targetDim)/")
            if upgradedString != raw, let upgraded = URL(string: upgradedString) {
                return upgraded
            }
            return url
        }

        // YouTube video thumbnails (`i.ytimg.com`, `img.youtube.com`)
        if host == "i.ytimg.com" || host == "img.youtube.com" {
            let baseWithoutQuery = raw.split(separator: "?", maxSplits: 1).first.map(String.init) ?? raw
            let targetFile: String
            switch tier {
            case .thumbnail: targetFile = "/mqdefault.jpg"
            case .card: targetFile = "/hqdefault.jpg"
            case .hero: targetFile = "/maxresdefault.jpg"
            }
            for candidate in ["/maxresdefault.jpg", "/hqdefault.jpg", "/mqdefault.jpg", "/sddefault.jpg", "/default.jpg"] {
                if baseWithoutQuery.hasSuffix(candidate),
                   let upgraded = URL(string: baseWithoutQuery.replacingOccurrences(of: candidate, with: targetFile)),
                   upgraded != url {
                    return upgraded
                }
            }
        }

        return url
    }
}

struct ArtworkView: View {
    let image: UIImage?
    let remoteURL: URL?
    let cornerRadius: CGFloat
    let resolution: ArtworkResolutionTier

    @Environment(\.rechordPalette) private var palette
    @State private var useFallbackURL = false

    init(
        image: UIImage?,
        remoteURL: URL? = nil,
        cornerRadius: CGFloat = 10,
        resolution: ArtworkResolutionTier = .card
    ) {
        self.image = image
        self.remoteURL = remoteURL
        self.cornerRadius = cornerRadius
        self.resolution = resolution
    }

    private var activeRemoteURL: URL? {
        guard let remoteURL else { return nil }
        if useFallbackURL {
            return remoteURL
        }
        return ArtworkURLResolver.resolvedURL(from: remoteURL, tier: resolution)
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else if let activeRemoteURL {
                    AsyncImage(url: activeRemoteURL) { phase in
                        switch phase {
                        case .success(let loaded):
                            loaded
                                .resizable()
                                .interpolation(.high)
                                .scaledToFill()
                        case .failure:
                            placeholder
                                .onAppear {
                                    if !useFallbackURL, let remoteURL, activeRemoteURL != remoteURL {
                                        useFallbackURL = true
                                    }
                                }
                        case .empty:
                            placeholder
                        @unknown default:
                            placeholder
                        }
                    }
                    .id(activeRemoteURL)
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onChange(of: remoteURL) { _, _ in
                useFallbackURL = false
            }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [
                    palette.surfaceContainerHigh,
                    palette.surfaceContainer,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(palette.onSurfaceVariant.opacity(0.45))
        }
    }
}

enum TimeFormatting {
    static func mmss(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
