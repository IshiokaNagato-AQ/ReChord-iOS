// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Adapted from dabestakoh/ReChord (GPL-3.0):
//   - BiniLyrics.kt
//   - BetterLyrics.kt
//   - DirectCatalogLyrics.kt
//   - YouTubeLyrics.kt

import Foundation

/// Minimal HTTP transport protocol so all 4 lyrics providers are 100% unit-testable offline.
public protocol LyricsHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, Int)
}

/// Ephemeral `URLSession` client with 8-second timeout (no cookies, no disk URLCache leakage).
public final class URLSessionLyricsHTTPClient: LyricsHTTPClient, @unchecked Sendable {
    public static let shared = URLSessionLyricsHTTPClient()

    private let session: URLSession

    public init(timeoutSeconds: TimeInterval = 8.0) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        config.httpCookieStorage = nil
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    public func data(for request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

/// Common interface implemented by all lyrics providers.
public protocol LyricsProvider: Sendable {
    var name: String { get }
    func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument?
}

enum LyricsLogHelper {
    /// Formats a URL strictly as `scheme://host` for privacy-safe `AppLog` category `"Lyrics"`.
    static func schemeAndHost(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? "https"
        let host = url.host?.lowercased() ?? "unknown"
        return "\(scheme)://\(host)"
    }
}

// MARK: - 0. BiniLyrics / lrc.red Apple Music TTML (`https://lyrics-api.binimum.org/`)

public struct BiniLyricsProvider: LyricsProvider {
    public let name = "BiniLyrics"
    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    public static let searchEndpoint = "https://lyrics-api.binimum.org/"
    public static let userAgent = "ReChord (https://github.com/dabestakoh/ReChord)"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }
        guard var comps = URLComponents(string: Self.searchEndpoint) else { return nil }

        var items: [URLQueryItem] = [
            URLQueryItem(name: "track", value: query.title),
            URLQueryItem(name: "artist", value: query.artist),
        ]
        if let album = query.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if query.durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(query.durationSeconds.rounded()))))
        }
        comps.queryItems = items

        guard let searchURL = comps.url else { return nil }
        var searchReq = URLRequest(url: searchURL)
        searchReq.timeoutInterval = timeoutSeconds
        searchReq.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        searchReq.setValue("application/json", forHTTPHeaderField: "Accept")

        let origin = LyricsLogHelper.schemeAndHost(searchURL)
        let (searchData, searchStatus) = try await http.data(for: searchReq)
        guard (200...299).contains(searchStatus) else {
            AppLog.log("Lyrics", "\(name) \(origin) HTTP \(searchStatus)", level: .debug)
            return nil
        }

        guard let ttmlURL = Self.selectBestTTMLURL(from: searchData, query: query) else {
            return nil
        }

        var docReq = URLRequest(url: ttmlURL)
        docReq.timeoutInterval = timeoutSeconds
        docReq.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        docReq.setValue("application/xml, text/xml, */*", forHTTPHeaderField: "Accept")

        let docOrigin = LyricsLogHelper.schemeAndHost(ttmlURL)
        let (docData, docStatus) = try await http.data(for: docReq)
        guard (200...299).contains(docStatus),
              let rawText = String(data: docData, encoding: .utf8)
        else {
            AppLog.log("Lyrics", "\(name) \(docOrigin) TTML HTTP \(docStatus)", level: .debug)
            return nil
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let doc: LyricsDocument?
        if trimmed.hasPrefix("<") {
            doc = LRCParser.parseTTML(trimmed, provider: name)
        } else {
            doc = LRCParser.parseLRC(trimmed, provider: name)
        }
        if let doc {
            AppLog.log("Lyrics", "\(name) \(docOrigin) hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    public static func selectBestTTMLURL(from data: Data, query: LyricsQuery) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              !results.isEmpty
        else {
            return nil
        }

        var firstAcceptable: URL?
        for item in results {
            guard let urlString = item["lyricsUrl"] as? String,
                  let url = URL(string: urlString),
                  url.scheme?.lowercased() == "https"
            else {
                continue
            }
            let candTitle = (item["track_name"] as? String) ?? ""
            let candArtist = (item["artist_name"] as? String) ?? ""
            let candDuration: Double? = {
                if let d = item["duration"] as? Double { return d }
                if let i = item["duration"] as? Int { return Double(i) }
                return nil
            }()

            guard LyricsMatchValidator.isAcceptableMatch(
                query: query,
                candidateTitle: candTitle,
                candidateArtist: candArtist,
                candidateDuration: candDuration
            ) else {
                continue
            }

            let timingType = (item["timing_type"] as? String)?.lowercased()
            if timingType == "word" {
                return url
            }
            if firstAcceptable == nil {
                firstAcceptable = url
            }
        }
        return firstAcceptable
    }
}

// MARK: - 1. BetterLyrics (`https://lyrics-api.boidu.dev/getLyrics`)

public struct BetterLyricsProvider: LyricsProvider {
    public let name = "BetterLyrics"
    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    public static let endpointBase = "https://lyrics-api.boidu.dev/getLyrics"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }
        guard var comps = URLComponents(string: Self.endpointBase) else { return nil }

        var items: [URLQueryItem] = [
            URLQueryItem(name: "s", value: query.title),
            URLQueryItem(name: "a", value: query.artist),
        ]
        if let album = query.album, !album.isEmpty {
            items.append(URLQueryItem(name: "al", value: album))
        }
        if query.durationSeconds > 0 {
            items.append(URLQueryItem(name: "d", value: String(Int(query.durationSeconds.rounded()))))
        }
        comps.queryItems = items

        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let origin = LyricsLogHelper.schemeAndHost(url)
        let (data, status) = try await http.data(for: request)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(origin) HTTP \(status)", level: .debug)
            return nil
        }

        let doc = Self.parseResponse(data: data, provider: name)
        if let doc {
            AppLog.log("Lyrics", "\(name) \(origin) hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    public static func parseResponse(data: Data, provider: String = "BetterLyrics") -> LyricsDocument? {
        // 1. JSON envelope (`{ ttml: "...", lrc: "...", lyrics: "..." }`)
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let ttml = root["ttml"] as? String, !ttml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let doc = LRCParser.parseTTML(ttml, provider: provider) {
                return doc
            }
            for key in ["lrc", "syncedLyrics", "lyrics", "plainLyrics"] {
                if let text = root[key] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if trimmed.hasPrefix("<"), let doc = LRCParser.parseTTML(trimmed, provider: provider) {
                        return doc
                    }
                    if let doc = LRCParser.parseLRC(trimmed, provider: provider) {
                        return doc
                    }
                }
            }
        }

        // 2. Raw TTML XML or LRC fallback
        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("<"), let doc = LRCParser.parseTTML(trimmed, provider: provider) {
                return doc
            }
        }
        return nil
    }
}

