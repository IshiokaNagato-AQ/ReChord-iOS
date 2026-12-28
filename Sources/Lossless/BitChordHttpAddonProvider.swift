// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// BitChord HTTP Addon discovery, search & stream parsing adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - addons/src/main/kotlin/re/muwmix/yuma/addons/BitChordHttpAddonClient.kt
//   - addons/src/main/kotlin/re/muwmix/yuma/addons/AddonUrlDetector.kt
//   - addons/src/main/kotlin/re/muwmix/yuma/addons/AddonResponseParser.kt

import Foundation
import Observation

public struct BitChordAddonQualityOption: Codable, Equatable, Hashable, Sendable {
    public let value: String
    public let label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

public struct BitChordHttpAddon: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let author: String
    public let version: String
    public let description: String
    public let baseUrl: String
    public var isEnabled: Bool
    public let qualityOptions: [BitChordAddonQualityOption]
    public let defaultSettings: [String: String]
    public var selectedQuality: String?

    public init(
        id: String,
        name: String,
        author: String = "",
        version: String = "",
        description: String = "",
        baseUrl: String,
        isEnabled: Bool = true,
        qualityOptions: [BitChordAddonQualityOption] = [],
        defaultSettings: [String: String] = [:],
        selectedQuality: String? = nil
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.version = version
        self.description = description
        self.baseUrl = baseUrl
        self.isEnabled = isEnabled
        self.qualityOptions = qualityOptions
        self.defaultSettings = defaultSettings
        self.selectedQuality = selectedQuality
    }

    public var providerID: String {
        "addon:\(id)"
    }
}

public struct BitChordAddonTrack: Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String?
    public let durationMs: Int64?
    public let isrc: String?
    public let streamUrl: String?

    public init(
        id: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationMs: Int64? = nil,
        isrc: String? = nil,
        streamUrl: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.isrc = isrc
        self.streamUrl = streamUrl
    }

    public var catalogTrack: CatalogTrack {
        CatalogTrack(id: id, title: title, artist: artist, album: album, durationMs: durationMs, isrc: isrc)
    }
}

public enum BitChordAddonError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case notJSON
    case unsupportedJSIndex
    case requiresAppAttestation
    case missingSearchSupport
    case unrecognizedManifest
    case httpError(Int)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid http:// or https:// addon URL."
        case .notJSON:
            return "This URL returned HTML or text instead of JSON."
        case .unsupportedJSIndex:
            return "JavaScript module indices are not supported on iOS; use an HTTP addon URL."
        case .requiresAppAttestation:
            return "This addon requires BitChord app attestation and cannot be used here."
        case .missingSearchSupport:
            return "This addon does not advertise search support."
        case .unrecognizedManifest:
            return "Unrecognized addon manifest format."
        case .httpError(let code):
            return "Addon server returned HTTP \(code)."
        case .network(let message):
            return message
        }
    }
}

/// Pure `URLSession` client for BitChord-compatible HTTP addons (discovery, search, and stream).
public final class BitChordHttpAddonClient: @unchecked Sendable {
    public static let shared = BitChordHttpAddonClient()

    private static let khzRegex = try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*kHz"#, options: [.caseInsensitive])
    private static let bitDepthRegex = try! NSRegularExpression(pattern: #"(\d+)\s*bit"#, options: [.caseInsensitive])
    private static let kbpsRegex = try! NSRegularExpression(pattern: #"(\d+)\s*kbps"#, options: [.caseInsensitive])
    private static let strictPathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/\\;")
        return set
    }()

    private let urlSession: URLSession
    private let ownsSession: Bool

    public init(urlSession: URLSession? = nil) {
        if let urlSession {
            self.urlSession = urlSession
            self.ownsSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 12
            self.urlSession = URLSession(configuration: cfg)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            urlSession.finishTasksAndInvalidate()
        }
    }

    /// Validates that a URL string uses `http` or `https` and has a non-empty host.
    public static func validatedHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url
    }

