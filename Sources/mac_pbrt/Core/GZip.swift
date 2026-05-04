import Foundation
import zlib

enum GZipError: LocalizedError {
    case openFailed(path: String)
    case readFailed(path: String, message: String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let path):
            return "Could not open gzip file: \(path)"
        case .readFailed(let path, let message):
            return "Failed to read gzip file \(path): \(message)"
        }
    }
}

func loadDataFromPossiblyGzippedFile(_ url: URL) throws -> Data {
    guard url.pathExtension.lowercased() == "gz" else {
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
    return try decompressGZipFile(at: url)
}

func decompressGZipFile(at url: URL) throws -> Data {
    guard let file = gzopen(url.path, "rb") else {
        throw GZipError.openFailed(path: url.path)
    }
    defer { gzclose(file) }

    let chunkSize = 64 * 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
    defer { buffer.deallocate() }

    var output = Data()
    while true {
        let bytesRead = gzread(file, buffer, UInt32(chunkSize))
        if bytesRead > 0 {
            output.append(buffer, count: Int(bytesRead))
            continue
        }
        if bytesRead == 0 {
            if gzeof(file) != 0 {
                return output
            }
            var errorNumber: Int32 = 0
            let errorPtr = gzerror(file, &errorNumber)
            let message = errorPtr.map { String(cString: $0) } ?? "Unknown error"
            throw GZipError.readFailed(path: url.path, message: message)
        }

        var errorNumber: Int32 = 0
        let errorPtr = gzerror(file, &errorNumber)
        let message = errorPtr.map { String(cString: $0) } ?? "Unknown error"
        throw GZipError.readFailed(path: url.path, message: message)
    }
}
