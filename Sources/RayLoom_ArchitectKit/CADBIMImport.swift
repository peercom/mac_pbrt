import Foundation

public enum ArchitecturalImportFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case obj = "OBJ"
    case gltf = "glTF"
    case usd = "USD/USDZ"
    case fbx = "FBX"
    case blender = "Blender"
    case ifcFuture = "IFC Future"

    public var id: String { rawValue }
}

public enum ImportCleanupAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case detectUnits = "Detect Units"
    case repairNormals = "Repair Normals"
    case mergeDuplicateMaterials = "Merge Duplicate Materials"
    case instanceRepeatedGeometry = "Instance Repeated Geometry"
    case removeHiddenObjects = "Remove Hidden Objects"
    case detectGlass = "Detect Glass"
    case organizeLayers = "Organize Layers"
    case normalizeToMeters = "Normalize To Meters"

    public var id: String { rawValue }
}

public struct CADBIMImportCleanupPolicy: Codable, Equatable, Sendable {
    public var preferredUnit: ArchitecturalUnit
    public var enabledActions: Set<ImportCleanupAction>
    public var mergeMaterialNameSimilarity: Double
    public var instanceGeometryToleranceMeters: Double
    public var glassNameHints: [String]
    public var hiddenLayerNameHints: [String]

    public init(preferredUnit: ArchitecturalUnit = .meters,
                enabledActions: Set<ImportCleanupAction> = Set(CADBIMImportCleanupPolicy.defaultActions),
                mergeMaterialNameSimilarity: Double = 0.92,
                instanceGeometryToleranceMeters: Double = 0.001,
                glassNameHints: [String] = ["glass", "glazing", "window", "low iron", "laminated"],
                hiddenLayerNameHints: [String] = ["hidden", "off", "construction", "reference"]) {
        self.preferredUnit = preferredUnit
        self.enabledActions = enabledActions
        self.mergeMaterialNameSimilarity = max(0, min(1, mergeMaterialNameSimilarity))
        self.instanceGeometryToleranceMeters = max(0, instanceGeometryToleranceMeters)
        self.glassNameHints = glassNameHints
        self.hiddenLayerNameHints = hiddenLayerNameHints
    }

    public static let defaultActions: [ImportCleanupAction] = [
        .detectUnits,
        .repairNormals,
        .mergeDuplicateMaterials,
        .instanceRepeatedGeometry,
        .removeHiddenObjects,
        .detectGlass,
        .organizeLayers,
        .normalizeToMeters
    ]

    public func contains(_ action: ImportCleanupAction) -> Bool {
        enabledActions.contains(action)
    }

    public mutating func set(_ action: ImportCleanupAction, enabled: Bool) {
        if enabled {
            enabledActions.insert(action)
        } else {
            enabledActions.remove(action)
        }
    }
}

public struct CADBIMImportSummary: Codable, Equatable, Sendable {
    public var format: ArchitecturalImportFormat
    public var sourceName: String
    public var detectedUnit: ArchitecturalUnit?
    public var geometryFidelity: CADBIMImportGeometryFidelity
    public var bounds: CADBIMImportBounds?
    public var materialPreviews: [CADBIMImportedMaterial]
    public var lightPreviews: [CADBIMImportedLight]
    public var assetReferences: [CADBIMImportAssetReference]
    public var objectPreviews: [CADBIMImportedObject]
    public var previewMeshes: [CADBIMPreviewMesh]
    public var meshCount: Int
    public var triangleCount: Int
    public var materialCount: Int
    public var lightCount: Int
    public var hiddenObjectCount: Int
    public var repeatedGeometryCandidateCount: Int
    public var glassMaterialCandidateCount: Int

