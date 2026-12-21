// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Catalog & search models adapted from dabestakoh/ReChord (GPL-3.0):
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/ExploreScreen.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/MixesScreen.kt
//   - sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/SearchScreen.kt

import Foundation
import Observation

/// Mood or genre tile displayed on Home ("Find Your Mood") and Explore ("Moods & Genres").
public struct ExploreMoodItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let searchQuery: String
    public let stripeHex: UInt32
    public let secondaryHex: UInt32
    public let systemImage: String

    public init(
        id: String,
        title: String,
        subtitle: String,
        searchQuery: String,
        stripeHex: UInt32,
        secondaryHex: UInt32,
        systemImage: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.searchQuery = searchQuery
        self.stripeHex = stripeHex
        self.secondaryHex = secondaryHex
        self.systemImage = systemImage
    }
}

public enum ExploreMoodCatalog {
    /// 7 core moods for Home's "Find Your Mood" horizontal shelf.
    public static let coreMoods: [ExploreMoodItem] = [
        ExploreMoodItem(id: "mood_chill", title: "Chill", subtitle: "Unwind & relax", searchQuery: "Chill Lo-Fi Acoustic Mix", stripeHex: 0x2B5876, secondaryHex: 0x4E4376, systemImage: "moon.stars.fill"),
        ExploreMoodItem(id: "mood_focus", title: "Focus", subtitle: "Deep work beats", searchQuery: "Deep Focus Instrumental Beats", stripeHex: 0x1D4350, secondaryHex: 0x4A7C59, systemImage: "brain.head.profile"),
        ExploreMoodItem(id: "mood_energy", title: "Energy", subtitle: "Upbeat anthems", searchQuery: "High Energy Pop Dance Hits", stripeHex: 0xB83B5E, secondaryHex: 0xF08A5D, systemImage: "bolt.fill"),
        ExploreMoodItem(id: "mood_workout", title: "Workout", subtitle: "Push the pace", searchQuery: "Workout Gym Hype Mix", stripeHex: 0xC0392B, secondaryHex: 0x8E44AD, systemImage: "figure.run"),
        ExploreMoodItem(id: "mood_latenight", title: "Late Night", subtitle: "After-hours vibes", searchQuery: "Late Night R&B Chill", stripeHex: 0x232526, secondaryHex: 0x414345, systemImage: "sparkles"),
        ExploreMoodItem(id: "mood_feelgood", title: "Feel Good", subtitle: "Bright & sunny", searchQuery: "Feel Good Pop Classics", stripeHex: 0xD35400, secondaryHex: 0xF39C12, systemImage: "sun.max.fill"),
        ExploreMoodItem(id: "mood_commute", title: "Commute", subtitle: "Easy drive tracks", searchQuery: "Road Trip Indie Pop Mix", stripeHex: 0x16A085, secondaryHex: 0x2980B9, systemImage: "car.fill"),
    ]

