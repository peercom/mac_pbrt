import RayLoom_ArchitectKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let rayLoomArchitectProject = UTType(exportedAs: "com.rayloom.architect.project")
}

struct ArchitecturalProjectDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.rayLoomArchitectProject] }
    static var writableContentTypes: [UTType] { [.rayLoomArchitectProject] }

    var package: ArchitecturalProjectPackage

    init(package: ArchitecturalProjectPackage = ArchitecturalProjectPackage()) {
        self.package = package
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents {
            self.package = try ArchitecturalProjectPackage.decode(from: data)
            return
        }

        guard let manifest = configuration.file.fileWrappers?[ArchitecturalProjectPackage.projectFileName],
              let data = manifest.regularFileContents else {
            throw ArchitecturalProjectPackageError.missingProjectManifest
        }

        self.package = try ArchitecturalProjectPackage.decode(from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let manifest = FileWrapper(regularFileWithContents: try package.encodedData())
        manifest.preferredFilename = ArchitecturalProjectPackage.projectFileName
        return FileWrapper(directoryWithFileWrappers: [
            ArchitecturalProjectPackage.projectFileName: manifest
        ])
    }
}
