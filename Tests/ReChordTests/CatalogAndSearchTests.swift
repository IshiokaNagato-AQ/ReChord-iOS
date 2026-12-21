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
}
