import Compression
import Foundation

/// Minimal pure-Swift ZIP reader supporting Stored (0) and Raw Deflate (8) entries
/// with IEEE 802.3 CRC-32 validation. Uses byte-shift decoding exclusively (never
/// unaligned pointer loads).
public final class ZipArchiveReader {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let compressionMethod: UInt16
        public let expectedCRC32: UInt32
        public let compressedSize: UInt32
        public let uncompressedSize: UInt32
        public let localHeaderOffset: UInt32
    }

    private static let eocdSignature: UInt32 = 0x0605_4b50
    private static let centralDirSignature: UInt32 = 0x0201_4b50
    private static let localHeaderSignature: UInt32 = 0x0403_4b50
    private static let maxUncompressedBytes = 64 * 1024 * 1024

    private let bytes: [UInt8]
    public let entries: [Entry]

    public convenience init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    public init(data: Data) throws {
        let array = [UInt8](data)
        self.bytes = array
        self.entries = try Self.parseCentralDirectory(bytes: array)
    }

    public var entryNames: [String] {
        entries.map(\.name)
    }

    public func testArchive() throws {
        for entry in entries {
            _ = try readEntry(entry)
        }
    }

    public func readEntry(named name: String) throws -> Data {
        guard let entry = entries.first(where: { $0.name == name }) else {
            throw ApkInspectionError("ZIP entry not found: \(name)")
        }
        return try readEntry(entry)
    }

    public func readEntry(_ entry: Entry) throws -> Data {
        let offset = Int(entry.localHeaderOffset)
        guard offset >= 0, offset + 30 <= bytes.count else {
            throw ApkInspectionError("ZIP local header offset out of bounds for \(entry.name)")
        }
        guard Self.readUInt32LE(bytes, at: offset) == Self.localHeaderSignature else {
            throw ApkInspectionError("Invalid ZIP local file header signature for \(entry.name)")
        }

        let nameLength = Int(Self.readUInt16LE(bytes, at: offset + 26))
        let extraLength = Int(Self.readUInt16LE(bytes, at: offset + 28))
        let dataStart = offset + 30 + nameLength + extraLength
        let compressedCount = Int(entry.compressedSize)
        guard dataStart >= 0, dataStart + compressedCount <= bytes.count else {
            throw ApkInspectionError("ZIP entry data truncated for \(entry.name)")
        }
        guard Int(entry.uncompressedSize) <= Self.maxUncompressedBytes else {
            throw ApkInspectionError("ZIP entry exceeds maximum allowed size: \(entry.name)")
        }

        let compressedSlice = Array(bytes[dataStart..<(dataStart + compressedCount)])
        let output: Data

        switch entry.compressionMethod {
        case 0:
            guard compressedCount == Int(entry.uncompressedSize) else {
                throw ApkInspectionError("Stored ZIP entry size mismatch for \(entry.name)")
            }
            output = Data(compressedSlice)
        case 8:
            output = try Self.inflateRawDeflate(compressedSlice, expectedSize: Int(entry.uncompressedSize))
        default:
            throw ApkInspectionError("Unsupported ZIP compression method \(entry.compressionMethod) for \(entry.name)")
        }

        let actualCRC = Self.crc32(output)
        if actualCRC != entry.expectedCRC32 {
            throw ApkInspectionError(
                String(
                    format: "CRC-32 mismatch for %@ (expected %08x, got %08x)",
                    entry.name, entry.expectedCRC32, actualCRC
                )
            )
        }
        return output
    }

    private static func parseCentralDirectory(bytes: [UInt8]) throws -> [Entry] {
        guard bytes.count >= 22 else {
            throw ApkInspectionError("Invalid ZIP archive: file too small")
        }
        let maxCommentLength = 65_535
        let searchStart = max(0, bytes.count - 22 - maxCommentLength)
        var eocdOffset: Int?
        var idx = bytes.count - 22
        while idx >= searchStart {
            if readUInt32LE(bytes, at: idx) == eocdSignature {
                eocdOffset = idx
                break
            }
            if idx == searchStart { break }
            idx -= 1
        }
        guard let eocd = eocdOffset else {
            throw ApkInspectionError("Invalid ZIP archive: end-of-central-directory not found")
        }

        let entryCount = Int(readUInt16LE(bytes, at: eocd + 10))
        let cdOffset = Int(readUInt32LE(bytes, at: eocd + 16))
        guard cdOffset >= 0, cdOffset <= bytes.count else {
            throw ApkInspectionError("Invalid ZIP archive: central directory offset out of bounds")
        }

        var cursor = cdOffset
        var parsed: [Entry] = []
        parsed.reserveCapacity(entryCount)

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count else {
                throw ApkInspectionError("Invalid ZIP archive: truncated central directory header")
            }
            guard readUInt32LE(bytes, at: cursor) == centralDirSignature else {
                throw ApkInspectionError("Invalid ZIP archive: bad central directory signature")
            }
            let method = readUInt16LE(bytes, at: cursor + 10)
            let crc = readUInt32LE(bytes, at: cursor + 16)
            let compressedSize = readUInt32LE(bytes, at: cursor + 20)
            let uncompressedSize = readUInt32LE(bytes, at: cursor + 24)
            let nameLen = Int(readUInt16LE(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16LE(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16LE(bytes, at: cursor + 32))
            let localOffset = readUInt32LE(bytes, at: cursor + 42)

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else {
                throw ApkInspectionError("Invalid ZIP archive: truncated entry filename")
            }
            guard let name = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8) else {
                throw ApkInspectionError("Invalid ZIP archive: non-UTF-8 entry filename")
            }

            parsed.append(Entry(
                name: name,
                compressionMethod: method,
                expectedCRC32: crc,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset
            ))

            cursor = nameEnd + extraLen + commentLen
        }
        return parsed
    }

    private static func inflateRawDeflate(_ compressed: [UInt8], expectedSize: Int) throws -> Data {
        if expectedSize == 0 {
            return Data()
        }
        let capacity = min(max(expectedSize, 1), maxUncompressedBytes)
        var destination = [UInt8](repeating: 0, count: capacity)
        let decodedCount = compressed.withUnsafeBufferPointer { srcPtr -> Int in
            destination.withUnsafeMutableBufferPointer { dstPtr -> Int in
                guard let srcBase = srcPtr.baseAddress, let dstBase = dstPtr.baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dstBase,
                    capacity,
                    srcBase,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedSize else {
            throw ApkInspectionError("ZIP deflate decompression failed (expected \(expectedSize) bytes, got \(decodedCount))")
        }
        return Data(destination.prefix(decodedCount))
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var c = UInt32(index)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
