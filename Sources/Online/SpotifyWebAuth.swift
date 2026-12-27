// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
//
// Spotify web-login method, ported from ReChord (Android, GPL-3.0):
// the user signs in to Spotify in a WebView; the app keeps the `sp_dc`
// cookie, loads open.spotify.com in a hidden WebView to read the bearer
// token its web player mints for itself, and calls the same private
// GraphQL queries the web player uses. No Spotify Client ID is needed.

import Foundation
import Security
import UIKit
import WebKit

public struct SpotifyHarvestedToken: Equatable, Sendable {
    public let accessToken: String
    public let clientId: String?
    public let expiresAt: Date

    public init(accessToken: String, clientId: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.clientId = clientId
        self.expiresAt = expiresAt
    }
}

public struct SpotifyWebPage<Item> {
    public let items: [Item]
    public let total: Int
    public let rawCount: Int
}

public struct SpotifyClientToken: Equatable, Sendable {
    public let token: String
    public let ttlSeconds: Int
}

/// Keychain storage for the Spotify `sp_dc` login cookie.
enum SpotifyWebCookieStore {
    private static let service = "com.rechord.ios.spotify.web"
    private static let account = "sp_dc"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ cookie: String) {
        let data = Data(cookie.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            if addStatus != errSecSuccess {
                AppLog.log("Spotify-Auth", "Keychain sp_dc add failed (status=\(addStatus))", level: .error)
            }
        } else if status != errSecSuccess {
            AppLog.log("Spotify-Auth", "Keychain sp_dc update failed (status=\(status))", level: .error)
        }
    }

    static func read() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else {
            return nil
        }
        return value
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

/// Constants and pure parsers for the Spotify web-player method (unit tested).
public enum SpotifyWebSupport {
    public static let gqlURL = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    public static let chromeUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
    public static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    public static let webPlayerURL = URL(string: "https://open.spotify.com/")!
    public static let loginURL = URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!

    /// Allowlist of HTTPS domains permitted during Spotify login and SSO/captcha flows (`BUG-18`).
    private static let allowedAuthDomains: [String] = [
        "spotify.com",
        "scdn.co",
        "spotifycdn.com",
        "google.com",
        "gstatic.com",
        "googleapis.com",
        "googleusercontent.com",
        "recaptcha.net",
        "cloudflare.com",
        "apple.com",
        "facebook.com",
        "fbcdn.net",
        "arkoselabs.com",
        "hcaptcha.com",
    ]

    /// Allows allowlisted HTTPS auth/SSO pages and standard browser subframe schemes (`about:`, subframe `blob:`/`data:`)
    /// while blocking custom app schemes (`spotify://`, `itms-apps://`, etc.), insecure `http://`, and untrusted hosts.
    public static func isAllowedWebViewNavigation(url: URL, isMainFrame: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        switch scheme {
        case "https":
            guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !host.isEmpty
            else {
                return false
            }
            return allowedAuthDomains.contains { domain in
                host == domain || host.hasSuffix(".\(domain)")
            }
        case "about":
            return true
        case "blob", "data":
            return !isMainFrame
        default:
            return false
        }
    }

