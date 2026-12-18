// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Internal Spotify spclient transport adapted to Swift from YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Foundation

/// Authenticated client for Spotify's internal spclient endpoints (`spclient.wg.spotify.com`).
/// Sends the login5 access token, Android client token, and Android app headers.
final class SpotifySpclientClient {
    static let shared = SpotifySpclientClient()

    private let baseURL = "https://spclient.wg.spotify.com/"
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func getBytes(pathWithQuery: String, accept: String = "application/x-protobuf") async throws -> Data {
        try await send(pathWithQuery: pathWithQuery, method: "GET", body: nil, contentType: nil, accept: accept)
    }

    func postBytes(
        pathWithQuery: String,
        body: Data,
        contentType: String = "application/x-protobuf",
        accept: String = "application/x-protobuf"
    ) async throws -> Data {
        try await send(pathWithQuery: pathWithQuery, method: "POST", body: body, contentType: contentType, accept: accept)
    }

    // MARK: - Private

    private func send(
        pathWithQuery: String,
        method: String,
        body: Data?,
        contentType: String?,
        accept: String
    ) async throws -> Data {
        guard let url = URL(string: baseURL + pathWithQuery) else {
            throw SpotifyAPIError.invalidURL
        }
        let authorization = try await SpotifyAuthService.shared.ensureAuthorization()
        DiagnosticLog.shared.log("Spotify-Spclient", "\(method) \(pathWithQuery)")
        let (data, response) = try await perform(
            url: url,
            method: method,
            body: body,
            contentType: contentType,
            accept: accept,
            authorization: authorization
        )
        guard let http = response as? HTTPURLResponse else {
            return data
        }
        DiagnosticLog.shared.log("Spotify-Spclient", "\(method) \(pathWithQuery) HTTP \(http.statusCode) (\(data.count) bytes)")
        if http.statusCode == 401 {
            do {
                try await SpotifyAuthService.shared.refreshAccessToken()
            } catch {
                throw SpotifyAPIError.unauthorized
            }
            let refreshed = try await SpotifyAuthService.shared.ensureAuthorization()
            let (retryData, retryResponse) = try await perform(
                url: url,
                method: method,
                body: body,
                contentType: contentType,
                accept: accept,
                authorization: refreshed
            )
            guard let retryHTTP = retryResponse as? HTTPURLResponse else {
                return retryData
            }
            DiagnosticLog.shared.log("Spotify-Spclient", "Retry \(method) \(pathWithQuery) HTTP \(retryHTTP.statusCode)")
            if retryHTTP.statusCode == 401 {
                throw SpotifyAPIError.unauthorized
            }
            if !(200...299).contains(retryHTTP.statusCode) {
                throw SpotifyAPIError.httpError(retryHTTP.statusCode)
            }
            return retryData
        }
        if !(200...299).contains(http.statusCode) {
            DiagnosticLog.shared.log("Spotify-Spclient", "\(method) \(pathWithQuery) failed HTTP \(http.statusCode)")
            throw SpotifyAPIError.httpError(http.statusCode)
        }
        return data
    }

    private func perform(
        url: URL,
        method: String,
        body: Data?,
        contentType: String?,
        accept: String,
        authorization: SpotifyAuthorization
    ) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(authorization.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(authorization.clientToken, forHTTPHeaderField: "client-token")
        request.setValue(SpotifyAndroidIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(SpotifyAndroidIdentity.platform, forHTTPHeaderField: "App-Platform")
        request.setValue(SpotifyAndroidIdentity.clientVersion, forHTTPHeaderField: "Spotify-App-Version")
        request.setValue(SpotifyAndroidIdentity.clientId, forHTTPHeaderField: "X-Client-Id")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("audio-track", forHTTPHeaderField: "x-accept-list-items")
        request.setValue(Locale.current.identifier.replacingOccurrences(of: "_", with: "-"), forHTTPHeaderField: "Accept-Language")
        if let body {
            request.setValue(contentType ?? "application/x-protobuf", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return try await session.data(for: request)
    }
}
