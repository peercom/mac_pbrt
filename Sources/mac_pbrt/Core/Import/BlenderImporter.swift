import Foundation
import os.log

public enum BlenderImportError: Error, LocalizedError {
    case blenderNotFound
    case exportScriptNotFound
    case executionFailed(String)
    case outputNotFound
    
    public var errorDescription: String? {
        switch self {
        case .blenderNotFound:
            return "Blender executable could not be found. Set BLENDER_PATH or install Blender in /Applications."
        case .exportScriptNotFound:
            return "mac_pbrt_export.py could not be found in the app bundle, SwiftPM resources, or source tree."
        case .executionFailed(let msg):
            return "Blender headless execution failed: \(msg)"
        case .outputNotFound:
            return "Blender export completed but the expected scene.pbrt output was missing."
        }
    }
}

public actor BlenderImporter {
    public static let shared = BlenderImporter()
    
    /// Executes Blender headlessly to export a given `.blend` file into a `.pbrt` file.
    /// Returns the URL to the generated `scene.pbrt` file residing in a temporary directory.
    public func importScene(from blendURL: URL, progressUpdate: @escaping (String) -> Void = { _ in }) async throws -> URL {
        let manager = FileManager.default
        
        guard let blenderExecutableURL = Self.resolveBlenderExecutableURL() else {
            throw BlenderImportError.blenderNotFound
        }
        
        guard let scriptURL = Self.resolveExportScriptURL() else {
            throw BlenderImportError.exportScriptNotFound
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
        let output = ProcessOutputCollector()
        outHandle.readabilityHandler = { fh in
            let data = fh.availableData
            guard !data.isEmpty else { return }
            output.append(data)
            if let str = String(data: data, encoding: .utf8), !str.isEmpty {
                os_log("Blender Export: %{public}@", log: .default, type: .debug, str)
            }
        }
        
        progressUpdate("Starting Blender headless execution...")
        
        try process.run()
        process.waitUntilExit()
        outHandle.readabilityHandler = nil
        output.append(outHandle.readDataToEndOfFile())
        
        if process.terminationStatus != 0 {
            let outputString = output.stringValue()
            throw BlenderImportError.executionFailed("Blender exited with status \(process.terminationStatus). Output: \(outputString)")
        }
        
        let pbrtURL = tempDir.appendingPathComponent("scene.pbrt")
        if !manager.fileExists(atPath: pbrtURL.path) {
            throw BlenderImportError.outputNotFound
        }
        
        progressUpdate("Blender export complete.")
        
        return pbrtURL
    }

    private static func resolveBlenderExecutableURL() -> URL? {
        let manager = FileManager.default
        let environment = ProcessInfo.processInfo.environment

        if let explicitPath = environment["BLENDER_PATH"], manager.isExecutableFile(atPath: explicitPath) {
            return URL(fileURLWithPath: explicitPath)
        }

        let candidates = [
            "/Applications/Blender.app/Contents/MacOS/Blender",
            "/opt/homebrew/bin/blender",
            "/usr/local/bin/blender"
        ]
        for path in candidates where manager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        return executableFromPath(named: "blender")
    }

    private static func executableFromPath(named name: String) -> URL? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["which", name]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let path = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path)
        else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    private static func resolveExportScriptURL() -> URL? {
        let manager = FileManager.default

        if let bundled = Bundle.main.url(forResource: "mac_pbrt_export", withExtension: "py") {
            return bundled
        }

        #if SWIFT_PACKAGE
        if let packaged = Bundle.module.url(forResource: "mac_pbrt_export", withExtension: "py") {
            return packaged
        }
        #endif

        let cwd = URL(fileURLWithPath: manager.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("Sources/mac_pbrt/Resources/mac_pbrt_export.py"),
            cwd.deletingLastPathComponent().appendingPathComponent("Sources/mac_pbrt/Resources/mac_pbrt_export.py")
        ]

        for url in candidates where manager.fileExists(atPath: url.path) {
            return url
        }

        return nil
    }
}

private final class ProcessOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ newData: Data) {
        guard !newData.isEmpty else { return }
        lock.lock()
        data.append(newData)
        lock.unlock()
    }

    func stringValue() -> String {
        lock.lock()
        let captured = data
        lock.unlock()
        return String(data: captured, encoding: .utf8) ?? "Unknown error"
    }
}
