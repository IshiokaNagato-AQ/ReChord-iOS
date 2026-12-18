// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Hashcash solver adapted to Swift from YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import CommonCrypto
import Foundation

/// SHA-1 Hashcash proof-of-work solver used by Spotify's client-token and login5 endpoints.
enum SpotifyHashcash {
    /// Finds a 16-byte suffix such that SHA1(prefix + suffix) ends with at least `bits` zero bits.
    /// `context` is hashed with SHA-1 and its last 8 bytes seed the counter, matching Spotify's protocol.
    static func solve(context: Data, prefix: Data, bits: Int) throws -> Data {
        guard (0...64).contains(bits), (1...256).contains(prefix.count) else {
            throw SpotifyAuthError.server("Invalid Spotify challenge parameters.")
        }
        let prefixBytes = [UInt8](prefix)
        let seedDigest = sha1([UInt8](context))
        var seed: UInt64 = 0
        for index in 12..<20 {
            seed = (seed << 8) | UInt64(seedDigest[index])
        }

        var input = prefixBytes + [UInt8](repeating: 0, count: 16)
        let inputCount = input.count
        var digest = [UInt8](repeating: 0, count: 20)
        let deadline = Date().addingTimeInterval(30)
        var counter: UInt64 = 0

        while true {
            if counter & 1023 == 0, Date() > deadline {
                throw SpotifyAuthError.server("Spotify verification took too long. Please try again.")
            }
            let seededCounter = seed &+ counter
            for offset in 0..<8 {
                input[prefixBytes.count + offset] = UInt8((seededCounter >> UInt64(56 - offset * 8)) & 0xFF)
                input[prefixBytes.count + 8 + offset] = UInt8((counter >> UInt64(56 - offset * 8)) & 0xFF)
            }
            input.withUnsafeBufferPointer { source in
                digest.withUnsafeMutableBufferPointer { destination in
                    _ = CC_SHA1(source.baseAddress, CC_LONG(inputCount), destination.baseAddress)
                }
            }
            var tail: UInt64 = 0
            for index in 12..<20 {
                tail = (tail << 8) | UInt64(digest[index])
            }
            if tail.trailingZeroBitCount >= bits {
                return Data(input[prefixBytes.count..<(prefixBytes.count + 16)])
            }
            counter &+= 1
        }
    }

    private static func sha1(_ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: 20)
        bytes.withUnsafeBufferPointer { source in
            digest.withUnsafeMutableBufferPointer { destination in
                _ = CC_SHA1(source.baseAddress, CC_LONG(bytes.count), destination.baseAddress)
            }
        }
        return digest
    }
}
