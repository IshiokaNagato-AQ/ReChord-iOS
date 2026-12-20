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

    func testAllowedWebViewNavigationPolicy() throws {
        let allowedMain = [
            "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F",
            "https://open.spotify.com/",
            "https://accounts.google.com/o/oauth2/v2/auth",
            "https://www.recaptcha.net/recaptcha/api2/anchor",
            "https://apis.google.com/js/api.js",
            "https://challenges.cloudflare.com/cdn-cgi/challenge-platform",
            "about:blank",
            "about:srcdoc",
        ]
        for raw in allowedMain {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: true), "Expected allowed main-frame URL: \(raw)")
            XCTAssertTrue(SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: false), "Expected allowed subframe URL: \(raw)")
        }

        let subframeOnly = [
            "blob:https://accounts.spotify.com/1234",
            "data:text/html,<h1>ok</h1>",
        ]
        for raw in subframeOnly {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: true), "Expected blocked main-frame URL: \(raw)")
            XCTAssertTrue(SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: false), "Expected allowed subframe URL: \(raw)")
        }

        let blocked = [
            "spotify://open",
            "spotify:track:123",
            "itms-apps://itunes.apple.com/app/id324684580",
            "itmss://itunes.apple.com/app/id324684580",
            "http://open.spotify.com/",
            "javascript:void(0)",
        ]
        for raw in blocked {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: true), "Expected blocked main-frame URL: \(raw)")
            XCTAssertFalse(SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: false), "Expected blocked subframe URL: \(raw)")
        }
        if let emptyHost = URL(string: "https://") {
            XCTAssertFalse(SpotifyWebSupport.isAllowedWebViewNavigation(url: emptyHost, isMainFrame: true))
            XCTAssertFalse(SpotifyWebSupport.isAllowedWebViewNavigation(url: emptyHost, isMainFrame: false))
        }
    }

    func testIgnorableWebViewErrors() {
        let urlCancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        let frameInterrupted = NSError(domain: "WebKitErrorDomain", code: 102)
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let otherWebKit = NSError(domain: "WebKitErrorDomain", code: 101)

        XCTAssertTrue(SpotifyWebSupport.isIgnorableWebViewError(urlCancelled))
        XCTAssertTrue(SpotifyWebSupport.isIgnorableWebViewError(frameInterrupted))
        XCTAssertFalse(SpotifyWebSupport.isIgnorableWebViewError(offline))
        XCTAssertFalse(SpotifyWebSupport.isIgnorableWebViewError(otherWebKit))
    }

    func testRedactedURLSummaryOnlyLogsSchemeAndHost() {
        XCTAssertEqual(
            SpotifyWebSupport.redactedURLSummary(URL(string: "https://accounts.spotify.com/login?email=user@example.com&sp_dc=secret#frag")),
            "https://accounts.spotify.com"
        )
        XCTAssertEqual(
            SpotifyWebSupport.redactedURLSummary(URL(string: "spotify://open/track/123?token=abc")),
            "spotify://open"
        )
        XCTAssertEqual(
            SpotifyWebSupport.redactedURLSummary(URL(string: "about:blank")),
            "about:"
        )
        XCTAssertEqual(
            SpotifyWebSupport.redactedURLSummary(nil),
            "none"
        )
    }

    func testPlaylistAndTrackArtworkAndOwnerParsing() throws {
        let playlistJSON = """
        {"data":{"me":{"libraryV3":{"totalCount":1,"items":[
          {"item":{
            "__typename":"PlaylistResponseWrapper",
            "_uri":"spotify:playlist:pl-art",
            "data":{
              "__typename":"Playlist",
              "name":"Late Night Jazz",
              "ownerV2":{"data":{"name":"Alex"}},
              "tracks":{"totalCount":18},
              "images":{"items":[{"sources":[
                {"url":"https://i.scdn.co/image/small","width":60},
                {"url":"https://i.scdn.co/image/large","width":640},
                {"url":"https://i.scdn.co/image/medium","width":300}
              ]}]}
            }
          }}
        ]}}}}
        """
        let playlistRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(playlistJSON.utf8)) as? [String: Any])
        let playlistPage = SpotifyWebParsers.parsePlaylistPage(root: playlistRoot)
        let firstPlaylist = try XCTUnwrap(playlistPage.items.first)
        XCTAssertEqual(firstPlaylist.owner, "Alex")
        XCTAssertEqual(firstPlaylist.imageURLString, "https://i.scdn.co/image/large")

        let recentsVars = SpotifyWebParsers.libraryVariables(offset: 0, order: "Recents")
        XCTAssertEqual(recentsVars["order"] as? String, "Recents")

        let likedJSON = """
        {"data":{"me":{"library":{"tracks":{"totalCount":1,"items":[
          {"track":{
            "_uri":"spotify:track:t-art",
            "data":{
              "name":"Blue in Green",
              "trackDuration":{"totalMilliseconds":327000},
              "artists":{"items":[{"profile":{"name":"Miles Davis"}}]},
              "albumOfTrack":{
                "name":"Kind of Blue",
                "coverArt":{"sources":[
                  {"url":"https://i.scdn.co/image/t64","width":64},
                  {"url":"https://i.scdn.co/image/t640","width":640}
                ]}
              }
            }
          }}
        ]}}}}}
        """
        let likedRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(likedJSON.utf8)) as? [String: Any])
        let likedTrack = try XCTUnwrap(SpotifyWebParsers.parseLikedPage(root: likedRoot).items.first)
        XCTAssertEqual(likedTrack.album, "Kind of Blue")
        XCTAssertEqual(likedTrack.imageURLString, "https://i.scdn.co/image/t640")
    }

    func testListeningHistoryRanking() {
        let t1 = Track(relativePath: "ytm://v1", fileName: "v1.m4a", format: .m4a, title: "Song A", artist: "Artist 1", album: "YTM", durationSeconds: 200, youtubeVideoId: "v1")
        let t2 = Track(relativePath: "ytm://v2", fileName: "v2.m4a", format: .m4a, title: "Song B", artist: "Artist 2", album: "YTM", durationSeconds: 180, youtubeVideoId: "v2")
        let now = Date(timeIntervalSince1970: 10_000)
        let entries = [
            ListeningHistoryEntry(id: "yt:v1", track: t1, playCount: 5, lastPlayedAt: now.addingTimeInterval(-60)),
            ListeningHistoryEntry(id: "yt:v2", track: t2, playCount: 2, lastPlayedAt: now),
        ]

        XCTAssertEqual(ListeningHistoryStore.sortedRecent(entries).map(\.id), ["yt:v2", "yt:v1"])
        XCTAssertEqual(ListeningHistoryStore.sortedTop(entries).map(\.id), ["yt:v1", "yt:v2"])
    }
}
