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
    /// `true` when this provider can supply word/syllable-level timestamps.
    var supportsWordSync: Bool { get }
    func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument?
}

public extension LyricsProvider {
    var supportsWordSync: Bool { false }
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
    public var supportsWordSync: Bool { true }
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
    public var supportsWordSync: Bool { true }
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
    public var supportsWordSync: Bool { true }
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

// MARK: - 5. LyricsPlus (`https://lyricsplus.binimum.org/v2/lyrics/get` + Mirror)

/// Syllable-timed lyrics aggregating Apple Music, Musixmatch, and QQ Music via LyricsPlus v2.
public struct LyricsPlusProvider: LyricsProvider {
    public let name = "LyricsPlus"
    public var supportsWordSync: Bool { true }

    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    public static let mirrors: [String] = [
        "https://lyricsplus.binimum.org",
        "https://lyricsplus.prjktla.my.id",
    ]
    public static let userAgent = "ReChord (https://github.com/dabestakoh/ReChord)"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }

        let perMirrorTimeout = max(1.0, min(timeoutSeconds, timeoutSeconds / Double(max(1, Self.mirrors.count)) + 1.0))

        for host in Self.mirrors {
            if Task.isCancelled { return nil }
            guard var comps = URLComponents(string: "\(host)/v2/lyrics/get") else { continue }
            var items: [URLQueryItem] = [
                URLQueryItem(name: "title", value: query.title),
                URLQueryItem(name: "artist", value: query.artist),
                URLQueryItem(
                    name: "duration",
                    value: query.durationSeconds > 0 ? String(Int(query.durationSeconds.rounded())) : "-1"
                ),
            ]
            if let album = query.album, !album.isEmpty {
                items.append(URLQueryItem(name: "album", value: album))
            }
            if let videoId = query.youtubeVideoId, !videoId.isEmpty {
                items.append(URLQueryItem(name: "id", value: videoId))
            }
            comps.queryItems = items
            guard let url = comps.url else { continue }

            var request = URLRequest(url: url)
            request.timeoutInterval = perMirrorTimeout
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let origin = LyricsLogHelper.schemeAndHost(url)
            let data: Data
            let status: Int
            do {
                (data, status) = try await http.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                continue
            }
            guard (200...299).contains(status) else {
                AppLog.log("Lyrics", "\(name) \(origin) HTTP \(status)", level: .debug)
                continue
            }

            if let doc = Self.parseResponse(data: data, query: query, provider: name) {
                AppLog.log("Lyrics", "\(name) \(origin) hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
                return doc
            }
        }
        return nil
    }

