// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

/// Pure, offline-testable artwork URL upgrader that requests original/maximum-resolution cover art
/// from Google/YouTube Music, Spotify, and YouTube image CDNs.
public enum ArtworkURLResolver {
    public static func highResURL(from url: URL) -> URL {
        guard let host = url.host?.lowercased() else { return url }
        let raw = url.absoluteString

        // Google / YouTube Music CDN (`lh3.googleusercontent.com`, `yt3.ggpht.com`, etc.):
        // `=s0` requests the original unscaled image resolution instead of `=w544-h544-l90-rj` or `=w120-h120`.
        if host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com") {
            if let eqRange = raw.range(of: "=", options: .backwards) {
                let suffix = String(raw[eqRange.upperBound...])
                let isSizingParam = suffix.hasPrefix("w") || suffix.hasPrefix("s") || suffix.hasPrefix("h")
                if isSizingParam, suffix != "s0",
                   let upgraded = URL(string: String(raw[..<eqRange.lowerBound]) + "=s0") {
                    return upgraded
                }
            }
            return url
        }

        // Spotify CDN (`i.scdn.co`, `mosaic.scdn.co`): upgrade 64px (`ab67616d00004851`) and 300px (`ab67616d00001e02`)
        // album/track covers to Spotify's full 640px original (`ab67616d0000b273`), and playlist mosaics to 640px.
        if host == "i.scdn.co" {
            let upgradedString = raw
                .replacingOccurrences(of: "ab67616d00004851", with: "ab67616d0000b273")
                .replacingOccurrences(of: "ab67616d00001e02", with: "ab67616d0000b273")
            if upgradedString != raw, let upgraded = URL(string: upgradedString) {
                return upgraded
            }
            return url
        }
        if host == "mosaic.scdn.co" {
            let upgradedString = raw
                .replacingOccurrences(of: "mosaic.scdn.co/60/", with: "mosaic.scdn.co/640/")
                .replacingOccurrences(of: "mosaic.scdn.co/300/", with: "mosaic.scdn.co/640/")
            if upgradedString != raw, let upgraded = URL(string: upgradedString) {
                return upgraded
            }
            return url
        }

        // YouTube video thumbnails (`i.ytimg.com`, `img.youtube.com`): request clean `maxresdefault.jpg`
        // without signed `?sqp=...&rs=...` crop params (ArtworkView automatically falls back to `remoteURL` on 404).
        if host == "i.ytimg.com" || host == "img.youtube.com" {
            let baseWithoutQuery = raw.split(separator: "?", maxSplits: 1).first.map(String.init) ?? raw
            for candidate in ["/hqdefault.jpg", "/mqdefault.jpg", "/sddefault.jpg", "/default.jpg"] {
                if baseWithoutQuery.hasSuffix(candidate),
                   let upgraded = URL(string: baseWithoutQuery.replacingOccurrences(of: candidate, with: "/maxresdefault.jpg")) {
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

    @State private var useFallbackURL = false

    init(image: UIImage?, remoteURL: URL? = nil, cornerRadius: CGFloat = 10) {
        self.image = image
        self.remoteURL = remoteURL
        self.cornerRadius = cornerRadius
    }

    private var activeRemoteURL: URL? {
        guard let remoteURL else { return nil }
        if useFallbackURL {
            return remoteURL
        }
        return ArtworkURLResolver.highResURL(from: remoteURL)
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
                    ReChordTheme.surfaceElevated,
                    ReChordTheme.surface,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(0.32))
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