// MARK: - 2. LRCLIB (`https://lrclib.net/api/get` + `/api/search`)

public struct LRCLIBProvider: LyricsProvider {
    public let name = "LRCLIB"
    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    public static let getEndpoint = "https://lrclib.net/api/get"
    public static let searchEndpoint = "https://lrclib.net/api/search"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }

        // 1. Exact lookup via `/api/get`
        if let exact = try await fetchExact(for: query) {
            return exact
        }

        // 2. Validated search fallback via `/api/search`
        return try await fetchSearch(for: query)
    }

    private func fetchExact(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard var comps = URLComponents(string: Self.getEndpoint) else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: query.title),
            URLQueryItem(name: "artist_name", value: query.artist),
        ]
        if let album = query.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if query.durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(query.durationSeconds.rounded()))))
        }
        comps.queryItems = items

        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.setValue("ReChord-iOS/0.3.4", forHTTPHeaderField: "User-Agent")

        let origin = LyricsLogHelper.schemeAndHost(url)
        let (data, status) = try await http.data(for: request)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(origin) HTTP \(status)", level: .debug)
            return nil
        }

        let doc = Self.parseSingleRecord(data: data, query: query, provider: name)
        if let doc {
            AppLog.log("Lyrics", "\(name) \(origin) get hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    private func fetchSearch(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard var comps = URLComponents(string: Self.searchEndpoint) else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "track_name", value: query.title),
            URLQueryItem(name: "artist_name", value: query.artist),
        ]
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.setValue("ReChord-iOS/0.3.4", forHTTPHeaderField: "User-Agent")

        let origin = LyricsLogHelper.schemeAndHost(url)
        let (data, status) = try await http.data(for: request)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(origin) search HTTP \(status)", level: .debug)
            return nil
        }

        let doc = Self.parseSearchResults(data: data, query: query, provider: name)
        if let doc {
            AppLog.log("Lyrics", "\(name) \(origin) search hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    public static func parseSingleRecord(
        data: Data,
        query: LyricsQuery,
        provider: String = "LRCLIB"
    ) -> LyricsDocument? {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return documentFromRecord(dict, query: query, provider: provider)
    }

    public static func parseSearchResults(
        data: Data,
        query: LyricsQuery,
        provider: String = "LRCLIB"
    ) -> LyricsDocument? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        var bestPlain: LyricsDocument?
        for item in list {
            guard let doc = documentFromRecord(item, query: query, provider: provider) else {
                continue
            }
            if doc.syncMode.isSynced {
                return doc
            }
            if bestPlain == nil {
                bestPlain = doc
            }
        }
        return bestPlain
    }

    private static func documentFromRecord(
        _ dict: [String: Any],
        query: LyricsQuery,
        provider: String
    ) -> LyricsDocument? {
        if (dict["instrumental"] as? Bool) == true {
            return nil
        }
        let trackName = (dict["trackName"] as? String) ?? (dict["name"] as? String) ?? ""
        let artistName = (dict["artistName"] as? String) ?? ""
        let duration = (dict["duration"] as? Double) ?? (dict["duration"] as? Int).map(Double.init)

        guard LyricsMatchValidator.isAcceptableMatch(
            query: query,
            candidateTitle: trackName,
            candidateArtist: artistName,
            candidateDuration: duration
        ) else {
            return nil
        }

        if let synced = dict["syncedLyrics"] as? String,
           !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let doc = LRCParser.parseLRC(synced, provider: provider) {
            return doc
        }
        if let plain = dict["plainLyrics"] as? String,
           !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let doc = LRCParser.parsePlain(plain, provider: provider) {
            return doc
        }
        return nil
    }
}

