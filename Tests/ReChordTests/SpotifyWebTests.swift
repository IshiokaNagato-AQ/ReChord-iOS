// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import XCTest
@testable import ReChord

final class SpotifyWebTests: XCTestCase {

    func testTokenPayloadParsingSkipsAnonymous() throws {
        let anonymous = #"{"accessToken":"anon","isAnonymous":true,"accessTokenExpirationTimestampMs":1900000000000}"#
        XCTAssertNil(SpotifyWebParsers.parseTokenPayload(anonymous))

        let loggedIn = #"{"accessToken":"real-token","isAnonymous":false,"accessTokenExpirationTimestampMs":1900000000000,"clientId":"client-abc"}"#
        let now = Date(timeIntervalSince1970: 1_000)
        let token = try XCTUnwrap(SpotifyWebParsers.parseTokenPayload(loggedIn, now: now))
        XCTAssertEqual(token.accessToken, "real-token")
        XCTAssertEqual(token.clientId, "client-abc")
        XCTAssertEqual(token.expiresAt.timeIntervalSince1970, 1_900_000_000, accuracy: 1)

        let noExpiry = #"{"accessToken":"real-token","isAnonymous":false}"#
        let fallback = try XCTUnwrap(SpotifyWebParsers.parseTokenPayload(noExpiry, now: now))
        XCTAssertEqual(fallback.expiresAt.timeIntervalSince1970, 4_600, accuracy: 0.01)
        XCTAssertNil(SpotifyWebParsers.parseTokenPayload(#"{"accessToken":""}"#))
    }

    func testClientVersionParsingFromWebPlayerHTML() {
        let config = #"{"clientVersion":"1.2.3.4.5","foo":true}"#
        let base64 = Data(config.utf8).base64EncodedString()
        let html = """
        <html><head><script id="appServerConfig" type="text/plain">\(base64)</script></head><body></body></html>
        """
        XCTAssertEqual(SpotifyWebParsers.parseClientVersion(fromHTML: html), "1.2.3.4.5")
        XCTAssertNil(SpotifyWebParsers.parseClientVersion(fromHTML: "<html></html>"))
    }

    func testDeviceIDFromSetCookieHeaders() {
        let headers = [
            "sp_t=abc123; Version=1; Domain=spotify.com; Path=/",
            "sp_key=other; Path=/",
        ]
        XCTAssertEqual(SpotifyWebParsers.parseDeviceID(fromSetCookieHeaders: headers), "abc123")
        XCTAssertNil(SpotifyWebParsers.parseDeviceID(fromSetCookieHeaders: ["sp_key=other"]))
    }

    func testClientTokenParsing() throws {
        let ok = #"{"response_type":"RESPONSE_GRANTED_TOKEN_RESPONSE","granted_token":{"token":"ct-1","expires_after_seconds":"3600"}}"#
        let parsed = try XCTUnwrap(SpotifyWebParsers.parseClientToken(data: Data(ok.utf8)))
        XCTAssertEqual(parsed.token, "ct-1")
        XCTAssertEqual(parsed.ttlSeconds, 3600)

        let denied = #"{"response_type":"RESPONSE_DENIED"}"#
        XCTAssertNil(SpotifyWebParsers.parseClientToken(data: Data(denied.utf8)))
    }

    func testGraphQLRequestBody() throws {
        let data = SpotifyWebParsers.graphQLBody(
            operation: "libraryV3",
            hash: SpotifyWebSupport.libraryHash,
            variables: SpotifyWebParsers.libraryVariables(offset: 50)
        )
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["operationName"] as? String, "libraryV3")
        let extensions = try XCTUnwrap(root["extensions"] as? [String: Any])
        let persisted = try XCTUnwrap(extensions["persistedQuery"] as? [String: Any])
        XCTAssertEqual(persisted["version"] as? Int, 1)
        XCTAssertEqual(persisted["sha256Hash"] as? String, SpotifyWebSupport.libraryHash)
        let variables = try XCTUnwrap(root["variables"] as? [String: Any])
        XCTAssertEqual(variables["offset"] as? Int, 50)
        XCTAssertEqual(variables["filters"] as? [String], ["Playlists"])
        XCTAssertTrue(variables["folderUri"] is NSNull)
    }

    func testPlaylistPageParsing() throws {
        let json = """
        {"data":{"me":{"libraryV3":{"totalCount":75,"items":[
          {"item":{"__typename":"Playlist","_uri":"spotify:playlist:pl1","data":{"__typename":"Playlist","name":"Road Trip","tracks":{"totalCount":12}}}},
          {"item":{"__typename":"Folder","_uri":"spotify:user:me:folder:1","data":{"__typename":"Folder","name":"Folder"}}},
          {"item":{"__typename":"Playlist","_uri":"spotify:playlist:pl2","data":{"__typename":"Playlist","name":"","tracks":{"totalCount":0}}}}
        ]}}}}
        """
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let page = SpotifyWebParsers.parsePlaylistPage(root: root)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items.first, SpotifyPlaylistSummary(id: "pl1", name: "Road Trip", trackCount: 12))
        XCTAssertEqual(page.total, 75)
        XCTAssertEqual(page.rawCount, 3)
    }

