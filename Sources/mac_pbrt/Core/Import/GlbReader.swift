import Foundation

public struct GlbContent: Sendable {
    public let jsonData: Data
    public let binChunk: Data?
}

public enum GlbReaderError: LocalizedError {
    case invalidHeader
    case unsupportedVersion(UInt32)
    case malformedChunk
    case missingJSONChunk

    public var errorDescription: String? {
        switch self {
        case .invalidHeader: return "Invalid GLB header"
        case .unsupportedVersion(let version): return "Unsupported GLB version: \(version)"
        case .malformedChunk: return "Malformed GLB chunk"
        case .missingJSONChunk: return "Missing JSON chunk in GLB"
        }
    }
}

public enum GlbReader {
    private static let magic: UInt32 = 0x46546C67 // glTF
    private static let jsonChunkType: UInt32 = 0x4E4F534A // JSON
    private static let binChunkType: UInt32 = 0x004E4942 // BIN\0

    public static func read(url: URL) throws -> GlbContent {
        let data = try Data(contentsOf: url)
        return try read(data: data)
    }

    public static func read(data: Data) throws -> GlbContent {
        guard data.count >= 12 else { throw GlbReaderError.invalidHeader }

        let magic = readUInt32LE(data: data, offset: 0)
        let version = readUInt32LE(data: data, offset: 4)
        let length = readUInt32LE(data: data, offset: 8)

        guard magic == self.magic, length == data.count else {
            throw GlbReaderError.invalidHeader
        }
        guard version == 2 else {
            throw GlbReaderError.unsupportedVersion(version)
        }

        var cursor = 12
        var jsonChunk: Data?
        var binChunk: Data?

        while cursor + 8 <= data.count {
            let chunkLength = Int(readUInt32LE(data: data, offset: cursor))
            let chunkType = readUInt32LE(data: data, offset: cursor + 4)
            cursor += 8

            guard chunkLength >= 0,
                  cursor + chunkLength <= data.count else {
                throw GlbReaderError.malformedChunk
            }

            let chunkData = data.subdata(in: cursor..<(cursor + chunkLength))
            cursor += chunkLength

            if chunkType == jsonChunkType {
                jsonChunk = chunkData
            } else if chunkType == binChunkType {
                binChunk = chunkData
            }
        }

        guard let jsonChunk else {
            throw GlbReaderError.missingJSONChunk
        }

        return GlbContent(jsonData: jsonChunk, binChunk: binChunk)
    }

    private static func readUInt32LE(data: Data, offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            let ptr = raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            return UInt32(ptr[0]) | (UInt32(ptr[1]) << 8) | (UInt32(ptr[2]) << 16) | (UInt32(ptr[3]) << 24)
        }
    }
}
