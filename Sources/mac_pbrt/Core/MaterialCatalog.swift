import Foundation

public enum MeasuredMaterialVariant: String, Codable, Sendable {
    case spectral
    case rgb
}

public struct RGLMaterialCatalog: Codable, Sendable {
    public let schemaVersion: Int
    public let catalog: String
    public let name: String
    public let source: String
    public let generatedAt: String
    public let license: String
    public let materials: [RGLMaterialEntry]
}

public struct RGLMaterialEntry: Codable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let tags: [String]
    public let isotropic: Bool
    public let anisotropic: Bool
    public let license: String
    public let sourcePage: String
    public let variants: RGLMaterialVariants
    public let rawData: RGLMaterialDownload?
    public let previews: [String]
    public let diagnostics: RGLMaterialDiagnostics?
    public let measurement: [String: String]

    public func download(for variant: MeasuredMaterialVariant) -> RGLMaterialDownload? {
        switch variant {
        case .spectral:
            return variants.spectral
        case .rgb:
            return variants.rgb
        }
    }
}

public struct RGLMaterialVariants: Codable, Sendable {
    public let spectral: RGLMaterialDownload?
    public let rgb: RGLMaterialDownload?
}

public struct RGLMaterialDownload: Codable, Sendable {
    public let url: String?
    public let sizeText: String?
}

public struct RGLMaterialDiagnostics: Codable, Sendable {
    public let slicesRaw: String?
    public let slicesFilled: String?
    public let parameterization: String?
    public let ndf: String?
    public let angles: String?
}

public enum MaterialCatalogError: LocalizedError {
    case bundledCatalogMissing(String)
    case invalidCatalog(String)
    case materialNotFound(String)
    case variantUnavailable(materialID: String, variant: MeasuredMaterialVariant)
    case invalidDownloadURL(String)
    case downloadFailed(String)
    case bsdfLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .bundledCatalogMissing(let name):
            return "Bundled material catalog is missing: \(name)"
        case .invalidCatalog(let name):
            return "Material catalog could not be decoded: \(name)"
        case .materialNotFound(let id):
            return "Measured material not found in catalog: \(id)"
        case .variantUnavailable(let materialID, let variant):
            return "Measured material \(materialID) does not provide a \(variant.rawValue) variant."
        case .invalidDownloadURL(let url):
            return "Invalid measured material download URL: \(url)"
        case .downloadFailed(let message):
            return "Measured material download failed: \(message)"
        case .bsdfLoadFailed(let path):
            return "Measured material file could not be loaded: \(path)"
        }
    }
}

public final class RGLMaterialCatalogStore: @unchecked Sendable {
    public static let shared = RGLMaterialCatalogStore()

    private let lock = NSLock()
    private var cachedCatalog: RGLMaterialCatalog?
    private var cachedByID: [String: RGLMaterialEntry] = [:]
    private var cachedByName: [String: RGLMaterialEntry] = [:]

    public init() {}

    public func catalog() throws -> RGLMaterialCatalog {
        lock.lock()
        if let cachedCatalog {
            lock.unlock()
            return cachedCatalog
        }
        lock.unlock()

        guard let url = Bundle.module.url(
            forResource: "rgl-materials",
            withExtension: "json",
            subdirectory: "MaterialCatalogs"
        ) ?? Bundle.module.url(forResource: "rgl-materials", withExtension: "json") else {
            throw MaterialCatalogError.bundledCatalogMissing("rgl-materials.json")
        }

        let data = try Data(contentsOf: url)
        let decoded: RGLMaterialCatalog
        do {
            decoded = try JSONDecoder().decode(RGLMaterialCatalog.self, from: data)
        } catch {
            throw MaterialCatalogError.invalidCatalog("rgl-materials.json")
        }

        var byID: [String: RGLMaterialEntry] = [:]
        var byName: [String: RGLMaterialEntry] = [:]
        for material in decoded.materials {
            byID[material.id.lowercased()] = material
            byName[material.name.lowercased()] = material
        }

        lock.lock()
        cachedCatalog = decoded
        cachedByID = byID
        cachedByName = byName
        lock.unlock()

        return decoded
    }

