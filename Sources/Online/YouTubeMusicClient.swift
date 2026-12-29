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
    public let durationSeconds: Double?
    public let bitDepth: Int?
    public let losslessOrigin: String?
    public let cacheSource: String
    public let cacheFormatId: Int?

    public init(
        url: URL,
        headers: [String: String],
        mimeType: String,
        bitrateKbps: Int?,
        sampleRateHz: Int?,
        clientName: String,
        isHLS: Bool,
        durationSeconds: Double? = nil,
        bitDepth: Int? = nil,
        losslessOrigin: String? = nil,
        cacheSource: String = AudioDiskCache.defaultSource,
        cacheFormatId: Int? = nil
    ) {
        self.url = url
        self.headers = headers
        self.mimeType = mimeType
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.clientName = clientName
        self.isHLS = isHLS
        self.durationSeconds = durationSeconds
        self.bitDepth = bitDepth
        self.losslessOrigin = losslessOrigin
        self.cacheSource = cacheSource
        self.cacheFormatId = cacheFormatId
    }

    public var isFLAC: Bool {
        mimeType.lowercased().contains("flac")
    }

    public var isFromDiskCache: Bool {
        url.host?.lowercased() == "cache.rechord.local"
    }

    public var isFromLocalDownload: Bool {
        url.isFileURL && clientName == "DOWNLOADED"
    }

    public var isLosslessStream: Bool {
        let lower = mimeType.lowercased()
        return isFLAC || lower.contains("alac") || lower.contains("wav") || lower.contains("aiff")
    }

    public var isHiResStream: Bool {
        guard isLosslessStream else { return false }
        return (bitDepth ?? 0) > 16 || (sampleRateHz ?? 0) > 48_000
    }

    public var displayQualityLine: String {
        let lower = mimeType.lowercased()
        if isLosslessStream {
            let tag: String
            if isFLAC {
                tag = isHiResStream ? "Hi-Res FLAC" : "FLAC"
            } else if lower.contains("alac") {
                tag = isHiResStream ? "Hi-Res ALAC" : "ALAC"
            } else if lower.contains("wav") {
                tag = "WAV"
            } else {
                tag = "AIFF"
            }
            var specParts: [String] = []
            if let bitDepth, bitDepth > 0 {
                specParts.append("\(bitDepth)-bit")
            }
            if let sampleRateHz, sampleRateHz > 0 {
                specParts.append(AudioSessionSnapshot.formatSampleRateHz(Double(sampleRateHz)))
            }
            var parts = [tag]
            if !specParts.isEmpty {
                parts.append(specParts.joined(separator: " / "))
            }
            if let origin = losslessOrigin, !origin.isEmpty {
                parts.append(origin)
            } else {
                parts.append("Stereo")
            }
            return parts.joined(separator: " · ")
        }

        let formatTag: String = {
            if isHLS { return "HLS" }
            if lower.contains("mpeg") || lower.contains("mp3") { return "MP3" }
            return "AAC"
        }()
        var parts = [formatTag]
        if let kbps = bitrateKbps { parts.append("\(kbps) kbps") }
        if let sr = sampleRateHz { parts.append(AudioSessionSnapshot.formatSampleRateHz(Double(sr))) }
        if let origin = losslessOrigin, !origin.isEmpty {
            parts.append(origin)
        } else {
            parts.append("Stereo")
        }
        return parts.joined(separator: " · ")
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
    private let backendLock = NSLock()
    private var backendBaseURL: URL?
    private var backendToken: String?
    private let visitorLock = NSLock()
    private var cachedVisitorData: String?
    private var visitorDataFetchedAt: Date?
    private let stsLock = NSLock()
    private var cachedSTS: Int?
    private var stsFetchedAt: Date?
    private let homeShelvesLock = NSLock()
    private var cachedHomeShelves: [MusicShelf]?
    private var homeShelvesFetchedAt: Date?
    private var inFlightHomeShelvesTask: Task<[MusicShelf], Error>?
    private let homeShelvesTTL: TimeInterval = 300

    /// True when requests are routed through the ReChord account backend.
    public var isUsingBackend: Bool {
        backendSnapshot().baseURL != nil
    }

    /// Routes music requests through the ReChord backend. Pass `nil` to go direct.
    public func configureBackend(baseURL: URL?, token: String?) {
        backendLock.lock()
        backendBaseURL = baseURL
        backendToken = token
        backendLock.unlock()
        clearHomeShelvesCache()
    }

    /// Clears the in-memory Home/Explore shelves cache and cancels any in-flight shared load.
    public func clearHomeShelvesCache() {
        homeShelvesLock.lock()
        cachedHomeShelves = nil
        homeShelvesFetchedAt = nil
        let task = inFlightHomeShelvesTask
        inFlightHomeShelvesTask = nil
        homeShelvesLock.unlock()
        task?.cancel()
    }

    private func backendSnapshot() -> (baseURL: URL?, token: String?) {
        backendLock.lock()
        defer { backendLock.unlock() }
        return (backendBaseURL, backendToken)
    }

    public struct StreamClientIdentity: Sendable {
        public let clientName: String
        public let clientId: String
        public let clientVersion: String
        public let userAgent: String
        public let osName: String?
        public let osVersion: String?
        public let deviceMake: String?
        public let deviceModel: String?
        public let androidSdkVersion: String?
        public let loginSupported: Bool
        public let requiresSTS: Bool
        public let requiresAuth: Bool

        public init(
            clientName: String,
            clientId: String,
            clientVersion: String,
            userAgent: String,
            osName: String? = nil,
            osVersion: String? = nil,
            deviceMake: String? = nil,
            deviceModel: String? = nil,
            androidSdkVersion: String? = nil,
            loginSupported: Bool = false,
            requiresSTS: Bool = false,
            requiresAuth: Bool = false
        ) {
            self.clientName = clientName
            self.clientId = clientId
            self.clientVersion = clientVersion
            self.userAgent = userAgent
            self.osName = osName
            self.osVersion = osVersion
            self.deviceMake = deviceMake
            self.deviceModel = deviceModel
            self.androidSdkVersion = androidSdkVersion
            self.loginSupported = loginSupported
            self.requiresSTS = requiresSTS
            self.requiresAuth = requiresAuth
        }

        public var mediaHeaders: [String: String] {
            ["User-Agent": userAgent]
        }
    }

    public static let webRemixVersion = "1.20260707.12.00"
    public static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    /// Client fallback chain modeled on YumaPlayer: VISIONOS fast-path first, followed by
    /// login-capable clients (for age-restricted/explicit tracks when signed in) and VR/Android fallbacks.
    public static let streamClients: [StreamClientIdentity] = [
        StreamClientIdentity(
            clientName: "VISIONOS",
            clientId: "101",
            clientVersion: "0.1",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            osName: "visionOS",
            osVersion: "1.3.21O771",
            deviceMake: "Apple",
            deviceModel: "RealityDevice14,1",
            loginSupported: false
        ),
        StreamClientIdentity(
            clientName: "WEB",
            clientId: "1",
            clientVersion: "2.20260708.00.00",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15",
            loginSupported: true,
            requiresSTS: true,
            requiresAuth: true
        ),
        StreamClientIdentity(
            clientName: "WEB_CREATOR",
            clientId: "62",
            clientVersion: "1.20260708.06.00",
            userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
            loginSupported: true,
            requiresSTS: true,
            requiresAuth: true
        ),
        StreamClientIdentity(
            clientName: "TVHTML5",
            clientId: "7",
            clientVersion: "5.20260707",
            userAgent: "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1",
            osName: "Tizen",
            osVersion: "2.4.0",
            deviceMake: "Samsung",
            deviceModel: "UKS9800",
            loginSupported: true,
            requiresSTS: true
        ),
        StreamClientIdentity(
            clientName: "WEB_EMBEDDED_PLAYER",
            clientId: "56",
            clientVersion: "1.20260707.01.00",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15",
            loginSupported: true
        ),
        StreamClientIdentity(
            clientName: "ANDROID_MUSIC",
            clientId: "21",
            clientVersion: "7.27.52",
            userAgent: "com.google.android.apps.youtube.music/7.27.52 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002; Cronet/132.0.6834.79) gzip",
            osName: "Android",
            osVersion: "15",
            deviceMake: "Google",
            deviceModel: "Pixel 9 Pro",
            androidSdkVersion: "35",
            loginSupported: true
        ),
        StreamClientIdentity(
            clientName: "IOS_MUSIC",
            clientId: "26",
            clientVersion: "7.27.0",
            userAgent: "com.google.ios.youtubemusic/7.27.0 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)",
            osName: "iOS",
            osVersion: "17.5.1.21F90",
            deviceMake: "Apple",
            deviceModel: "iPhone16,2",
            loginSupported: true
        ),
        StreamClientIdentity(
            clientName: "IOS",
            clientId: "5",
            clientVersion: "20.11.6",
            userAgent: "com.google.ios.youtube/20.11.6 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            osName: "iPhone",
            osVersion: "18.3.2.22D82",
            deviceMake: "Apple",
            deviceModel: "iPhone16,2",
            loginSupported: true
        ),
        StreamClientIdentity(
            clientName: "ANDROID_VR",
            clientId: "28",
            clientVersion: "1.61.48",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/132.0.6808.3)",
            osName: "Android",
            osVersion: "12",
            deviceMake: "Oculus",
            deviceModel: "Quest 3",
            androidSdkVersion: "32",
            loginSupported: false
        ),
        StreamClientIdentity(
            clientName: "ANDROID_VR",
            clientId: "28",
            clientVersion: "1.43.32",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)",
            osName: "Android",
            osVersion: "12",
            deviceMake: "Oculus",
            deviceModel: "Quest 3",
            androidSdkVersion: "32",
            loginSupported: false
        ),
        StreamClientIdentity(
            clientName: "ANDROID",
            clientId: "3",
            clientVersion: "21.10.38",
            userAgent: "com.google.android.youtube/21.10.38 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002; Cronet/132.0.6834.79) gzip",
            osName: "Android",
            osVersion: "15",
            deviceMake: "Google",
            deviceModel: "Pixel 9 Pro",
            androidSdkVersion: "35",
            loginSupported: true
        ),
    ]

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: - Search, Home, Radio

    /// Searches YouTube Music songs (filter `EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D` = Songs).
    public func searchSongs(query: String) async throws -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let backend = backendSnapshot()
        if let baseURL = backend.baseURL {
            let response: BackendTracksResponse = try await backendRequest(
                baseURL: baseURL,
                token: backend.token,
                method: "GET",
                path: "/api/ytmusic/search",
                queryItems: [URLQueryItem(name: "q", value: trimmed)]
            )
            return response.tracks
        }

        let body: [String: Any] = [
            "context": webRemixContext(),
            "query": trimmed,
            "params": "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D",
        ]
        let data = try await postWebRemix(endpoint: "search", body: body)
        let songs = Self.parseSearchResponse(data: data)
        if !songs.isEmpty {
            return songs
        }
        // Fallback to unfiltered search if the Songs-only chip returned no rows.
        let broadBody: [String: Any] = [
            "context": webRemixContext(),
            "query": trimmed,
        ]
        let broadData = try await postWebRemix(endpoint: "search", body: broadBody)
        return Self.parseSearchResponse(data: broadData)
    }

    /// Searches YouTube Music Videos (`EgWKAQIQAWoKEAMQBBAJEAoQBQ%3D%3D` = Videos) for second-chance
    /// Spotify matching (`B4`), falling back to unfiltered search if empty.
    public func searchVideos(query: String) async throws -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let backend = backendSnapshot()
        if let baseURL = backend.baseURL {
            let response: BackendTracksResponse = try await backendRequest(
                baseURL: baseURL,
                token: backend.token,
                method: "GET",
                path: "/api/ytmusic/search",
                queryItems: [URLQueryItem(name: "q", value: trimmed)]
            )
            return response.tracks
        }

        let body: [String: Any] = [
            "context": webRemixContext(),
            "query": trimmed,
            "params": "EgWKAQIQAWoKEAMQBBAJEAoQBQ%3D%3D",
        ]
        let data = try await postWebRemix(endpoint: "search", body: body)
        let videos = Self.parseSearchResponse(data: data)
        if !videos.isEmpty {
            return videos
        }
        let broadBody: [String: Any] = [
            "context": webRemixContext(),
            "query": trimmed,
        ]
        let broadData = try await postWebRemix(endpoint: "search", body: broadBody)
        return Self.parseSearchResponse(data: broadData)
    }

    /// Loads YouTube Music Home shelves (`FEmusic_home`), falling back to Explore (`FEmusic_explore`).
    /// Coalesces concurrent cold-launch callers (Home, Explore, Radio) and caches non-empty results
    /// for 5 minutes unless `forceRefresh` is true (`BUG-25`).
    public func fetchHomeShelves(forceRefresh: Bool = false) async throws -> [MusicShelf] {
        let now = Date()
        let taskToAwait: Task<[MusicShelf], Error>
        var createdNewTask = false

        homeShelvesLock.lock()
        if !forceRefresh,
           let cached = cachedHomeShelves,
           !cached.isEmpty,
           let fetchedAt = homeShelvesFetchedAt,
           now.timeIntervalSince(fetchedAt) < homeShelvesTTL {
            homeShelvesLock.unlock()
            return cached
        }
        if !forceRefresh, let existing = inFlightHomeShelvesTask {
            taskToAwait = existing
            homeShelvesLock.unlock()
        } else {
            let newTask = Task<[MusicShelf], Error> { [self] in
                try await self.performFetchHomeShelves()
            }
            if !forceRefresh {
                inFlightHomeShelvesTask = newTask
            }
            createdNewTask = true
            taskToAwait = newTask
            homeShelvesLock.unlock()
        }

        do {
            let shelves = try await taskToAwait.value
            homeShelvesLock.lock()
            if !shelves.isEmpty {
                cachedHomeShelves = shelves
                homeShelvesFetchedAt = Date()
            }
            if createdNewTask, inFlightHomeShelvesTask == taskToAwait {
                inFlightHomeShelvesTask = nil
            }
            homeShelvesLock.unlock()
            return shelves
        } catch {
            homeShelvesLock.lock()
            if createdNewTask, inFlightHomeShelvesTask == taskToAwait {
                inFlightHomeShelvesTask = nil
            }
            homeShelvesLock.unlock()
            throw error
        }
    }

    private func performFetchHomeShelves() async throws -> [MusicShelf] {
        let backend = backendSnapshot()
        if let baseURL = backend.baseURL {
            let response: BackendShelvesResponse = try await backendRequest(
                baseURL: baseURL,
                token: backend.token,
                method: "GET",
                path: "/api/ytmusic/home"
            )
            return response.shelves.map { MusicShelf(id: $0.id, title: $0.title, tracks: $0.tracks) }
        }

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

    /// Fetches YouTube Music Radio / Up Next recommendations for a given `videoId`,
    /// adapting result ordering for `"familiar"` vs `"discovery"` mode (`B5`).
    /// Falls back from `RDAMVM<id>` to `RD<id>` when the audio-only radio returns empty
    /// (e.g. for regular YouTube video matches from B4).
    public func fetchUpNextRadio(
        videoId: String,
        mode: String = "familiar",
        seedArtist: String? = nil
    ) async throws -> [Track] {
        let normalizedMode = mode.lowercased() == "discovery" ? "discovery" : "familiar"
        let backend = backendSnapshot()
        if let baseURL = backend.baseURL {
            let response: BackendTracksResponse = try await backendRequest(
                baseURL: baseURL,
                token: backend.token,
                method: "GET",
                path: "/api/ytmusic/radio",
                queryItems: [URLQueryItem(name: "videoId", value: videoId)]
            )
            return Self.applyRadioMode(response.tracks, mode: normalizedMode, seedArtist: seedArtist)
        }

        let primaryBody: [String: Any] = [
            "context": webRemixContext(),
            "videoId": videoId,
            "playlistId": "RDAMVM\(videoId)",
            "isAudioOnly": true,
        ]
        let primaryData = try await postWebRemix(endpoint: "next", body: primaryBody)
        var parsed = Self.parseUpNextResponse(data: primaryData, excludingVideoId: videoId)

        if parsed.isEmpty {
            let fallbackBody: [String: Any] = [
                "context": webRemixContext(),
                "videoId": videoId,
                "playlistId": "RD\(videoId)",
            ]
            let fallbackData = try await postWebRemix(endpoint: "next", body: fallbackBody)
            parsed = Self.parseUpNextResponse(data: fallbackData, excludingVideoId: videoId)
            AppLog.log(
                "YT-Radio",
                "RDAMVM empty for videoId=\(videoId); RD fallback count=\(parsed.count)",
                level: .info
            )
        }

        return Self.applyRadioMode(parsed, mode: normalizedMode, seedArtist: seedArtist)
    }

    /// Reorders radio tracks for `"discovery"` mode by interleaving distinct artists first so
    /// repeated tracks by the same artist don't dominate Up Next (`B5`).
    public static func applyRadioMode(_ tracks: [Track], mode: String, seedArtist: String? = nil) -> [Track] {
        guard mode.lowercased() == "discovery", tracks.count > 1 else {
            return tracks
        }
        let normalizedSeed = seedArtist?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var primaryPass: [Track] = []
        var deferred: [Track] = []
        var seenArtists: Set<String> = []
        if let normalizedSeed, !normalizedSeed.isEmpty {
            seenArtists.insert(normalizedSeed)
        }

        for track in tracks {
            let artistKey = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !artistKey.isEmpty && !seenArtists.contains(artistKey) {
                seenArtists.insert(artistKey)
                primaryPass.append(track)
            } else {
                deferred.append(track)
            }
        }
        return primaryPass + deferred
    }

    // MARK: - Stream Resolution (iOS-Native AAC/M4A or HLS)

    /// Extracts the first playable child playlist or media segment URL from an HLS `.m3u8` text,
    /// preferring an `#EXT-X-MEDIA:TYPE=AUDIO` URI when present.
    public static func firstHLSPlaylistEntryURL(from playlistText: String, baseURL: URL) -> URL? {
        let lines = playlistText.components(separatedBy: .newlines)
        // Prefer audio-only rendition URI in master playlists when available.
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-MEDIA:"),
                  line.contains("TYPE=AUDIO"),
                  let uriRange = line.range(of: "URI=\"")
            else {
                continue
            }
            let afterPrefix = line[uriRange.upperBound...]
            if let endQuote = afterPrefix.firstIndex(of: "\"") {
                let uri = String(afterPrefix[..<endQuote])
                if let resolved = URL(string: uri, relativeTo: baseURL)?.absoluteURL {
                    return resolved
                }
            }
        }
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                return resolved
            }
        }
        return nil
    }

    /// Probes the stream with a bounded byte range using the exact headers our loader/player
    /// will send, rejecting non-2xx responses, HTML error pages, 1 MB PO-token-capped URLs,
    /// and HLS manifests whose child media segments return HTTP 403 (e.g. unsolved `/n/` challenge).
    private func probeStream(_ stream: ResolvedAudioStream) async -> Bool {
        if stream.isHLS {
            return await probeHLSStream(stream)
        }

        var req = URLRequest(url: stream.url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        for (key, value) in stream.headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        // If the track is larger than 1 MB, probe past the 1,048,576-byte boundary so we
        // immediately reject PO-token-capped streams (e.g., IOS without pot=) that 403 after 1 MB.
        let clen = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init) ?? 0
        let probeRange = clen > 1_200_000 ? "bytes=1100000-1104095" : "bytes=0-65535"
        req.setValue(probeRange, forHTTPHeaderField: "Range")

        do {
            // .bytes returns as soon as headers arrive; cancel immediately so we don't buffer extra bytes.
            let (bytes, response) = try await session.bytes(for: req)
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else { return false }
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "-"
            let lowerType = contentType.lowercased()
            let isHTML = lowerType.contains("text/html")
            let ok = (200..<300).contains(http.statusCode) && !isHTML
            if ok {
                AppLog.log("YT-Stream", "probe \(stream.clientName) OK: HTTP \(http.statusCode) type=\(contentType)")
            } else {
                AppLog.log("YT-Stream", "probe \(stream.clientName) failed: HTTP \(http.statusCode) type=\(contentType)")
            }
            return ok
        } catch {
            AppLog.log("YT-Stream", "probe \(stream.clientName) error: \(error.localizedDescription)")
            return false
        }
    }

    /// Follows master HLS manifest → variant playlist → first media segment to verify that
    /// `googlevideo.com` actually allows downloading media bytes (not just HTTP 200 on the master playlist).
    private func probeHLSStream(_ stream: ResolvedAudioStream) async -> Bool {
        var currentURL = stream.url
        do {
            for depth in 0..<2 {
                var req = URLRequest(url: currentURL)
                req.httpMethod = "GET"
                req.timeoutInterval = 8
                for (key, value) in stream.headers {
                    req.setValue(value, forHTTPHeaderField: key)
                }
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else { return false }
                let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "-"
                guard (200..<300).contains(http.statusCode),
                      !contentType.lowercased().contains("text/html")
                else {
                    AppLog.log("YT-Stream", "probe \(stream.clientName) HLS playlist[\(depth)] failed: HTTP \(http.statusCode) type=\(contentType)")
                    return false
                }
                guard let text = String(data: data, encoding: .utf8),
                      text.contains("#EXTM3U"),
                      let nextURL = Self.firstHLSPlaylistEntryURL(from: text, baseURL: currentURL)
                else {
                    AppLog.log("YT-Stream", "probe \(stream.clientName) HLS playlist[\(depth)] invalid/empty")
                    return false
                }
                currentURL = nextURL
                // If this playlist directly contains media segments (has #EXTINF), stop walking and probe the segment.
                if text.contains("#EXTINF:") {
                    break
                }
            }

            var segReq = URLRequest(url: currentURL)
            segReq.httpMethod = "GET"
            segReq.timeoutInterval = 8
            for (key, value) in stream.headers {
                segReq.setValue(value, forHTTPHeaderField: key)
            }
            segReq.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
            let (bytes, segResponse) = try await session.bytes(for: segReq)
            bytes.task.cancel()
            guard let segHTTP = segResponse as? HTTPURLResponse else { return false }
            let segType = segHTTP.value(forHTTPHeaderField: "Content-Type") ?? "-"
            let ok = (200..<300).contains(segHTTP.statusCode) && !segType.lowercased().contains("text/html")
            if ok {
                AppLog.log("YT-Stream", "probe \(stream.clientName) HLS segment OK: HTTP \(segHTTP.statusCode) type=\(segType)")
            } else {
                AppLog.log("YT-Stream", "probe \(stream.clientName) HLS segment failed: HTTP \(segHTTP.statusCode) type=\(segType)")
            }
            return ok
        } catch {
            AppLog.log("YT-Stream", "probe \(stream.clientName) HLS error: \(error.localizedDescription)")
            return false
        }
    }

    /// Detects bot-check / `LOGIN_REQUIRED` playability failures that warrant a one-time `visitorData` refresh (`B3`).
    public static func isBotCheckResponse(status: String?, reason: String?) -> Bool {
        let combined = "\(status ?? "") \(reason ?? "")".lowercased()
        if combined.contains("not a bot") || combined.contains("confirm you're not a bot") || combined.contains("confirm you\u{2019}re not a bot") {
            return true
        }
        if combined.contains("login_required") && !combined.contains("confirm your age") && !combined.contains("inappropriate") {
            return true
        }
        return false
    }

    /// Clears the cached anonymous `visitorData` so the next request fetches a fresh token (`B3`).
    public func invalidateVisitorData() {
        visitorLock.lock()
        cachedVisitorData = nil
        visitorDataFetchedAt = nil
        visitorLock.unlock()
    }

    /// Resolves a direct iOS-playable audio stream (`audio/mp4` AAC or HLS) for `videoId`.
    /// Every candidate is probed from this device before being accepted.
    public func resolveAudioStream(
        videoId: String,
        audioQuality: AudioQuality? = nil,
        isMetered: Bool? = nil
    ) async throws -> ResolvedAudioStream {
        try Task.checkCancellation()
        var lastReason = "no client succeeded"
        let backend = backendSnapshot()
        let ytCreds = YouTubeAuthStore.currentCredentials()
        let ytAuthSummary = ytCreds?.authSchemeSummary ?? "off"
        let requestedQuality = audioQuality ?? AudioQualityPreferences.currentAudioQuality()
        let networkMetered = isMetered ?? NetworkPathMonitor.shared.isMetered
        let effectiveQuality = requestedQuality.effective(isMetered: networkMetered)
        AppLog.log("YT-Stream", "Resolving videoId=\(videoId) quality=\(requestedQuality.rawValue)->\(effectiveQuality.rawValue) metered=\(networkMetered) with \(Self.streamClients.count) clients (backend=\(backend.baseURL != nil), ytAuth=\(ytAuthSummary), loginInfo=\(ytCreds?.hasLoginInfo ?? false))")

        // 1) Backend (if configured), only trusted if this device can actually fetch the URL.
        if let baseURL = backend.baseURL {
            do {
                try Task.checkCancellation()
                let response: BackendStreamResponse = try await backendRequest(
                    baseURL: baseURL,
                    token: backend.token,
                    method: "POST",
                    path: "/api/ytmusic/resolve",
                    body: ["videoId": videoId]
                )
                let s = response.stream
                if let url = URL(string: s.url) {
                    let stream = ResolvedAudioStream(
                        url: url,
                        headers: s.headers,
                        mimeType: s.mimeType,
                        bitrateKbps: s.bitrateKbps,
                        sampleRateHz: s.sampleRateHz,
                        clientName: s.clientName,
                        isHLS: s.isHLS
                    )
                    if await probeStream(stream) {
                        AppLog.log("YT-Stream", "Using backend stream (\(s.clientName)) \(s.mimeType) hls=\(s.isHLS) host=\(url.host ?? "-")")
                        return stream
                    }
                    lastReason = "backend: \(s.clientName) URL rejected by googlevideo (IP-bound?)"
                    AppLog.log("YT-Stream", "\(lastReason), falling back to on-device resolve")
                } else {
                    lastReason = "backend: invalid stream URL"
                    AppLog.log("YT-Stream", lastReason)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled && Task.isCancelled {
                throw CancellationError()
            } catch {
                lastReason = "backend: \(error.localizedDescription)"
                AppLog.log("YT-Stream", "\(lastReason), falling back to on-device resolve")
            }
        }

        // 2) On-device client chain (with fresh YouTube visitorData so VISIONOS & native clients pass bot checks)
        var visitorData = await fetchVisitorDataIfNeeded()
        var signatureTimestamp: Int?
        var triedAuthenticatedWebView = false
        var didRefreshVisitorDataForBotCheck = false

        for (index, client) in Self.streamClients.enumerated() {
            try Task.checkCancellation()
            if client.requiresAuth && ytCreds == nil {
                continue
            }
            if client.requiresSTS && signatureTimestamp == nil {
                signatureTimestamp = await fetchSignatureTimestampIfNeeded(videoId: videoId)
                try Task.checkCancellation()
            }

            var attempt = 0
            while attempt < 2 {
                attempt += 1
                try Task.checkCancellation()
                do {
                    let data = try await postPlayer(
                        videoId: videoId,
                        client: client,
                        visitorData: visitorData,
                        signatureTimestamp: signatureTimestamp
                    )
                    let candidates = Self.parsePlayerCandidates(
                        data: data,
                        client: client,
                        audioQuality: requestedQuality,
                        isMetered: networkMetered
                    )
                    if !candidates.isEmpty {
                        for stream in candidates {
                            try Task.checkCancellation()
                            let host = stream.url.host ?? "-"
                            AppLog.log("YT-Stream", "\(client.clientName) \(client.clientVersion) candidate → \(stream.mimeType) \(stream.bitrateKbps ?? 0)kbps \(stream.sampleRateHz ?? 0)Hz hls=\(stream.isHLS) host=\(host)")
                            if await probeStream(stream) {
                                AppLog.log("YT-Stream", "Selected \(client.clientName) \(client.clientVersion) (hls=\(stream.isHLS))")
                                return stream
                            }
                            lastReason = "\(client.clientName): URL rejected by googlevideo"
                        }
                        break
                    } else if let status = Self.extractPlayabilityReason(data: data) {
                        lastReason = "\(client.clientName): \(status)"
                        AppLog.log("YT-Stream", "\(client.clientName) \(client.clientVersion) unplayable: \(status)")
                        // B3: On VISIONOS bot check, refresh visitorData and retry VISIONOS once.
                        if client.clientName == "VISIONOS",
                           !didRefreshVisitorDataForBotCheck,
                           Self.isBotCheckResponse(status: status, reason: status) {
                            didRefreshVisitorDataForBotCheck = true
                            invalidateVisitorData()
                            AppLog.log("YT-Stream", "VISIONOS bot check detected; refreshing visitorData and retrying once", level: .info)
                            visitorData = await fetchVisitorDataIfNeeded(forceRefresh: true)
                            continue
                        }
                        break
                    } else {
                        AppLog.log("YT-Stream", "\(client.clientName) \(client.clientVersion) returned no iOS-compatible stream")
                        break
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let urlErr as URLError where urlErr.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
                } catch {
                    lastReason = "\(client.clientName): \(error.localizedDescription)"
                    AppLog.log("YT-Stream", "\(client.clientName) \(client.clientVersion) error: \(error.localizedDescription)")
                    break
                }
            }

            // If VISIONOS (index 0) failed and we have a verified YouTube session (`LOGIN_INFO`),
            // try the authenticated hidden WebView right after WEB (index 1) so age-restricted tracks
            // don't waste seconds grinding through unauthenticated mobile clients first.
            if index == 1, !triedAuthenticatedWebView, let creds = ytCreds, creds.hasLoginInfo {
                try Task.checkCancellation()
                triedAuthenticatedWebView = true
                if let resolved = await tryAuthenticatedWebView(videoId: videoId, credentials: creds, lastReason: &lastReason) {
                    return resolved
                }
            }
        }

        // 3) Fallback authenticated hidden-WebView attempt if not yet tried.
        try Task.checkCancellation()
        if !triedAuthenticatedWebView, let creds = ytCreds, creds.hasLoginInfo {
            if let resolved = await tryAuthenticatedWebView(videoId: videoId, credentials: creds, lastReason: &lastReason) {
                return resolved
            }
        } else if ytCreds == nil,
            (lastReason.localizedCaseInsensitiveContains("confirm your age")
                || lastReason.localizedCaseInsensitiveContains("inappropriate")
                || lastReason.localizedCaseInsensitiveContains("LOGIN_REQUIRED")) {
            lastReason += " — Sign in to YouTube in Settings to play age-restricted tracks."
        }

        AppLog.log("YT-Stream", "All clients failed for videoId=\(videoId): \(lastReason)")
        throw YouTubeMusicError.noPlayableStream(lastReason)
    }

    private func tryAuthenticatedWebView(
        videoId: String,
        credentials: YouTubeAuthCredentials,
        lastReason: inout String
    ) async -> ResolvedAudioStream? {
        AppLog.log("YT-Stream", "Trying authenticated MWEB_WEBVIEW for videoId=\(videoId)")
        do {
            let webStream = try await YouTubeWebStreamResolver.resolve(videoId: videoId, credentials: credentials)
            let host = webStream.url.host ?? "-"
            AppLog.log("YT-Stream", "MWEB_WEBVIEW candidate → \(webStream.mimeType) hls=\(webStream.isHLS) host=\(host)")
            if await probeStream(webStream) {
                AppLog.log("YT-Stream", "Selected MWEB_WEBVIEW (hls=\(webStream.isHLS))")
                return webStream
            }
            var cookieHeaders = webStream.headers
            cookieHeaders["Cookie"] = credentials.cookieHeader
            let cookieStream = ResolvedAudioStream(
                url: webStream.url,
                headers: cookieHeaders,
                mimeType: webStream.mimeType,
                bitrateKbps: webStream.bitrateKbps,
                sampleRateHz: webStream.sampleRateHz,
                clientName: webStream.clientName,
                isHLS: webStream.isHLS,
                durationSeconds: webStream.durationSeconds
            )
            if await probeStream(cookieStream) {
                AppLog.log("YT-Stream", "Selected MWEB_WEBVIEW with session cookies (hls=\(cookieStream.isHLS))")
                return cookieStream
            }
            lastReason = "MWEB_WEBVIEW: URL rejected by googlevideo"
        } catch {
            lastReason = error.localizedDescription
            AppLog.log("YT-Stream", "MWEB_WEBVIEW failed: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Backend

    /// Imports public Spotify metadata through the backend when configured, otherwise reads the embed page directly.
    public func importSpotify(url: String) async throws -> SpotifyImportResult {
        let backend = backendSnapshot()
        if let baseURL = backend.baseURL {
            let response: BackendSpotifyResult = try await backendRequest(
                baseURL: baseURL,
                token: backend.token,
                method: "POST",
                path: "/api/spotify/import",
                body: ["url": url]
            )
            let tracks = response.tracks.map {
                SpotifyTrackReference(
                    id: $0.id,
                    title: $0.title,
                    artist: $0.artist,
                    durationSeconds: $0.durationSeconds
                )
            }
            return SpotifyImportResult(collectionTitle: response.collectionTitle, tracks: tracks)
        }
        return try await SpotifyImportService.fetchMetadata(for: url)
    }

    private func backendRequest<T: Decodable>(
        baseURL: URL,
        token: String?,
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: [String: Any]? = nil
    ) async throws -> T {
        try await BackendClient.request(
            baseURL: baseURL,
            token: token,
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            session: session
        )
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
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        return data
    }

    /// Fetches and caches an unauthenticated YouTube `visitorData` token from `/youtubei/v1/visitor_id`.
    /// Required by `VISIONOS` (and helpful for other clients) to avoid `Sign in to confirm you're not a bot`.
    private func fetchVisitorDataIfNeeded(forceRefresh: Bool = false) async -> String? {
        visitorLock.lock()
        let existing = cachedVisitorData
        let fetchedAt = visitorDataFetchedAt
        visitorLock.unlock()

        if !forceRefresh, let existing, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 6 * 3600 {
            return existing
        }

        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") else {
            return existing
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["context": webRemixContext()])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let responseContext = root["responseContext"] as? [String: Any],
                  let vd = responseContext["visitorData"] as? String, !vd.isEmpty
            else {
                return existing
            }
            visitorLock.lock()
            cachedVisitorData = vd
            visitorDataFetchedAt = Date()
            visitorLock.unlock()
            AppLog.log("YT-Stream", "Fetched visitorData")
            return vd
        } catch {
            AppLog.log("YT-Stream", "visitorData fetch error: \(error.localizedDescription)")
            return existing
        }
    }

    /// Extracts YouTube's current `signatureTimestamp` (`STS`) from a watch or embed HTML page.
    public static func extractSignatureTimestamp(from html: String) -> Int? {
        let patterns = [
            #""STS"\s*:\s*(\d+)"#,
            #""signatureTimestamp"\s*:\s*(\d+)"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(html.startIndex..., in: html)
            if let match = regex.firstMatch(in: html, range: range),
               match.numberOfRanges > 1,
               let numRange = Range(match.range(at: 1), in: html),
               let value = Int(html[numRange]),
               value > 0 {
                return value
            }
        }
        return nil
    }

    private func fetchSignatureTimestampIfNeeded(videoId: String) async -> Int? {
        stsLock.lock()
        let existing = cachedSTS
        let fetchedAt = stsFetchedAt
        stsLock.unlock()

        if let existing, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 6 * 3600 {
            return existing
        }

        guard let url = URL(string: "https://www.youtube.com/watch?v=\(videoId)") else {
            return existing
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8),
                  let sts = Self.extractSignatureTimestamp(from: html)
            else {
                return existing
            }
            stsLock.lock()
            cachedSTS = sts
            stsFetchedAt = Date()
            stsLock.unlock()
            AppLog.log("YT-Stream", "Fetched signatureTimestamp=\(sts)", level: .debug)
            return sts
        } catch {
            AppLog.log("YT-Stream", "signatureTimestamp fetch error: \(error.localizedDescription)", level: .debug)
            return existing
        }
    }

    private func postPlayer(
        videoId: String,
        client: StreamClientIdentity,
        visitorData: String?,
        signatureTimestamp: Int? = nil
    ) async throws -> Data {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            throw YouTubeMusicError.invalidResponse
        }
        let authCreds = client.loginSupported ? YouTubeAuthStore.currentCredentials() : nil
        let locale = Locale.current
        var clientDict: [String: Any] = [
            "clientName": client.clientName,
            "clientVersion": client.clientVersion,
            "hl": locale.language.languageCode?.identifier ?? "en",
            "gl": locale.region?.identifier ?? "US",
        ]
        if client.clientName == "WEB" || client.clientName == "WEB_EMBEDDED_PLAYER" {
            clientDict["userAgent"] = client.userAgent
        }
        // Only send anonymous visitorData on unauthenticated requests; mixing an anonymous
        // visitorData token with logged-in cookies can cause YouTube to reject age verification.
        if authCreds == nil, let visitorData, !visitorData.isEmpty {
            clientDict["visitorData"] = visitorData
        }
        if let osName = client.osName { clientDict["osName"] = osName }
        if let osVersion = client.osVersion { clientDict["osVersion"] = osVersion }
        if let make = client.deviceMake { clientDict["deviceMake"] = make }
        if let model = client.deviceModel { clientDict["deviceModel"] = model }
        if let sdk = client.androidSdkVersion { clientDict["androidSdkVersion"] = sdk }

        var contextDict: [String: Any] = ["client": clientDict]
        if client.clientName == "WEB_EMBEDDED_PLAYER" {
            contextDict["thirdParty"] = ["embedUrl": "https://www.reddit.com/"]
        }

        var body: [String: Any] = [
            "context": contextDict,
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        if client.requiresSTS, let sts = signatureTimestamp {
            body["playbackContext"] = [
                "contentPlaybackContext": [
                    "signatureTimestamp": sts
                ]
            ]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if authCreds == nil, let visitorData, !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        if let creds = authCreds {
            let origin = "https://www.youtube.com"
            request.setValue(creds.cookieHeader, forHTTPHeaderField: "Cookie")
            request.setValue(creds.authorizationHeader(origin: origin), forHTTPHeaderField: "Authorization")
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(origin, forHTTPHeaderField: "X-Origin")
            request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            request.setValue("true", forHTTPHeaderField: "X-Youtube-Bootstrap-Logged-In")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        return data
    }

    // MARK: - Stream URL & Header Normalization (YumaPlayer StreamClientUtils parity)

    /// Patches the `cver` query parameter in a googlevideo URL to match the client version
    /// used in `/player`, preventing version-mismatch HTTP 403 responses.
    public static func patchClientVersion(urlString: String, clientVersion: String) -> String {
        guard urlString.contains("cver="),
              let regex = try? NSRegularExpression(pattern: "cver=[^&]+")
        else {
            return urlString
        }
        let range = NSRange(urlString.startIndex..., in: urlString)
        return regex.stringByReplacingMatches(
            in: urlString,
            range: range,
            withTemplate: "cver=\(clientVersion)"
        )
    }

    /// Resolves strict media request headers based on the stream URL's `c` / `cver` query params:
    /// matches `User-Agent` to the client family/version, and includes `Origin`/`Referer` only
    /// for web/TV clients (omitting them for native clients like VISIONOS, IOS, and ANDROID_VR).
    public static func resolvedMediaHeaders(for url: URL, fallbackClient: StreamClientIdentity) -> [String: String] {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let cParam = comps?.queryItems?.first(where: { $0.name == "c" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let cverParam = comps?.queryItems?.first(where: { $0.name == "cver" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let matchedClient: StreamClientIdentity?
        if !cParam.isEmpty {
            matchedClient = streamClients.first(where: {
                $0.clientName.uppercased() == cParam && !cverParam.isEmpty && $0.clientVersion == cverParam
            }) ?? streamClients.first(where: {
                $0.clientName.uppercased() == cParam
            })
        } else {
            matchedClient = nil
        }

        let effectiveName = cParam.isEmpty ? fallbackClient.clientName.uppercased() : cParam
        let userAgent: String
        if let matched = matchedClient {
            userAgent = matched.userAgent
        } else if effectiveName == "WEB" || effectiveName == "WEB_REMIX" || effectiveName == "MWEB" || effectiveName == "WEB_CREATOR" || effectiveName == "WEB_EMBEDDED_PLAYER" {
            userAgent = webUserAgent
        } else {
            userAgent = fallbackClient.userAgent
        }

        var headers: [String: String] = ["User-Agent": userAgent]
        if effectiveName == "TVHTML5" || effectiveName == "TVHTML5_SIMPLY_EMBEDDED_PLAYER" || effectiveName == "TVHTML5_SIMPLY" {
            headers["Origin"] = "https://www.youtube.com"
            headers["Referer"] = "https://www.youtube.com/tv"
        } else if effectiveName == "WEB_REMIX" {
            headers["Origin"] = "https://music.youtube.com"
            headers["Referer"] = "https://music.youtube.com/"
        } else if effectiveName == "MWEB" || effectiveName == "MWEB_WEBVIEW" {
            headers["Origin"] = "https://m.youtube.com"
            headers["Referer"] = "https://m.youtube.com/"
        } else if effectiveName == "WEB" || effectiveName == "WEB_CREATOR" || effectiveName == "WEB_EMBEDDED_PLAYER" {
            headers["Origin"] = "https://www.youtube.com"
            headers["Referer"] = "https://www.youtube.com/"
        }
        return headers
    }

    // MARK: - Pure JSON Parsers (Unit Tested)

    public static func parsePlayerResponse(
        data: Data,
        client: StreamClientIdentity,
        audioQuality: AudioQuality = .highest,
        isMetered: Bool = false
    ) -> ResolvedAudioStream? {
        parsePlayerCandidates(
            data: data,
            client: client,
            audioQuality: audioQuality,
            isMetered: isMetered
        ).first
    }

    private struct RankedAdaptiveCandidate {
        let bitrate: Int
        let codecRank: Int
        let sampleRate: Int
        let stream: ResolvedAudioStream
    }

    private static func extractCodec(from mimeType: String) -> String? {
        guard let range = mimeType.range(of: #"codecs="([^"]+)""#, options: .regularExpression) else {
            return nil
        }
        let match = String(mimeType[range])
        guard let firstQuote = match.firstIndex(of: "\""),
              let lastQuote = match.lastIndex(of: "\""),
              firstQuote < lastQuote
        else {
            return nil
        }
        let inner = match[match.index(after: firstQuote)..<lastQuote]
        return inner.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func codecRank(for codec: String?) -> Int {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return 0 }
        if codec.contains("opus") { return 3 }
        if codec.contains("mp4a") { return 2 }
        return 1
    }

    public static func parsePlayerCandidates(
        data: Data,
        client: StreamClientIdentity,
        audioQuality: AudioQuality = .highest,
        isMetered: Bool = false
    ) -> [ResolvedAudioStream] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = root["streamingData"] as? [String: Any]
        else {
            return []
        }

        var candidates: [ResolvedAudioStream] = []
        let videoLengthSeconds: Double? = {
            guard let details = root["videoDetails"] as? [String: Any] else { return nil }
            if let str = details["lengthSeconds"] as? String, let secs = Double(str), secs > 0 {
                return secs
            }
            if let num = details["lengthSeconds"] as? Double, num > 0 {
                return num
            }
            return nil
        }()

        // 1. Rank direct iOS-native audio/mp4 (AAC) adaptive formats by AudioQuality
        //    (adapted from YumaPlayer PlaybackFormatSelector.kt with preferMp4 = true).
        if let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] {
            var mp4Candidates: [RankedAdaptiveCandidate] = []
            for fmt in adaptive {
                guard let rawURLString = fmt["url"] as? String,
                      let mimeType = fmt["mimeType"] as? String
                else {
                    continue
                }
                let lowerMime = mimeType.lowercased()
                let codec = extractCodec(from: mimeType)
                let isMP4Audio = lowerMime.hasPrefix("audio/mp4") || (codec?.lowercased().contains("mp4a") == true && lowerMime.hasPrefix("audio/"))
                // iOS AVPlayer natively supports audio/mp4 (AAC/mp4a); skip WebM/Opus.
                guard isMP4Audio else { continue }

                let patchedURLString = patchClientVersion(urlString: rawURLString, clientVersion: client.clientVersion)
                guard let url = URL(string: patchedURLString) else { continue }

                let bitrate = (fmt["bitrate"] as? Int) ?? (fmt["averageBitrate"] as? Int) ?? 0
                let sampleRate = (fmt["audioSampleRate"] as? String).flatMap(Int.init)
                    ?? (fmt["audioSampleRate"] as? Int)
                let formatDuration: Double? = {
                    if let msStr = fmt["approxDurationMs"] as? String, let ms = Double(msStr), ms > 0 {
                        return ms / 1000.0
                    }
                    if let ms = fmt["approxDurationMs"] as? Double, ms > 0 {
                        return ms / 1000.0
                    }
                    return videoLengthSeconds
                }()
                let candidate = ResolvedAudioStream(
                    url: url,
                    headers: resolvedMediaHeaders(for: url, fallbackClient: client),
                    mimeType: mimeType,
                    bitrateKbps: bitrate > 0 ? bitrate / 1000 : nil,
                    sampleRateHz: sampleRate,
                    clientName: client.clientName,
                    isHLS: false,
                    durationSeconds: formatDuration
                )
                mp4Candidates.append(
                    RankedAdaptiveCandidate(
                        bitrate: bitrate,
                        codecRank: codecRank(for: codec),
                        sampleRate: sampleRate ?? 0,
                        stream: candidate
                    )
                )
            }

            let preferHigher: (RankedAdaptiveCandidate, RankedAdaptiveCandidate) -> Bool = { lhs, rhs in
                if lhs.bitrate != rhs.bitrate { return lhs.bitrate > rhs.bitrate }
                if lhs.codecRank != rhs.codecRank { return lhs.codecRank > rhs.codecRank }
                return lhs.sampleRate > rhs.sampleRate
            }
            let preferLowerAboveTarget: (RankedAdaptiveCandidate, RankedAdaptiveCandidate) -> Bool = { lhs, rhs in
                if lhs.bitrate != rhs.bitrate { return lhs.bitrate < rhs.bitrate }
                if lhs.codecRank != rhs.codecRank { return lhs.codecRank > rhs.codecRank }
                return lhs.sampleRate > rhs.sampleRate
            }

            let ranked: [RankedAdaptiveCandidate]
            if let targetBitrate = audioQuality.targetBitrateBps(isMetered: isMetered) {
                let preferred = mp4Candidates.filter { $0.bitrate <= targetBitrate }.sorted(by: preferHigher)
                let fallback = mp4Candidates.filter { $0.bitrate > targetBitrate }.sorted(by: preferLowerAboveTarget)
                ranked = preferred + fallback
            } else {
                ranked = mp4Candidates.sorted(by: preferHigher)
            }

            candidates.append(contentsOf: ranked.map(\.stream))
        }

        // 2. Fallback to HLS manifest URL (natively supported by iOS AVPlayer, commonly returned by IOS client).
        if let rawHLSString = streamingData["hlsManifestUrl"] as? String {
            let patchedHLS = patchClientVersion(urlString: rawHLSString, clientVersion: client.clientVersion)
            if let hlsURL = URL(string: patchedHLS) {
                candidates.append(ResolvedAudioStream(
                    url: hlsURL,
                    headers: resolvedMediaHeaders(for: hlsURL, fallbackClient: client),
                    mimeType: "application/vnd.apple.mpegurl",
                    bitrateKbps: nil,
                    sampleRateHz: nil,
                    clientName: client.clientName,
                    isHLS: true,
                    durationSeconds: videoLengthSeconds
                ))
            }
        }

        // 3. Last resort: progressive mp4 format (muxed audio+video; AVPlayer plays audio cleanly).
        if let formats = streamingData["formats"] as? [[String: Any]] {
            for fmt in formats {
                guard let rawURLString = fmt["url"] as? String,
                      let mimeType = fmt["mimeType"] as? String,
                      mimeType.lowercased().contains("mp4")
                else {
                    continue
                }
                let patchedURLString = patchClientVersion(urlString: rawURLString, clientVersion: client.clientVersion)
                guard let url = URL(string: patchedURLString) else { continue }

                let bitrate = (fmt["bitrate"] as? Int) ?? 0
                let formatDuration: Double? = {
                    if let msStr = fmt["approxDurationMs"] as? String, let ms = Double(msStr), ms > 0 {
                        return ms / 1000.0
                    }
                    return videoLengthSeconds
                }()
                candidates.append(ResolvedAudioStream(
                    url: url,
                    headers: resolvedMediaHeaders(for: url, fallbackClient: client),
                    mimeType: mimeType,
                    bitrateKbps: bitrate > 0 ? bitrate / 1000 : nil,
                    sampleRateHz: nil,
                    clientName: client.clientName,
                    isHLS: false,
                    durationSeconds: formatDuration
                ))
                break
            }
        }

        return candidates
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
            if let wrapper = dict["playlistPanelVideoWrapperRenderer"] as? [String: Any] {
                if let primary = wrapper["primaryRenderer"] {
                    collectPlaylistPanelRenderers(from: primary, into: &tracks, seenIds: &seenIds)
                }
                return
            }
            if let renderer = dict["playlistPanelVideoRenderer"] as? [String: Any],
               let videoId = renderer["videoId"] as? String,
               !videoId.isEmpty,
               !seenIds.contains(videoId) {
                let title = extractText(from: renderer["title"]) ?? "Unknown Title"
                let bylineRuns = extractRunsTexts(from: renderer["longBylineText"] ?? renderer["shortBylineText"])
                let parsedMeta = parseMetadataRuns(bylineRuns)
                let duration = parseDurationString(extractText(from: renderer["lengthText"])) ?? parsedMeta.durationSeconds
                let thumb = extractBestThumbnailURL(from: renderer["thumbnail"])
                seenIds.insert(videoId)
                tracks.append(makeOnlineTrack(
                    videoId: videoId,
                    title: title,
                    artist: parsedMeta.artist,
                    album: parsedMeta.album,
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

        let subtitleRuns = flexColumns.count > 1 ? extractFlexColumnRuns(flexColumns[1]) : []
        let parsedMeta = parseMetadataRuns(subtitleRuns)
        let thumb = extractBestThumbnailURL(from: renderer["thumbnail"])

        return makeOnlineTrack(
            videoId: videoId,
            title: title,
            artist: parsedMeta.artist,
            album: parsedMeta.album,
            durationSeconds: parsedMeta.durationSeconds,
            artworkURL: thumb
        )
    }

    private static func parseTwoRowItem(_ renderer: [String: Any]) -> Track? {
        guard let videoId = extractVideoId(from: renderer["navigationEndpoint"] ?? renderer), !videoId.isEmpty else {
            return nil
        }
        guard let title = extractText(from: renderer["title"]), !title.isEmpty else { return nil }
        let parsedMeta = parseMetadataRuns(extractRunsTexts(from: renderer["subtitle"]))
        let thumb = extractBestThumbnailURL(from: renderer["thumbnailRenderer"])

        return makeOnlineTrack(
            videoId: videoId,
            title: title,
            artist: parsedMeta.artist,
            album: "YouTube Music",
            durationSeconds: parsedMeta.durationSeconds,
            artworkURL: thumb
        )
    }

    /// Groups YouTube Music subtitle/byline `runs` into bullet-separated (`•` / `·`) semantic fields
    /// so multi-artist credits joined by `", "` or `" & "` stay intact instead of leaking `","` as
    /// the album name.
    public static func parseMetadataRuns(_ runs: [String]) -> (artist: String, album: String, durationSeconds: Double) {
        var rawSegments: [String] = []
        var current = ""
        for run in runs {
            let trimmed = run.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "•" || trimmed == "·" {
                let candidate = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    rawSegments.append(candidate)
                }
                current = ""
            } else {
                current += run
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            rawSegments.append(tail)
        }

        var segments = rawSegments.filter { seg in
            let lower = seg.lowercased()
            guard lower != "song", lower != "video" else { return false }
            return seg.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        }

        var durationSeconds: Double = 0
        if let last = segments.last, let parsed = parseDurationString(last) {
            durationSeconds = parsed
            segments.removeLast()
        }

        segments.removeAll { seg in
            seg.localizedCaseInsensitiveContains("plays") || seg.localizedCaseInsensitiveContains("views")
        }

        let artist = segments.first ?? "YouTube Music"
        let album = segments.count > 1 ? segments[1] : "YouTube Music"
        return (artist, album, durationSeconds)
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