    /// 12 duotone Moods & Genres sleeves for Explore's 2-column grid.
    public static let genresAndMoods: [ExploreMoodItem] = [
        ExploreMoodItem(id: "genre_tophits", title: "Top Hits", subtitle: "Chart toppers", searchQuery: "Top Global Hits", stripeHex: 0xD7263D, secondaryHex: 0x5C162E, systemImage: "flame.fill"),
        ExploreMoodItem(id: "genre_opm", title: "OPM Classics", subtitle: "Pinoy favorites", searchQuery: "OPM Classics Acoustic", stripeHex: 0x1B6CA8, secondaryHex: 0x0F3460, systemImage: "guitars.fill"),
        ExploreMoodItem(id: "genre_lofi", title: "Lo-Fi Beats", subtitle: "Study & chill", searchQuery: "Lo-Fi Chillhop Beats", stripeHex: 0x4B3F72, secondaryHex: 0x1F2041, systemImage: "headphones"),
        ExploreMoodItem(id: "genre_jpop", title: "J-Pop", subtitle: "Tokyo essentials", searchQuery: "J-Pop Top Hits", stripeHex: 0xE84A5F, secondaryHex: 0x2A363B, systemImage: "music.mic"),
        ExploreMoodItem(id: "genre_rnb", title: "R&B Chill", subtitle: "Smooth & soulful", searchQuery: "R&B Chill Vibes", stripeHex: 0x6C5B7B, secondaryHex: 0x355C7D, systemImage: "waveform"),
        ExploreMoodItem(id: "genre_acoustic", title: "Acoustic", subtitle: "Stripped back", searchQuery: "Acoustic Unplugged Covers", stripeHex: 0x8D6E63, secondaryHex: 0x4E342E, systemImage: "music.note"),
        ExploreMoodItem(id: "genre_workout", title: "Workout", subtitle: "High BPM energy", searchQuery: "Workout Pump Up Songs", stripeHex: 0xC0392B, secondaryHex: 0x2C3E50, systemImage: "figure.run"),
        ExploreMoodItem(id: "genre_latenight", title: "Late Night", subtitle: "Midnight drive", searchQuery: "Late Night Drive Synthwave", stripeHex: 0x2C3E50, secondaryHex: 0x1A1A2E, systemImage: "moon.fill"),
        ExploreMoodItem(id: "genre_citypop", title: "City Pop", subtitle: "80s Japanese groove", searchQuery: "Japanese City Pop Classics", stripeHex: 0x2E86AB, secondaryHex: 0xA23B72, systemImage: "building.2.fill"),
        ExploreMoodItem(id: "genre_indie", title: "Indie Folk", subtitle: "Warm & organic", searchQuery: "Indie Folk Chill Mix", stripeHex: 0x3D7A5A, secondaryHex: 0x1E3D2F, systemImage: "leaf.fill"),
        ExploreMoodItem(id: "genre_hiphop", title: "Hip-Hop", subtitle: "Fresh bars & beats", searchQuery: "Hip-Hop Rap Essentials", stripeHex: 0xB8860B, secondaryHex: 0x3E2723, systemImage: "speaker.wave.3.fill"),
        ExploreMoodItem(id: "genre_classical", title: "Classical", subtitle: "Timeless scores", searchQuery: "Classical Piano Orchestra", stripeHex: 0x5D6D7E, secondaryHex: 0x212F3D, systemImage: "pianokeys"),
    ]
}

/// Signature station or Made-for-You mix card on `RadioMixesView`.
public struct RadioStationItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let searchQuery: String
    public let primaryHex: UInt32
    public let secondaryHex: UInt32

    public init(
        id: String,
        title: String,
        subtitle: String,
        searchQuery: String,
        primaryHex: UInt32,
        secondaryHex: UInt32
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.searchQuery = searchQuery
        self.primaryHex = primaryHex
        self.secondaryHex = secondaryHex
    }
}

public enum RadioStationCatalog {
    public static let signatureStations: [RadioStationItem] = [
        RadioStationItem(id: "station_supermix", title: "My Supermix", subtitle: "A personalized blend of favorites and discovery", searchQuery: "Popular Music Mix", primaryHex: 0xE63946, secondaryHex: 0x1D3557),
        RadioStationItem(id: "station_discover", title: "Discover Mix", subtitle: "Fresh tracks tailored to your listening", searchQuery: "Indie Alternative New Music", primaryHex: 0x457B9D, secondaryHex: 0x1D3557),
        RadioStationItem(id: "station_newrelease", title: "New Release Mix", subtitle: "Latest drops from trending artists", searchQuery: "New Music Releases 2026", primaryHex: 0x2A9D8F, secondaryHex: 0x264653),
        RadioStationItem(id: "station_replay", title: "Replay Mix", subtitle: "Songs you keep coming back to", searchQuery: "Most Played Pop Classics", primaryHex: 0xF4A261, secondaryHex: 0x7F4F24),
        RadioStationItem(id: "station_archive", title: "Archive Mix", subtitle: "Throwbacks and timeless cuts", searchQuery: "2000s 2010s Throwback Hits", primaryHex: 0x8338EC, secondaryHex: 0x3A0CA3),
        RadioStationItem(id: "station_focus", title: "Focus Mix", subtitle: "Steady instrumentals and ambient grooves", searchQuery: "Ambient Focus Study Mix", primaryHex: 0x3A86FF, secondaryHex: 0x1B263B),
    ]

