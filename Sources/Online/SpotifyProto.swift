// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Protobuf writer/reader adapted to Swift from YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Foundation

/// Minimal protobuf wire-format writer for Spotify client-token and login5 requests.
struct ProtoWriter {
    private static let wireVarint = 0
    private static let wireLengthDelimited = 2

    private var data = Data()

    mutating func writeBytes(field: Int, _ value: Data) {
        writeTag(field: field, wireType: Self.wireLengthDelimited)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func writeString(field: Int, _ value: String) {
        writeBytes(field: field, Data(value.utf8))
    }

    mutating func writeInt32(field: Int, _ value: Int) {
        writeTag(field: field, wireType: Self.wireVarint)
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func writeInt64(field: Int, _ value: Int64) {
        writeTag(field: field, wireType: Self.wireVarint)
        writeVarint(UInt64(bitPattern: value))
    }

    mutating func writeUInt32(field: Int, _ value: Int) {
        writeTag(field: field, wireType: Self.wireVarint)
        writeVarint(UInt64(UInt32(truncatingIfNeeded: value)))
    }

    mutating func writeEnum(field: Int, _ value: Int) {
        writeInt32(field: field, value)
    }

    mutating func writeBool(field: Int, _ value: Bool) {
        writeInt32(field: field, value ? 1 : 0)
    }

    func toData() -> Data {
        data
    }

    private mutating func writeTag(field: Int, wireType: Int) {
        writeVarint(UInt64((field << 3) | wireType))
    }

    private mutating func writeVarint(_ raw: UInt64) {
        var value = raw
        while true {
            if value & ~0x7F == 0 {
                data.append(UInt8(value))
                return
            }
            data.append(UInt8((value & 0x7F) | 0x80))
            value >>= 7
        }
    }
}

func buildProto(_ block: (inout ProtoWriter) -> Void) -> Data {
    var writer = ProtoWriter()
    block(&writer)
    return writer.toData()
}

/// Minimal protobuf wire-format reader for Spotify client-token and login5 responses.
final class SpotifyProto {
    private var delimited: [Int: [Data]] = [:]
    private var varints: [Int: UInt64] = [:]

    init(_ data: Data) {
        let bytes = [UInt8](data)
        var pos = 0
        while pos < bytes.count {
            guard let (tag, afterTag) = Self.readVarint(bytes, at: pos) else { return }
            pos = afterTag
            let field = Int(tag >> 3)
            let wireType = Int(tag & 0x7)
            switch wireType {
            case 0:
                guard let (value, afterVarint) = Self.readVarint(bytes, at: pos) else { return }
                pos = afterVarint
                varints[field] = value
            case 1:
                guard pos + 8 <= bytes.count else { return }
                pos += 8
            case 2:
                guard let (lengthValue, afterLen) = Self.readVarint(bytes, at: pos) else { return }
                let length = Int(truncatingIfNeeded: lengthValue)
                guard length >= 0, afterLen + length <= bytes.count else { return }
                delimited[field, default: []].append(Data(bytes[afterLen..<(afterLen + length)]))
                pos = afterLen + length
            case 5:
                guard pos + 4 <= bytes.count else { return }
                pos += 4
            default:
                return
            }
        }
    }

    func bytes(field: Int) -> Data? {
        delimited[field]?.last
    }

    func text(field: Int) -> String? {
        guard let data = bytes(field: field) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func number(field: Int) -> Int? {
        varints[field].map { Int(truncatingIfNeeded: $0) }
    }

    /// ZigZag-decoded signed 32-bit integer (protobuf `sint32`).
    func sint32(field: Int) -> Int? {
        guard let value = varints[field] else { return nil }
        let n = Int(truncatingIfNeeded: value)
        return (n >> 1) ^ -(n & 1)
    }

    func long(field: Int) -> UInt64? {
        varints[field]
    }

    func message(field: Int) -> SpotifyProto? {
        bytes(field: field).map(SpotifyProto.init)
    }

    func messages(field: Int) -> [SpotifyProto] {
        delimited[field, default: []].map(SpotifyProto.init)
    }

    private static func readVarint(_ bytes: [UInt8], at start: Int) -> (UInt64, Int)? {
        var pos = start
        var shift: UInt64 = 0
        var result: UInt64 = 0
        while pos < bytes.count, shift < 64 {
            let byte = UInt64(bytes[pos])
            pos += 1
            result |= (byte & 0x7F) << shift
            if byte & 0x80 == 0 {
                return (result, pos)
            }
            shift += 7
        }
        return nil
    }
}
