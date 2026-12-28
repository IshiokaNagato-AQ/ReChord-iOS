// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class OnlineBackendTests: XCTestCase {

    func testPlayerParserPrefersHighestBitrateAudioMP4OverWebMForIOS() throws {
        let json: [String: Any] = [
            "playabilityStatus": ["status": "OK"],
            "streamingData": [
                "adaptiveFormats": [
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
                        "bitrate": 48_000,
                        "audioSampleRate": "22050",
                    ],
                    [
                        "itag": 140,
                        "url": "https://example.googlevideo.com/videoplayback?itag=140",
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "bitrate": 130_000,
                        "audioSampleRate": "44100",
                    ],
                ]
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let client = YouTubeMusicClient.streamClients[0]

        let resolved = YouTubeMusicClient.parsePlayerResponse(data: data, client: client)
        XCTAssertNotNil(resolved)
        XCTAssertEqual(resolved?.url.absoluteString, "https://example.googlevideo.com/videoplayback?itag=140")
        XCTAssertEqual(resolved?.bitrateKbps, 130)
        XCTAssertEqual(resolved?.sampleRateHz, 44_100)
        XCTAssertEqual(resolved?.isHLS, false)
        XCTAssertEqual(resolved?.clientName, client.clientName)
        XCTAssertEqual(resolved?.headers["User-Agent"], client.userAgent)
    }

    func testPlayerParserFallsBackToHLSManifest() throws {
        let json: [String: Any] = [
            "streamingData": [
                "hlsManifestUrl": "https://manifest.googlevideo.com/api/manifest/hls_variant/example.m3u8"
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let client = YouTubeMusicClient.streamClients[0]

        let resolved = YouTubeMusicClient.parsePlayerResponse(data: data, client: client)
        XCTAssertNotNil(resolved)
        XCTAssertEqual(resolved?.isHLS, true)
        XCTAssertEqual(resolved?.url.absoluteString, "https://manifest.googlevideo.com/api/manifest/hls_variant/example.m3u8")
    }

    func testSearchResponseParsesSongMetadataAndUpgradesArtwork() throws {
        let json: [String: Any] = [
            "contents": [
                "musicShelfRenderer": [
                    "title": ["runs": [["text": "Songs"]]],
                    "contents": [
                        [
                            "musicResponsiveListItemRenderer": [
                                "playlistItemData": ["videoId": "dQw4w9WgXcQ"],
                                "thumbnail": [
                                    "musicThumbnailRenderer": [
                                        "thumbnail": [
                                            "thumbnails": [
                                                ["url": "https://lh3.googleusercontent.com/abc123=w60-h60-l90-rj", "width": 60],
                                                ["url": "https://lh3.googleusercontent.com/abc123=w120-h120-l90-rj", "width": 120],
                                            ]
                                        ]
                                    ]
                                ],
                                "flexColumns": [
                                    [
                                        "musicResponsiveListItemFlexColumnRenderer": [
                                            "text": ["runs": [["text": "Never Gonna Give You Up"]]]
                                        ]
                                    ],
                                    [
                                        "musicResponsiveListItemFlexColumnRenderer": [
                                            "text": [
                                                "runs": [
                                                    ["text": "Rick Astley"],
                                                    ["text": " • "],
                                                    ["text": "Whenever You Need Somebody"],
                                                    ["text": " • "],
                                                    ["text": "3:33"],
                                                ]
                                            ]
                                        ]
                                    ],
                                ],
                            ]
                        ]
                    ],
                ]
            ]
        ]

        let data = try JSONSerialization.data(withJSONObject: json)
        let tracks = YouTubeMusicClient.parseSearchResponse(data: data)

        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].youtubeVideoId, "dQw4w9WgXcQ")
        XCTAssertEqual(tracks[0].title, "Never Gonna Give You Up")
        XCTAssertEqual(tracks[0].artist, "Rick Astley")
        XCTAssertEqual(tracks[0].album, "Whenever You Need Somebody")
        XCTAssertEqual(tracks[0].durationSeconds, 213, accuracy: 0.01)
        XCTAssertEqual(tracks[0].artworkURLString, "https://lh3.googleusercontent.com/abc123=w544-h544-l90-rj")
        XCTAssertTrue(tracks[0].isOnline)
    }

    func testYouTubeMusicMultiArtistRunsPreserveCoArtistsAndDoNotLeakCommaAsAlbum() throws {
        let multiArtist = YouTubeMusicClient.parseMetadataRuns([
            "Yu-Peng Chen", ", ", "HOYO-MiX", " • ", "Daybreak (OST)", " • ", "3:45",
        ])
        XCTAssertEqual(multiArtist.artist, "Yu-Peng Chen, HOYO-MiX")
        XCTAssertEqual(multiArtist.album, "Daybreak (OST)")
        XCTAssertEqual(multiArtist.durationSeconds, 225, accuracy: 0.01)

        let multiArtistNoAlbum = YouTubeMusicClient.parseMetadataRuns([
            "Song", " • ", "Yu-Peng Chen", ", ", "Silver Palace", " • ", "1.2M plays", " • ", "4:02",
        ])
        XCTAssertEqual(multiArtistNoAlbum.artist, "Yu-Peng Chen, Silver Palace")
        XCTAssertEqual(multiArtistNoAlbum.album, "YouTube Music")
        XCTAssertEqual(multiArtistNoAlbum.durationSeconds, 242, accuracy: 0.01)

        let strayPunctuation = YouTubeMusicClient.parseMetadataRuns([
            "Yu-Peng Chen", " • ", ",", " • ", "3:10",
        ])
        XCTAssertEqual(strayPunctuation.artist, "Yu-Peng Chen")
        XCTAssertEqual(strayPunctuation.album, "YouTube Music")
        XCTAssertEqual(strayPunctuation.durationSeconds, 190, accuracy: 0.01)
    }

    func testSpotifyURLParsing() {
        XCTAssertEqual(
            SpotifyImportService.parseSpotifyURL("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc"),
            SpotifyImportService.ParsedSpotifyLink(kind: "playlist", id: "37i9dQZF1DXcBWIGoYBM5M")
        )
        XCTAssertEqual(
            SpotifyImportService.parseSpotifyURL("https://open.spotify.com/intl-en/track/4cOdK2wGLETKBW3PvgPWqT"),
            SpotifyImportService.ParsedSpotifyLink(kind: "track", id: "4cOdK2wGLETKBW3PvgPWqT")
        )
        XCTAssertNil(SpotifyImportService.parseSpotifyURL("https://example.com/playlist/123"))
    }

    func testSpotifyEmbedHTMLPlaylistParsing() {
        let html = """
        <html><head></head><body>
        <script id="__NEXT_DATA__" type="application/json">
        {"props":{"pageProps":{"state":{"data":{"entity":{"name":"Late Night Drive","trackList":[{"title":"Nightcall","subtitle":"Kavinsky","duration":258000},{"title":"Midnight City","subtitle":"M83","duration":243000}]}}}}}}
        </script>
        </body></html>
        """

        let result = SpotifyImportService.parseEmbedHTML(html)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.collectionTitle, "Late Night Drive")
        XCTAssertEqual(result?.tracks.count, 2)
        XCTAssertEqual(result?.tracks[0].title, "Nightcall")
        XCTAssertEqual(result?.tracks[0].artist, "Kavinsky")
        XCTAssertEqual(result?.tracks[0].durationSeconds ?? 0, 258.0, accuracy: 0.01)
        XCTAssertEqual(result?.tracks[1].searchQuery, "Midnight City M83")
    }

    func testPatchClientVersionAndResolvedMediaHeaders() throws {
        let patched = YouTubeMusicClient.patchClientVersion(
            urlString: "https://rr1.googlevideo.com/videoplayback?c=IOS&cver=19.01.1&clen=1234",
            clientVersion: "20.11.6"
        )
        XCTAssertEqual(patched, "https://rr1.googlevideo.com/videoplayback?c=IOS&cver=20.11.6&clen=1234")

        let iosURL = try XCTUnwrap(URL(string: patched))
        let fallback = YouTubeMusicClient.streamClients[0]
        let iosHeaders = YouTubeMusicClient.resolvedMediaHeaders(for: iosURL, fallbackClient: fallback)
        XCTAssertTrue(iosHeaders["User-Agent"]?.contains("com.google.ios.youtube/20.11.6") == true)
        XCTAssertNil(iosHeaders["Origin"])
        XCTAssertNil(iosHeaders["Referer"])

        let webURL = try XCTUnwrap(URL(string: "https://rr1.googlevideo.com/videoplayback?c=WEB_REMIX&clen=1234"))
        let webHeaders = YouTubeMusicClient.resolvedMediaHeaders(for: webURL, fallbackClient: fallback)
        XCTAssertEqual(webHeaders["Origin"], "https://music.youtube.com")
        XCTAssertEqual(webHeaders["Referer"], "https://music.youtube.com/")
    }

    func testYouTubeAuthSupportFiltersDomainAndRequiresLoginInfo() throws {
        XCTAssertTrue(YouTubeAuthSupport.isYouTubeCookieDomain(".youtube.com"))
        XCTAssertTrue(YouTubeAuthSupport.isYouTubeCookieDomain("music.youtube.com"))
        XCTAssertFalse(YouTubeAuthSupport.isYouTubeCookieDomain(".google.com"))
        XCTAssertFalse(YouTubeAuthSupport.isYouTubeCookieDomain("notyoutube.com"))

        XCTAssertTrue(YouTubeAuthSupport.isYouTubeAppHost("music.youtube.com"))
        XCTAssertTrue(YouTubeAuthSupport.isYouTubeAppHost("m.youtube.com"))
        XCTAssertFalse(YouTubeAuthSupport.isYouTubeAppHost("accounts.youtube.com"))
        XCTAssertFalse(YouTubeAuthSupport.isYouTubeAppHost("accounts.google.com"))

        let googleSapisid = try XCTUnwrap(HTTPCookie(properties: [
            .name: "SAPISID",
            .value: "google-val",
            .domain: ".google.com",
            .path: "/",
            .secure: "TRUE",
        ]))
        let ytSapisid = try XCTUnwrap(HTTPCookie(properties: [
            .name: "SAPISID",
            .value: "yt-val",
            .domain: ".youtube.com",
            .path: "/",
            .secure: "TRUE",
        ]))
        let ytLoginInfo = try XCTUnwrap(HTTPCookie(properties: [
            .name: "LOGIN_INFO",
            .value: "AFmmF2swtest",
            .domain: ".youtube.com",
            .path: "/",
            .secure: "TRUE",
        ]))
        let yt3p = try XCTUnwrap(HTTPCookie(properties: [
            .name: "__Secure-3PAPISID",
            .value: "yt-3p",
            .domain: ".youtube.com",
            .path: "/",
            .secure: "TRUE",
        ]))

        // Google-only cookies or YouTube cookies missing LOGIN_INFO must be rejected.
        XCTAssertNil(YouTubeAuthSupport.buildCredentials(from: [googleSapisid]))
        XCTAssertNil(YouTubeAuthSupport.buildCredentials(from: [googleSapisid, ytSapisid]))

        // Complete .youtube.com cookies succeed and exclude .google.com cookies.
        let creds = try XCTUnwrap(YouTubeAuthSupport.buildCredentials(from: [googleSapisid, ytSapisid, ytLoginInfo, yt3p]))
        XCTAssertTrue(creds.hasLoginInfo)
        XCTAssertEqual(creds.sapisid, "yt-val")
        XCTAssertEqual(creds.cookieValue(named: "SAPISID"), "yt-val")
        XCTAssertEqual(creds.cookieCount, 3)

        let rebuilt = creds.makeWebViewCookies(host: "m.youtube.com")
        XCTAssertEqual(rebuilt.count, 3)
        XCTAssertTrue(rebuilt.allSatisfy { $0.domain == ".youtube.com" })
    }

    func testYouTubeWebStreamSupportValidationAndSignalParsing() {
        XCTAssertNotNil(YouTubeWebStreamSupport.watchURL(videoId: "DuQGokwsWF8"))
        XCTAssertNil(YouTubeWebStreamSupport.watchURL(videoId: "bad/id?x=1"))

        XCTAssertTrue(YouTubeWebStreamSupport.isPlayableMediaURL("https://rr1---sn-abc.googlevideo.com/videoplayback?itag=18&expire=999"))
        XCTAssertTrue(YouTubeWebStreamSupport.isPlayableMediaURL("https://manifest.googlevideo.com/api/manifest/hls_variant/example.m3u8"))
        XCTAssertFalse(YouTubeWebStreamSupport.isPlayableMediaURL("https://rr1.googlevideo.com/videoplayback?sabr=1&ump=1"))
        XCTAssertFalse(YouTubeWebStreamSupport.isPlayableMediaURL("blob:https://m.youtube.com/1234"))
        XCTAssertFalse(YouTubeWebStreamSupport.isPlayableMediaURL("https://evil.example.com/videoplayback"))

        let hlsSignal = YouTubeWebStreamSupport.parseSignal(
            from: #"{"url":"https://manifest.googlevideo.com/api/manifest/hls_variant/test.m3u8","isHLS":true,"duration":184.5}"#
        )
        XCTAssertEqual(
            hlsSignal,
            .stream(
                url: URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/test.m3u8")!,
                isHLS: true,
                mimeType: "application/vnd.apple.mpegurl",
                durationSeconds: 184.5
            )
        )

        let errSignal = YouTubeWebStreamSupport.parseSignal(from: #"{"error":"LOGIN_REQUIRED: Sign in to confirm your age"}"#)
        XCTAssertEqual(errSignal, .failed(reason: "LOGIN_REQUIRED: Sign in to confirm your age"))
    }

    func testExtractSignatureTimestampFromHTML() {
        XCTAssertEqual(
            YouTubeMusicClient.extractSignatureTimestamp(from: #"{"STS":20802001,"INNERTUBE_API_KEY":"x"}"#),
            20802001
        )
        XCTAssertEqual(
            YouTubeMusicClient.extractSignatureTimestamp(from: #"{"signatureTimestamp":20512}"#),
            20512
        )
        XCTAssertNil(YouTubeMusicClient.extractSignatureTimestamp(from: "<html>no sts</html>"))
    }

    func testFirstHLSPlaylistEntryURLPrefersAudioRenditionAndResolvesSegments() throws {
        let base = try XCTUnwrap(URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/file/index.m3u8"))
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="en",URI="https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/140/index.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=500000,AUDIO="audio"
        https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/134/index.m3u8
        """
        XCTAssertEqual(
            YouTubeMusicClient.firstHLSPlaylistEntryURL(from: master, baseURL: base)?.absoluteString,
            "https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/140/index.m3u8"
        )

        let mediaPlaylist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        https://rr1---sn-test.googlevideo.com/videoplayback/sq/0/itag/140
        """
        XCTAssertEqual(
            YouTubeMusicClient.firstHLSPlaylistEntryURL(from: mediaPlaylist, baseURL: base)?.absoluteString,
            "https://rr1---sn-test.googlevideo.com/videoplayback/sq/0/itag/140"
        )
    }

    // MARK: - B3: Bot-check detection & B5: Radio Discovery diversification

    func testVisionOSBotCheckDetectionDistinguishesBotCheckFromAgeGate() {
        XCTAssertTrue(YouTubeMusicClient.isBotCheckResponse(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you're not a bot"))
        XCTAssertTrue(YouTubeMusicClient.isBotCheckResponse(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you\u{2019}re not a bot"))
        XCTAssertTrue(YouTubeMusicClient.isBotCheckResponse(status: "LOGIN_REQUIRED", reason: "LOGIN_REQUIRED"))
        XCTAssertFalse(YouTubeMusicClient.isBotCheckResponse(status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age"))
        XCTAssertFalse(YouTubeMusicClient.isBotCheckResponse(status: "OK", reason: nil))
    }

    func testDiscoveryModeDiversifiesRadioResultsWhileFamiliarPreservesOrder() {
        let tracks = [
            Track(relativePath: "ytm://1", fileName: "1.m4a", format: .m4a, title: "A1", artist: "Artist A", album: "YT", durationSeconds: 180, youtubeVideoId: "1"),
            Track(relativePath: "ytm://2", fileName: "2.m4a", format: .m4a, title: "A2", artist: "Artist A", album: "YT", durationSeconds: 180, youtubeVideoId: "2"),
            Track(relativePath: "ytm://3", fileName: "3.m4a", format: .m4a, title: "B1", artist: "Artist B", album: "YT", durationSeconds: 180, youtubeVideoId: "3"),
            Track(relativePath: "ytm://4", fileName: "4.m4a", format: .m4a, title: "C1", artist: "Artist C", album: "YT", durationSeconds: 180, youtubeVideoId: "4"),
        ]

        let familiar = YouTubeMusicClient.applyRadioMode(tracks, mode: "familiar")
        XCTAssertEqual(familiar.map(\.title), ["A1", "A2", "B1", "C1"])

        let discovery = YouTubeMusicClient.applyRadioMode(tracks, mode: "discovery")
        XCTAssertEqual(discovery.map(\.title), ["A1", "B1", "C1", "A2"])
    }

    // MARK: - B6 & NEW-01: WebView Origin Allowlists & SpotifyImportService Validation

    func testYouTubeWebStreamResolverAndAuthRejectUntrustedOrigins() throws {
        XCTAssertTrue(YouTubeWebStreamSupport.isAllowedWebViewURL(try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=abc12345678"))))
        XCTAssertTrue(YouTubeWebStreamSupport.isAllowedWebViewURL(try XCTUnwrap(URL(string: "https://rr1.googlevideo.com/videoplayback"))))
        XCTAssertFalse(YouTubeWebStreamSupport.isAllowedWebViewURL(try XCTUnwrap(URL(string: "https://evil.example.com/phish"))))
        XCTAssertFalse(YouTubeWebStreamSupport.isAllowedWebViewURL(try XCTUnwrap(URL(string: "http://m.youtube.com/watch?v=abc"))))

        XCTAssertTrue(YouTubeWebStreamSupport.isTrustedMessageOrigin(host: "m.youtube.com"))
        XCTAssertTrue(YouTubeWebStreamSupport.isTrustedMessageOrigin(host: "youtube.com"))
        XCTAssertFalse(YouTubeWebStreamSupport.isTrustedMessageOrigin(host: "evilyoutube.com"))
        XCTAssertFalse(YouTubeWebStreamSupport.isTrustedMessageOrigin(host: "evil.example.com"))

        XCTAssertTrue(YouTubeAuthSupport.isAllowedLoginURL(try XCTUnwrap(URL(string: "https://accounts.google.com/signin"))))
        XCTAssertFalse(YouTubeAuthSupport.isAllowedLoginURL(try XCTUnwrap(URL(string: "https://evil-google.com/signin"))))

        // SpotifyImportService strict host & alphanumeric ID check
        XCTAssertNotNil(SpotifyImportService.parseSpotifyURL("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT"))
        XCTAssertNil(SpotifyImportService.parseSpotifyURL("https://notspotify.com/track/4cOdK2wGLETKBW3PvgPWqT"))
        XCTAssertNil(SpotifyImportService.parseSpotifyURL("https://open.spotify.com/track/../../evil"))
    }
}