    public static let madeForYou: [RadioStationItem] = [
        RadioStationItem(id: "mfy_chill", title: "Chill Mix", subtitle: "Mellow acoustic, lo-fi, and indie favorites for unwinding.", searchQuery: "Chill Indie Acoustic Mix", primaryHex: 0x2B5876, secondaryHex: 0x4E4376),
        RadioStationItem(id: "mfy_energy", title: "Energy Mix", subtitle: "Up-tempo pop, dance, and electronic tracks to keep moving.", searchQuery: "Upbeat Pop Dance Energy", primaryHex: 0xD7263D, secondaryHex: 0xF46036),
        RadioStationItem(id: "mfy_night", title: "Midnight Mix", subtitle: "Late-night R&B, synthwave, and atmospheric grooves.", searchQuery: "Midnight R&B Synthwave", primaryHex: 0x240046, secondaryHex: 0x5A189A),
        RadioStationItem(id: "mfy_acoustic", title: "Unplugged Mix", subtitle: "Intimate live sessions, guitar ballads, and piano covers.", searchQuery: "Unplugged Live Acoustic Sessions", primaryHex: 0x6B705C, secondaryHex: 0x3F4238),
    ]
}

/// Filter tabs for online search results (`SearchScreen.kt`).
public enum SearchFilterKind: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case songs = "Songs"
    case artists = "Artists"
    case albums = "Albums"

    public var id: String { rawValue }
}

/// Pure grouping & ranking helpers for Search results (unit-tested offline).
public enum SearchResultGrouping {
    public struct ArtistGroup: Identifiable, Equatable, Sendable {
        public let id: String
        public let artist: String
        public let tracks: [Track]
    }

    public struct AlbumGroup: Identifiable, Equatable, Sendable {
        public let id: String
        public let album: String
        public let artist: String
        public let tracks: [Track]
    }

    public static func topResult(from tracks: [Track]) -> Track? {
        tracks.first
    }

    public static func artistGroups(from tracks: [Track]) -> [ArtistGroup] {
        var order: [String] = []
        var grouped: [String: (name: String, tracks: [Track])] = [:]
        for track in tracks {
            let trimmed = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = (trimmed, [track])
            } else {
                grouped[key]?.tracks.append(track)
            }
        }
        return order.compactMap { key in
            guard let entry = grouped[key] else { return nil }
            return ArtistGroup(id: key, artist: entry.name, tracks: entry.tracks)
        }
    }

    public static func albumGroups(from tracks: [Track]) -> [AlbumGroup] {
        var order: [String] = []
        var grouped: [String: (album: String, artist: String, tracks: [Track])] = [:]
        for track in tracks {
            let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedAlbum.isEmpty, trimmedAlbum.lowercased() != "youtube music" else { continue }
            let key = trimmedAlbum.lowercased()
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = (trimmedAlbum, track.artist, [track])
            } else {
                grouped[key]?.tracks.append(track)
            }
        }
        return order.compactMap { key in
            guard let entry = grouped[key] else { return nil }
            return AlbumGroup(id: key, album: entry.album, artist: entry.artist, tracks: entry.tracks)
        }
    }
}

/// Persisted recent search history stored in `UserDefaults`.
@Observable
public final class SearchHistoryStore: @unchecked Sendable {
    public static let shared = SearchHistoryStore()

    private let defaults: UserDefaults
    private let storageKey: String
    private let maxCount: Int

    public private(set) var queries: [String] = []

    public init(
        defaults: UserDefaults = .standard,
        key: String = "rechord.searchHistory",
        maxCount: Int = 15
    ) {
        self.defaults = defaults
        self.storageKey = key
        self.maxCount = max(1, maxCount)
        self.queries = defaults.stringArray(forKey: key) ?? []
    }

    public func record(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lowered = trimmed.lowercased()
        queries.removeAll { $0.lowercased() == lowered }
        queries.insert(trimmed, at: 0)
        if queries.count > maxCount {
            queries = Array(queries.prefix(maxCount))
        }
        defaults.set(queries, forKey: storageKey)
    }

    public func remove(_ query: String) {
        let lowered = query.lowercased()
        queries.removeAll { $0.lowercased() == lowered }
        defaults.set(queries, forKey: storageKey)
    }

    public func clear() {
        queries.removeAll()
        defaults.removeObject(forKey: storageKey)
    }
}
