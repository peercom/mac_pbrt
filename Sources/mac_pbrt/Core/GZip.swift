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
    var closed = false
    defer { if !closed { gzclose(file) } }

    let chunkSize = 64 * 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
    defer { buffer.deallocate() }

    // Spool to a mapped temporary file rather than retaining the complete
    // decompressed input alongside the parsed scene. The mapping remains valid
    // after unlink; neither the lexer nor the PLY reader needs another copy.
    let temporaryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("rayloom-inflate-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: temporaryURL.path, contents: nil) else {
        throw GZipError.openFailed(path: temporaryURL.path)
    }
    defer { try? FileManager.default.removeItem(at: temporaryURL) }
    let output = try FileHandle(forWritingTo: temporaryURL)
    defer { try? output.close() }
    while true {
        let bytesRead = gzread(file, buffer, UInt32(chunkSize))
        if bytesRead > 0 {
            try output.write(contentsOf: Data(bytesNoCopy: buffer, count: Int(bytesRead), deallocator: .none))
            continue
        }
        var errorNumber: Int32 = 0
        let errorPtr = gzerror(file, &errorNumber)
        if bytesRead == 0 && gzeof(file) != 0 && errorNumber == Z_OK {
            let status = gzclose(file)
            closed = true
            guard status == Z_OK else {
                throw GZipError.readFailed(path: url.path, message: "Invalid gzip stream (zlib \(status))")
            }
            return try Data(contentsOf: temporaryURL, options: .alwaysMapped)
        }
        let message = errorPtr.map { String(cString: $0) } ?? "Unknown error"
        throw GZipError.readFailed(path: url.path, message: message)
    }
}
