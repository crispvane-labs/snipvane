import Foundation

public enum AppleTriggerBoundary: UInt8, Sendable, Codable, Equatable {
    case immediate = 0
    case wordBoundary = 1
    case delimiter = 2
}

public enum AppleCaseMode: UInt8, Sendable, Codable, Equatable {
    case exact = 0
    case caseInsensitive = 1
    case propagateCase = 2
}

public struct CompactIndexEntry: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var trigger: String
    public var replacement: String
    public var boundary: AppleTriggerBoundary
    public var caseMode: AppleCaseMode
    public var appExclusions: [String]

    public init(
        id: UUID = UUID(),
        trigger: String,
        replacement: String,
        boundary: AppleTriggerBoundary = .wordBoundary,
        caseMode: AppleCaseMode = .exact,
        appExclusions: [String] = []
    ) {
        self.id = id
        self.trigger = trigger
        self.replacement = replacement
        self.boundary = boundary
        self.caseMode = caseMode
        self.appExclusions = appExclusions
    }
}

public enum CompactIndexError: Error, Sendable, Equatable {
    case truncatedHeader
    case invalidMagic
    case unsupportedVersion(UInt16)
    case invalidBoundaryByte(UInt8)
    case invalidCaseModeByte(UInt8)
    case unexpectedEndOfFile
    case invalidUtf8String
    case unreasonableCount
}

/// Binary codec 100% wire-compatible with Rust `core/storage/src/compact_index.rs` (`TXPX` v1).
public enum CompactIndexCodec {
    public static let magic: [UInt8] = [0x54, 0x58, 0x50, 0x58] // "TXPX"
    public static let version: UInt16 = 1

    public static func encode(_ entries: [CompactIndexEntry]) -> Data {
        var out = Data(capacity: 16 + entries.count * 64)
        out.append(contentsOf: magic)
        appendUInt16LE(&out, version)
        appendUInt32LE(&out, UInt32(entries.count))

        for entry in entries {
            var rawUuid = entry.id.uuid
            withUnsafeBytes(of: &rawUuid) { out.append(contentsOf: $0) }
            out.append(entry.boundary.rawValue)
            out.append(entry.caseMode.rawValue)
            appendLengthPrefixedUtf8(&out, entry.trigger)
            appendLengthPrefixedUtf8(&out, entry.replacement)
            appendUInt32LE(&out, UInt32(entry.appExclusions.count))
            for app in entry.appExclusions {
                appendLengthPrefixedUtf8(&out, app)
            }
        }
        return out
    }

    public static func decode(_ input: Data) throws -> [CompactIndexEntry] {
        // A slice keeps the indices of the buffer it was cut from, while everything below counts from zero.
        let data = input.startIndex == 0 ? input : Data(input)
        var cursor = 0
        guard data.count >= 10 else {
            throw CompactIndexError.truncatedHeader
        }
        guard Array(data.prefix(4)) == magic else {
            throw CompactIndexError.invalidMagic
        }
        cursor += 4

        let fileVersion = try readUInt16LE(data, &cursor)
        guard fileVersion == version else {
            throw CompactIndexError.unsupportedVersion(fileVersion)
        }

        let rawCount = try readUInt32LE(data, &cursor)
        guard rawCount <= 200_000 else {
            throw CompactIndexError.unreasonableCount
        }
        let count = Int(rawCount)
        var entries: [CompactIndexEntry] = []
        entries.reserveCapacity(min(count, 1024))

        for _ in 0..<count {
            let uuidBytes = try readBytes(data, &cursor, count: 16)
            let uuid = uuidBytes.withUnsafeBytes { raw -> UUID in
                let tuple = raw.load(as: uuid_t.self)
                return UUID(uuid: tuple)
            }

            let boundaryRaw = try readUInt8(data, &cursor)
            guard let boundary = AppleTriggerBoundary(rawValue: boundaryRaw) else {
                throw CompactIndexError.invalidBoundaryByte(boundaryRaw)
            }

            let caseRaw = try readUInt8(data, &cursor)
            guard let caseMode = AppleCaseMode(rawValue: caseRaw) else {
                throw CompactIndexError.invalidCaseModeByte(caseRaw)
            }

            let trigger = try readLengthPrefixedUtf8(data, &cursor)
            let replacement = try readLengthPrefixedUtf8(data, &cursor)

            let exclCountRaw = try readUInt32LE(data, &cursor)
            guard exclCountRaw <= 4096 else {
                throw CompactIndexError.unreasonableCount
            }
            var exclusions: [String] = []
            exclusions.reserveCapacity(Int(min(exclCountRaw, 32)))
            for _ in 0..<Int(exclCountRaw) {
                exclusions.append(try readLengthPrefixedUtf8(data, &cursor))
            }

            entries.append(
                CompactIndexEntry(
                    id: uuid,
                    trigger: trigger,
                    replacement: replacement,
                    boundary: boundary,
                    caseMode: caseMode,
                    appExclusions: exclusions
                )
            )
        }

        return entries
    }

    private static func appendUInt16LE(_ data: inout Data, _ val: UInt16) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ data: inout Data, _ val: UInt32) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLengthPrefixedUtf8(_ data: inout Data, _ str: String) {
        let utf8 = Data(str.utf8)
        appendUInt32LE(&data, UInt32(utf8.count))
        data.append(utf8)
    }

    private static func readBytes(_ data: Data, _ cursor: inout Int, count: Int) throws -> Data {
        guard count >= 0, data.count - cursor >= count else {
            throw CompactIndexError.unexpectedEndOfFile
        }
        let slice = data.subdata(in: cursor..<(cursor + count))
        cursor += count
        return slice
    }

    private static func readUInt8(_ data: Data, _ cursor: inout Int) throws -> UInt8 {
        let bytes = try readBytes(data, &cursor, count: 1)
        return bytes[0]
    }

    private static func readUInt16LE(_ data: Data, _ cursor: inout Int) throws -> UInt16 {
        let bytes = try readBytes(data, &cursor, count: 2)
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, _ cursor: inout Int) throws -> UInt32 {
        let bytes = try readBytes(data, &cursor, count: 4)
        return UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
    }

    private static func readLengthPrefixedUtf8(_ data: Data, _ cursor: inout Int) throws -> String {
        let byteLen = Int(try readUInt32LE(data, &cursor))
        let slice = try readBytes(data, &cursor, count: byteLen)
        // `String(data:encoding:)` would drop a leading byte order mark. This repairs invalid bytes instead of failing,
        // so the result has to match the input.
        let decoded = String(decoding: slice, as: UTF8.self)
        guard decoded.utf8.elementsEqual(slice) else {
            throw CompactIndexError.invalidUtf8String
        }
        return decoded
    }
}