    public func material(idOrName: String) throws -> RGLMaterialEntry {
        _ = try catalog()
        let normalized = idOrName.lowercased()

        lock.lock()
        let result = cachedByID[normalized]
            ?? cachedByName[normalized]
            ?? cachedByID["rgl/\(normalized)"]
        lock.unlock()

        guard let result else {
            throw MaterialCatalogError.materialNotFound(idOrName)
        }
        return result
    }
}

public struct MeasuredMaterialReference: Sendable {
    public var catalog: String
    public var id: String
    public var variant: MeasuredMaterialVariant
    public var localPath: String?
    public var remoteURL: String?
    public var downloadIfNeeded: Bool

    public init(catalog: String = "rgl",
                id: String,
                variant: MeasuredMaterialVariant = .spectral,
                localPath: String? = nil,
                remoteURL: String? = nil,
                downloadIfNeeded: Bool = true) {
        self.catalog = catalog
        self.id = id
        self.variant = variant
        self.localPath = localPath
        self.remoteURL = remoteURL
        self.downloadIfNeeded = downloadIfNeeded
    }
}

public final class MeasuredMaterialResolver: @unchecked Sendable {
    public static let shared = MeasuredMaterialResolver()

    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func material(for reference: MeasuredMaterialReference) throws -> MeasuredMaterial {
        let path = try resolveFilePath(for: reference)
        guard let data = BSDFLoader.load(path: path) else {
            throw MaterialCatalogError.bsdfLoadFailed(path)
        }
        return MeasuredMaterial(filename: path, brdfData: data)
    }

    public func resolveFilePath(for reference: MeasuredMaterialReference) throws -> String {
        if let localPath = reference.localPath, fileManager.fileExists(atPath: localPath) {
            return localPath
        }

        let catalogName = reference.catalog.lowercased()
        if catalogName == "rgl" {
            let entry = try RGLMaterialCatalogStore.shared.material(idOrName: reference.id)
            guard let download = entry.download(for: reference.variant), let urlString = download.url else {
                throw MaterialCatalogError.variantUnavailable(materialID: reference.id, variant: reference.variant)
            }
            return try cachedOrDownloadedPath(
                catalog: "rgl",
                materialName: entry.name,
                variant: reference.variant,
                urlString: urlString,
                downloadIfNeeded: reference.downloadIfNeeded
            )
        }

        if let remoteURL = reference.remoteURL {
            return try cachedOrDownloadedPath(
                catalog: catalogName,
                materialName: reference.id,
                variant: reference.variant,
                urlString: remoteURL,
                downloadIfNeeded: reference.downloadIfNeeded
            )
        }

        throw MaterialCatalogError.materialNotFound("\(reference.catalog)/\(reference.id)")
    }

    private func cachedOrDownloadedPath(catalog: String,
                                        materialName: String,
                                        variant: MeasuredMaterialVariant,
                                        urlString: String,
                                        downloadIfNeeded: Bool) throws -> String {
        guard let url = URL(string: urlString) else {
            throw MaterialCatalogError.invalidDownloadURL(urlString)
        }

        let filename = url.lastPathComponent.isEmpty
            ? "\(materialName)_\(variant.rawValue).bsdf"
            : url.lastPathComponent
        let directory = try cacheDirectory(catalog: catalog, materialName: materialName)
        let destination = directory.appendingPathComponent(filename)

        if fileManager.fileExists(atPath: destination.path) {
            return destination.path
        }
        guard downloadIfNeeded else {
            throw MaterialCatalogError.downloadFailed("File is not cached and automatic download is disabled: \(filename)")
        }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        DiagnosticsLogger().log("[Measured] Downloading \(materialName) \(variant.rawValue) from \(urlString)")
        do {
            let data = try Data(contentsOf: url)
            try data.write(to: destination, options: .atomic)
        } catch {
            throw MaterialCatalogError.downloadFailed(error.localizedDescription)
        }

        return destination.path
    }

    private func cacheDirectory(catalog: String, materialName: String) throws -> URL {
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let safeMaterialName = materialName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return appSupport
            .appendingPathComponent("Rayloom", isDirectory: true)
            .appendingPathComponent("Materials", isDirectory: true)
            .appendingPathComponent(catalog, isDirectory: true)
            .appendingPathComponent(safeMaterialName, isDirectory: true)
    }
}