    /// Returns true only for trusted Spotify origins allowed to post harvested web tokens (`BUG-18`).
    public static func isTrustedTokenOrigin(host: String?) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        return host == "open.spotify.com" || host == "accounts.spotify.com"
    }

    /// Returns true only for secure cookies scoped to `spotify.com` (`BUG-18`).
    public static func isValidSpotifySessionCookie(_ cookie: HTTPCookie) -> Bool {
        guard cookie.name == "sp_dc", cookie.isSecure, !cookie.value.isEmpty else { return false }
        let domain = cookie.domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return domain == "spotify.com" || domain == ".spotify.com" || domain.hasSuffix(".spotify.com")
    }

    /// Returns true for expected cancellation/interruption errors raised when WebKit redirects
    /// or when `decidePolicyFor` intentionally cancels a custom app-scheme link.
    public static func isIgnorableWebViewError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
            return true
        }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 {
            return true
        }
        return false
    }

    /// Formats a URL for diagnostics logging with scheme and host only (never path, query, or fragment).
    public static func redactedURLSummary(_ url: URL?) -> String {
        guard let url, let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return "none"
        }
        if let host = url.host?.lowercased(), !host.isEmpty {
            return "\(scheme)://\(host)"
        }
        return "\(scheme):"
    }

    public static let libraryHash = "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3"
    public static let playlistHash = "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763"
    public static let likedHash = "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
    public static let likedCoverURL = "https://misc.scdn.co/liked-songs/liked-songs-640.png"

    /// Injected before the web player's own bundle runs; reports `/api/token` responses back to Swift.
    public static let hookScript = #"""
    (function () {
      if (window.__rechordTokenHook) return;
      window.__rechordTokenHook = true;
      var report = function (body) {
        try { window.webkit.messageHandlers.spotifyToken.postMessage(String(body)); } catch (e) {}
      };
      var isToken = function (u) {
        try { return String(u).indexOf('/api/token') !== -1; } catch (e) { return false; }
      };
      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function (input, init) {
          var url = (input && input.url) ? input.url : input;
          var result = origFetch.apply(this, arguments);
          if (isToken(url)) {
            try {
              result.then(function (res) {
                res.clone().text().then(report).catch(function () {});
              }).catch(function () {});
            } catch (e) {}
          }
          return result;
        };
      }
      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__rechordUrl = url;
        return origOpen.apply(this, arguments);
      };
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        try {
          xhr.addEventListener('load', function () {
            if (isToken(xhr.__rechordUrl)) {
              try { report(xhr.responseText); } catch (e) {}
            }
          });
        } catch (e) {}
        return origSend.apply(this, arguments);
      };
    })();
    """#
}

public enum SpotifyWebParsers {

    // MARK: Token harvest and session

    /// Reads the web player's `/api/token` response. Anonymous tokens are ignored so the logged-in one wins.
    public static func parseTokenPayload(_ payload: String, now: Date = Date()) -> SpotifyHarvestedToken? {
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = root["accessToken"] as? String,
              !token.isEmpty
        else {
            return nil
        }
        let anonymous = (root["isAnonymous"] as? Bool) == true || (root["isAnonymous"] as? String)?.lowercased() == "true"
        if anonymous { return nil }
        let expiryMs = double(root["accessTokenExpirationTimestampMs"]) ?? 0
        let expiresAt = expiryMs > 0 ? Date(timeIntervalSince1970: expiryMs / 1000) : now.addingTimeInterval(3600)
        let clientId = (root["clientId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SpotifyHarvestedToken(accessToken: token, clientId: clientId, expiresAt: expiresAt)
    }

    /// Reads `clientVersion` from the base64 `appServerConfig` block on open.spotify.com.
    public static func parseClientVersion(fromHTML html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<script[^>]*id="appServerConfig"[^>]*>([^<]+)</script>"#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html)
        else {
            return nil
        }
        let base64 = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any],
              let version = json["clientVersion"] as? String,
              !version.isEmpty
        else {
            return nil
        }
        return version
    }

    /// Reads the `sp_t` device id from Set-Cookie header values.
    public static func parseDeviceID(fromSetCookieHeaders headers: [String]) -> String? {
        for header in headers {
            guard let regex = try? NSRegularExpression(pattern: #"sp_t=([^;]+)"#),
                  let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
                  let range = Range(match.range(at: 1), in: header)
            else {
                continue
            }
            let value = String(header[range])
            if !value.isEmpty { return value }
        }
        return nil
    }

    public static func parseClientToken(data: Data) -> SpotifyClientToken? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["response_type"] as? String) == "RESPONSE_GRANTED_TOKEN_RESPONSE",
              let granted = root["granted_token"] as? [String: Any],
              let token = granted["token"] as? String,
              !token.isEmpty
        else {
            return nil
        }
        let ttl = int(granted["expires_after_seconds"]) ?? 3600
        return SpotifyClientToken(token: token, ttlSeconds: ttl)
    }

    // MARK: GraphQL request and pages

    public static func graphQLBody(operation: String, hash: String, variables: [String: Any]) -> Data {
        let body: [String: Any] = [
            "variables": variables,
            "operationName": operation,
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]],
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [])) ?? Data()
    }

    public static func libraryVariables(offset: Int, order: String? = nil) -> [String: Any] {
        [
            "filters": ["Playlists"],
            "order": order ?? NSNull(),
            "textFilter": "",
            "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
            "limit": 50,
            "offset": offset,
            "flatten": true,
            "expandedFolders": [],
            "folderUri": NSNull(),
            "includeFoldersWhenFlattening": false,
        ]
    }

    public static func playlistTrackVariables(playlistId: String, offset: Int) -> [String: Any] {
        [
            "uri": "spotify:playlist:\(playlistId)",
            "offset": offset,
            "limit": 100,
            "enableWatchFeedEntrypoint": false,
        ]
    }

    public static func likedTrackVariables(offset: Int) -> [String: Any] {
        [
            "offset": offset,
            "limit": 100,
        ]
    }

    /// `data.me.libraryV3` — the user's playlists.
    public static func parsePlaylistPage(root: [String: Any]) -> SpotifyWebPage<SpotifyPlaylistSummary> {
        guard let data = dict(root["data"]),
              let me = dict(data["me"]),
              let library = dict(me["libraryV3"])
        else {
            return SpotifyWebPage(items: [], total: 0, rawCount: 0)
        }
        let rawItems = array(library["items"]) ?? []
        var playlists: [SpotifyPlaylistSummary] = []
        for element in rawItems {
            guard let wrapper = dict(dict(element)?["item"]),
                  let typeName = string(wrapper["__typename"]), typeName.lowercased().contains("playlist"),
                  let itemData = dict(wrapper["data"]),
                  string(itemData["__typename"]) == "Playlist",
                  let uri = string(wrapper["_uri"]),
                  let name = string(itemData["name"]), !name.isEmpty
            else {
                continue
            }
            let id = uri.components(separatedBy: ":").last ?? uri
            let owner = string(dict(dict(itemData["ownerV2"])?["data"])?["name"])
            let imageURL = largestImageURL(from: dict(itemData["images"]))
            playlists.append(SpotifyPlaylistSummary(
                id: id,
                name: name,
                trackCount: int(dict(itemData["tracks"])?["totalCount"]) ?? 0,
                owner: owner,
                imageURLString: imageURL
            ))
        }
        let total = int(library["totalCount"]) ?? rawItems.count
        return SpotifyWebPage(items: playlists, total: total, rawCount: rawItems.count)
    }

    /// `data.playlistV2.content` — tracks of one playlist.
    public static func parseTrackPage(root: [String: Any]) -> SpotifyWebPage<SpotifyTrackReference> {
        guard let data = dict(root["data"]),
              let playlist = dict(data["playlistV2"]),
              let content = dict(playlist["content"])
        else {
            return SpotifyWebPage(items: [], total: 0, rawCount: 0)
        }
        let rawItems = array(content["items"]) ?? []
        var tracks: [SpotifyTrackReference] = []
        var seen = Set<String>()
        for element in rawItems {
            guard let itemData = dict(dict(dict(element)?["itemV2"])?["data"]),
                  let track = makeTrack(from: itemData, uri: string(itemData["uri"]) ?? string(itemData["_uri"])),
                  seen.insert(track.id).inserted
            else {
                continue
            }
            tracks.append(track)
        }
        let total = int(content["totalCount"]) ?? rawItems.count
        return SpotifyWebPage(items: tracks, total: total, rawCount: rawItems.count)
    }

    /// `data.me.library.tracks` — the Liked Songs collection.
    public static func parseLikedPage(root: [String: Any]) -> SpotifyWebPage<SpotifyTrackReference> {
        guard let data = dict(root["data"]),
              let me = dict(data["me"]),
              let library = dict(me["library"]),
              let tracksNode = dict(library["tracks"])
        else {
            return SpotifyWebPage(items: [], total: 0, rawCount: 0)
        }
        let rawItems = array(tracksNode["items"]) ?? []
        var tracks: [SpotifyTrackReference] = []
        var seen = Set<String>()
        for element in rawItems {
            guard let wrapper = dict(dict(element)?["track"]),
                  let itemData = dict(wrapper["data"]),
                  let track = makeTrack(from: itemData, uri: string(wrapper["_uri"]) ?? string(itemData["uri"])),
                  seen.insert(track.id).inserted
            else {
                continue
            }
            tracks.append(track)
        }
        let total = int(tracksNode["totalCount"]) ?? rawItems.count
        return SpotifyWebPage(items: tracks, total: total, rawCount: rawItems.count)
    }

    private static func makeTrack(from data: [String: Any], uri: String?) -> SpotifyTrackReference? {
        guard let title = string(data["name"]), !title.isEmpty else { return nil }
        let artists = (array(dict(data["artists"])?["items"]) ?? [])
            .compactMap { dict($0) }
            .compactMap { string(dict($0["profile"])?["name"]) }
            .filter { !$0.isEmpty }
        let albumNode = dict(data["albumOfTrack"])
        let albumName = string(albumNode?["name"])
        let imageURL = widestSourceURL(from: array(dict(albumNode?["coverArt"])?["sources"]))
        let durationNode = dict(data["trackDuration"]) ?? dict(data["duration"])
        let durationMs = double(durationNode?["totalMilliseconds"]) ?? 0
        let idPart = (uri ?? title).components(separatedBy: ":").last ?? title
        return SpotifyTrackReference(
            id: "spotify-\(idPart)",
            title: title,
            artist: artists.joined(separator: ", "),
            album: albumName,
            durationSeconds: durationMs / 1000.0,
            imageURLString: imageURL
        )
    }

    private static func largestImageURL(from imagesNode: [String: Any]?) -> String? {
        guard let firstItem = array(imagesNode?["items"])?.first,
              let sources = array(dict(firstItem)?["sources"])
        else {
            return nil
        }
        return widestSourceURL(from: sources)
    }

    private static func widestSourceURL(from sources: [Any]?) -> String? {
        guard let sources, !sources.isEmpty else { return nil }
        var best: (url: String, width: Int)?
        for entry in sources {
            guard let item = dict(entry), let url = string(item["url"]), !url.isEmpty else { continue }
            let width = int(item["width"]) ?? 0
            if best == nil || width >= best!.width {
                best = (url, width)
            }
        }
        return best?.url
    }

    // MARK: JSON helpers

    private static func dict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    private static func string(_ value: Any?) -> String? {
        value as? String
    }

    private static func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? String { return Double(value) }
        return nil
    }
}

/// Receives `/api/token` bodies from the hidden web player and reports load failures.
final class SpotifyHarvestHandler: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private var continuation: CheckedContinuation<SpotifyHarvestedToken, Error>?
    var onFinish: (() -> Void)?
    private static let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

    func start(_ continuation: CheckedContinuation<SpotifyHarvestedToken, Error>) {
        self.continuation = continuation
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard let url = navigationAction.request.url,
              SpotifyWebSupport.isAllowedWebViewNavigation(url: url, isMainFrame: isMainFrame)
        else {
            AppLog.log("Spotify-Auth", "Harvest blocked navigation (\(SpotifyWebSupport.redactedURLSummary(navigationAction.request.url)), main=\(isMainFrame))")
            decisionHandler(.cancel)
            return
        }
        decisionHandler(Self.allowWithoutAppLink)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failWithNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failWithNavigationError(error)
    }

    private func failWithNavigationError(_ error: Error) {
        if SpotifyWebSupport.isIgnorableWebViewError(error) { return }
        let ns = error as NSError
        AppLog.log("Spotify-Auth", "Harvest navigation error [\(ns.domain) \(ns.code)]")
        fail(SpotifyAccountError.webLoginFailed("Could not load Spotify. Check your internet connection and try again."))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              SpotifyWebSupport.isTrustedTokenOrigin(host: message.frameInfo.securityOrigin.host)
        else {
            return
        }
        guard let body = message.body as? String,
              let token = SpotifyWebParsers.parseTokenPayload(body)
        else {
            return
        }
        AppLog.log("Spotify-Auth", "Harvested web token (hasClientId=\(token.clientId != nil))")
        finish(.success(token))
    }

    func fail(_ error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<SpotifyHarvestedToken, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        onFinish?()
        switch result {
        case .success(let token):
            continuation.resume(returning: token)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

/// Mints and caches the web player's bearer token by loading open.spotify.com with the saved cookie.
@MainActor
final class SpotifyWebTokenProvider {
    private var cached: SpotifyHarvestedToken?
    private var clientTokenValue: String?
    private var clientTokenExpiresAt: Date?
    private var inFlightTokenTask: Task<SpotifyHarvestedToken, Error>?
    private var inFlightClientTokenTask: Task<String?, Never>?
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 20
            self.session = URLSession(configuration: cfg)
        }
    }

    func invalidate() {
        cached = nil
        clientTokenValue = nil
        clientTokenExpiresAt = nil
    }

    func token(cookie: String, forceRefresh: Bool = false) async throws -> SpotifyHarvestedToken {
        if !forceRefresh, let cached, cached.expiresAt > Date().addingTimeInterval(60) {
            return cached
        }
        if let existing = inFlightTokenTask {
            AppLog.log("Spotify-Auth", "Coalescing concurrent hidden token harvest", level: .debug)
            return try await existing.value
        }
        let task = Task { @MainActor [weak self] () throws -> SpotifyHarvestedToken in
            guard let self else { throw SpotifyAccountError.cancelled }
            let harvested = try await self.harvestViaWebView(cookie: cookie)
            self.cached = harvested
            self.clientTokenValue = nil
            self.clientTokenExpiresAt = nil
            return harvested
        }
        inFlightTokenTask = task
        defer { inFlightTokenTask = nil }
        return try await task.value
    }

    private func harvestViaWebView(cookie: String) async throws -> SpotifyHarvestedToken {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })
        else {
            throw SpotifyAccountError.webLoginFailed("Could not open a hidden window to finish Spotify login. Try again.")
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let controller = WKUserContentController()
        let handler = SpotifyHarvestHandler()
        controller.add(handler, name: "spotifyToken")
        controller.addUserScript(
            WKUserScript(
                source: SpotifyWebSupport.hookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController = controller

        if let httpCookie = HTTPCookie(properties: [
            .name: "sp_dc",
            .value: cookie,
            .domain: ".spotify.com",
            .path: "/",
            .secure: "TRUE",
        ]) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                configuration.websiteDataStore.httpCookieStore.setCookie(httpCookie) {
                    continuation.resume()
                }
            }
        }

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        webView.customUserAgent = SpotifyWebSupport.chromeUserAgent
        webView.isUserInteractionEnabled = false
        webView.alpha = 0.01
        webView.navigationDelegate = handler
        window.addSubview(webView)

        defer {
            handler.onFinish = nil
            controller.removeScriptMessageHandler(forName: "spotifyToken")
            controller.removeAllUserScripts()
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.removeFromSuperview()
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SpotifyHarvestedToken, Error>) in
                handler.start(continuation)
                let timeout = Task { @MainActor [weak handler] in
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    guard !Task.isCancelled else { return }
                    AppLog.log("Spotify-Auth", "Hidden token harvest timed out after 20s")
                    handler?.fail(SpotifyAccountError.webLoginTimeout)
                }
                handler.onFinish = { timeout.cancel() }
                AppLog.log("Spotify-Auth", "Starting hidden token harvest (\(SpotifyWebSupport.redactedURLSummary(SpotifyWebSupport.webPlayerURL)))")
                webView.load(URLRequest(url: SpotifyWebSupport.webPlayerURL))
            }
        } onCancel: {
            Task { @MainActor [weak handler] in
                handler?.fail(SpotifyAccountError.cancelled)
            }
        }
    }

    /// The second header the web endpoints want next to the bearer (best effort, like the original app).
    func clientToken(for token: SpotifyHarvestedToken) async -> String? {
        if let value = clientTokenValue, let expiry = clientTokenExpiresAt, expiry > Date().addingTimeInterval(30) {
            return value
        }
        if let existing = inFlightClientTokenTask {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] () -> String? in
            guard let self else { return nil }
            return await self.fetchClientToken(for: token)
        }
        inFlightClientTokenTask = task
        defer { inFlightClientTokenTask = nil }
        return await task.value
    }

    private func fetchClientToken(for token: SpotifyHarvestedToken) async -> String? {
        guard let clientId = token.clientId, !clientId.isEmpty else { return nil }
        guard let sessionInfo = await webSession() else { return nil }
        let payload: [String: Any] = [
            "client_data": [
                "client_version": sessionInfo.clientVersion,
                "client_id": clientId,
                "js_sdk_data": [
                    "device_brand": "unknown",
                    "device_model": "unknown",
                    "os": "iOS",
                    "os_version": UIDevice.current.systemVersion,
                    "device_id": sessionInfo.deviceId,
                    "device_type": "smartphone",
                ] as [String: Any],
            ] as [String: Any],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var request = URLRequest(url: URL(string: "https://clienttoken.spotify.com/v1/clienttoken")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(SpotifyWebSupport.chromeUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let parsed = SpotifyWebParsers.parseClientToken(data: data)
        else {
            return nil
        }
        clientTokenValue = parsed.token
        clientTokenExpiresAt = Date().addingTimeInterval(TimeInterval(parsed.ttlSeconds))
        return parsed.token
    }

    private func webSession() async -> (clientVersion: String, deviceId: String)? {
        var request = URLRequest(url: SpotifyWebSupport.webPlayerURL)
        request.timeoutInterval = 15
        request.setValue(SpotifyWebSupport.chromeUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let html = String(data: data, encoding: .utf8),
              let clientVersion = SpotifyWebParsers.parseClientVersion(fromHTML: html)
        else {
            return nil
        }
        var headerValues: [String] = []
        if let http = response as? HTTPURLResponse {
            for (key, value) in http.allHeaderFields {
                if String(describing: key).lowercased() == "set-cookie" {
                    headerValues.append(String(describing: value))
                }
            }
        }
        let deviceId = SpotifyWebParsers.parseDeviceID(fromSetCookieHeaders: headerValues) ?? UUID().uuidString
        return (clientVersion, deviceId)
    }
}

/// Calls the same private web-player queries as the original ReChord Spotify library.
enum SpotifyWebLibrary {
    static let maxPages = 10

    static func headers(bearer: String, clientToken: String?) -> [String: String] {
        var headers: [String: String] = [
            "Authorization": "Bearer \(bearer)",
            "Accept": "application/json",
            "app-platform": "WebPlayer",
            "Origin": "https://open.spotify.com",
            "Referer": "https://open.spotify.com/",
            "User-Agent": SpotifyWebSupport.chromeUserAgent,
        ]
        if let clientToken, !clientToken.isEmpty {
            headers["Client-Token"] = clientToken
        }
        return headers
    }

    static func playlists(headers: [String: String], order: String? = nil, session: URLSession = .shared) async throws -> [SpotifyPlaylistSummary] {
        var collected: [SpotifyPlaylistSummary] = []
        var offset = 0
        var pagesLoaded = 0
        for pageIndex in 0..<maxPages {
            let root = try await gql(
                operation: "libraryV3",
                hash: SpotifyWebSupport.libraryHash,
                variables: SpotifyWebParsers.libraryVariables(offset: offset, order: order),
                headers: headers,
                session: session
            )
            let page = SpotifyWebParsers.parsePlaylistPage(root: root)
            collected.append(contentsOf: page.items)
            offset += page.rawCount
            pagesLoaded += 1
            AppLog.log("Spotify-Auth", "Library page \(pageIndex + 1): +\(page.items.count) playlists (offset=\(offset)/\(page.total))", level: .debug)
            if page.rawCount == 0 || offset >= page.total { break }
        }
        AppLog.log("Spotify-Auth", "Loaded library (\(collected.count) playlists, pages=\(pagesLoaded), spclientFallback=false)", level: .info)
        return collected
    }

    static func likedTracks(headers: [String: String], session: URLSession = .shared) async throws -> [SpotifyTrackReference] {
        var collected: [SpotifyTrackReference] = []
        var offset = 0
        var pagesLoaded = 0
        for pageIndex in 0..<maxPages {
            let root = try await gql(
                operation: "fetchLibraryTracks",
                hash: SpotifyWebSupport.likedHash,
                variables: SpotifyWebParsers.likedTrackVariables(offset: offset),
                headers: headers,
                session: session
            )
            let page = SpotifyWebParsers.parseLikedPage(root: root)
            collected.append(contentsOf: page.items)
            offset += page.rawCount
            pagesLoaded += 1
            AppLog.log("Spotify-Auth", "Liked tracks page \(pageIndex + 1): +\(page.items.count) tracks (offset=\(offset)/\(page.total))", level: .debug)
            if page.rawCount == 0 || offset >= page.total { break }
        }
        AppLog.log("Spotify-Auth", "Loaded liked tracks (\(collected.count) tracks, pages=\(pagesLoaded), spclientFallback=false)", level: .info)
        return collected
    }

    static func playlistTracks(id: String, headers: [String: String], session: URLSession = .shared) async throws -> [SpotifyTrackReference] {
        var collected: [SpotifyTrackReference] = []
        var offset = 0
        var pagesLoaded = 0
        for pageIndex in 0..<maxPages {
            let root = try await gql(
                operation: "fetchPlaylist",
                hash: SpotifyWebSupport.playlistHash,
                variables: SpotifyWebParsers.playlistTrackVariables(playlistId: id, offset: offset),
                headers: headers,
                session: session
            )
            let page = SpotifyWebParsers.parseTrackPage(root: root)
            collected.append(contentsOf: page.items)
            offset += page.rawCount
            pagesLoaded += 1
            AppLog.log("Spotify-Auth", "Playlist page \(pageIndex + 1): +\(page.items.count) tracks (offset=\(offset)/\(page.total))", level: .debug)
            if page.rawCount == 0 || offset >= page.total { break }
        }
        AppLog.log("Spotify-Auth", "Loaded playlist (\(collected.count) tracks, pages=\(pagesLoaded), spclientFallback=false)", level: .info)
        return collected
    }

    static func gql(
        operation: String,
        hash: String,
        variables: [String: Any],
        headers: [String: String],
        session: URLSession = .shared
    ) async throws -> [String: Any] {
        var request = URLRequest(url: SpotifyWebSupport.gqlURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = SpotifyWebParsers.graphQLBody(operation: operation, hash: hash, variables: variables)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpotifyAccountError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let message = SpotifyAPIParsers.errorMessage(from: data) ?? ""
            throw SpotifyAccountError.http(status: http.statusCode, message: message)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyAccountError.invalidResponse
        }
        if let errors = root["errors"] as? [[String: Any]],
           let message = errors.first?["message"] as? String, !message.isEmpty {
            throw SpotifyAccountError.http(status: 400, message: message)
        }
        return root
    }
}