    public static func parseResponse(
        data: Data,
        query: LyricsQuery,
        provider: String = "LyricsPlus"
    ) -> LyricsDocument? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if (root["isError"] as? Bool) == true
            || (root["isError"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            || (root["ok"] as? Bool) == false
            || (root["ok"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "false"
            || (root["error"] as? Bool) == true {
            return nil
        }
        if let errStr = root["error"] as? String {
            let trimmed = errStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty && trimmed != "false" && trimmed != "0" {
                return nil
            }
        } else if root["error"] is [String: Any] {
            return nil
        }

        let meta = root["metadata"] as? [String: Any]
        let returnedTitle = (root["trackName"] as? String)
            ?? (root["title"] as? String)
            ?? (meta?["trackName"] as? String)
            ?? (meta?["title"] as? String)
        let returnedArtist = (root["artistName"] as? String)
            ?? (root["artist"] as? String)
            ?? (meta?["artistName"] as? String)
            ?? (meta?["artist"] as? String)

        if let returnedTitle, !returnedTitle.isEmpty {
            let acceptable = LyricsMatchValidator.isAcceptableMatch(
                query: query,
                candidateTitle: returnedTitle,
                candidateArtist: returnedArtist ?? query.artist,
                candidateDuration: nil
            )
            guard acceptable else { return nil }
        }

        // Parse structured `lyrics` (word/syllable timings) BEFORE `syncedLyrics` so a line-synced
        // LRC field never shadows syllable-level word timings in the same response.
        var structuredDoc: LyricsDocument?
        if let rawLines = root["lyrics"] as? [[String: Any]], !rawLines.isEmpty {
            var parsed: [(line: LyricsLine, forceOpposite: Bool)] = []
            var anyWordTimings = false

            for item in rawLines {
                guard let lineStartMs = numberValue(item["time"]) else { continue }
                let lineDurMs = max(0, numberValue(item["duration"]) ?? 0)
                let lineStartSec = max(0, lineStartMs / 1000.0)
                let lineEndSec: Double? = lineDurMs > 0 ? max(lineStartSec, (lineStartMs + lineDurMs) / 1000.0) : nil

                var agent: String?
                var isBG = false
                var forceOpposite = false

                if let elementDict = item["element"] as? [String: Any] {
                    if let singer = elementDict["singer"] as? String, !singer.isEmpty {
                        agent = singer
                    }
                    if let bg = elementDict["isBackground"] as? Bool {
                        isBG = bg
                    }
                } else if let tags = item["element"] as? [String] {
                    for tag in tags {
                        let lower = tag.lowercased()
                        if lower == "opposite" || lower == "right" {
                            forceOpposite = true
                        } else if lower == "background" || lower == "x-bg" {
                            isBG = true
                        }
                    }
                }

                var words: [LyricsWord] = []
                if let syllabus = item["syllabus"] as? [[String: Any]], !syllabus.isEmpty {
                    for syl in syllabus {
                        guard let text = syl["text"] as? String, !text.isEmpty,
                              let sylTimeMs = numberValue(syl["time"])
                        else { continue }
                        let sylDurMs = max(0, numberValue(syl["duration"]) ?? 0)
                        let s = max(0, sylTimeMs / 1000.0)
                        let e = max(s, (sylTimeMs + sylDurMs) / 1000.0)
                        words.append(LyricsWord(id: words.count, startTime: s, endTime: e, text: text))
                    }
                }

                let joinedWordsText = words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty && !joinedWordsText.isEmpty {
                    anyWordTimings = true
                    let effectiveStart = lineStartSec > 0 ? min(lineStartSec, words[0].startTime) : words[0].startTime
                    let effectiveEnd = max(lineEndSec ?? words[words.count - 1].endTime, words[words.count - 1].endTime)
                    parsed.append((
                        LyricsLine(
                            id: parsed.count,
                            startTime: effectiveStart,
                            endTime: effectiveEnd,
                            text: joinedWordsText,
                            words: words,
                            isBackground: isBG,
                            agent: agent,
                            isOppositeAligned: forceOpposite
                        ),
                        forceOpposite
                    ))
                } else if let text = item["text"] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    parsed.append((
                        LyricsLine(
                            id: parsed.count,
                            startTime: lineStartSec,
                            endTime: lineEndSec,
                            text: trimmed,
                            words: [],
                            isBackground: isBG,
                            agent: agent,
                            isOppositeAligned: forceOpposite
                        ),
                        forceOpposite
                    ))
                }
            }

            if !parsed.isEmpty {
                parsed.sort { ($0.line.startTime ?? 0) < ($1.line.startTime ?? 0) }
                let reindexed = parsed.enumerated().map { idx, item in
                    LyricsLine(
                        id: idx,
                        startTime: item.line.startTime,
                        endTime: item.line.endTime,
                        text: item.line.text,
                        words: item.line.words,
                        isBackground: item.line.isBackground,
                        agent: item.line.agent,
                        isOppositeAligned: item.forceOpposite
                    )
                }
                let duetAligned = LRCParser.applyDuetAlignment(to: reindexed)
                let merged = duetAligned.enumerated().map { idx, line in
                    if parsed[idx].forceOpposite && !line.isOppositeAligned {
                        return LyricsLine(
                            id: line.id,
                            startTime: line.startTime,
                            endTime: line.endTime,
                            text: line.text,
                            words: line.words,
                            isBackground: line.isBackground,
                            agent: line.agent,
                            isOppositeAligned: true
                        )
                    }
                    return line
                }
                structuredDoc = LyricsDocument(
                    provider: provider,
                    syncMode: anyWordTimings ? .wordSynced : .lineSynced,
                    lines: merged
                )
            }
        }

        if let structuredDoc, structuredDoc.syncMode == .wordSynced {
            return structuredDoc
        }

        if let synced = root["syncedLyrics"] as? String,
           !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let syncedDoc = LRCParser.parseLRC(synced, provider: provider) {
            if syncedDoc.syncMode.priorityRank > (structuredDoc?.syncMode.priorityRank ?? 0) {
                return syncedDoc
            }
        }

        if let structuredDoc {
            return structuredDoc
        }

        if let plain = root["plainLyrics"] as? String,
           !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LRCParser.parsePlain(plain, provider: provider)
        }
        return nil
    }

    private static func numberValue(_ raw: Any?) -> Double? {
        let value: Double?
        if let d = raw as? Double { value = d }
        else if let i = raw as? Int { value = Double(i) }
        else if let s = raw as? String { value = Double(s) }
        else if let n = raw as? NSNumber { value = n.doubleValue }
        else { value = nil }
        guard let v = value, v.isFinite else { return nil }
        return v
    }
}

// MARK: - 6. Deezer Word-by-Word Lyrics (`api.deezer.com` + `pipe.deezer.com`)

/// Word-by-word and line-synced lyrics from Deezer's anonymous GraphQL API.
public final class DeezerLyricsProvider: LyricsProvider, @unchecked Sendable {
    public let name = "Deezer"
    public var supportsWordSync: Bool { true }

    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval
    private let tokenLock = NSLock()
    private var cachedJWT: (token: String, expiresAt: Date)?