    public init(format: ArchitecturalImportFormat,
                sourceName: String,
                detectedUnit: ArchitecturalUnit? = nil,
                geometryFidelity: CADBIMImportGeometryFidelity = .metadataOnly,
                bounds: CADBIMImportBounds? = nil,
                materialPreviews: [CADBIMImportedMaterial] = [],
                lightPreviews: [CADBIMImportedLight] = [],
                assetReferences: [CADBIMImportAssetReference] = [],
                objectPreviews: [CADBIMImportedObject] = [],
                previewMeshes: [CADBIMPreviewMesh] = [],
                meshCount: Int = 0,
                triangleCount: Int = 0,
                materialCount: Int = 0,
                lightCount: Int = 0,
                hiddenObjectCount: Int = 0,
                repeatedGeometryCandidateCount: Int = 0,
                glassMaterialCandidateCount: Int = 0) {
        self.format = format
        self.sourceName = sourceName
        self.detectedUnit = detectedUnit
        self.geometryFidelity = geometryFidelity
        self.bounds = bounds
        self.materialPreviews = materialPreviews
        self.lightPreviews = lightPreviews
        self.assetReferences = assetReferences
        self.objectPreviews = objectPreviews
        self.previewMeshes = previewMeshes
        self.meshCount = max(0, meshCount)
        self.triangleCount = max(0, triangleCount)
        self.materialCount = max(materialPreviews.count, materialCount)
        self.lightCount = max(lightPreviews.count, lightCount)
        self.hiddenObjectCount = max(0, hiddenObjectCount)
        self.repeatedGeometryCandidateCount = max(0, repeatedGeometryCandidateCount)
        self.glassMaterialCandidateCount = max(0, glassMaterialCandidateCount)
    }

    enum CodingKeys: String, CodingKey {
        case format
        case sourceName
        case detectedUnit
        case geometryFidelity
        case bounds
        case materialPreviews
        case lightPreviews
        case assetReferences
        case objectPreviews
        case previewMeshes
        case meshCount
        case triangleCount
        case materialCount
        case lightCount
        case hiddenObjectCount
        case repeatedGeometryCandidateCount
        case glassMaterialCandidateCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            format: try container.decode(ArchitecturalImportFormat.self, forKey: .format),
            sourceName: try container.decode(String.self, forKey: .sourceName),
            detectedUnit: try container.decodeIfPresent(ArchitecturalUnit.self, forKey: .detectedUnit),
            geometryFidelity: try container.decodeIfPresent(CADBIMImportGeometryFidelity.self, forKey: .geometryFidelity) ?? .metadataOnly,
            bounds: try container.decodeIfPresent(CADBIMImportBounds.self, forKey: .bounds),
            materialPreviews: try container.decodeIfPresent([CADBIMImportedMaterial].self, forKey: .materialPreviews) ?? [],
            lightPreviews: try container.decodeIfPresent([CADBIMImportedLight].self, forKey: .lightPreviews) ?? [],
            assetReferences: try container.decodeIfPresent([CADBIMImportAssetReference].self, forKey: .assetReferences) ?? [],
            objectPreviews: try container.decodeIfPresent([CADBIMImportedObject].self, forKey: .objectPreviews) ?? [],
            previewMeshes: try container.decodeIfPresent([CADBIMPreviewMesh].self, forKey: .previewMeshes) ?? [],
            meshCount: try container.decodeIfPresent(Int.self, forKey: .meshCount) ?? 0,
            triangleCount: try container.decodeIfPresent(Int.self, forKey: .triangleCount) ?? 0,
            materialCount: try container.decodeIfPresent(Int.self, forKey: .materialCount) ?? 0,
            lightCount: try container.decodeIfPresent(Int.self, forKey: .lightCount) ?? 0,
            hiddenObjectCount: try container.decodeIfPresent(Int.self, forKey: .hiddenObjectCount) ?? 0,
            repeatedGeometryCandidateCount: try container.decodeIfPresent(Int.self, forKey: .repeatedGeometryCandidateCount) ?? 0,
            glassMaterialCandidateCount: try container.decodeIfPresent(Int.self, forKey: .glassMaterialCandidateCount) ?? 0
        )
    }
}

public enum CADBIMImportGeometryFidelity: String, Codable, Sendable {
    case exactPreview = "Exact Preview"
    case partialPreview = "Partial Preview"
    case proxyPreview = "Proxy Preview"
    case metadataOnly = "Metadata Only"
}

