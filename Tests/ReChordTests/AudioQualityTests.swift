// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class AudioQualityTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "rechord.tests.audioquality.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    private func makeAdaptivePlayerJSON(formats: [[String: Any]]) throws -> Data {
        let root: [String: Any] = [
            "playabilityStatus": ["status": "OK"],
            "streamingData": [
                "adaptiveFormats": formats
            ],
        ]
        return try JSONSerialization.data(withJSONObject: root)
    }

    private var standardThreeTierFormats: [[String: Any]] {
        [
            [
                "itag": 251,
                "url": "https://example.googlevideo.com/videoplayback?itag=251",
                "mimeType": "audio/webm; codecs=\"opus\"",
                "bitrate": 160_000,
                "audioSampleRate": "48000",
            ],
            [
                "itag": 139,
                "url": "https://example.googlevideo.com/videoplayback?itag=139",
                "mimeType": "audio/mp4; codecs=\"mp4a.40.5\"",
                "bitrate": 48_800,
                "audioSampleRate": "22050",
            ],
            [
                "itag": 140,
                "url": "https://example.googlevideo.com/videoplayback?itag=140",
                "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                "bitrate": 129_500,
                "audioSampleRate": "44100",
            ],
            [
                "itag": 141,
                "url": "https://example.googlevideo.com/videoplayback?itag=141",
                "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                "bitrate": 256_000,
                "audioSampleRate": "44100",
            ],
        ]
    }

    func testLowQualitySelectsItag139() throws {
        let data = try makeAdaptivePlayerJSON(formats: standardThreeTierFormats)
        let client = YouTubeMusicClient.streamClients[0]

        let candidates = YouTubeMusicClient.parsePlayerCandidates(
            data: data,
            client: client,
            audioQuality: .low,
            isMetered: false
        )
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates[0].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=139")
        // Fallback order above 70kbps target should be ascending (140 before 141)
        XCTAssertEqual(candidates[1].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=140")
        XCTAssertEqual(candidates[2].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=141")
    }

    func testHighQualitySelectsItag140() throws {
        let data = try makeAdaptivePlayerJSON(formats: standardThreeTierFormats)
        let client = YouTubeMusicClient.streamClients[0]

        let candidates = YouTubeMusicClient.parsePlayerCandidates(
            data: data,
            client: client,
            audioQuality: .high,
            isMetered: false
        )
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates[0].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=140")
        XCTAssertEqual(candidates[1].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=139")
        XCTAssertEqual(candidates[2].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=141")
    }

    func testHighestQualitySelectsItag141() throws {
        let data = try makeAdaptivePlayerJSON(formats: standardThreeTierFormats)
        let client = YouTubeMusicClient.streamClients[0]

        let candidates = YouTubeMusicClient.parsePlayerCandidates(
            data: data,
            client: client,
            audioQuality: .highest,
            isMetered: false
        )
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates[0].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=141")
        XCTAssertEqual(candidates[1].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=140")
        XCTAssertEqual(candidates[2].url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=139")
    }

    func testAutoQualityRespectsMeteredVsUnmeteredNetwork() throws {
        let data = try makeAdaptivePlayerJSON(formats: standardThreeTierFormats)
        let client = YouTubeMusicClient.streamClients[0]

        let unmetered = YouTubeMusicClient.parsePlayerResponse(
            data: data,
            client: client,
            audioQuality: .auto,
            isMetered: false
        )
        XCTAssertEqual(unmetered?.url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=141")

        let metered = YouTubeMusicClient.parsePlayerResponse(
            data: data,
            client: client,
            audioQuality: .auto,
            isMetered: true
        )
        XCTAssertEqual(metered?.url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=140")
    }

    func testLowQualityFallsBackToLowestAboveTargetWhenNo48kExists() throws {
        let formats: [[String: Any]] = [
            [
                "itag": 141,
                "url": "https://example.googlevideo.com/videoplayback?itag=141",
                "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                "bitrate": 256_000,
                "audioSampleRate": "44100",
            ],
            [
                "itag": 140,
                "url": "https://example.googlevideo.com/videoplayback?itag=140",
                "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                "bitrate": 129_500,
                "audioSampleRate": "44100",
            ],
        ]
        let data = try makeAdaptivePlayerJSON(formats: formats)
        let client = YouTubeMusicClient.streamClients[0]

        let resolved = YouTubeMusicClient.parsePlayerResponse(
            data: data,
            client: client,
            audioQuality: .low,
            isMetered: false
        )
        XCTAssertEqual(resolved?.url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=140")
    }

    func testAudioQualityPreferencesPersistsAndDefaultsToAuto() {
        XCTAssertEqual(AudioQualityPreferences.currentAudioQuality(defaults: defaults), .auto)
        let prefs = AudioQualityPreferences(defaults: defaults)
        XCTAssertEqual(prefs.audioQuality, .auto)

        prefs.audioQuality = .low
        XCTAssertEqual(AudioQualityPreferences.currentAudioQuality(defaults: defaults), .low)

        let reloaded = AudioQualityPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.audioQuality, .low)
    }

    func testNetworkPathSnapshotMeteredCoversExpensiveAndConstrained() {
        XCTAssertFalse(NetworkPathSnapshot(isExpensive: false, isConstrained: false).isMetered)
        XCTAssertTrue(NetworkPathSnapshot(isExpensive: true, isConstrained: false).isMetered)
        XCTAssertTrue(NetworkPathSnapshot(isExpensive: false, isConstrained: true).isMetered)
        XCTAssertTrue(NetworkPathSnapshot(isExpensive: true, isConstrained: true).isMetered)
    }
}