    func testLikedPageParsing() throws {
        let json = """
        {"data":{"me":{"library":{"tracks":{"totalCount":2,"items":[
          {"track":{"_uri":"spotify:track:t1","data":{"name":"Liked Song","trackDuration":{"totalMilliseconds":210000},"artists":{"items":[{"profile":{"name":"Artist A"}},{"profile":{"name":"Artist B"}}]}}}},
          {"track":{"_uri":"spotify:track:t2","data":{"name":"Second Song","duration":{"totalMilliseconds":1000},"artists":{"items":[{"profile":{"name":"Artist C"}}]}}}}
        ]}}}}}
        """
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let page = SpotifyWebParsers.parseLikedPage(root: root)
        XCTAssertEqual(page.items.count, 2)
        let first = try XCTUnwrap(page.items.first)
        XCTAssertEqual(first.title, "Liked Song")
        XCTAssertEqual(first.artist, "Artist A, Artist B")
        XCTAssertEqual(first.durationSeconds, 210, accuracy: 0.01)
        XCTAssertEqual(first.searchQuery, "Liked Song Artist A, Artist B")
        XCTAssertEqual(page.total, 2)
    }

    func testPlaylistTrackPageParsing() throws {
        let json = """
        {"data":{"playlistV2":{"content":{"totalCount":1,"items":[
          {"itemV2":{"data":{"uri":"spotify:track:p1","name":"Playlist Song","duration":{"totalMilliseconds":180000},"artists":{"items":[{"profile":{"name":"Playlist Artist"}}]}}}},
          {"itemV2":{"data":{"uri":"spotify:track:p2","name":"","duration":{"totalMilliseconds":0},"artists":{"items":[]}}}}
        ]}}}}
        """
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let page = SpotifyWebParsers.parseTrackPage(root: root)
        XCTAssertEqual(page.items.count, 1)
        let first = try XCTUnwrap(page.items.first)
        XCTAssertEqual(first.title, "Playlist Song")
        XCTAssertEqual(first.artist, "Playlist Artist")
        XCTAssertEqual(page.total, 1)
        XCTAssertEqual(page.rawCount, 2)
    }

    func testTokenPayloadValuesAreStringOrNumber() throws {
        let numericExpiry = #"{"accessToken":"t","isAnonymous":false,"accessTokenExpirationTimestampMs":"1900000000000"}"#
        let token = try XCTUnwrap(SpotifyWebParsers.parseTokenPayload(numericExpiry))
        XCTAssertEqual(token.expiresAt.timeIntervalSince1970, 1_900_000_000, accuracy: 1)
        XCTAssertNil(token.clientId)
    }
}