    public static let searchEndpoint = "https://api.deezer.com/search"
    public static let authEndpoint = "https://auth.deezer.com/login/anonymous?jo=p&rto=c"
    public static let pipeEndpoint = "https://pipe.deezer.com/api"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }
        guard let trackId = try await searchTrackID(for: query), trackId > 0 else { return nil }
        guard let pipeURL = URL(string: Self.pipeEndpoint) else { return nil }

        let origin = LyricsLogHelper.schemeAndHost(pipeURL)
        let gql = "query { track(trackId: \"\(trackId)\") { lyrics { text synchronizedLines { milliseconds line } synchronizedWordByWordLines { start words { start end word } } } } }"
        let body = try JSONSerialization.data(withJSONObject: ["query": gql])

        // Retry once with a fresh anonymous JWT if the cached token was rejected (HTTP 401/403 or GraphQL errors).
        for attempt in 0..<2 {
            if Task.isCancelled { return nil }
            guard let jwt = try await anonymousToken() else { return nil }

            var req = URLRequest(url: pipeURL)
            req.httpMethod = "POST"
            req.timeoutInterval = timeoutSeconds
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
            req.httpBody = body

            let (data, status) = try await http.data(for: req)
            if status == 401 || status == 403 {
                invalidateToken(jwt)
                AppLog.log("Lyrics", "\(name) \(origin) HTTP \(status) (attempt \(attempt + 1))", level: .debug)
                continue
            }
            guard (200...299).contains(status) else {
                AppLog.log("Lyrics", "\(name) \(origin) HTTP \(status)", level: .debug)
                return nil
            }

            if let doc = Self.parsePipeResponse(data: data, provider: name) {
                AppLog.log("Lyrics", "\(name) \(origin) hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
                return doc
            }

            if Self.responseIndicatesGraphQLError(data: data) {
                invalidateToken(jwt)
                AppLog.log("Lyrics", "\(name) \(origin) GraphQL error (attempt \(attempt + 1))", level: .debug)
                continue
            }
            return nil
        }
        return nil
    }

    private static func responseIndicatesGraphQLError(data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errors = root["errors"] as? [Any],
              !errors.isEmpty
        else {
            return false
        }
        return true
    }

