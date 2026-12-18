// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Spotify login5 protocol adapted to Swift from YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Foundation

/// Spotify credential blob saved by login5 so the session can be restored without re-entering the password.
public struct SpotifyStoredCredential: Codable, Equatable, Sendable {
    public let username: String
    public let bytes: Data

    public init(username: String, bytes: Data) {
        self.username = username
        self.bytes = bytes
    }
}

public struct SpotifyLoginGrant: Sendable {
    public let accessToken: String
    public let expiresAt: Date
    public let credential: SpotifyStoredCredential?
    public let username: String?

    public var isValid: Bool {
        Date() < expiresAt
    }
}

/// Native Spotify account login using Spotify's login5 protocol (email verification code or password).
final class SpotifyLogin5Client {
    private static let methodStoredCredential = 100
    private static let methodPassword = 101
    private static let methodEmail = 111
    private static let maxRounds = 4

    func loginWithEmailCode(
        clientToken: String,
        deviceId: String,
        userAgent: String,
        email: String,
        onCodeChallenge: @escaping (Int) async throws -> String
    ) async throws -> SpotifyLoginGrant {
        let credential = buildProto { writer in
            writer.writeString(field: 1, email.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try await exchange(
            clientToken: clientToken,
            deviceId: deviceId,
            userAgent: userAgent,
            method: Self.methodEmail,
            credentials: credential,
            version: 4,
            flowId: UUID().uuidString,
            onCodeChallenge: onCodeChallenge
        )
    }

    func loginWithPassword(
        clientToken: String,
        deviceId: String,
        userAgent: String,
        usernameOrEmail: String,
        password: String,
        onCodeChallenge: @escaping (Int) async throws -> String
    ) async throws -> SpotifyLoginGrant {
        let credential = buildProto { writer in
            writer.writeString(field: 1, usernameOrEmail.trimmingCharacters(in: .whitespacesAndNewlines))
            writer.writeString(field: 2, password)
        }
        do {
            return try await exchange(
                clientToken: clientToken,
                deviceId: deviceId,
                userAgent: userAgent,
                method: Self.methodPassword,
                credentials: credential,
                version: 4,
                flowId: UUID().uuidString,
                onCodeChallenge: onCodeChallenge
            )
        } catch SpotifyAuthError.protocolRefused {
            return try await exchange(
                clientToken: clientToken,
                deviceId: deviceId,
                userAgent: userAgent,
                method: Self.methodPassword,
                credentials: credential,
                version: 3,
                flowId: nil,
                onCodeChallenge: onCodeChallenge
            )
        }
    }

    func restoreWithCredential(
        clientToken: String,
        deviceId: String,
        userAgent: String,
        saved: SpotifyStoredCredential
    ) async throws -> SpotifyLoginGrant {
        let credential = buildProto { writer in
            writer.writeString(field: 1, saved.username)
            writer.writeBytes(field: 2, saved.bytes)
        }
        return try await exchange(
            clientToken: clientToken,
            deviceId: deviceId,
            userAgent: userAgent,
            method: Self.methodStoredCredential,
            credentials: credential,
            version: 3,
            flowId: nil,
            onCodeChallenge: { _ in throw SpotifyAuthError.notAuthenticated }
        )
    }

    // MARK: - Protocol Exchange

    private func exchange(
        clientToken: String,
        deviceId: String,
        userAgent: String,
        method: Int,
        credentials: Data,
        version: Int,
        flowId: String?,
        onCodeChallenge: @escaping (Int) async throws -> String
    ) async throws -> SpotifyLoginGrant {
        var context: Data?
        var solutions: [Data] = []
        var codeSubmitted = false

        for _ in 0..<Self.maxRounds {
            let requestBody = buildProto { writer in
                writer.writeBytes(field: 1, buildProto { client in
                    client.writeString(field: 1, SpotifyAndroidIdentity.clientId)
                    client.writeString(field: 2, deviceId)
                })
                if let context {
                    writer.writeBytes(field: 2, context)
                }
                if !solutions.isEmpty {
                    writer.writeBytes(field: 3, buildProto { list in
                        for solution in solutions {
                            list.writeBytes(field: 1, solution)
                        }
                    })
                }
                if version == 4, let flowId {
                    writer.writeString(field: 6, flowId)
                }
                writer.writeBytes(field: method, credentials)
            }

            let responseBytes = try await postLogin(
                version: version,
                clientToken: clientToken,
                userAgent: userAgent,
                body: requestBody
            )
            let response = SpotifyProto(responseBytes)

            if let ok = response.message(field: 1) {
                guard let grant = readGrant(ok) else {
                    throw SpotifyAuthError.server("Spotify returned an invalid login grant.")
                }
                return grant
            }
            if let errorCode = response.number(field: 2) {
                throw mapLoginError(errorCode: errorCode, method: method, codeSubmitted: codeSubmitted)
            }

            guard let challengeContext = response.bytes(field: 5) else {
                throw SpotifyAuthError.server("Spotify login response was incomplete.")
            }
            let challenges = response.message(field: 3)?.messages(field: 1) ?? []
            guard !challenges.isEmpty, challenges.count <= 4 else {
                throw SpotifyAuthError.server("Spotify sent an unexpected login challenge.")
            }

            context = challengeContext
            var newSolutions: [Data] = []

            for challenge in challenges {
                if let hashcash = challenge.message(field: 1) {
                    let bits = hashcash.number(field: 2) ?? 0
                    guard let prefix = hashcash.bytes(field: 1) else {
                        throw SpotifyAuthError.server("Spotify sent an invalid hashcash challenge.")
                    }
                    let clock = ContinuousClock()
                    let started = clock.now
                    let suffix = try SpotifyHashcash.solve(context: challengeContext, prefix: prefix, bits: bits)
                    let elapsed = started.duration(to: clock.now)
                    let components = elapsed.components
                    let seconds = Int64(components.seconds)
                    let nanos = Int(components.attoseconds / 1_000_000_000)
                    newSolutions.append(buildProto { writer in
                        writer.writeBytes(field: 1, buildProto { answer in
                            answer.writeBytes(field: 1, suffix)
                            answer.writeBytes(field: 2, buildProto { timing in
                                timing.writeInt64(field: 1, seconds)
                                timing.writeInt32(field: 2, nanos)
                            })
                        })
                    })
                } else if let codeChallenge = challenge.message(field: 2) {
                    let rawLength = codeChallenge.number(field: 2) ?? 6
                    let length = (1...12).contains(rawLength) ? rawLength : 6
                    let code = try await onCodeChallenge(length)
                    codeSubmitted = true
                    newSolutions.append(buildProto { writer in
                        writer.writeBytes(field: 2, buildProto { answer in
                            answer.writeString(field: 1, code)
                        })
                    })
                } else {
                    throw SpotifyAuthError.unsupportedChallenge
                }
            }
            solutions = newSolutions
        }
        throw SpotifyAuthError.tooManyAttempts
    }

    private func postLogin(
        version: Int,
        clientToken: String,
        userAgent: String,
        body: Data
    ) async throws -> Data {
        guard let url = URL(string: "https://login5.spotify.com/v\(version)/login") else {
            throw SpotifyAuthError.server("Invalid Spotify login endpoint.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Accept")
        request.setValue(clientToken, forHTTPHeaderField: "client-token")
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SpotifyAuthError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyAuthError.server("Spotify login request failed.")
        }
        if http.statusCode == 400 {
            throw SpotifyAuthError.protocolRefused
        }
        if http.statusCode == 429 {
            throw SpotifyAuthError.tooManyAttempts
        }
        guard (200...299).contains(http.statusCode) else {
            throw SpotifyAuthError.server("Spotify login failed (HTTP \(http.statusCode)).")
        }
        return data
    }

    private func readGrant(_ ok: SpotifyProto) -> SpotifyLoginGrant? {
        guard let accessToken = ok.text(field: 2),
              !accessToken.isEmpty,
              accessToken.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else {
            return nil
        }
        guard let expiresSec = ok.number(field: 4), expiresSec > 0 else {
            return nil
        }
        let username = ok.text(field: 1)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let credentialBytes = ok.bytes(field: 3)
        let credential: SpotifyStoredCredential?
        if let credentialBytes, !credentialBytes.isEmpty, let username, !username.isEmpty {
            credential = SpotifyStoredCredential(username: username, bytes: credentialBytes)
        } else {
            credential = nil
        }
        let lifetime = TimeInterval(expiresSec)
        let expiresAt = Date().addingTimeInterval(lifetime - min(30, lifetime / 10))
        return SpotifyLoginGrant(
            accessToken: accessToken,
            expiresAt: expiresAt,
            credential: credential,
            username: username
        )
    }

    private func mapLoginError(errorCode: Int, method: Int, codeSubmitted: Bool) -> SpotifyAuthError {
        switch errorCode {
        case 1:
            if method == Self.methodEmail && codeSubmitted {
                return .invalidVerificationCode
            }
            return .invalidCredentials
        case 3:
            return .protocolRefused
        case 5:
            return .noAccount
        case 6, 8:
            return .tooManyAttempts
        default:
            return .server("Spotify sign-in failed (error \(errorCode)).")
        }
    }
}
