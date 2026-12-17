// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

public struct BackendUser: Codable, Equatable, Sendable {
    public let id: String
    public let email: String
    public let displayName: String
}

public enum BackendError: Error, LocalizedError {
    case invalidServerURL
    case http(status: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Enter a valid server URL, like http://192.168.1.10:8787."
        case .http(_, let message):
            return message
        case .invalidResponse:
            return "The server returned an unreadable response."
        }
    }
}

struct BackendAuthResponse: Codable {
    let token: String
    let user: BackendUser
}

struct BackendUserResponse: Codable {
    let user: BackendUser
}

struct BackendErrorBody: Codable {
    let error: String?
}

struct BackendTracksResponse: Codable {
    let tracks: [Track]
}

struct BackendShelf: Codable {
    let id: String
    let title: String
    let tracks: [Track]
}

struct BackendShelvesResponse: Codable {
    let shelves: [BackendShelf]
}

struct BackendStream: Codable {
    let url: String
    let headers: [String: String]
    let mimeType: String
    let bitrateKbps: Int?
    let sampleRateHz: Int?
    let clientName: String
    let isHLS: Bool
}

struct BackendStreamResponse: Codable {
    let stream: BackendStream
}

struct BackendSpotifyTrack: Codable {
    let id: String
    let title: String
    let artist: String
    let durationSeconds: Double
}

struct BackendSpotifyResult: Codable {
    let collectionTitle: String
    let tracks: [BackendSpotifyTrack]
}

/// Small JSON client for the ReChord account backend.
enum BackendClient {
    static func normalizedBaseURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else {
            return nil
        }
        return url
    }

    static func request<T: Decodable>(
        baseURL: URL,
        token: String?,
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem] = [],
        body: [String: Any]? = nil,
        session: URLSession = .shared
    ) async throws -> T {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw BackendError.invalidServerURL
        }
        let basePath = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        components.path = basePath + path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw BackendError.invalidServerURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(BackendErrorBody.self, from: data))?.error
                ?? "Server returned HTTP \(http.statusCode)."
            throw BackendError.http(status: http.statusCode, message: message)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BackendError.invalidResponse
        }
    }
}
