import Foundation
import os.log

public enum BlenderImportError: Error, LocalizedError {
    case blenderNotFound
    case executionFailed(String)
    case outputNotFound
    
    public var errorDescription: String? {
        switch self {
        case .blenderNotFound:
            return "Blender executable could not be found at the specified path."
        case .executionFailed(let msg):
            return "Blender headless execution failed: \(msg)"
        case .outputNotFound:
            return "Blender export completed but the expected scene.pbrt output was missing."
        }
    }
}

public actor BlenderImporter {
    public static let shared = BlenderImporter()
    
    // User configurable path
    public let blenderExecutableURL: URL = URL(fileURLWithPath: "/Applications/Blender.app/Contents/MacOS/Blender")
    
    /// Executes Blender headlessly to export a given `.blend` file into a `.pbrt` file.
    /// Returns the URL to the generated `scene.pbrt` file residing in a temporary directory.
    public func importScene(from blendURL: URL, progressUpdate: @escaping (String) -> Void = { _ in }) async throws -> URL {
        let manager = FileManager.default
        
        guard manager.fileExists(atPath: blenderExecutableURL.path) else {
            throw BlenderImportError.blenderNotFound
        }
        
        // Locate python script in bundle or return generic error
        guard let scriptURL = Bundle.main.url(forResource: "mac_pbrt_export", withExtension: "py") else {
            throw BlenderImportError.executionFailed("mac_pbrt_export.py not found in app bundle.")
        }
        
        let tempDir = manager.temporaryDirectory.appendingPathComponent("blender_import_\(UUID().uuidString)")
        try manager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        
        let process = Process()
        process.executableURL = blenderExecutableURL
        process.arguments = [
            "-b", blendURL.path,
            "-P", scriptURL.path,
            "--",
            "--outdir", tempDir.path
        ]
        
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        
        let outHandle = pipe.fileHandleForReading
        outHandle.readabilityHandler = { fh in
            if let data = try? fh.readToEnd(), let str = String(data: data, encoding: .utf8), !str.isEmpty {
                os_log("Blender Export: %{public}@", log: .default, type: .debug, str)
            }
        }
        
        progressUpdate("Starting Blender headless execution...")
        
        try process.run()
        process.waitUntilExit()
        outHandle.readabilityHandler = nil
        
        if process.terminationStatus != 0 {
            let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            let outputString = String(data: outputData, encoding: .utf8) ?? "Unknown error"
            throw BlenderImportError.executionFailed("Blender exited with status \(process.terminationStatus). Output: \(outputString)")
        }
        
        let pbrtURL = tempDir.appendingPathComponent("scene.pbrt")
        if !manager.fileExists(atPath: pbrtURL.path) {
            throw BlenderImportError.outputNotFound
        }
        
        progressUpdate("Blender export complete.")
        
        return pbrtURL
    }
}