public struct CADBIMPreviewVertex: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var textureU: Double?
    public var textureV: Double?
    public var normalX: Double?
    public var normalY: Double?
    public var normalZ: Double?

    public init(x: Double,
                y: Double,
                z: Double,
                textureU: Double? = nil,
                textureV: Double? = nil,
                normalX: Double? = nil,
                normalY: Double? = nil,
                normalZ: Double? = nil) {
        self.x = x
        self.y = y
        self.z = z
        self.textureU = textureU
        self.textureV = textureV
        self.normalX = normalX
        self.normalY = normalY
        self.normalZ = normalZ
    }
}

public struct CADBIMPreviewTriangle: Codable, Equatable, Sendable {
    public var a: CADBIMPreviewVertex
    public var b: CADBIMPreviewVertex
    public var c: CADBIMPreviewVertex
    public var materialName: String?

    public init(a: CADBIMPreviewVertex,
                b: CADBIMPreviewVertex,
                c: CADBIMPreviewVertex,
                materialName: String? = nil) {
        self.a = a
        self.b = b
        self.c = c
        self.materialName = materialName
    }
}

public struct CADBIMPreviewMesh: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var objectKind: CADBIMImportedObjectKind
    public var visible: Bool
    public var triangles: [CADBIMPreviewTriangle]

    public init(name: String,
                objectKind: CADBIMImportedObjectKind,
                visible: Bool = true,
                triangles: [CADBIMPreviewTriangle] = []) {
        self.name = name
        self.objectKind = objectKind
        self.visible = visible
        self.triangles = triangles
    }

    public var triangleCount: Int { triangles.count }
}

public enum CADBIMImportedObjectKind: String, Codable, Sendable {
    case object
    case group
    case node
    case mesh
    case light
}

public struct CADBIMImportedObject: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue):\(name)" }
    public var name: String
    public var kind: CADBIMImportedObjectKind
    public var visible: Bool
    public var triangleCount: Int
    public var materialName: String?

    public init(name: String,
                kind: CADBIMImportedObjectKind,
                visible: Bool = true,
                triangleCount: Int = 0,
                materialName: String? = nil) {
        self.name = name
        self.kind = kind
        self.visible = visible
        self.triangleCount = max(0, triangleCount)
        self.materialName = materialName
    }
}

public enum CADBIMImportAssetKind: String, Codable, Sendable {
    case texture
    case image
    case buffer
    case materialLibrary
    case embedded
    case unknown
}

public struct CADBIMImportAssetReference: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue):\(path)" }
    public var kind: CADBIMImportAssetKind
    public var path: String
    public var exists: Bool?

    public init(kind: CADBIMImportAssetKind,
                path: String,
                exists: Bool? = nil) {
        self.kind = kind
        self.path = path
        self.exists = exists
    }
}

public enum CADBIMImportedLightType: String, Codable, Sendable {
    case point
    case spot
    case directional
    case unknown
}

public struct CADBIMImportedLight: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var type: CADBIMImportedLightType
    public var color: CADBIMLinearColor
    public var intensity: Double?
    public var range: Double?
    public var innerConeAngle: Double?
    public var outerConeAngle: Double?
    public var position: [Double]?
    public var direction: [Double]?

    public init(name: String,
                type: CADBIMImportedLightType = .unknown,
                color: CADBIMLinearColor = CADBIMLinearColor(red: 1, green: 1, blue: 1),
                intensity: Double? = nil,
                range: Double? = nil,
                innerConeAngle: Double? = nil,
                outerConeAngle: Double? = nil,
                position: [Double]? = nil,
                direction: [Double]? = nil) {
        self.name = name
        self.type = type
        self.color = color
        self.intensity = intensity.map { max(0, $0) }
        self.range = range.map { max(0, $0) }
        self.innerConeAngle = innerConeAngle.map { max(0, $0) }
        self.outerConeAngle = outerConeAngle.map { max(0, $0) }
        self.position = position.map { Array($0.prefix(3)) }
        self.direction = direction.map { Array($0.prefix(3)) }
    }
}