    /// Strictly encodes a single URL path segment (excluding `/`, `\`, `;`, and control chars; rejecting `.` and `..`).
    public static func encodePathSegment(_ raw: String) -> String? {
        guard !raw.isEmpty, raw != ".", raw != ".." else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            return nil
        }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }
        return raw.addingPercentEncoding(withAllowedCharacters: strictPathSegmentAllowed)
    }

    // MARK: - Discovery & Manifest Parsing

    public func identify(rawURL: String) async throws -> BitChordHttpAddon {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Self.validatedHTTPURL(trimmed),
              let host = parsed.host
        else {
            throw BitChordAddonError.invalidURL
        }

        let base = Self.normalizeBase(trimmed)
        let withoutQuery = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
        let candidates: [String]
        if withoutQuery.lowercased().hasSuffix(".json") {
            candidates = Array(NSOrderedSet(array: [trimmed, "\(base)/manifest.json"]).compactMap { $0 as? String })
        } else {
            candidates = Array(NSOrderedSet(array: ["\(base)/manifest.json", trimmed]).compactMap { $0 as? String })
        }

        var firstFormatError: BitChordAddonError?
        var lastError: Error?

        for candidate in candidates {
            do {
                let data = try await fetchJSON(urlString: candidate)
                return try Self.parseManifest(data: data, sourceURL: candidate)
            } catch let err as BitChordAddonError {
                if firstFormatError == nil { firstFormatError = err }
                lastError = err
            } catch {
                lastError = error
            }
        }

        // Fallback probe: `<base>/search?q=music` returning `{"tracks":[...]}`
        if let probeData = try? await fetchJSON(urlString: "\(base)/search?q=music"),
           let obj = try? JSONSerialization.jsonObject(with: probeData) as? [String: Any],
           obj["tracks"] is [Any] {
            return BitChordHttpAddon(
                id: base,
                name: host,
                baseUrl: base
            )
        }

        if let firstFormatError {
            throw firstFormatError
        }
        if let err = lastError as? BitChordAddonError {
            throw err
        }
        throw BitChordAddonError.network(lastError?.localizedDescription ?? "Unable to reach addon URL.")
    }

    public static func parseManifest(data: Data, sourceURL: String) throws -> BitChordHttpAddon {
        guard let rawText = String(data: data, encoding: .utf8) else {
            throw BitChordAddonError.notJSON
        }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") || (!trimmed.hasPrefix("{") && !trimmed.hasPrefix("[")) {
            throw BitChordAddonError.notJSON
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BitChordAddonError.notJSON
        }

        if obj.keys.contains(where: { $0.hasPrefix("category:") }) {
            throw BitChordAddonError.unsupportedJSIndex
        }

        let hasResources = obj["resources"] is [Any]
        let looksLikeManifest = hasResources || (obj["id"] != nil && (obj["name"] != nil || obj["version"] != nil))
        guard looksLikeManifest else {
            throw BitChordAddonError.unrecognizedManifest
        }

        if isTruthy(obj["bitchordAuth"]) {
            throw BitChordAddonError.requiresAppAttestation
        }

        if let resources = obj["resources"] as? [String], !resources.isEmpty {
            let lowerResources = resources.map { $0.lowercased() }
            if !lowerResources.contains("search") {
                throw BitChordAddonError.missingSearchSupport
            }
        }

        var defaultSettings: [String: String] = [:]
        var qualityOptions: [BitChordAddonQualityOption] = []
        if let settings = obj["settings"] as? [[String: Any]] {
            for setting in settings {
                guard let key = setting["key"] as? String else { continue }
                if let defVal = stringValue(setting["default"]) {
                    defaultSettings[key] = defVal
                }
                if key == "quality", let rawOptions = setting["options"] as? [Any] {
                    var seen = Set<String>()
                    var parsed: [BitChordAddonQualityOption] = []
                    for opt in rawOptions {
                        if let dict = opt as? [String: Any] {
                            if let value = stringValue(dict["value"]) ?? stringValue(dict["id"]), !value.isEmpty {
                                let label = stringValue(dict["label"]) ?? stringValue(dict["name"]) ?? value
                                if seen.insert(value).inserted {
                                    parsed.append(BitChordAddonQualityOption(value: value, label: label))
                                }
                            }
                        } else if let value = stringValue(opt), !value.isEmpty {
                            if seen.insert(value).inserted {
                                parsed.append(BitChordAddonQualityOption(value: value, label: value))
                            }
                        }
                    }
                    if parsed.count > 1 {
                        qualityOptions = parsed
                    }
                }
            }
        }

        let base = normalizeBase(sourceURL)
        let host = URL(string: sourceURL)?.host ?? base
        let id = (obj["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? base
        let name = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? host

        return BitChordHttpAddon(
            id: id,
            name: name,
            author: (obj["author"] as? String) ?? "",
            version: (obj["version"] as? String) ?? "",
            description: (obj["description"] as? String) ?? "",
            baseUrl: base,
            isEnabled: true,
            qualityOptions: qualityOptions,
            defaultSettings: defaultSettings
        )
    }

    // MARK: - Search & Stream Resolution

    public func resolveStream(
        addon: BitChordHttpAddon,
        query: TrackQuery,
        requestedQuality: FlacQuality
    ) async -> FlacStreamUrl? {
        let qualityParam = Self.resolveQualityParam(addon: addon, requestedQuality: requestedQuality)
        let terms = query.searchTerms()
        let fallbackTerm = "\(query.artist) \(query.title)".trimmingCharacters(in: .whitespacesAndNewlines)
        let searchTerms = terms.isEmpty ? (fallbackTerm.isEmpty ? [] : [fallbackTerm]) : terms
        guard !searchTerms.isEmpty else { return nil }

        for term in searchTerms {
            if Task.isCancelled { return nil }
            guard let tracks = try? await search(
                addon: addon,
                query: term,
                title: query.title,
                artist: query.artist,
                quality: qualityParam
            ), !tracks.isEmpty else {
                continue
            }

            let byId = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
            let catalog = tracks.map(\.catalogTrack)
            guard let best = FlacTrackMatcher.ranked(query: query, candidates: catalog).first,
                  let matched = byId[best.track.id]
            else {
                continue
            }

            if let resolved = try? await stream(
                addon: addon,
                trackId: matched.id,
                quality: qualityParam,
                requestedQuality: requestedQuality
            ) {
                return resolved
            }

            if let direct = matched.streamUrl, let url = Self.validatedHTTPURL(direct) {
                return FlacStreamUrl(
                    url: url,
                    expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 30 * 60 * 1000,
                    codec: Self.inferCodec(rawCodec: nil, mimeType: nil, audioQuality: qualityParam, urlString: direct),
                    origin: addon.name,
                    formatId: requestedQuality.rawValue
                )
            }
        }
        return nil
    }

    public struct AddonConnectionTestResult: Equatable, Sendable {
        public let ok: Bool
        public let latencyMs: Int
        public let tracksFound: Int
        public let message: String

        public init(ok: Bool, latencyMs: Int, tracksFound: Int, message: String) {
            self.ok = ok
            self.latencyMs = latencyMs
            self.tracksFound = tracksFound
            self.message = message
        }
    }

    /// Runs a live search probe against an HTTP addon (matching YumaPlayer `AddonManager.testAddon`).
    public func testConnection(addon: BitChordHttpAddon) async -> AddonConnectionTestResult {
        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let tracks = try await search(addon: addon, query: "Daft Punk", quality: "LOW")
            let latencyMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            return AddonConnectionTestResult(
                ok: true,
                latencyMs: latencyMs,
                tracksFound: tracks.count,
                message: "OK · \(tracks.count) track\(tracks.count == 1 ? "" : "s") in \(latencyMs) ms"
            )
        } catch {
            let latencyMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            return AddonConnectionTestResult(
                ok: false,
                latencyMs: latencyMs,
                tracksFound: 0,
                message: "Failed (\(latencyMs) ms): \(error.localizedDescription)"
            )
        }
    }

    public func search(
        addon: BitChordHttpAddon,
        query: String,
        title: String = "",
        artist: String = "",
        quality: String
    ) async throws -> [BitChordAddonTrack] {
        let base = addon.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: "\(base)/search") else {
            throw BitChordAddonError.invalidURL
        }
        var items: [URLQueryItem] = addon.defaultSettings.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.removeAll { $0.name == "quality" || $0.name == "q" || $0.name == "title" || $0.name == "artist" }
        items.append(URLQueryItem(name: "quality", value: quality))
        items.append(URLQueryItem(name: "q", value: query))
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "title", value: title))
        }
        if !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "artist", value: artist))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw BitChordAddonError.invalidURL }
        let data = try await fetchJSON(urlString: url.absoluteString)
        return Self.parseTracks(data: data)
    }

    public func stream(
        addon: BitChordHttpAddon,
        trackId: String,
        quality: String,
        requestedQuality: FlacQuality = .hiRes
    ) async throws -> FlacStreamUrl? {
        let base = addon.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let encodedId = Self.encodePathSegment(trackId),
              var comps = URLComponents(string: "\(base)/stream/\(encodedId)")
        else {
            throw BitChordAddonError.invalidURL
        }
        var items: [URLQueryItem] = addon.defaultSettings.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.removeAll { $0.name == "quality" }
        items.append(URLQueryItem(name: "quality", value: quality))
        comps.queryItems = items
        guard let url = comps.url else { throw BitChordAddonError.invalidURL }
        let data = try await fetchJSON(urlString: url.absoluteString)
        return Self.parseStream(data: data, origin: addon.name, formatId: requestedQuality.rawValue)
    }

    public static func parseTracks(data: Data) -> [BitChordAddonTrack] {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let array: [[String: Any]]
        if let arr = parsed as? [[String: Any]] {
            array = arr
        } else if let dict = parsed as? [String: Any], let tracks = dict["tracks"] as? [[String: Any]] {
            array = tracks
        } else {
            return []
        }

        return array.compactMap { obj in
            guard let id = stringValue(obj["id"]), !id.isEmpty,
                  let title = obj["title"] as? String, !title.isEmpty
            else {
                return nil
            }
            let artist = (obj["artist"] as? String) ?? ""
            let album = obj["album"] as? String
            let rawDur = doubleValue(obj["duration"]) ?? doubleValue(obj["durationMs"])
            let durationMs: Int64? = rawDur.map { $0 < 100_000 ? Int64(($0 * 1000.0).rounded()) : Int64($0.rounded()) }
            let isrc = obj["isrc"] as? String
            let streamUrl = (obj["streamUrl"] as? String) ?? (obj["streamURL"] as? String)
            return BitChordAddonTrack(
                id: id,
                title: title,
                artist: artist,
                album: album,
                durationMs: durationMs,
                isrc: isrc,
                streamUrl: streamUrl
            )
        }
    }

    public static func parseStream(data: Data, origin: String, formatId: Int? = nil) -> FlacStreamUrl? {
        guard let rawText = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowerTrimmed = trimmed.lowercased()
        if (lowerTrimmed.hasPrefix("http://") || lowerTrimmed.hasPrefix("https://")),
           let directURL = Self.validatedHTTPURL(trimmed) {
            return FlacStreamUrl(
                url: directURL,
                expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 30 * 60 * 1000,
                codec: inferCodec(rawCodec: nil, mimeType: nil, audioQuality: nil, urlString: trimmed),
                origin: origin,
                formatId: formatId
            )
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let trackObj = obj["track"] as? [String: Any]

        let rawURL = (obj["url"] as? String)
            ?? (obj["streamUrl"] as? String)
            ?? (trackObj?["streamUrl"] as? String)
            ?? (trackObj?["url"] as? String)

        if let errorMsg = obj["error"] as? String, !errorMsg.isEmpty, (rawURL?.isEmpty ?? true) {
            return nil
        }

        if isEncryptedValue(obj["encrypted"]) {
            return nil
        }

        guard let rawURL, let url = Self.validatedHTTPURL(rawURL) else {
            return nil
        }

        var sampleRate = intValue(obj["sampleRate"])
            ?? intValue(obj["sampleRateHz"])
            ?? intValue(trackObj?["sampleRate"])
        if let sr = sampleRate, sr > 0, sr < 1000 {
            sampleRate = sr * 1000
        }

        let bitDepth = intValue(obj["bitDepth"])
            ?? intValue(obj["bitsPerSample"])
            ?? intValue(trackObj?["bitDepth"])

        var bitrate = intValue(obj["bitrate"])
            ?? intValue(obj["bitrateKbps"])
            ?? intValue(trackObj?["bitrate"])
        if let br = bitrate, br > 3000 {
            bitrate = br / 1000
        }

        let rawCodec = (obj["codec"] as? String)
            ?? (obj["fileCodec"] as? String)
            ?? (obj["container"] as? String)
            ?? (obj["containerFormat"] as? String)
            ?? (trackObj?["codec"] as? String)
        let mimeType = (obj["mimeType"] as? String) ?? (trackObj?["mimeType"] as? String)
        let audioQuality = (obj["audioQuality"] as? String) ?? (trackObj?["audioQuality"] as? String)

        let fallbackText = [
            obj["quality"] as? String,
            obj["streamQuality"] as? String,
            audioQuality,
            obj["format"] as? String,
        ].compactMap { $0 }.joined(separator: " ")

        let resolvedCodec = inferCodec(rawCodec: rawCodec, mimeType: mimeType, audioQuality: audioQuality, urlString: rawURL)
        let expiresAtMs = int64Value(obj["expiresAtMs"])
            ?? (Int64(Date().timeIntervalSince1970 * 1000) + 30 * 60 * 1000)
        let cover = (obj["coverArtUrl"] as? String) ?? (obj["artworkUrl"] as? String)

        return FlacStreamUrl(
            url: url,
            expiresAtMs: expiresAtMs,
            codec: resolvedCodec,
            bitsPerSample: bitDepth ?? extractBitDepth(from: fallbackText),
            sampleRateHz: sampleRate ?? extractKhz(from: fallbackText),
            bitrateKbps: bitrate ?? extractKbps(from: fallbackText),
            coverArtUrl: cover,
            origin: origin,
            formatId: formatId
        )
    }

    public static func resolveQualityParam(addon: BitChordHttpAddon, requestedQuality: FlacQuality) -> String {
        if let picked = addon.selectedQuality, !picked.isEmpty {
            if addon.qualityOptions.isEmpty { return picked }
            if let match = addon.qualityOptions.first(where: { $0.value.caseInsensitiveCompare(picked) == .orderedSame }) {
                return match.value
            }
        }
        if let first = addon.qualityOptions.first {
            return first.value
        }
        return "LOSSLESS"
    }

    public static func normalizeBase(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.contains("://"), let slash = s.lastIndex(of: "/") {
            let tail = String(s[s.index(after: slash)...])
            if tail.lowercased().hasSuffix(".json") {
                s = String(s[..<slash])
                while s.hasSuffix("/") { s.removeLast() }
            }
        }
        return s
    }

    private func fetchJSON(urlString: String) async throws -> Data {
        guard let url = Self.validatedHTTPURL(urlString) else { throw BitChordAddonError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw BitChordAddonError.network("Unreadable response from addon.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw BitChordAddonError.httpError(http.statusCode)
        }
        return data
    }

    private static func inferCodec(rawCodec: String?, mimeType: String?, audioQuality: String?, urlString: String) -> String? {
        if let rawCodec, !rawCodec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return rawCodec
        }
        if let mime = mimeType?.lowercased() {
            if mime.contains("flac") { return "flac" }
            if mime.contains("audio/mpeg") || mime.contains("mp3") { return "mp3" }
            if mime.contains("aac") || mime.contains("mp4") { return "aac" }
            if mime.contains("wav") { return "wav" }
        }
        if let q = audioQuality?.uppercased(), q.contains("LOSSLESS") || q.contains("FLAC") {
            return "flac"
        }
        let clean = urlString.split(separator: "?", maxSplits: 1).first.map(String.init) ?? urlString
        let ext = (clean as NSString).pathExtension.lowercased()
        if ["flac", "mp3", "aac", "m4a", "mp4", "wav", "alac"].contains(ext) {
            return ext
        }
        return "flac"
    }

    private static func isTruthy(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let i = value as? Int { return i == 1 }
        if let s = value as? String {
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower == "true" || lower == "1"
        }
        return false
    }

    private static func isEncryptedValue(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let i = value as? Int { return i == 1 }
        if let s = value as? String {
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !lower.isEmpty && lower != "false" && lower != "none" && lower != "0"
        }
        return false
    }

    private static func extractKhz(from text: String) -> Int? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = khzRegex.firstMatch(in: text, range: range),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text),
              let val = Double(text[r])
        else {
            return nil
        }
        return Int((val * 1000.0).rounded())
    }

    private static func extractBitDepth(from text: String) -> Int? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = bitDepthRegex.firstMatch(in: text, range: range),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text)
        else {
            return nil
        }
        return Int(text[r])
    }

    private static func extractKbps(from text: String) -> Int? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = kbpsRegex.firstMatch(in: text, range: range),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text)
        else {
            return nil
        }
        return Int(text[r])
    }

    private static func stringValue(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let i = any as? Int { return String(i) }
        if let i = any as? Int64 { return String(i) }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d.rounded()) }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private static func int64Value(_ any: Any?) -> Int64? {
        if let i = any as? Int64 { return i }
        if let i = any as? Int { return Int64(i) }
        if let d = any as? Double { return Int64(d.rounded()) }
        if let s = any as? String { return Int64(s) }
        return nil
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }
}

