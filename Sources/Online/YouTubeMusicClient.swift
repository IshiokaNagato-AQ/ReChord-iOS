// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

public struct MusicShelf: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let tracks: [Track]

    public init(id: String = UUID().uuidString, title: String, tracks: [Track]) {
        self.id = id
        self.title = title
        self.tracks = tracks
    }
}

public struct ResolvedAudioStream: Equatable, Sendable {
    public let url: URL
    public let headers: [String: String]
    public let mimeType: String
    public let bitrateKbps: Int?
    public let sampleRateHz: Int?
    public let clientName: String
    public let isHLS: Bool

    public init(
        url: URL,
        headers: [String: String],
        mimeType: String,
        bitrateKbps: Int?,
        sampleRateHz: Int?,
        clientName: String,
        isHLS: Bool
    ) {
        self.url = url
        self.headers = headers
        self.mimeType = mimeType
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.clientName = clientName
        self.isHLS = isHLS
    }
}

public enum YouTubeMusicError: Error, LocalizedError {
    case invalidResponse
    case noPlayableStream(String)
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "YouTube Music returned an unreadable response."
        case .noPlayableStream(let detail):
            return "Could not resolve an iOS-playable audio stream (\(detail))."
        case .httpError(let code):
            return "YouTube Music request failed (HTTP \(code))."
        }
    }
}

/// Clean-room Swift InnerTube client for YouTube Music search, home shelves, radio recommendations,
/// and direct iOS-native (`audio/mp4` AAC or HLS) stream resolution.
public final class YouTubeMusicClient: @unchecked Sendable {
    public static let shared = YouTubeMusicClient()

    private let session: URLSession

    public struct StreamClientIdentity: Sendable {
        public let clientName: String
        public let clientId: String
        public let clientVersion: String
        public let userAgent: String
        public let osName: String?
        public let osVersion: String?
        public let deviceMake: String?
        public let deviceModel: String?
        public let androidSdkVersion: Int?

        public var mediaHeaders: [String: String] {
            ["User-Agent": userAgent]
        }
    }

    public static let webRemixVersion = "1.20260707.12.00"
    public static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    /// Client fallback chain ordered for direct `audio/mp4` (AAC) + HLS support without JS ciphering.
    /// The ANDROID 20.x client is tried first because the IOS client now often returns SABR-only
    /// `adaptiveFormats` without direct URLs or an HLS manifest (playability `OK`, but no playable stream).
    public static let streamClients: [StreamClientIdentity] = [
        StreamClientIdentity(
            clientName: "ANDROID",
            clientId: "3",
            clientVersion: "20.10.38",
            userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip",
            osName: "Android",
            osVersion: "14",
            deviceMake: nil,
            deviceModel: nil,
            androidSdkVersion: 34
        ),
        StreamClientIdentity(
            clientName: "IOS",
            clientId: "5",
            clientVersion: "21.29.1",
            userAgent: "com.google.ios.youtube/21.29.1 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X;)",
            osName: "iPhone",
            osVersion: "18.5.22F76",
            deviceMake: "Apple",
            deviceModel: "iPhone16,2",
            androidSdkVersion: nil
        ),
        StreamClientIdentity(
            clientName: "IOS",
            clientId: "5",
            clientVersion: "21.26.4",
            userAgent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            osName: "iPhone",
            osVersion: "18.3.2.22D82",
            deviceMake: "Apple",
            deviceModel: "iPhone16,2",
            androidSdkVersion: nil
        ),
    ]

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Search, Home, Radio