// MARK: - 3. NetEase (`https://music.163.com/api/search/get` + `/api/song/lyric`)

public struct NetEaseLyricsProvider: LyricsProvider {
    public let name = "NetEase"
    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    public static let searchEndpoint = "https://music.163.com/api/search/get"
    public static let lyricEndpoint = "https://music.163.com/api/song/lyric"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }
        guard let songId = try await searchBestSongID(for: query) else { return nil }
        return try await fetchLyric(songId: songId)
    }

    private func searchBestSongID(for query: LyricsQuery) async throws -> Int? {
        guard var comps = URLComponents(string: Self.searchEndpoint) else { return nil }
        let searchTerm = "\(query.title) \(query.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        comps.queryItems = [
            URLQueryItem(name: "s", value: searchTerm),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "offset", value: "0"),
        ]
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        let origin = LyricsLogHelper.schemeAndHost(url)
        let (data, status) = try await http.data(for: request)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(origin) search HTTP \(status)", level: .debug)
            return nil
        }

        return Self.pickBestSongID(fromSearchData: data, query: query)
    }

    private func fetchLyric(songId: Int) async throws -> LyricsDocument? {
        guard var comps = URLComponents(string: Self.lyricEndpoint) else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "id", value: String(songId)),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "yv", value: "1"),
            URLQueryItem(name: "tv", value: "-1"),
        ]
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        let origin = LyricsLogHelper.schemeAndHost(url)
        let (data, status) = try await http.data(for: request)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(origin) lyric HTTP \(status)", level: .debug)
            return nil
        }

        let doc = Self.parseLyricResponse(data: data, provider: name)
        if let doc {
            AppLog.log("Lyrics", "\(name) \(origin) hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    public static func pickBestSongID(fromSearchData data: Data, query: LyricsQuery) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]]
        else {
            return nil
        }

        for song in songs {
            guard let id = song["id"] as? Int,
                  let title = song["name"] as? String
            else {
                continue
            }
            let artists = (song["artists"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .joined(separator: ", ") ?? ""
            let durationMs = (song["duration"] as? Double) ?? (song["duration"] as? Int).map(Double.init)
            let durationSec = durationMs.map { $0 / 1000.0 }

            if LyricsMatchValidator.isAcceptableMatch(
                query: query,
                candidateTitle: title,
                candidateArtist: artists,
                candidateDuration: durationSec
            ) {
                return id
            }
        }
        return nil
    }

    public static func parseLyricResponse(data: Data, provider: String = "NetEase") -> LyricsDocument? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let yrc = root["yrc"] as? [String: Any],
           let yrcText = yrc["lyric"] as? String,
           !yrcText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let doc = LRCParser.parseYRC(yrcText, provider: provider) {
            return doc
        }
        if let lrc = root["lrc"] as? [String: Any],
           let lrcText = lrc["lyric"] as? String,
           !lrcText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let doc = LRCParser.parseLRC(lrcText, provider: provider) {
            return doc
        }
        return nil
    }
}

// MARK: - 4. YouTube Music Lyrics (New Read-Only InnerTube Client — `YouTubeMusicClient.swift` Untouched)

public struct YouTubeMusicLyricsProvider: LyricsProvider {
    public let name = "YouTube Music"
    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    private static let nextEndpoint = URL(string: "https://music.youtube.com/youtubei/v1/next?prettyPrint=false")!
    private static let browseEndpoint = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false")!
    private static let webRemixVersion = "1.20260707.12.00"
    private static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard let videoId = query.youtubeVideoId, !videoId.isEmpty else { return nil }

        // Step 1: `/youtubei/v1/next` -> locate `MPLYt` Lyrics tab browseId
        let nextBody: [String: Any] = [
            "context": Self.webRemixContext(),
            "videoId": videoId,
        ]
        let nextData = try await post(url: Self.nextEndpoint, body: nextBody)
        guard let browseId = Self.extractLyricsBrowseID(fromNextData: nextData) else {
            return nil
        }

        // Step 2: `/youtubei/v1/browse` with `MPLYt...` browseId -> extract plain lyrics
        let browseBody: [String: Any] = [
            "context": Self.webRemixContext(),
            "browseId": browseId,
        ]
        let browseData = try await post(url: Self.browseEndpoint, body: browseBody)
        let doc = Self.parseBrowseLyrics(data: browseData, provider: name)
        if let doc {
            AppLog.log("Lyrics", "\(name) \(LyricsLogHelper.schemeAndHost(Self.browseEndpoint)) hit (plain, \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    private func post(url: URL, body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, status) = try await http.data(for: request)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(LyricsLogHelper.schemeAndHost(url)) HTTP \(status)", level: .debug)
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func webRemixContext() -> [String: Any] {
        [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": webRemixVersion,
                "hl": "en",
                "gl": "US",
            ]
        ]
    }

    /// Recursively locates the `browseId` starting with `"MPLYt"` in a `/youtubei/v1/next` response.
    public static func extractLyricsBrowseID(fromNextData data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return findBrowseID(in: root)
    }

    private static func findBrowseID(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let endpoint = dict["browseEndpoint"] as? [String: Any],
               let browseId = endpoint["browseId"] as? String,
               browseId.hasPrefix("MPLYt") {
                return browseId
            }
            if let browseId = dict["browseId"] as? String, browseId.hasPrefix("MPLYt") {
                return browseId
            }
            for value in dict.values {
                if let found = findBrowseID(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findBrowseID(in: element) {
                    return found
                }
            }
        }
        return nil
    }

    /// Extracts plain lyrics text from `musicDescriptionShelfRenderer.description` in `/youtubei/v1/browse`.
    public static func parseBrowseLyrics(data: Data, provider: String = "YouTube Music") -> LyricsDocument? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        guard let text = findDescriptionText(in: root) else { return nil }
        return LRCParser.parsePlain(text, provider: provider)
    }

    private static func findDescriptionText(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let shelf = dict["musicDescriptionShelfRenderer"] as? [String: Any],
               let desc = shelf["description"] as? [String: Any],
               let text = extractText(from: desc),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            for value in dict.values {
                if let found = findDescriptionText(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findDescriptionText(in: element) {
                    return found
                }
            }
        }
        return nil
    }

    private static func extractText(from node: [String: Any]) -> String? {
        if let simple = node["simpleText"] as? String {
            return simple
        }
        if let runs = node["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }
}