/// Persisted store of user-added BitChord HTTP addons.
@Observable
public final class BitChordAddonStore: @unchecked Sendable {
    public static let shared = BitChordAddonStore()
    public static let storageKey = "rechord.lossless.httpAddons"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let client: BitChordHttpAddonClient
    @ObservationIgnored private var storedAddons: [BitChordHttpAddon] = []

    public private(set) var addons: [BitChordHttpAddon] = []

    public init(defaults: UserDefaults = .standard, client: BitChordHttpAddonClient = .shared) {
        self.defaults = defaults
        self.client = client
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([BitChordHttpAddon].self, from: data) {
            self.storedAddons = decoded
            self.addons = decoded
        }
    }

    public func currentAddons() -> [BitChordHttpAddon] {
        lock.lock()
        defer { lock.unlock() }
        return storedAddons
    }

    public func addAddon(from rawURL: String) async throws -> BitChordHttpAddon {
        let descriptor = try await client.identify(rawURL: rawURL)
        await MainActor.run {
            self.upsert(descriptor)
        }
        return descriptor
    }

    public func upsert(_ addon: BitChordHttpAddon) {
        lock.lock()
        var next = storedAddons
        if let idx = next.firstIndex(where: { $0.id == addon.id || $0.baseUrl == addon.baseUrl }) {
            next[idx] = addon
        } else {
            next.append(addon)
        }
        storedAddons = next
        lock.unlock()
        persist(next)
        publishAddonsOnMainActor(next)
    }