    /// Searches YouTube Music songs (filter `EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D` = Songs).
    public func searchSongs(query: String) async throws -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let body: [String: Any] = [
            "context": webRemixContext(),
            "query": trimmed,
            "params": "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D",
        ]
        let data = try await postWebRemix(endpoint: "search", body: body)
        let songs = Self.parseSearchResponse(data: data)
        DiagnosticLog.shared.log("YT-API", "Search \"\(trimmed)\": \(songs.count) songs (filtered)")
        if !songs.isEmpty {
            return songs
        }
        // Fallback to unfiltered search if the Songs-only chip returned no rows.
        let broadBody: [String: Any] = [
            "context": webRemixContext(),
            "query": trimmed,
        ]
        let broadData = try await postWebRemix(endpoint: "search", body: broadBody)
        let broadSongs = Self.parseSearchResponse(data: broadData)
        DiagnosticLog.shared.log("YT-API", "Search \"\(trimmed)\": \(broadSongs.count) songs (unfiltered fallback)")
        return broadSongs
    }

    /// Loads YouTube Music Home shelves (`FEmusic_home`), falling back to Explore (`FEmusic_explore`).
    public func fetchHomeShelves() async throws -> [MusicShelf] {
        let homeBody: [String: Any] = [
            "context": webRemixContext(),
            "browseId": "FEmusic_home",
        ]
        let homeData = try await postWebRemix(endpoint: "browse", body: homeBody)
        let shelves = Self.parseHomeResponse(data: homeData)
        if !shelves.isEmpty {
            return shelves
        }
        let exploreBody: [String: Any] = [
            "context": webRemixContext(),
            "browseId": "FEmusic_explore",
        ]
        let exploreData = try await postWebRemix(endpoint: "browse", body: exploreBody)
        return Self.parseHomeResponse(data: exploreData)
    }

    /// Fetches YouTube Music Radio / Up Next recommendations for a given `videoId`.
    public func fetchUpNextRadio(videoId: String) async throws -> [Track] {
        let body: [String: Any] = [
            "context": webRemixContext(),
            "videoId": videoId,
            "playlistId": "RDAMVM\(videoId)",
            "isAudioOnly": true,
        ]
        let data = try await postWebRemix(endpoint: "next", body: body)
        return Self.parseUpNextResponse(data: data, excludingVideoId: videoId)
    }

    // MARK: - Stream Resolution (iOS-Native AAC/M4A or HLS)

    /// Resolves a direct iOS-playable audio stream (`audio/mp4` AAC or HLS) for `videoId`.
    public func resolveAudioStream(videoId: String) async throws -> ResolvedAudioStream {
        var lastReason = "no client succeeded"
        DiagnosticLog.shared.log("YT-Stream", "Resolving videoId=\(videoId) with \(Self.streamClients.count) clients")
        for client in Self.streamClients {
            do {
                let data = try await postPlayer(videoId: videoId, client: client)
                if let stream = Self.parsePlayerResponse(data: data, client: client) {
                    DiagnosticLog.shared.log(
                        "YT-Stream",
                        "\(client.clientName) \(client.clientVersion) OK → \(stream.mimeType) \(stream.bitrateKbps.map { "\($0)kbps" } ?? "-") \(stream.sampleRateHz.map { "\($0)Hz" } ?? "-") hls=\(stream.isHLS) host=\(stream.url.host ?? "-")"
                    )
                    return stream
                }
                let status = Self.extractPlayabilityReason(data: data) ?? "no playabilityStatus"
                let hasStreamingData = Self.hasStreamingData(data: data)
                let detail = hasStreamingData ? "\(status) (no direct URL or HLS in streamingData)" : "\(status) (no streamingData)"
                DiagnosticLog.shared.log("YT-Stream", "\(client.clientName) \(client.clientVersion) no stream: \(detail)")
                lastReason = "\(client.clientName): \(detail)"
            } catch {
                DiagnosticLog.shared.log("YT-Stream", "\(client.clientName) \(client.clientVersion) failed: \(error.localizedDescription)")
                lastReason = "\(client.clientName): \(error.localizedDescription)"
            }
        }
        DiagnosticLog.shared.log("YT-Stream", "All clients failed for videoId=\(videoId): \(lastReason)")
        throw YouTubeMusicError.noPlayableStream(lastReason)
    }

    private static func hasStreamingData(data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = root["streamingData"] as? [String: Any]
        else {
            return false
        }
        return !streamingData.isEmpty
    }

    // MARK: - Networking

    private func webRemixContext() -> [String: Any] {
        let locale = Locale.current
        let hl = locale.language.languageCode?.identifier ?? "en"
        let gl = locale.region?.identifier ?? "US"
        return [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": Self.webRemixVersion,
                "hl": hl,
                "gl": gl,
            ]
        ]
    }

    private func postWebRemix(endpoint: String, body: [String: Any]) async throws -> Data {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw YouTubeMusicError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            DiagnosticLog.shared.log("YT-API", "\(endpoint) HTTP \(http.statusCode)")
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        DiagnosticLog.shared.log("YT-API", "\(endpoint) HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) (\(data.count) bytes)")
        return data
    }

    private func postPlayer(videoId: String, client: StreamClientIdentity) async throws -> Data {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            throw YouTubeMusicError.invalidResponse
        }
        let locale = Locale.current
        var clientDict: [String: Any] = [
            "clientName": client.clientName,
            "clientVersion": client.clientVersion,
            "hl": locale.language.languageCode?.identifier ?? "en",
            "gl": locale.region?.identifier ?? "US",
        ]
        if let osName = client.osName { clientDict["osName"] = osName }
        if let osVersion = client.osVersion { clientDict["osVersion"] = osVersion }
        if let make = client.deviceMake { clientDict["deviceMake"] = make }
        if let model = client.deviceModel { clientDict["deviceModel"] = model }
        if let sdk = client.androidSdkVersion { clientDict["androidSdkVersion"] = sdk }

        let body: [String: Any] = [
            "context": ["client": clientDict],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            DiagnosticLog.shared.log("YT-Player", "\(client.clientName) HTTP \(http.statusCode)")
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        return data
    }

    // MARK: - Pure JSON Parsers (Unit Tested)

    public static func parsePlayerResponse(data: Data, client: StreamClientIdentity) -> ResolvedAudioStream? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = root["streamingData"] as? [String: Any]
        else {
            return nil
        }

        // 1. Prefer highest-bitrate direct iOS-native audio/mp4 (AAC) adaptive format.
        if let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] {
            var bestAudioMP4: (bitrate: Int, stream: ResolvedAudioStream)?
            for fmt in adaptive {
                guard let urlString = fmt["url"] as? String,
                      let url = URL(string: urlString),
                      let mimeType = fmt["mimeType"] as? String
                else {
                    continue
                }
                let lowerMime = mimeType.lowercased()
                // iOS AVPlayer natively supports audio/mp4 (AAC/mp4a); skip WebM/Opus.
                guard lowerMime.hasPrefix("audio/mp4") else { continue }

                let bitrate = (fmt["bitrate"] as? Int) ?? (fmt["averageBitrate"] as? Int) ?? 0
                let sampleRate = (fmt["audioSampleRate"] as? String).flatMap(Int.init)
                    ?? (fmt["audioSampleRate"] as? Int)
                let candidate = ResolvedAudioStream(
                    url: url,
                    headers: client.mediaHeaders,
                    mimeType: mimeType,
                    bitrateKbps: bitrate > 0 ? bitrate / 1000 : nil,
                    sampleRateHz: sampleRate,
                    clientName: client.clientName,
                    isHLS: false
                )
                if bestAudioMP4 == nil || bitrate > bestAudioMP4!.bitrate {
                    bestAudioMP4 = (bitrate, candidate)
                }
            }
            if let best = bestAudioMP4?.stream {
                return best
            }
        }

        // 2. Fallback to HLS manifest URL (natively supported by iOS AVPlayer, commonly returned by IOS client).
        if let hlsString = streamingData["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsString) {
            return ResolvedAudioStream(
                url: hlsURL,
                headers: client.mediaHeaders,
                mimeType: "application/vnd.apple.mpegurl",
                bitrateKbps: nil,
                sampleRateHz: nil,
                clientName: client.clientName,
                isHLS: true
            )
        }

        // 3. Last resort: progressive mp4 format (muxed audio+video; AVPlayer plays audio cleanly).
        if let formats = streamingData["formats"] as? [[String: Any]] {
            for fmt in formats {
                guard let urlString = fmt["url"] as? String,
                      let url = URL(string: urlString),
                      let mimeType = fmt["mimeType"] as? String,
                      mimeType.lowercased().contains("mp4")
                else {
                    continue
                }
                let bitrate = (fmt["bitrate"] as? Int) ?? 0
                return ResolvedAudioStream(
                    url: url,
                    headers: client.mediaHeaders,
                    mimeType: mimeType,
                    bitrateKbps: bitrate > 0 ? bitrate / 1000 : nil,
                    sampleRateHz: nil,
                    clientName: client.clientName,
                    isHLS: false
                )
            }
        }

        return nil
    }

    public static func extractPlayabilityReason(data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let playability = root["playabilityStatus"] as? [String: Any]
        else {
            return nil
        }
        let status = playability["status"] as? String ?? "UNKNOWN"
        if let reason = playability["reason"] as? String, !reason.isEmpty {
            return "\(status): \(reason)"
        }
        return status
    }

    public static func parseSearchResponse(data: Data) -> [Track] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var seenIds = Set<String>()
        var tracks: [Track] = []
        collectResponsiveListItems(from: root, into: &tracks, seenIds: &seenIds)
        return tracks
    }

    public static func parseHomeResponse(data: Data) -> [MusicShelf] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var shelves: [MusicShelf] = []
        collectShelves(from: root, into: &shelves)
        return shelves
    }

    public static func parseUpNextResponse(data: Data, excludingVideoId: String) -> [Track] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var seenIds: Set<String> = [excludingVideoId]
        var tracks: [Track] = []
        collectPlaylistPanelRenderers(from: root, into: &tracks, seenIds: &seenIds)
        return tracks
    }

    // MARK: - Recursive InnerTube Renderer Walkers

    private static func collectShelves(from node: Any, into shelves: inout [MusicShelf]) {
        if let dict = node as? [String: Any] {
            if let carousel = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let title = extractShelfTitle(from: carousel["header"]) ?? "Discover"
                var seen = Set<String>()
                var items: [Track] = []
                if let contents = carousel["contents"] {
                    collectResponsiveListItems(from: contents, into: &items, seenIds: &seen)
                    collectTwoRowItems(from: contents, into: &items, seenIds: &seen)
                }
                if !items.isEmpty {
                    shelves.append(MusicShelf(id: "\(title)-\(shelves.count)", title: title, tracks: items))
                }
                return
            }
            if let shelf = dict["musicShelfRenderer"] as? [String: Any] {
                let title = extractText(from: shelf["title"]) ?? "Songs"
                var seen = Set<String>()
                var items: [Track] = []
                if let contents = shelf["contents"] {
                    collectResponsiveListItems(from: contents, into: &items, seenIds: &seen)
                }
                if !items.isEmpty {
                    shelves.append(MusicShelf(id: "\(title)-\(shelves.count)", title: title, tracks: items))
                }
                return
            }
            for value in dict.values {
                collectShelves(from: value, into: &shelves)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectShelves(from: element, into: &shelves)
            }
        }
    }

    private static func collectResponsiveListItems(from node: Any, into tracks: inout [Track], seenIds: inout Set<String>) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let track = parseResponsiveListItem(renderer),
               let vid = track.youtubeVideoId,
               !seenIds.contains(vid) {
                seenIds.insert(vid)
                tracks.append(track)
                return
            }
            for value in dict.values {
                collectResponsiveListItems(from: value, into: &tracks, seenIds: &seenIds)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectResponsiveListItems(from: element, into: &tracks, seenIds: &seenIds)
            }
        }
    }

    private static func collectTwoRowItems(from node: Any, into tracks: inout [Track], seenIds: inout Set<String>) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["musicTwoRowItemRenderer"] as? [String: Any],
               let track = parseTwoRowItem(renderer),
               let vid = track.youtubeVideoId,
               !seenIds.contains(vid) {
                seenIds.insert(vid)
                tracks.append(track)
                return
            }
            for value in dict.values {
                collectTwoRowItems(from: value, into: &tracks, seenIds: &seenIds)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectTwoRowItems(from: element, into: &tracks, seenIds: &seenIds)
            }
        }
    }

    private static func collectPlaylistPanelRenderers(from node: Any, into tracks: inout [Track], seenIds: inout Set<String>) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["playlistPanelVideoRenderer"] as? [String: Any],
               let videoId = renderer["videoId"] as? String,
               !videoId.isEmpty,
               !seenIds.contains(videoId) {
                let title = extractText(from: renderer["title"]) ?? "Unknown Title"
                let byline = extractRunsTexts(from: renderer["longBylineText"] ?? renderer["shortBylineText"])
                    .filter { $0 != " • " && $0 != " · " }
                let artist = byline.first ?? "YouTube Music"
                let album = byline.count > 1 ? byline[1] : "YouTube Music"
                let duration = parseDurationString(extractText(from: renderer["lengthText"])) ?? 0
                let thumb = extractBestThumbnailURL(from: renderer["thumbnail"])
                seenIds.insert(videoId)
                tracks.append(makeOnlineTrack(
                    videoId: videoId,
                    title: title,
                    artist: artist,
                    album: album,
                    durationSeconds: duration,
                    artworkURL: thumb
                ))
                return
            }
            for value in dict.values {
                collectPlaylistPanelRenderers(from: value, into: &tracks, seenIds: &seenIds)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectPlaylistPanelRenderers(from: element, into: &tracks, seenIds: &seenIds)
            }
        }
    }

    private static func parseResponsiveListItem(_ renderer: [String: Any]) -> Track? {
        guard let videoId = extractVideoId(from: renderer), !videoId.isEmpty else { return nil }
        guard let flexColumns = renderer["flexColumns"] as? [[String: Any]], !flexColumns.isEmpty else { return nil }

        let titleRuns = extractFlexColumnRuns(flexColumns[0])
        guard let title = titleRuns.first, !title.isEmpty else { return nil }

        var subtitleParts: [String] = []
        if flexColumns.count > 1 {
            subtitleParts = extractFlexColumnRuns(flexColumns[1]).filter {
                let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return !t.isEmpty && t != "•" && t != "·" && t.lowercased() != "song" && t.lowercased() != "video"
            }
        }

        var durationSeconds: Double = 0
        if let last = subtitleParts.last, let parsed = parseDurationString(last) {
            durationSeconds = parsed
            subtitleParts.removeLast()
        }
        // Drop view/play count suffixes like "12M plays"
        subtitleParts.removeAll { $0.localizedCaseInsensitiveContains("plays") || $0.localizedCaseInsensitiveContains("views") }

        let artist = subtitleParts.first ?? "YouTube Music"
        let album = subtitleParts.count > 1 ? subtitleParts[1] : "YouTube Music"
        let thumb = extractBestThumbnailURL(from: renderer["thumbnail"])

        return makeOnlineTrack(
            videoId: videoId,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            artworkURL: thumb
        )
    }

    private static func parseTwoRowItem(_ renderer: [String: Any]) -> Track? {
        guard let videoId = extractVideoId(from: renderer["navigationEndpoint"] ?? renderer), !videoId.isEmpty else {
            return nil
        }
        guard let title = extractText(from: renderer["title"]), !title.isEmpty else { return nil }
        let subtitleParts = extractRunsTexts(from: renderer["subtitle"]).filter {
            let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && t != "•" && t != "·" && t.lowercased() != "song" && t.lowercased() != "video"
        }
        let artist = subtitleParts.first ?? "YouTube Music"
        let thumb = extractBestThumbnailURL(from: renderer["thumbnailRenderer"])

        return makeOnlineTrack(
            videoId: videoId,
            title: title,
            artist: artist,
            album: "YouTube Music",
            durationSeconds: 0,
            artworkURL: thumb
        )
    }

    private static func makeOnlineTrack(
        videoId: String,
        title: String,
        artist: String,
        album: String,
        durationSeconds: Double,
        artworkURL: String?
    ) -> Track {
        Track(
            bookmarkData: Data(),
            relativePath: "ytm://\(videoId)",
            fileName: "\(videoId).m4a",
            format: .m4a,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            artworkURLString: artworkURL,
            youtubeVideoId: videoId
        )
    }

    private static func extractVideoId(from node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let vid = dict["videoId"] as? String, !vid.isEmpty {
                return vid
            }
            if let watch = dict["watchEndpoint"] as? [String: Any],
               let vid = watch["videoId"] as? String, !vid.isEmpty {
                return vid
            }
            // Prefer playlistItemData or overlay watchEndpoint first
            if let itemData = dict["playlistItemData"] as? [String: Any],
               let vid = itemData["videoId"] as? String, !vid.isEmpty {
                return vid
            }
            for key in ["overlay", "navigationEndpoint", "flexColumns"] {
                if let sub = dict[key], let found = extractVideoId(from: sub) {
                    return found
                }
            }
            for value in dict.values {
                if let found = extractVideoId(from: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = extractVideoId(from: element) {
                    return found
                }
            }
        }
        return nil
    }

    private static func extractFlexColumnRuns(_ column: [String: Any]) -> [String] {
        guard let renderer = column["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = renderer["text"]
        else {
            return []
        }
        return extractRunsTexts(from: text)
    }

    private static func extractShelfTitle(from header: Any?) -> String? {
        guard let dict = header as? [String: Any] else { return nil }
        if let basic = dict["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any] {
            return extractText(from: basic["title"])
        }
        return extractText(from: dict["title"])
    }

    private static func extractText(from node: Any?) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String {
            return simple
        }
        let runs = extractRunsTexts(from: dict)
        return runs.isEmpty ? nil : runs.joined()
    }

    private static func extractRunsTexts(from node: Any?) -> [String] {
        guard let dict = node as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]]
        else {
            return []
        }
        return runs.compactMap { $0["text"] as? String }
    }

    private static func extractBestThumbnailURL(from node: Any?) -> String? {
        guard let node else { return nil }
        var urls: [(width: Int, url: String)] = []
        collectThumbnails(from: node, into: &urls)
        guard let best = urls.max(by: { $0.width < $1.width }) else { return nil }
        // Upgrade small lh3.googleusercontent.com thumbnails to crisp 544x544 square artwork.
        if best.url.contains("lh3.googleusercontent.com"),
           let eqRange = best.url.range(of: "=w") {
            return String(best.url[..<eqRange.lowerBound]) + "=w544-h544-l90-rj"
        }
        return best.url
    }

    private static func collectThumbnails(from node: Any, into results: inout [(width: Int, url: String)]) {
        if let dict = node as? [String: Any] {
            if let thumbs = dict["thumbnails"] as? [[String: Any]] {
                for thumb in thumbs {
                    if let url = thumb["url"] as? String {
                        let w = (thumb["width"] as? Int) ?? 0
                        results.append((w, url))
                    }
                }
                return
            }
            for value in dict.values {
                collectThumbnails(from: value, into: &results)
            }
        } else if let array = node as? [Any] {
            for item in array {
                collectThumbnails(from: item, into: &results)
            }
        }
    }

    public static func parseDurationString(_ text: String?) -> Double? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 2 {
            return Double(parts[0] * 60 + parts[1])
        }
        return Double(parts[0] * 3600 + parts[1] * 60 + parts[2])
    }
}
