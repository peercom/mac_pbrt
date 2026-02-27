import Foundation

public enum GlbReaderError: LocalizedError {
    case unreadableFile
    case invalidHeader
    case unsupportedVersion(UInt32)
    case missingJSONChunk
    case malformedChunk

    public var errorDescription: String? {
        switch self {
        case .unreadableFile: return "Unable to read GLB file"
        case .invalidHeader: return "Invalid GLB header"
        case .unsupportedVersion(let v): return "Unsupported GLB version \(v)"
        case .missingJSONChunk: return "GLB file is missing JSON chunk"
        case .malformedChunk: return "GLB file has malformed chunk data"
        }
    }
}

public struct GlbFile: Sendable {
    public let jsonData: Data
    public let binChunk: Data?
}

public enum GlbReader {
    private static let headerLength = 12
    private static let chunkHeaderLength = 8

    private static let magic: UInt32 = 0x46546C67 // glTF
    private static let chunkJSON: UInt32 = 0x4E4F534A // JSON
    private static let chunkBIN: UInt32 = 0x004E4942 // BIN\0

    public static func read(url: URL) throws -> GlbFile {
        guard let data = try? Data(contentsOf: url) else {
            throw GlbReaderError.unreadableFile
        }
        return try read(data: data)
    }

    public static func read(data: Data) throws -> GlbFile {
        guard data.count >= headerLength else {
            throw GlbReaderError.invalidHeader
        }

        let magicValue = try readU32(data, at: 0)
        let version = try readU32(data, at: 4)
        let totalLength = try readU32(data, at: 8)

        guard magicValue == magic else {
            throw GlbReaderError.invalidHeader
        }
        guard version == 2 else {
            throw GlbReaderError.unsupportedVersion(version)
        }
        guard Int(totalLength) <= data.count else {
            throw GlbReaderError.invalidHeader
        }

        var offset = headerLength
        var jsonData: Data?
        var binData: Data?

        while offset + chunkHeaderLength <= Int(totalLength) {
            let chunkLength = Int(try readU32(data, at: offset))
            let chunkType = try readU32(data, at: offset + 4)
            offset += chunkHeaderLength

            guard offset + chunkLength <= Int(totalLength) else {
                throw GlbReaderError.malformedChunk
            }

            let chunk = data.subdata(in: offset..<(offset + chunkLength))
            if chunkType == chunkJSON {
                jsonData = chunk
            } else if chunkType == chunkBIN {
                binData = chunk
            }

            offset += chunkLength
        }

        guard let finalJSON = jsonData else {
            throw GlbReaderError.missingJSONChunk
        }

        return GlbFile(jsonData: finalJSON, binChunk: binData)
    }

    private static func readU32(_ data: Data, at offset: Int) throws -> UInt32 {
        guard offset + 4 <= data.count else {
            throw GlbReaderError.malformedChunk
        }
        return data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: offset)
            return UInt32(littleEndian: base.assumingMemoryBound(to: UInt32.self).pointee)
        }
    }
}
