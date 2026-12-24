// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class CatalogAndSearchTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.rechord.tests.catalog.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testSearchHistoryStoreDeduplicatesCapsAndPersists() {
        let store = SearchHistoryStore(defaults: defaults, key: "test.history", maxCount: 3)
        store.record("  Stars Align  ")
        store.record("City Pop")
        store.record("stars align") // case-insensitive dedupe -> moves to front
        XCTAssertEqual(store.queries, ["stars align", "City Pop"])

        store.record("Lo-Fi")
        store.record("OPM") // exceeds cap 3 -> drops oldest ("City Pop")
        XCTAssertEqual(store.queries, ["OPM", "Lo-Fi", "stars align"])

        store.remove("lo-fi")
        XCTAssertEqual(store.queries, ["OPM", "stars align"])

        let reloaded = SearchHistoryStore(defaults: defaults, key: "test.history", maxCount: 3)
        XCTAssertEqual(reloaded.queries, ["OPM", "stars align"])

        reloaded.clear()
        XCTAssertTrue(reloaded.queries.isEmpty)
    }

    func testSearchResultGroupingProducesTopResultArtistsAndAlbums() {
        let t1 = Track(
            relativePath: "yt/v1",
            fileName: "v1.m4a",
            format: .m4a,
            title: "Psycho",
            artist: "Red Velvet",
            album: "The ReVe Festival Finale",
            durationSeconds: 210,
            youtubeVideoId: "v1"
        )
        let t2 = Track(
            relativePath: "yt/v2",
            fileName: "v2.m4a",
            format: .m4a,
            title: "Bad Boy",
            artist: "red velvet",
            album: "The Perfect Red Velvet",
            durationSeconds: 211,
            youtubeVideoId: "v2"
        )
        let t3 = Track(
            relativePath: "yt/v3",
            fileName: "v3.m4a",
            format: .m4a,
            title: "Love Dive",
            artist: "IVE",
            album: "YouTube Music",
            durationSeconds: 177,
            youtubeVideoId: "v3"
        )

        let tracks = [t1, t2, t3]
        XCTAssertEqual(SearchResultGrouping.topResult(from: tracks)?.youtubeVideoId, "v1")

        let artists = SearchResultGrouping.artistGroups(from: tracks)
        XCTAssertEqual(artists.count, 2)
        XCTAssertEqual(artists[0].artist, "Red Velvet")
        XCTAssertEqual(artists[0].tracks.count, 2)
        XCTAssertEqual(artists[1].artist, "IVE")

        let albums = SearchResultGrouping.albumGroups(from: tracks)
        XCTAssertEqual(albums.count, 2) // "YouTube Music" placeholder excluded
        XCTAssertEqual(albums.map(\.album), ["The ReVe Festival Finale", "The Perfect Red Velvet"])
    }

    func testExploreAndRadioCatalogsHaveUniqueNonEmptyEntries() {
        XCTAssertEqual(ExploreMoodCatalog.coreMoods.count, 7)
        XCTAssertEqual(ExploreMoodCatalog.genresAndMoods.count, 12)
        XCTAssertEqual(Set(ExploreMoodCatalog.coreMoods.map(\.id)).count, 7)
        XCTAssertEqual(Set(ExploreMoodCatalog.genresAndMoods.map(\.id)).count, 12)
        XCTAssertTrue(ExploreMoodCatalog.genresAndMoods.allSatisfy { !$0.searchQuery.isEmpty })

        XCTAssertEqual(RadioStationCatalog.signatureStations.count, 6)
        XCTAssertEqual(RadioStationCatalog.madeForYou.count, 4)
        XCTAssertEqual(Set(RadioStationCatalog.signatureStations.map(\.id)).count, 6)
        XCTAssertTrue(RadioStationCatalog.signatureStations.allSatisfy { !$0.searchQuery.isEmpty })
    }

    // MARK: - SearchTypeaheadStore Tests

    func testScopeSwitcherVisibilityMatchesEmptyTrimmedQuery() {
        XCTAssertTrue(SearchTypeaheadStore.shouldShowScopeSwitcher(query: ""))
        XCTAssertTrue(SearchTypeaheadStore.shouldShowScopeSwitcher(query: "   \t\n  "))
        XCTAssertFalse(SearchTypeaheadStore.shouldShowScopeSwitcher(query: "a"))
        XCTAssertFalse(SearchTypeaheadStore.shouldShowScopeSwitcher(query: "  City Pop  "))
    }

    func testTypeaheadRankingDeduplicatesHistoryBeforeLocalAndCapsResults() {
        let history = SearchHistoryStore(defaults: defaults, key: "test.typeahead.history", maxCount: 10)
        history.record("Night City")
        history.record("City Pop")
        history.record("Acoustic")

        let localTracks = [
            Track(
                relativePath: "local/1.flac",
                fileName: "1.flac",
                format: .flac,
                title: "City Pop", // duplicates history entry (case-insensitive)
                artist: "City Lights",
                album: "Midnight City",
                durationSeconds: 200
            ),
            Track(
                relativePath: "local/2.flac",
                fileName: "2.flac",
                format: .flac,
                title: "Cityscape",
                artist: "Unknown Artist",
                album: "YouTube Music",
                durationSeconds: 180
            ),
            Track(
                relativePath: "local/3.flac",
                fileName: "3.flac",
                format: .flac,
                title: "Electric City",
                artist: "Citizen",
                album: "City Dreams",
                durationSeconds: 210
            ),
        ]

        let ranked = SearchTypeaheadStore.rankedTextSuggestions(
            query: "  city ",
            historyQueries: history.queries,
            localTracks: localTracks,
            limit: 5
        )

        // History matches come first (prefix "City Pop" before substring "Night City"),
        // then local prefix matches ("City Lights", "Cityscape", "City Dreams"), capped at 5,
        // with case-insensitive deduplication of "City Pop" ("Citizen" does not contain "city").
        XCTAssertEqual(ranked.map(\.text), [
            "City Pop",
            "Night City",
            "City Lights",
            "Cityscape",
            "City Dreams"
        ])
        XCTAssertEqual(ranked.map(\.source), [
            .history,
            .history,
            .localArtist,
            .localTrack,
            .localAlbum
        ])

        // Empty or whitespace query yields no suggestions.
        XCTAssertTrue(
            SearchTypeaheadStore.rankedTextSuggestions(
                query: "   ",
                historyQueries: history.queries,
                localTracks: localTracks
            ).isEmpty
        )
    }

    @MainActor
    func testTypeaheadDebounceOnlyFiresFinalQueryOnce() async throws {
        actor QueryRecorder {
            private(set) var queries: [String] = []
            func record(_ q: String) { queries.append(q) }
        }

        let recorder = QueryRecorder()
        let finalTrack = Track(
            relativePath: "yt/abc123",
            fileName: "abc123.m4a",
            format: .m4a,
            title: "Stars Align",
            artist: "K/DA",
            album: "ALL OUT",
            durationSeconds: 205,
            youtubeVideoId: "abc123"
        )

        let store = SearchTypeaheadStore(
            debounceNanoseconds: 45_000_000, // 45ms fast deterministic debounce
            onlineSearch: { query in
                await recorder.record(query)
                return [finalTrack]
            }
        )

        store.updateQuery("s", historyQueries: [], localTracks: [])
        try await Task.sleep(nanoseconds: 10_000_000)
        store.updateQuery("st", historyQueries: [], localTracks: [])
        try await Task.sleep(nanoseconds: 10_000_000)
        store.updateQuery("stars", historyQueries: [], localTracks: [])

        // Wait past the debounce window for the final query to settle.
        try await Task.sleep(nanoseconds: 100_000_000)

        let invoked = await recorder.queries
        XCTAssertEqual(invoked, ["stars"])
        XCTAssertEqual(store.mediaSuggestions, [finalTrack])
        XCTAssertFalse(store.isLoadingOnline)
    }

    @MainActor
    func testTypeaheadSuppressesStaleOutOfOrderResponsesAndClearCancelsInFlight() async throws {
        let slowTrack = Track(
            relativePath: "yt/slow1",
            fileName: "slow1.m4a",
            format: .m4a,
            title: "Stale Slow Result",
            artist: "Old Artist",
            album: "Old Album",
            durationSeconds: 180,
            youtubeVideoId: "slow1"
        )
        let fastTrack = Track(
            relativePath: "yt/fast2",
            fileName: "fast2.m4a",
            format: .m4a,
            title: "Fresh Fast Result",
            artist: "New Artist",
            album: "New Album",
            durationSeconds: 190,
            youtubeVideoId: "fast2"
        )

        let store = SearchTypeaheadStore(
            debounceNanoseconds: 5_000_000, // 5ms
            onlineSearch: { query in
                if query == "first" {
                    // Simulate a slow network call that ignores cancellation and returns late.
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    return [slowTrack]
                } else {
                    try? await Task.sleep(nanoseconds: 15_000_000)
                    return [fastTrack]
                }
            }
        )

        // Trigger slow "first" query and allow it to pass debounce into the async provider.
        store.updateQuery("first", historyQueries: [], localTracks: [])
        try await Task.sleep(nanoseconds: 20_000_000)

        // Supersede with faster "second" query.
        store.updateQuery("second", historyQueries: [], localTracks: [])
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.mediaSuggestions, [fastTrack])
        XCTAssertFalse(store.isLoadingOnline)

        // Wait until after the slow "first" closure finishes; it must NOT overwrite "second".
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(store.mediaSuggestions, [fastTrack])
        XCTAssertFalse(store.isLoadingOnline)

        // Now verify clear() cancels/suppresses an in-flight request.
        store.updateQuery("first", historyQueries: [], localTracks: [])
        try await Task.sleep(nanoseconds: 20_000_000)
        store.clear()
        XCTAssertTrue(store.textSuggestions.isEmpty)
        XCTAssertTrue(store.mediaSuggestions.isEmpty)
        XCTAssertFalse(store.isLoadingOnline)

        try await Task.sleep(nanoseconds: 130_000_000)
        XCTAssertTrue(store.mediaSuggestions.isEmpty)
        XCTAssertFalse(store.isLoadingOnline)
    }
}