    public func setEnabled(_ enabled: Bool, forAddonID id: String) {
        lock.lock()
        var next = storedAddons
        if let idx = next.firstIndex(where: { $0.id == id }) {
            next[idx].isEnabled = enabled
            storedAddons = next
            lock.unlock()
            persist(next)
            publishAddonsOnMainActor(next)
            return
        }
        lock.unlock()
    }

    public func setSelectedQuality(_ quality: String?, forAddonID id: String) {
        lock.lock()
        var next = storedAddons
        if let idx = next.firstIndex(where: { $0.id == id }) {
            next[idx].selectedQuality = quality
            storedAddons = next
            lock.unlock()
            persist(next)
            publishAddonsOnMainActor(next)
            return
        }
        lock.unlock()
    }

    public func remove(id: String) {
        lock.lock()
        let next = storedAddons.filter { $0.id != id }
        storedAddons = next
        lock.unlock()
        persist(next)
        publishAddonsOnMainActor(next)
    }

    private func publishAddonsOnMainActor(_ next: [BitChordHttpAddon]) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.addons = next
            }
        } else {
            Task { @MainActor in
                self.addons = self.currentAddons()
            }
        }
    }

    public func dynamicResolvers() -> [String: FlacProviderResolver] {
        let enabledAddons = currentAddons().filter(\.isEnabled)
        var map: [String: FlacProviderResolver] = [:]
        let httpClient = self.client
        for addon in enabledAddons {
            map[addon.providerID] = { query, quality in
                await httpClient.resolveStream(addon: addon, query: query, requestedQuality: quality)
            }
        }
        return map
    }

    private func persist(_ list: [BitChordHttpAddon]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
