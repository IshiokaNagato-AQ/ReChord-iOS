// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import XCTest
@testable import ReChord

final class SpotifyAccountTests: XCTestCase {

    func testPKCEChallengeMatchesRFC7636Example() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(SpotifyPKCE.codeChallenge(for: verifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testAuthorizationURLHasRequiredParameters() throws {
        let config = SpotifyAuthConfig(clientID: "client-123", redirectURI: "rechord://spotify-callback")
        let url = try XCTUnwrap(SpotifyPKCE.authorizationURL(config: config, verifier: "verifier", state: "state-1"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(values["client_id"], "client-123")
        XCTAssertEqual(values["response_type"], "code")
        XCTAssertEqual(values["redirect_uri"], "rechord://spotify-callback")
        XCTAssertEqual(values["code_challenge_method"], "S256")
        XCTAssertEqual(values["code_challenge"], SpotifyPKCE.codeChallenge(for: "verifier"))
        XCTAssertEqual(values["state"], "state-1")
        XCTAssertTrue(values["scope"]?.contains("user-library-read") == true)
        XCTAssertTrue(values["scope"]?.contains("user-read-recently-played") == true)
        XCTAssertTrue(values["scope"]?.contains("playlist-read-private") == true)
    }

    func testCallbackParsingChecksState() throws {
        let ok = try XCTUnwrap(URL(string: "rechord://spotify-callback?code=abc123&state=xyz"))
        XCTAssertEqual(SpotifyPKCE.authorizationCode(from: ok, expectedState: "xyz"), "abc123")
        XCTAssertNil(SpotifyPKCE.authorizationCode(from: ok, expectedState: "other"))
        let denied = try XCTUnwrap(URL(string: "rechord://spotify-callback?error=access_denied&state=xyz"))
        XCTAssertNil(SpotifyPKCE.authorizationCode(from: denied, expectedState: "xyz"))
    }

    func testConfigFromValues() {
        let empty = SpotifyAuthConfig(clientID: "")
        XCTAssertFalse(empty.isConfigured)
        XCTAssertEqual(empty.callbackScheme, "rechord")
        let placeholder = SpotifyAuthConfig(clientID: "$(SPOTIFY_CLIENT_ID)")
        XCTAssertFalse(placeholder.isConfigured)
        let ready = SpotifyAuthConfig(clientID: "abc", redirectURI: "rechord://spotify-callback")
        XCTAssertTrue(ready.isConfigured)
        XCTAssertEqual(ready.callbackScheme, "rechord")
    }

    func testTokenResponseParsingKeepsRefreshToken() throws {
        let json = #"{"access_token":"access-1","token_type":"Bearer","expires_in":3600,"refresh_token":"refresh-1"}"#
        let now = Date(timeIntervalSince1970: 1_000)
        let tokens = try SpotifyTokenClient.parseTokens(data: Data(json.utf8), previousRefreshToken: "old-refresh", now: now)
        XCTAssertEqual(tokens.accessToken, "access-1")
        XCTAssertEqual(tokens.refreshToken, "refresh-1")
        XCTAssertEqual(tokens.expiresAt.timeIntervalSince1970, 4_600, accuracy: 0.01)

        let refreshOnly = #"{"access_token":"access-2","expires_in":3600}"#
        let refreshed = try SpotifyTokenClient.parseTokens(data: Data(refreshOnly.utf8), previousRefreshToken: "old-refresh", now: now)
        XCTAssertEqual(refreshed.refreshToken, "old-refresh")
    }

    func testSavedTracksParsing() {
        let json = """
        {"items":[
          {"added_at":"2026-01-01","track":{"id":"t1","name":"Liked Song","duration_ms":210000,"artists":[{"name":"Artist A"},{"name":"Artist B"}]}},
          {"added_at":"2026-01-02","track":{"id":"t2","name":"Local File","is_local":true,"duration_ms":1000,"artists":[]}}
        ],"next":"https://api.spotify.com/v1/me/tracks?offset=50&limit=50"}
        """
        let data = Data(json.utf8)
        let tracks = SpotifyAPIParsers.tracks(from: data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].title, "Liked Song")
        XCTAssertEqual(tracks[0].artist, "Artist A, Artist B")
        XCTAssertEqual(tracks[0].durationSeconds, 210, accuracy: 0.01)
        XCTAssertEqual(tracks[0].searchQuery, "Liked Song Artist A, Artist B")
        XCTAssertEqual(SpotifyAPIParsers.nextPageURL(from: data), "https://api.spotify.com/v1/me/tracks?offset=50&limit=50")
    }

    func testRecentlyPlayedTopAndPlaylistItemsParsing() {
        let recently = """
        {"items":[{"played_at":"2026-01-01T00:00:00Z","track":{"id":"r1","name":"Recent Song","duration_ms":180000,"artists":[{"name":"Recent Artist"}]}}]}
        """
        let recentTracks = SpotifyAPIParsers.tracks(from: Data(recently.utf8))
        XCTAssertEqual(recentTracks.first?.title, "Recent Song")
        XCTAssertEqual(recentTracks.first?.artist, "Recent Artist")

        let top = """
        {"items":[{"id":"p1","name":"Top Song","duration_ms":200000,"artists":[{"name":"Top Artist"}]}],"next":null}
        """
        XCTAssertEqual(SpotifyAPIParsers.tracks(from: Data(top.utf8)).first?.title, "Top Song")
        XCTAssertNil(SpotifyAPIParsers.nextPageURL(from: Data(top.utf8)))

        let playlistItems = """
        {"items":[{"added_at":"2026-01-01","item":{"id":"pl1","name":"Playlist Song","duration_ms":150000,"artists":[{"name":"Playlist Artist"}]}},{"added_at":"2026-01-01","track":null}]}
        """
        let playlistTracks = SpotifyAPIParsers.tracks(from: Data(playlistItems.utf8))
        XCTAssertEqual(playlistTracks.count, 1)
        XCTAssertEqual(playlistTracks.first?.title, "Playlist Song")
    }

    func testPlaylistsProfileAndErrorParsing() {
        let playlists = """
        {"items":[{"id":"pl-1","name":"Road Trip","tracks":{"total":42}},{"id":"pl-2","name":"Empty","tracks":{"total":0}},null]}
        """
        let parsed = SpotifyAPIParsers.playlists(from: Data(playlists.utf8))
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0], SpotifyPlaylistSummary(id: "pl-1", name: "Road Trip", trackCount: 42))
        XCTAssertEqual(parsed[1].trackCount, 0)

        XCTAssertEqual(SpotifyAPIParsers.profileDisplayName(from: Data(#"{"id":"u1","display_name":"Alex"}"#.utf8)), "Alex")
        XCTAssertEqual(SpotifyAPIParsers.profileDisplayName(from: Data(#"{"id":"u1","display_name":null}"#.utf8)), "u1")
        XCTAssertEqual(
            SpotifyAPIParsers.errorMessage(from: Data(#"{"error":{"status":403,"message":"Player command failed"}}"#.utf8)),
            "Player command failed"
        )
    }

    // MARK: - B6 Security & TD-08 URL Scheme Tests

    func testSpotifyAPIURLValidationBlocksExfiltrationHostsAndHTTP() {
        XCTAssertEqual(
            SpotifyPKCE.validatedSpotifyAPIURL("/v1/me/tracks")?.absoluteString,
            "https://api.spotify.com/v1/me/tracks"
        )
        XCTAssertEqual(
            SpotifyPKCE.validatedSpotifyAPIURL("https://api.spotify.com/v1/me/tracks?offset=50")?.absoluteString,
            "https://api.spotify.com/v1/me/tracks?offset=50"
        )
        XCTAssertNil(SpotifyPKCE.validatedSpotifyAPIURL("http://api.spotify.com/v1/me/tracks"))
        XCTAssertNil(SpotifyPKCE.validatedSpotifyAPIURL("https://evil.example.com/v1/me/tracks"))
        XCTAssertNil(SpotifyPKCE.validatedSpotifyAPIURL("https://api.spotify.com.evil.tld/v1/me/tracks"))
    }

    func testURLSchemeMatchesProductionAndPreviewCallbacksAndRejectsEmptyState() throws {
        let previewCB = try XCTUnwrap(URL(string: "rechord-preview://spotify-callback?code=prev123&state=st1"))
        XCTAssertEqual(SpotifyPKCE.authorizationCode(from: previewCB, expectedState: "st1"), "prev123")
        XCTAssertNil(SpotifyPKCE.authorizationCode(from: previewCB, expectedState: ""))

        let rogueCB = try XCTUnwrap(URL(string: "evil://spotify-callback?code=prev123&state=st1"))
        XCTAssertNil(SpotifyPKCE.authorizationCode(from: rogueCB, expectedState: "st1"))

        let previewConfig = SpotifyAuthConfig(clientID: "cid", redirectURI: "rechord-preview://spotify-callback")
        XCTAssertEqual(previewConfig.callbackScheme, "rechord-preview")
    }
}