public struct CADBIMImportedMaterial: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var baseColor: CADBIMLinearColor
    public var roughness: Double?
    public var metallic: Double?
    public var opacity: Double?
    public var textureReferences: [String]
    public var realWorldWidthMeters: Double?
    public var realWorldHeightMeters: Double?
    public var textureRotationDegrees: Double?
    public var ior: Double?
    public var transmission: Double?
    public var absorption: Double?
    public var thicknessMeters: Double?
    public var shadowTransparency: Double?

    public init(name: String,
                baseColor: CADBIMLinearColor = CADBIMLinearColor(),
                roughness: Double? = nil,
                metallic: Double? = nil,
                opacity: Double? = nil,
                textureReferences: [String] = [],
                realWorldWidthMeters: Double? = nil,
                realWorldHeightMeters: Double? = nil,
                textureRotationDegrees: Double? = nil,
                ior: Double? = nil,
                transmission: Double? = nil,
                absorption: Double? = nil,
                thicknessMeters: Double? = nil,
                shadowTransparency: Double? = nil) {
        self.name = name
        self.baseColor = baseColor
        self.roughness = roughness.map { max(0, min(1, $0)) }
        self.metallic = metallic.map { max(0, min(1, $0)) }
        self.opacity = opacity.map { max(0, min(1, $0)) }
        self.textureReferences = Array(Set(textureReferences)).sorted()
        self.realWorldWidthMeters = realWorldWidthMeters.map { max(0.001, $0) }
        self.realWorldHeightMeters = realWorldHeightMeters.map { max(0.001, $0) }
        self.textureRotationDegrees = textureRotationDegrees
        self.ior = ior.map { max(1, min(2.5, $0)) }
        self.transmission = transmission.map { max(0, min(1, $0)) }
        self.absorption = absorption.map { max(0, min(1, $0)) }
        self.thicknessMeters = thicknessMeters.map { max(0.0001, $0) }
        self.shadowTransparency = shadowTransparency.map { max(0, min(1, $0)) }
    }
}

public struct CADBIMLinearColor: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double = 0.8,
                green: Double = 0.8,
                blue: Double = 0.8,
                alpha: Double = 1) {
        self.red = max(0, min(1, red))
        self.green = max(0, min(1, green))
        self.blue = max(0, min(1, blue))
        self.alpha = max(0, min(1, alpha))
    }
}

public struct CADBIMImportBounds: Codable, Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var minZ: Double
    public var maxX: Double
    public var maxY: Double
    public var maxZ: Double

    public init(minX: Double,
                minY: Double,
                minZ: Double,
                maxX: Double,
                maxY: Double,
                maxZ: Double) {
        self.minX = min(minX, maxX)
        self.minY = min(minY, maxY)
        self.minZ = min(minZ, maxZ)
        self.maxX = max(minX, maxX)
        self.maxY = max(minY, maxY)
        self.maxZ = max(minZ, maxZ)
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var depth: Double { maxZ - minZ }

    public var diagonal: Double {
        sqrt(width * width + height * height + depth * depth)
    }

    public func merged(with other: CADBIMImportBounds) -> CADBIMImportBounds {
        CADBIMImportBounds(
            minX: min(minX, other.minX),
            minY: min(minY, other.minY),
            minZ: min(minZ, other.minZ),
            maxX: max(maxX, other.maxX),
            maxY: max(maxY, other.maxY),
            maxZ: max(maxZ, other.maxZ)
        )
    }
}

public struct CADBIMImportCleanupPlan: Codable, Equatable, Sendable {
    public var source: CADBIMImportSummary
    public var actions: [ImportCleanupAction]
    public var normalizedUnit: ArchitecturalUnit
    public var estimatedMaterialReduction: Int
    public var estimatedInstanceCount: Int
    public var warnings: [String]