    private func searchTrackID(for query: LyricsQuery) async throws -> Int? {
        guard var comps = URLComponents(string: Self.searchEndpoint) else { return nil }
        let q = "\(query.title) \(query.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "limit", value: "8"),
        ]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        let (data, status) = try await http.data(for: req)
        guard (200...299).contains(status) else { return nil }
        return Self.pickBestTrackID(fromSearchData: data, query: query)
    }

    private func anonymousToken() async throws -> String? {
        let now = Date()
        if let existing = readCachedToken(now: now) {
            return existing
        }
        guard let authURL = URL(string: Self.authEndpoint) else { return nil }
        var req = URLRequest(url: authURL)
        req.timeoutInterval = timeoutSeconds
        let (data, status) = try await http.data(for: req)
        guard (200...299).contains(status),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let jwt = dict["jwt"] as? String,
              !jwt.isEmpty
        else {
            return nil
        }
        storeCachedToken(jwt, expiresAt: now.addingTimeInterval(240))
        return jwt
    }

    private func readCachedToken(now: Date) -> String? {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        if let cached = cachedJWT, cached.expiresAt > now {
            return cached.token
        }
        return nil
    }

    private func storeCachedToken(_ token: String, expiresAt: Date) {
        tokenLock.lock()
        cachedJWT = (token, expiresAt)
        tokenLock.unlock()
    }

    private func invalidateToken(_ token: String) {
        tokenLock.lock()
        if cachedJWT?.token == token {
            cachedJWT = nil
        }
        tokenLock.unlock()
    }

    public static func pickBestTrackID(fromSearchData data: Data, query: LyricsQuery) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]]
        else {
            return nil
        }
        for item in items {
            guard let id = item["id"] as? Int,
                  let title = item["title"] as? String
            else { continue }
            let artist = (item["artist"] as? [String: Any])?["name"] as? String ?? ""
            let duration = (item["duration"] as? Double) ?? (item["duration"] as? Int).map(Double.init)
            if LyricsMatchValidator.isAcceptableMatch(
                query: query,
                candidateTitle: title,
                candidateArtist: artist,
                candidateDuration: duration
            ) {
                return id
            }
        }
        return nil
    }

    public static func parsePipeResponse(data: Data, provider: String = "Deezer") -> LyricsDocument? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let track = dataObj["track"] as? [String: Any],
              let lyrics = track["lyrics"] as? [String: Any]
        else {
            return nil
        }

        // 1. Word-by-word synced lines
        if let wordLines = lyrics["synchronizedWordByWordLines"] as? [[String: Any]], !wordLines.isEmpty {
            var lines: [LyricsLine] = []
            for item in wordLines {
                guard let rawWords = item["words"] as? [[String: Any]], !rawWords.isEmpty else { continue }
                var tokens: [(start: Double, end: Double, text: String)] = []
                for rawWord in rawWords {
                    guard let startMs = numberValue(rawWord["start"]),
                          let text = (rawWord["word"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty
                    else { continue }
                    let endMs = numberValue(rawWord["end"]) ?? startMs
                    let s = max(0, startMs / 1000.0)
                    let e = max(s, endMs / 1000.0)
                    tokens.append((start: s, end: e, text: text))
                }
                guard !tokens.isEmpty else { continue }
                var words: [LyricsWord] = []
                words.reserveCapacity(tokens.count)
                for (wIdx, tok) in tokens.enumerated() {
                    let isLast = wIdx == tokens.count - 1
                    let needsSpace = !isLast && !Self.isUnspacedCJK(tok.text)
                    let text = needsSpace ? "\(tok.text) " : tok.text
                    words.append(LyricsWord(id: wIdx, startTime: tok.start, endTime: tok.end, text: text))
                }
                let lineText = words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                let rawStartSec = numberValue(item["start"]).map { max(0, $0 / 1000.0) }
                let effectiveStart: Double
                if let rawStartSec, rawStartSec > 0 {
                    effectiveStart = min(rawStartSec, words[0].startTime)
                } else {
                    effectiveStart = words[0].startTime
                }
                let endSec = words.last?.endTime
                lines.append(LyricsLine(
                    id: lines.count,
                    startTime: effectiveStart,
                    endTime: endSec,
                    text: lineText,
                    words: words
                ))
            }
            if !lines.isEmpty {
                lines.sort { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
                let reindexed = lines.enumerated().map { idx, l in
                    LyricsLine(id: idx, startTime: l.startTime, endTime: l.endTime, text: l.text, words: l.words)
                }
                return LyricsDocument(provider: provider, syncMode: .wordSynced, lines: reindexed)
            }
        }

        // 2. Line-synced fallback
        if let syncedLines = lyrics["synchronizedLines"] as? [[String: Any]], !syncedLines.isEmpty {
            var lines: [LyricsLine] = []
            for item in syncedLines {
                guard let ms = numberValue(item["milliseconds"]),
                      let text = (item["line"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty
                else { continue }
                lines.append(LyricsLine(id: lines.count, startTime: max(0, ms / 1000.0), endTime: nil, text: text))
            }
            if !lines.isEmpty {
                lines.sort { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
                let reindexed = lines.enumerated().map { idx, l in
                    let nextStart = (idx + 1 < lines.count) ? lines[idx + 1].startTime : nil
                    return LyricsLine(id: idx, startTime: l.startTime, endTime: nextStart, text: l.text)
                }
                return LyricsDocument(provider: provider, syncMode: .lineSynced, lines: reindexed)
            }
        }

        // 3. Plain fallback
        if let plain = lyrics["text"] as? String,
           !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LRCParser.parsePlain(plain, provider: provider)
        }
        return nil
    }

    private static func isUnspacedCJK(_ text: String) -> Bool {
        guard let last = text.unicodeScalars.last else { return false }
        switch last.value {
        case 0x3040...0x309F, // Hiragana
             0x30A0...0x30FF, // Katakana
             0x31F0...0x31FF, // Katakana Extensions
             0x3400...0x4DBF, // CJK Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF: // CJK Compatibility Ideographs
            return true
        default:
            return false
        }
    }

    private static func numberValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let s = raw as? String, let d = Double(s) { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }
}

// MARK: - 7. Unison Community Lyrics (`https://unison.boidu.dev/lyrics`)

/// Community-submitted TTML / Enhanced LRC / LRC lyrics provider.
public struct UnisonLyricsProvider: LyricsProvider {
    public let name = "Unison"
    public var supportsWordSync: Bool { true }

    private let http: any LyricsHTTPClient
    private let timeoutSeconds: TimeInterval

    public static let endpointBase = "https://unison.boidu.dev/lyrics"

    public init(http: any LyricsHTTPClient = URLSessionLyricsHTTPClient.shared, timeoutSeconds: TimeInterval = 8.0) {
        self.http = http
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetchLyrics(for query: LyricsQuery) async throws -> LyricsDocument? {
        guard !query.title.isEmpty else { return nil }
        guard var comps = URLComponents(string: Self.endpointBase) else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "song", value: query.title),
            URLQueryItem(name: "artist", value: query.artist),
        ]
        if let album = query.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if query.durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(query.durationSeconds.rounded()))))
        }
        comps.queryItems = items
        guard let url = comps.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let origin = LyricsLogHelper.schemeAndHost(url)
        let (data, status) = try await http.data(for: req)
        guard (200...299).contains(status) else {
            AppLog.log("Lyrics", "\(name) \(origin) HTTP \(status)", level: .debug)
            return nil
        }

        let doc = Self.parseResponse(data: data, query: query, provider: name)
        if let doc {
            AppLog.log("Lyrics", "\(name) \(origin) hit (\(doc.syncMode.rawValue), \(doc.lines.count) lines)", level: .debug)
        }
        return doc
    }

    public static func parseResponse(
        data: Data,
        query: LyricsQuery,
        provider: String = "Unison"
    ) -> LyricsDocument? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["success"] as? Bool) == true,
              let entry = root["data"] as? [String: Any],
              let rawLyrics = entry["lyrics"] as? String
        else {
            return nil
        }

        let trimmed = rawLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let song = entry["song"] as? String, !song.isEmpty {
            let artist = (entry["artist"] as? String) ?? query.artist
            guard LyricsMatchValidator.isAcceptableMatch(
                query: query,
                candidateTitle: song,
                candidateArtist: artist,
                candidateDuration: nil
            ) else {
                return nil
            }
        }

        let format = (entry["format"] as? String)?.lowercased() ?? ""
        let syncType = (entry["syncType"] as? String)?.lowercased() ?? ""

        if syncType == "plain" {
            return LRCParser.parsePlain(trimmed, provider: provider)
        }
        if format == "ttml" || trimmed.hasPrefix("<") {
            if let doc = LRCParser.parseTTML(trimmed, provider: provider) {
                return doc
            }
        }
        return LRCParser.parseLRC(trimmed, provider: provider)
    }
}
