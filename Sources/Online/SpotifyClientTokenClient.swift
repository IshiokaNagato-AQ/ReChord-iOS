// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Spotify Android client-token protocol adapted to Swift from YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Foundation

/// Spotify Android app identity used for client tokens and API headers.
enum SpotifyAndroidIdentity {
    static let clientId = "9a8d2f0ce77a4e248bb71fefcb557637"
    static let clientVersion = "9.2.0.26"
    static let platform = "Android"
    static let userAgent = "Spotify/\(clientVersion) Android/35 (Pixel 8)"

    /// Device platform info sent in the client-token request.
    static func platformProto() -> Data {
        buildProto { writer in
            writer.writeBytes(field: 1, buildProto { display in
                display.writeInt32(field: 1, 1080)
                display.writeInt32(field: 2, 2400)
                display.writeInt32(field: 3, 411)
                display.writeInt32(field: 4, 420)
                display.writeInt32(field: 5, 420)
            })
            writer.writeString(field: 2, "15")
            writer.writeUInt32(field: 3, 35)
            writer.writeString(field: 4, "shiba")
            writer.writeString(field: 5, "Pixel 8")
            writer.writeString(field: 6, "google")
            writer.writeString(field: 7, "Google")
            writer.writeUInt32(field: 8, 25)
        }
    }
}

struct SpotifyClientTokenGrant: Sendable {
    let token: String
    let validUntil: Date
    let domains: Set<String>

    var isValid: Bool {
        Date() < validUntil
    }
}

/// Requests a Spotify client token using the Android app identity and answers hashcash challenges.
final class SpotifyClientTokenClient {
    private let endpoint = URL(string: "https://clienttoken.spotify.com/v1/clienttoken")!

    func acquire(deviceId: String) async throws -> SpotifyClientTokenGrant {
        var requestBody = buildProto { writer in
            writer.writeEnum(field: 1, 1)
            writer.writeBytes(field: 2, buildProto { client in
                client.writeString(field: 1, SpotifyAndroidIdentity.clientVersion)
                client.writeString(field: 2, SpotifyAndroidIdentity.clientId)
                client.writeBytes(field: 3, buildProto { data in
                    data.writeBytes(field: 1, buildProto { device in
                        device.writeBytes(field: 1, SpotifyAndroidIdentity.platformProto())
                    })
                    data.writeString(field: 2, deviceId)
                })
            })
        }

        for _ in 0..<3 {
            let responseBytes = try await post(body: requestBody)
            let response = SpotifyProto(responseBytes)

            if let grant = response.message(field: 2) {
                guard let token = grant.text(field: 1),
                      token.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
                else {
                    throw SpotifyAuthError.server("Spotify returned an invalid client token.")
                }
                let expiresSec = grant.number(field: 2) ?? 0
                let refreshRaw = grant.number(field: 3) ?? 0
                let refreshSec = refreshRaw > 0 ? refreshRaw : expiresSec
                let effectiveSec = min(expiresSec, refreshSec)
                guard effectiveSec > 0 else {
                    throw SpotifyAuthError.server("Spotify client token has an invalid lifetime.")
                }
                let domains = Set(
                    grant.messages(field: 4)
                        .compactMap { $0.text(field: 1)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
                        .filter { !$0.isEmpty }
                )
                let lifetime = TimeInterval(effectiveSec)
                let validUntil = Date().addingTimeInterval(lifetime - min(30, lifetime / 10))
                return SpotifyClientTokenGrant(token: token, validUntil: validUntil, domains: domains)
            }

            guard let challenges = response.message(field: 3),
                  let state = challenges.text(field: 1),
                  !state.isEmpty
            else {
                throw SpotifyAuthError.server("Spotify client token response was incomplete.")
            }

            var answers: [Data] = []
            for challenge in challenges.messages(field: 2) {
                let type = challenge.number(field: 1)
                guard type == 3, let hashcash = challenge.message(field: 4) else {
                    throw SpotifyAuthError.server("Spotify requested an unsupported client token challenge.")
                }
                let bits = hashcash.number(field: 1) ?? 0
                guard let prefixHex = hashcash.text(field: 2), let prefix = Self.decodeHex(prefixHex) else {
                    throw SpotifyAuthError.server("Spotify sent an invalid client token challenge.")
                }
                let answer = try SpotifyHashcash.solve(context: Data(), prefix: prefix, bits: bits)
                let suffixHex = answer.map { String(format: "%02X", $0) }.joined()
                answers.append(buildProto { writer in
                    writer.writeEnum(field: 1, 3)
                    writer.writeBytes(field: 4, buildProto { hashcashAnswer in
                        hashcashAnswer.writeString(field: 1, suffixHex)
                    })
                })
            }

            guard !answers.isEmpty else {
                throw SpotifyAuthError.server("Spotify returned no client token challenges.")
            }
            requestBody = buildProto { writer in
                writer.writeEnum(field: 1, 2)
                writer.writeBytes(field: 3, buildProto { response in
                    response.writeString(field: 1, state)
                    for answer in answers {
                        response.writeBytes(field: 2, answer)
                    }
                })
            }
        }
        throw SpotifyAuthError.rateLimited
    }

    private func post(body: Data) async throws -> Data {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(SpotifyAndroidIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Accept")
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
            throw SpotifyAuthError.server("Spotify client token request failed.")
        }
        if http.statusCode == 429 {
            throw SpotifyAuthError.rateLimited
        }
        guard (200...299).contains(http.statusCode) else {
            throw SpotifyAuthError.server("Spotify client token request failed (HTTP \(http.statusCode)).")
        }
        return data
    }

    private static func decodeHex(_ text: String) -> Data? {
        guard text.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
}