    public init(source: CADBIMImportSummary,
                actions: [ImportCleanupAction],
                normalizedUnit: ArchitecturalUnit,
                estimatedMaterialReduction: Int,
                estimatedInstanceCount: Int,
                warnings: [String]) {
        self.source = source
        self.actions = actions
        self.normalizedUnit = normalizedUnit
        self.estimatedMaterialReduction = max(0, estimatedMaterialReduction)
        self.estimatedInstanceCount = max(0, estimatedInstanceCount)
        self.warnings = warnings
    }
}

public struct CADBIMImportPlanner: Sendable {
    public init() {}

    public func cleanupPlan(for summary: CADBIMImportSummary,
                            policy: CADBIMImportCleanupPolicy) -> CADBIMImportCleanupPlan {
        let actions = CADBIMImportCleanupPolicy.defaultActions.filter { policy.enabledActions.contains($0) }
        var warnings: [String] = []

        if summary.detectedUnit == nil, policy.contains(.detectUnits) {
            warnings.append("Unit detection requires importer metadata; falling back to \(policy.preferredUnit.rawValue).")
        }
        if summary.triangleCount == 0 {
            warnings.append("Import contains no triangles.")
        }
        if summary.materialCount == 0 {
            warnings.append("Import contains no materials.")
        }

        let materialReduction = policy.contains(.mergeDuplicateMaterials)
            ? max(0, Int(Double(summary.materialCount) * (1 - policy.mergeMaterialNameSimilarity)))
            : 0
        let instanceCount = policy.contains(.instanceRepeatedGeometry)
            ? summary.repeatedGeometryCandidateCount
            : 0
        let normalizedUnit = policy.contains(.normalizeToMeters)
            ? .meters
            : (summary.detectedUnit ?? policy.preferredUnit)

        return CADBIMImportCleanupPlan(
            source: summary,
            actions: actions,
            normalizedUnit: normalizedUnit,
            estimatedMaterialReduction: materialReduction,
            estimatedInstanceCount: instanceCount,
            warnings: warnings
        )
    }
}

struct CADBIMTextureReferencePathResolver: Sendable {
    private static let semanticRoles: Set<String> = [
        "baseColor",
        "metallicRoughness",
        "normal",
        "occlusion",
        "emissive",
        "transmission",
        "clearcoat",
        "clearcoatRoughness",
        "clearcoatNormal",
        "sheen",
        "sheenColor",
        "sheenRoughness",
        "specular",
        "specularColor",
        "thickness",
        "iridescence",
        "iridescenceThickness",
        "anisotropy"
    ]

    func parsed(_ reference: String) -> (role: String, path: String) {
        guard let colonIndex = reference.firstIndex(of: ":") else {
            return ("texture", reference)
        }
        let role = String(reference[..<colonIndex])
        guard Self.semanticRoles.contains(role) else {
            return ("texture", reference)
        }
        return (role, String(reference[reference.index(after: colonIndex)...]))
    }

    func payloadPath(from reference: String) -> String {
        parsed(reference).path
    }

    func handoffRelativePath(from reference: String) -> String? {
        let path = payloadPath(from: reference)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isFileLike(path) else {
            return nil
        }
        guard !path.hasPrefix("/"),
              !path.contains("..") else {
            return "textures/\(URL(fileURLWithPath: path).lastPathComponent)"
        }
        return path
    }

    private func isFileLike(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("data:") else {
            return false
        }
        return path.contains(".") || path.contains("/")
    }
}

struct CADBIMImportResourceResolver: Sendable {
    var rootDirectory: URL

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    func resolve(_ path: String) -> URL? {
        guard !path.isEmpty,
              !path.contains("\0") else {
            return nil
        }
        let baseURL = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedURL = URL(fileURLWithPath: path, relativeTo: baseURL)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let basePath = baseURL.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : "\(basePath)/"
        let resolvedPath = resolvedURL.path
        guard resolvedPath == basePath || resolvedPath.hasPrefix(basePrefix) else {
            return nil
        }
        return resolvedURL
    }
}
