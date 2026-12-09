import Foundation
import RayLoom_DracoBridge

private let gltfPreviewAccessorElementLimit = 5_000_000
private let gltfPreviewIndexElementLimit = gltfPreviewAccessorElementLimit * 3
private let architecturalTextImportByteLimit: Int64 = 256 * 1024 * 1024
private let architecturalBinaryImportByteLimit: Int64 = 512 * 1024 * 1024
private let architecturalMaterialLibraryByteLimit: Int64 = 32 * 1024 * 1024
private let architecturalTextLineByteLimit = 4 * 1024 * 1024
private let architecturalTextReadChunkSize = 64 * 1024

public struct ImportedArchitecturalScene: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case imported
        case unsupported
        case failed
    }

    public var sourceName: String
    public var sourcePath: String?
    public var sourceMetadata: ImportedSceneSourceMetadata?
    public var importedAt: Date
    public var summary: CADBIMImportSummary
    public var cleanupPlan: CADBIMImportCleanupPlan
    public var status: Status
    public var warnings: [String]

    public var id: String {
        if let sourcePath, !sourcePath.isEmpty {
            return sourcePath
        }
        return "\(sourceName)-\(importedAt.timeIntervalSinceReferenceDate)"
    }

    public init(sourceName: String,
                sourcePath: String? = nil,
                sourceMetadata: ImportedSceneSourceMetadata? = nil,
                importedAt: Date = Date(),
                summary: CADBIMImportSummary,
                cleanupPlan: CADBIMImportCleanupPlan,
                status: Status = .imported,
                warnings: [String] = []) {
        self.sourceName = sourceName
        self.sourcePath = sourcePath
        self.sourceMetadata = sourceMetadata
        self.importedAt = importedAt
        self.summary = summary
        self.cleanupPlan = cleanupPlan
        self.status = status
        self.warnings = warnings
    }
}

public struct ImportedSceneSourceMetadata: Codable, Equatable, Sendable {
    public var fileSizeBytes: Int64
    public var contentModificationDate: Date?

    public init(fileSizeBytes: Int64 = 0,
                contentModificationDate: Date? = nil) {
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.contentModificationDate = contentModificationDate
    }

    public func matches(_ other: ImportedSceneSourceMetadata,
                        modificationTolerance: TimeInterval = 1) -> Bool {
        guard fileSizeBytes == other.fileSizeBytes else {
            return false
        }
        switch (contentModificationDate, other.contentModificationDate) {
        case (.none, .none):
            return true
        case (.some(let lhs), .some(let rhs)):
            return abs(lhs.timeIntervalSince(rhs)) <= modificationTolerance
        default:
            return false
        }
    }
}

public enum ImportedSceneSourceState: String, Codable, Sendable {
    case current
    case modified
    case missing
    case unknown
}

public enum ArchitecturalSceneImportError: LocalizedError {
    case unsupportedExtension(String)
    case unreadableText(String)
    case unreadableGLTF
    case unreadableGLB
    case inputTooLarge(String, Int64, Int64)
    case inputLineTooLarge(String, Int, Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext):
            return "Unsupported architecture import extension: \(ext)."
        case .unreadableText(let name):
            return "Could not read \(name) as UTF-8 text."
        case .unreadableGLTF:
            return "Could not read glTF JSON."
        case .unreadableGLB:
            return "Could not read GLB container."
        case .inputTooLarge(let name, let actualBytes, let maxBytes):
            return "\(name) is too large to import safely (\(actualBytes) bytes, limit \(maxBytes) bytes)."
        case .inputLineTooLarge(let name, let actualBytes, let maxBytes):
            return "\(name) contains a text line that is too large to import safely (\(actualBytes) bytes, limit \(maxBytes) bytes)."
        }
    }
}

private struct ArchitecturalImportAssetResolver {
    var directory: URL

    init(relativeTo directory: URL) {
        self.directory = directory
    }

    func resolve(path: String) -> URL? {
        CADBIMImportResourceResolver(rootDirectory: directory).resolve(path)
    }

    func reference(kind: CADBIMImportAssetKind,
                   path: String) -> CADBIMImportAssetReference {
        guard let resolvedURL = resolve(path: path) else {
            return CADBIMImportAssetReference(kind: kind,
                                              path: path,
                                              exists: false)
        }
        return CADBIMImportAssetReference(kind: kind,
                                          path: path,
                                          exists: FileManager.default.fileExists(atPath: resolvedURL.path))
    }

    static func uniqueReferences(_ references: [CADBIMImportAssetReference]) -> [CADBIMImportAssetReference] {
        var seen = Set<String>()
        var result: [CADBIMImportAssetReference] = []
        for reference in references {
            let key = "\(reference.kind.rawValue):\(reference.path)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(reference)
        }
        return result
    }
}

private enum ArchitecturalImportFileIO {
    static func forEachTextLine(in url: URL,
                                maxBytes: Int64,
                                _ body: (String) throws -> Void) throws {
        try validateImportFileSize(url, maxBytes: maxBytes)
        let sourceName = url.lastPathComponent
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ArchitecturalSceneImportError.unreadableText(sourceName)
        }
        defer { try? handle.close() }

        var pending = Data()
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: architecturalTextReadChunkSize) ?? Data()
            } catch {
                throw ArchitecturalSceneImportError.unreadableText(sourceName)
            }
            guard !chunk.isEmpty else {
                break
            }
            pending.append(chunk)
            try processCompleteTextLines(&pending, sourceName: sourceName, body)
            if pending.count > architecturalTextLineByteLimit {
                throw ArchitecturalSceneImportError.inputLineTooLarge(sourceName,
                                                                      pending.count,
                                                                      architecturalTextLineByteLimit)
            }
        }

        if !pending.isEmpty {
            try processTextLine(pending, sourceName: sourceName, body)
        }
    }

    static func dataContents(of url: URL, maxBytes: Int64) throws -> Data {
        try validateImportFileSize(url, maxBytes: maxBytes)
        return try Data(contentsOf: url)
    }

    private static func processCompleteTextLines(_ pending: inout Data,
                                                 sourceName: String,
                                                 _ body: (String) throws -> Void) throws {
        while let newlineIndex = pending.firstIndex(of: 0x0A) {
            let lineData = pending[..<newlineIndex]
            try processTextLine(lineData, sourceName: sourceName, body)
            pending.removeSubrange(..<pending.index(after: newlineIndex))
        }
    }

    private static func processTextLine(_ lineData: Data,
                                        sourceName: String,
                                        _ body: (String) throws -> Void) throws {
        guard lineData.count <= architecturalTextLineByteLimit else {
            throw ArchitecturalSceneImportError.inputLineTooLarge(sourceName,
                                                                  lineData.count,
                                                                  architecturalTextLineByteLimit)
        }
        guard let line = String(data: lineData, encoding: .utf8) else {
            throw ArchitecturalSceneImportError.unreadableText(sourceName)
        }
        try body(line)
    }

    private static func validateImportFileSize(_ url: URL, maxBytes: Int64) throws {
        guard let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(fileSize) > maxBytes else {
            return
        }
        throw ArchitecturalSceneImportError.inputTooLarge(url.lastPathComponent, Int64(fileSize), maxBytes)
    }
}

private enum GLBContainerReader {
    static func read(url: URL) throws -> (jsonData: Data, binaryChunk: Data?) {
        let data = try ArchitecturalImportFileIO.dataContents(of: url, maxBytes: architecturalBinaryImportByteLimit)
        guard data.count >= 20 else { throw ArchitecturalSceneImportError.unreadableGLB }
        let magic = littleEndianUInt32(in: data, offset: 0)
        guard magic == 0x46546C67 else { throw ArchitecturalSceneImportError.unreadableGLB }
        let totalLength = Int(littleEndianUInt32(in: data, offset: 8))
        guard totalLength <= data.count else { throw ArchitecturalSceneImportError.unreadableGLB }

        var offset = 12
        var jsonData: Data?
        var binChunk: Data?
        while offset + 8 <= totalLength {
            let chunkLength = Int(littleEndianUInt32(in: data, offset: offset))
            let chunkType = littleEndianUInt32(in: data, offset: offset + 4)
            offset += 8
            guard offset + chunkLength <= totalLength else {
                throw ArchitecturalSceneImportError.unreadableGLB
            }
            let chunk = data.subdata(in: offset..<(offset + chunkLength))
            if chunkType == 0x4E4F534A {
                jsonData = chunk
            } else if chunkType == 0x004E4942 {
                binChunk = chunk
            }
            offset += chunkLength
        }

        guard let jsonData else { throw ArchitecturalSceneImportError.unreadableGLB }
        return (jsonData, binChunk)
    }

    private static func littleEndianUInt32(in data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }
}

private enum GltfReferencedBufferCollector {
    static func bufferIndices(meshes: [[String: Any]],
                              nodes: [[String: Any]],
                              accessors: [[String: Any]],
                              bufferViews: [[String: Any]]) -> Set<Int> {
        let accessorIndices = referencedAccessorIndices(meshes: meshes)
            .union(referencedInstancingAccessorIndices(nodes: nodes))
        var bufferViewIndices = Set<Int>()
        for accessorIndex in accessorIndices where accessors.indices.contains(accessorIndex) {
            let accessor = accessors[accessorIndex]
            if let bufferViewIndex = accessor["bufferView"] as? Int {
                bufferViewIndices.insert(bufferViewIndex)
            }
            if let sparse = accessor["sparse"] as? [String: Any] {
                if let indices = sparse["indices"] as? [String: Any],
                   let bufferViewIndex = indices["bufferView"] as? Int {
                    bufferViewIndices.insert(bufferViewIndex)
                }
                if let values = sparse["values"] as? [String: Any],
                   let bufferViewIndex = values["bufferView"] as? Int {
                    bufferViewIndices.insert(bufferViewIndex)
                }
            }
        }
        for mesh in meshes {
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                guard let extensions = primitive["extensions"] as? [String: Any],
                      let draco = extensions["KHR_draco_mesh_compression"] as? [String: Any],
                      let bufferViewIndex = draco["bufferView"] as? Int else {
                    continue
                }
                bufferViewIndices.insert(bufferViewIndex)
            }
        }
        return Set(bufferViewIndices.compactMap { bufferViewIndex in
            guard bufferViews.indices.contains(bufferViewIndex) else {
                return nil
            }
            return bufferViews[bufferViewIndex]["buffer"] as? Int ?? 0
        })
    }

    private static func referencedAccessorIndices(meshes: [[String: Any]]) -> Set<Int> {
        var indices = Set<Int>()
        for mesh in meshes {
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                if let indexAccessor = primitive["indices"] as? Int {
                    indices.insert(indexAccessor)
                }
                if let attributes = primitive["attributes"] as? [String: Any] {
                    for value in attributes.values {
                        if let accessorIndex = value as? Int {
                            indices.insert(accessorIndex)
                        }
                    }
                }
                if let targets = primitive["targets"] as? [[String: Any]] {
                    for target in targets {
                        for value in target.values {
                            if let accessorIndex = value as? Int {
                                indices.insert(accessorIndex)
                            }
                        }
                    }
                }
            }
        }
        return indices
    }

    private static func referencedInstancingAccessorIndices(nodes: [[String: Any]]) -> Set<Int> {
        var indices = Set<Int>()
        for node in nodes {
            guard let extensions = node["extensions"] as? [String: Any],
                  let instancing = extensions["EXT_mesh_gpu_instancing"] as? [String: Any],
                  let attributes = instancing["attributes"] as? [String: Any] else {
                continue
            }
            for value in attributes.values {
                if let accessorIndex = value as? Int {
                    indices.insert(accessorIndex)
                }
            }
        }
        return indices
    }
}

private enum GltfTextureReferenceCollector {
    static func materialTextureReferences(_ material: [String: Any],
                                          textures: [[String: Any]],
                                          images: [[String: Any]]) -> [String] {
        let pbr = material["pbrMetallicRoughness"] as? [String: Any] ?? [:]
        var references: [String] = []
        for entry in materialTextureInfos(material, pbr: pbr) {
            if let reference = textureReference(entry.textureInfo,
                                                slot: entry.slot,
                                                textures: textures,
                                                images: images) {
                references.append(reference)
            }
        }
        return references
    }

    static func referencedImageIndices(materials: [[String: Any]],
                                       textures: [[String: Any]],
                                       activeMaterialIndices: Set<Int>) -> Set<Int> {
        let materialEntries = activeMaterialIndices.isEmpty && !materials.isEmpty
            ? Array(materials.enumerated())
            : materials.enumerated().filter { activeMaterialIndices.contains($0.offset) }
        var imageIndices = Set<Int>()
        for (_, material) in materialEntries {
            let pbr = material["pbrMetallicRoughness"] as? [String: Any] ?? [:]
            for entry in materialTextureInfos(material, pbr: pbr) {
                if let sourceIndex = textureSourceIndex(entry.textureInfo, textures: textures) {
                    imageIndices.insert(sourceIndex)
                }
            }
        }
        return imageIndices
    }

    private static func materialTextureInfos(_ material: [String: Any],
                                             pbr: [String: Any]) -> [(slot: String, textureInfo: Any)] {
        var infos: [(slot: String, textureInfo: Any)] = []
        for entry in [
            ("baseColor", pbr["baseColorTexture"]),
            ("metallicRoughness", pbr["metallicRoughnessTexture"]),
            ("normal", material["normalTexture"]),
            ("occlusion", material["occlusionTexture"]),
            ("emissive", material["emissiveTexture"])
        ] {
            if let textureInfo = entry.1 {
                infos.append((entry.0, textureInfo))
            }
        }
        let extensions = material["extensions"] as? [String: Any] ?? [:]
        if let transmission = extensions["KHR_materials_transmission"] as? [String: Any],
           let textureInfo = transmission["transmissionTexture"] {
            infos.append(("transmission", textureInfo))
        }
        if let specular = extensions["KHR_materials_specular"] as? [String: Any],
           let textureInfo = specular["specularTexture"] {
            infos.append(("specular", textureInfo))
        }
        infos.append(contentsOf: extensionTextureInfosBySlot(extensions))
        return infos
    }

    private static func textureSourceIndex(_ textureInfo: Any?,
                                           textures: [[String: Any]]) -> Int? {
        guard let textureInfo = textureInfo as? [String: Any],
              let textureIndex = textureInfo["index"] as? Int,
              textures.indices.contains(textureIndex) else {
            return nil
        }
        let texture = textures[textureIndex]
        return (((texture["extensions"] as? [String: Any])?["EXT_texture_webp"] as? [String: Any])?["source"] as? Int)
            ?? (texture["source"] as? Int)
    }

    private static func textureReference(_ textureInfo: Any?,
                                         slot: String,
                                         textures: [[String: Any]],
                                         images: [[String: Any]]) -> String? {
        guard let textureInfo = textureInfo as? [String: Any],
              let textureIndex = textureInfo["index"] as? Int,
              textures.indices.contains(textureIndex) else {
            return nil
        }
        guard let sourceIndex = textureSourceIndex(textureInfo, textures: textures),
              images.indices.contains(sourceIndex) else {
            return "\(slot):Texture \(textureIndex + 1)"
        }
        return "\(slot):\(imageReference(images[sourceIndex], index: sourceIndex))"
    }

    private static func imageReference(_ image: [String: Any], index: Int) -> String {
        if let uri = image["uri"] as? String {
            if uri.hasPrefix("data:") {
                return image["name"] as? String ?? "Embedded image \(index + 1)"
            }
            return uri
        }
        if image["bufferView"] != nil {
            return image["name"] as? String ?? "Embedded image \(index + 1)"
        }
        return image["name"] as? String ?? "Image \(index + 1)"
    }

    private static func extensionTextureInfosBySlot(_ extensions: [String: Any]) -> [(slot: String, textureInfo: Any)] {
        let candidates: [(extensionName: String, textureKeys: [(slot: String, key: String)])] = [
            ("KHR_materials_clearcoat", [
                ("clearcoat", "clearcoatTexture"),
                ("clearcoatRoughness", "clearcoatRoughnessTexture"),
                ("clearcoatNormal", "clearcoatNormalTexture")
            ]),
            ("KHR_materials_sheen", [
                ("sheenColor", "sheenColorTexture"),
                ("sheenRoughness", "sheenRoughnessTexture")
            ]),
            ("KHR_materials_specular", [
                ("specularColor", "specularColorTexture")
            ]),
            ("KHR_materials_volume", [
                ("thickness", "thicknessTexture")
            ]),
            ("KHR_materials_iridescence", [
                ("iridescence", "iridescenceTexture"),
                ("iridescenceThickness", "iridescenceThicknessTexture")
            ]),
            ("KHR_materials_anisotropy", [
                ("anisotropy", "anisotropyTexture")
            ])
        ]
        var infos: [(slot: String, textureInfo: Any)] = []
        for candidate in candidates {
            guard let extensionObject = extensions[candidate.extensionName] as? [String: Any] else {
                continue
            }
            for texture in candidate.textureKeys {
                if let textureInfo = extensionObject[texture.key] {
                    infos.append((texture.slot, textureInfo))
                }
            }
        }
        return infos
    }
}

private enum GltfJSONValue {
    static func numericArray(_ value: Any?) -> [Double]? {
        guard let values = value as? [Any] else {
            return nil
        }
        return values.compactMap { item in
            if let double = item as? Double { return double }
            if let int = item as? Int { return Double(int) }
            if let number = item as? NSNumber { return number.doubleValue }
            return nil
        }
    }

    static func numericValue(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }
}

private enum GltfMaterialCollector {
    static func activeMaterialIndices(meshes: [[String: Any]]) -> Set<Int> {
        var indices = Set<Int>()
        for mesh in meshes {
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                if let material = primitive["material"] as? Int {
                    indices.insert(material)
                }
            }
        }
        return indices
    }

    static func materials(_ materials: [[String: Any]],
                          activeMaterialIndices: Set<Int>,
                          textures: [[String: Any]],
                          images: [[String: Any]]) -> [CADBIMImportedMaterial] {
        materialEntries(materials, activeMaterialIndices: activeMaterialIndices).map { index, material in
            let pbr = material["pbrMetallicRoughness"] as? [String: Any] ?? [:]
            let baseColorFactor = GltfJSONValue.numericArray(pbr["baseColorFactor"]) ?? [0.8, 0.8, 0.8, 1]
            let alphaMode = material["alphaMode"] as? String
            let alphaCutoff = GltfJSONValue.numericValue(material["alphaCutoff"])
            var opacity = baseColorFactor.count > 3 ? baseColorFactor[3] : nil
            if alphaMode == "MASK", let alphaCutoff {
                opacity = alphaCutoff
            } else if alphaMode == "OPAQUE" {
                opacity = 1
            }
            return CADBIMImportedMaterial(
                name: materialName(material, index: index),
                baseColor: CADBIMLinearColor(
                    red: baseColorFactor.indices.contains(0) ? baseColorFactor[0] : 0.8,
                    green: baseColorFactor.indices.contains(1) ? baseColorFactor[1] : 0.8,
                    blue: baseColorFactor.indices.contains(2) ? baseColorFactor[2] : 0.8,
                    alpha: baseColorFactor.indices.contains(3) ? baseColorFactor[3] : 1
                ),
                roughness: GltfJSONValue.numericValue(pbr["roughnessFactor"]),
                metallic: GltfJSONValue.numericValue(pbr["metallicFactor"]),
                opacity: opacity,
                textureReferences: GltfTextureReferenceCollector.materialTextureReferences(material,
                                                                                           textures: textures,
                                                                                           images: images)
            )
        }
    }

    static func materialNameLookup(_ materials: [[String: Any]],
                                   activeMaterialIndices: Set<Int>) -> [Int: String] {
        Dictionary(uniqueKeysWithValues: materialEntries(materials, activeMaterialIndices: activeMaterialIndices).map { index, material in
            (index, materialName(material, index: index))
        })
    }

    static func glassMaterialCandidateCount(_ materials: [[String: Any]],
                                            activeMaterialIndices: Set<Int>) -> Int {
        materials.enumerated().filter { index, material in
            guard activeMaterialIndices.contains(index) else { return false }
            return isGlassName(materialName(material, index: index)) || hasArchitecturalTransparencyCue(material)
        }.count
    }

    private static func materialEntries(_ materials: [[String: Any]],
                                        activeMaterialIndices: Set<Int>) -> [(offset: Int, element: [String: Any])] {
        activeMaterialIndices.isEmpty && !materials.isEmpty
            ? Array(materials.enumerated())
            : materials.enumerated().filter { activeMaterialIndices.contains($0.offset) }
    }

    private static func materialName(_ material: [String: Any], index: Int) -> String {
        material["name"] as? String ?? "Material \(index + 1)"
    }

    private static func isGlassName(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("glass")
            || name.localizedCaseInsensitiveContains("glazing")
            || name.localizedCaseInsensitiveContains("window")
    }

    private static func hasArchitecturalTransparencyCue(_ material: [String: Any]) -> Bool {
        if let alphaMode = material["alphaMode"] as? String,
           alphaMode == "BLEND" || alphaMode == "MASK" {
            return true
        }
        guard let extensions = material["extensions"] as? [String: Any] else {
            return false
        }
        if let transmission = extensions["KHR_materials_transmission"] as? [String: Any],
           (GltfJSONValue.numericValue(transmission["transmissionFactor"]) ?? 0) > 0 {
            return true
        }
        return extensions["KHR_materials_volume"] != nil
    }
}

private enum GltfTriangleCounter {
    static func count(meshes: [[String: Any]], accessors: [[String: Any]]) -> Int {
        meshes.reduce(0) { meshTotal, mesh in
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            return primitives.reduce(meshTotal) { primitiveTotal, primitive in
                let count = primitiveTriangleCount(primitive, accessors: accessors)
                let (sum, overflow) = primitiveTotal.addingReportingOverflow(count)
                return overflow ? Int.max : sum
            }
        }
    }

    static func count(meshIndex: Int, meshes: [[String: Any]], accessors: [[String: Any]]) -> Int {
        guard meshes.indices.contains(meshIndex) else {
            return 0
        }
        return count(meshes: [meshes[meshIndex]], accessors: accessors)
    }

    private static func primitiveTriangleCount(_ primitive: [String: Any], accessors: [[String: Any]]) -> Int {
        let mode = primitive["mode"] as? Int ?? 4
        let elementCount = primitiveElementCount(primitive, accessors: accessors)

        guard elementCount > 0 else {
            return 0
        }

        switch mode {
        case 4:
            return elementCount / 3
        case 5, 6:
            return max(0, elementCount - 2)
        default:
            return 0
        }
    }

    private static func primitiveElementCount(_ primitive: [String: Any], accessors: [[String: Any]]) -> Int {
        if let indices = primitive["indices"] as? Int {
            return accessorCount(indices, accessors: accessors)
        }
        guard let attributes = primitive["attributes"] as? [String: Any],
              let position = attributes["POSITION"] as? Int else {
            return 0
        }
        return accessorCount(position, accessors: accessors)
    }

    private static func accessorCount(_ index: Int, accessors: [[String: Any]]) -> Int {
        guard accessors.indices.contains(index) else {
            return 0
        }
        return max(0, accessors[index]["count"] as? Int ?? 0)
    }
}

private enum GltfObjectCollector {
    static func objects(nodes: [[String: Any]],
                        activeNodeIndices: Set<Int>,
                        meshes: [[String: Any]],
                        accessors: [[String: Any]]) -> [CADBIMImportedObject] {
        nodes.enumerated().compactMap { index, node in
            guard activeNodeIndices.contains(index) else {
                return nil
            }
            let hasLight = ((node["extensions"] as? [String: Any])?["KHR_lights_punctual"] as? [String: Any])?["light"] != nil
            guard node["mesh"] != nil || hasLight || node["name"] != nil else {
                return nil
            }
            let name = node["name"] as? String ?? "Node \(index + 1)"
            if hasLight, node["mesh"] == nil {
                return CADBIMImportedObject(name: name,
                                           kind: .light,
                                           visible: !GltfNodeVisibility.isHidden(node))
            }
            let meshIndex = node["mesh"] as? Int
            let triangles = meshIndex.map { GltfTriangleCounter.count(meshIndex: $0, meshes: meshes, accessors: accessors) } ?? 0
            return CADBIMImportedObject(name: name,
                                       kind: meshIndex == nil ? .node : .mesh,
                                       visible: !GltfNodeVisibility.isHidden(node),
                                       triangleCount: triangles)
        }
    }
}

private enum GltfLightCollector {
    static func lights(_ object: [String: Any],
                       nodes: [[String: Any]],
                       activeNodeIndices: Set<Int>,
                       worldTransforms: [Int: GltfPreviewTransform]) -> [CADBIMImportedLight] {
        guard let extensions = object["extensions"] as? [String: Any],
              let punctual = extensions["KHR_lights_punctual"] as? [String: Any],
              let lights = punctual["lights"] as? [[String: Any]] else {
            return []
        }
        var usedNames = Set<String>()
        return activeNodeIndices.sorted().compactMap { nodeIndex in
            guard nodes.indices.contains(nodeIndex) else {
                return nil
            }
            let node = nodes[nodeIndex]
            let nodeExtensions = node["extensions"] as? [String: Any]
            let nodePunctual = nodeExtensions?["KHR_lights_punctual"] as? [String: Any]
            guard let lightIndex = nodePunctual?["light"] as? Int,
                  lights.indices.contains(lightIndex) else {
                return nil
            }
            let light = lights[lightIndex]
            let colorValues = GltfJSONValue.numericArray(light["color"]) ?? [1, 1, 1]
            let spot = light["spot"] as? [String: Any]
            let transform = worldTransforms[nodeIndex] ?? .identity
            let position = transform.translationArray
            let type = lightType(light["type"] as? String)
            let direction = type == .point
                ? nil
                : transform.directionArray(localDirection: (0, 0, -1))
            let baseName = light["name"] as? String
                ?? node["name"] as? String
                ?? "Light \(lightIndex + 1)"
            let name: String
            if usedNames.contains(baseName), let nodeName = node["name"] as? String {
                name = "\(baseName) (\(nodeName))"
            } else {
                name = baseName
            }
            usedNames.insert(name)
            return CADBIMImportedLight(
                name: name,
                type: type,
                color: CADBIMLinearColor(
                    red: colorValues.indices.contains(0) ? colorValues[0] : 1,
                    green: colorValues.indices.contains(1) ? colorValues[1] : 1,
                    blue: colorValues.indices.contains(2) ? colorValues[2] : 1
                ),
                intensity: GltfJSONValue.numericValue(light["intensity"]),
                range: GltfJSONValue.numericValue(light["range"]),
                innerConeAngle: GltfJSONValue.numericValue(spot?["innerConeAngle"]),
                outerConeAngle: GltfJSONValue.numericValue(spot?["outerConeAngle"]),
                position: position,
                direction: direction
            )
        }
    }

    private static func lightType(_ type: String?) -> CADBIMImportedLightType {
        switch type {
        case "point":
            return .point
        case "spot":
            return .spot
        case "directional":
            return .directional
        default:
            return .unknown
        }
    }
}

private enum GltfNodeVisibility {
    static func isHidden(_ node: [String: Any]) -> Bool {
        if let name = node["name"] as? String {
            if name.localizedCaseInsensitiveContains("hidden")
                || name.localizedCaseInsensitiveContains("construction") {
                return true
            }
        }
        if booleanMetadataValue(node["visible"]) == false {
            return true
        }
        guard let extras = node["extras"] as? [String: Any] else {
            return false
        }
        for key in ["visible", "visibility", "isVisible", "show", "shown"] {
            if booleanMetadataValue(extras[key]) == false {
                return true
            }
        }
        for key in ["hidden", "isHidden", "hide", "disabled", "excludeFromRender"] {
            if booleanMetadataValue(extras[key]) == true {
                return true
            }
        }
        return false
    }

    private static func booleanMetadataValue(_ value: Any?) -> Bool? {
        if let bool = value as? Bool {
            return bool
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1", "on":
                return true
            case "false", "no", "0", "off":
                return false
            default:
                return nil
            }
        }
        return nil
    }
}

private enum GltfSceneTopology {
    static func visibleActiveNodeIndices(_ object: [String: Any],
                                         nodes: [[String: Any]]) -> Set<Int> {
        let roots = selectedSceneRootNodeIndices(object, nodes: nodes)
        guard !roots.isEmpty else {
            return reachableNodeIndices(object, nodes: nodes).filter { index in
                nodes.indices.contains(index) && !GltfNodeVisibility.isHidden(nodes[index])
            }
        }

        var active = Set<Int>()
        func visit(_ index: Int) {
            guard nodes.indices.contains(index),
                  !active.contains(index),
                  !GltfNodeVisibility.isHidden(nodes[index]) else {
                return
            }
            active.insert(index)
            let children = nodes[index]["children"] as? [Int] ?? []
            for child in children {
                visit(child)
            }
        }
        for root in roots {
            visit(root)
        }
        return active
    }

    static func reachableNodeIndices(_ object: [String: Any],
                                     nodes: [[String: Any]]) -> Set<Int> {
        let roots = selectedSceneRootNodeIndices(object, nodes: nodes)
        guard !roots.isEmpty else {
            return Set(nodes.indices)
        }

        var reachable = Set<Int>()
        func visit(_ index: Int) {
            guard nodes.indices.contains(index), !reachable.contains(index) else {
                return
            }
            reachable.insert(index)
            let children = nodes[index]["children"] as? [Int] ?? []
            for child in children {
                visit(child)
            }
        }
        for root in roots {
            visit(root)
        }
        return reachable
    }

    static func activeMeshIndices(nodes: [[String: Any]],
                                  activeNodeIndices: Set<Int>) -> [Int] {
        let indices = activeNodeIndices.compactMap { nodeIndex -> Int? in
            guard nodes.indices.contains(nodeIndex) else { return nil }
            return nodes[nodeIndex]["mesh"] as? Int
        }
        return Array(Set(indices)).sorted()
    }

    static func hiddenRootCount(reachableNodeIndices: Set<Int>,
                                nodes: [[String: Any]]) -> Int {
        hiddenRootNodeIndices(reachableNodeIndices: reachableNodeIndices, nodes: nodes).count
    }

    static func repeatedMeshReferenceCount(_ nodes: [[String: Any]],
                                           activeNodeIndices: Set<Int>) -> Int {
        var counts: [Int: Int] = [:]
        for (index, node) in nodes.enumerated() where activeNodeIndices.contains(index) {
            if let mesh = node["mesh"] as? Int {
                counts[mesh, default: 0] += 1
            }
        }
        return counts.values.reduce(0) { $0 + max(0, $1 - 1) }
    }

    private static func hiddenRootNodeIndices(reachableNodeIndices: Set<Int>,
                                              nodes: [[String: Any]]) -> Set<Int> {
        var hiddenRoots = Set<Int>()
        func visit(_ index: Int, ancestorHidden: Bool) {
            guard nodes.indices.contains(index), reachableNodeIndices.contains(index) else {
                return
            }
            let hidden = GltfNodeVisibility.isHidden(nodes[index])
            if hidden && !ancestorHidden {
                hiddenRoots.insert(index)
            }
            let children = nodes[index]["children"] as? [Int] ?? []
            for child in children {
                visit(child, ancestorHidden: ancestorHidden || hidden)
            }
        }
        let roots = nodes.indices.filter { index in
            reachableNodeIndices.contains(index)
                && !nodes.contains { node in
                    (node["children"] as? [Int] ?? []).contains(index)
                }
        }
        for root in roots {
            visit(root, ancestorHidden: false)
        }
        return hiddenRoots
    }

    private static func selectedSceneRootNodeIndices(_ object: [String: Any],
                                                     nodes: [[String: Any]]) -> [Int] {
        let scenes = object["scenes"] as? [[String: Any]] ?? []
        guard !scenes.isEmpty else {
            return []
        }
        let sceneIndex = object["scene"] as? Int ?? 0
        guard scenes.indices.contains(sceneIndex) else {
            return []
        }
        let roots = scenes[sceneIndex]["nodes"] as? [Int] ?? []
        return roots.filter { nodes.indices.contains($0) }
    }
}

public struct ArchitecturalSceneImportService: Sendable {
    private static let objPreviewTriangleBudget = 50_000

    public init() {}

    public func importScene(at url: URL,
                            policy: CADBIMImportCleanupPolicy,
                            importedAt: Date = Date()) throws -> ImportedArchitecturalScene {
        let summary = try summarize(url: url)
        let plan = CADBIMImportPlanner().cleanupPlan(for: summary, policy: policy)
        var warnings = plan.warnings
        warnings.append(contentsOf: importWarnings(for: summary))
        if summary.format == .blender {
            warnings.append("Blender files require the renderer-side headless conversion path before geometry can be rendered.")
        }

        return ImportedArchitecturalScene(
            sourceName: url.lastPathComponent,
            sourcePath: url.path,
            sourceMetadata: sourceMetadata(for: url),
            importedAt: importedAt,
            summary: summary,
            cleanupPlan: plan,
            status: summary.format == .blender ? .unsupported : .imported,
            warnings: warnings
        )
    }

    public func sourceState(for scene: ImportedArchitecturalScene) -> ImportedSceneSourceState {
        guard let sourcePath = scene.sourcePath, !sourcePath.isEmpty else {
            return .unknown
        }
        let url = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }
        guard let recorded = scene.sourceMetadata,
              let current = sourceMetadata(for: url) else {
            return .unknown
        }
        return recorded.matches(current) ? .current : .modified
    }

    public func sourceMetadata(for url: URL) -> ImportedSceneSourceMetadata? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
            return nil
        }
        return ImportedSceneSourceMetadata(
            fileSizeBytes: Int64(values.fileSize ?? 0),
            contentModificationDate: values.contentModificationDate
        )
    }

    public func summarize(url: URL) throws -> CADBIMImportSummary {
        switch url.pathExtension.lowercased() {
        case "obj":
            return try OBJSceneSummarizer().summarize(url: url)
        case "gltf":
            return try summarizeGLTF(url: url, format: .gltf)
        case "glb":
            return try summarizeGLB(url: url)
        case "usd", "usda", "usdc", "usdz":
            return unsupportedSummary(url: url, format: .usd)
        case "fbx":
            return unsupportedSummary(url: url, format: .fbx)
        case "blend":
            return unsupportedSummary(url: url, format: .blender)
        default:
            throw ArchitecturalSceneImportError.unsupportedExtension(url.pathExtension)
        }
    }

    private func unsupportedSummary(url: URL, format: ArchitecturalImportFormat) -> CADBIMImportSummary {
        CADBIMImportSummary(format: format, sourceName: url.lastPathComponent)
    }

    private func importWarnings(for summary: CADBIMImportSummary) -> [String] {
        var warnings: [String] = []
        switch summary.geometryFidelity {
        case .exactPreview:
            break
        case .partialPreview:
            warnings.append("Preview shows a budgeted subset of exact mesh geometry; final rendering needs the complete decoded mesh.")
        case .proxyPreview:
            warnings.append("Preview uses proxy massing because exact mesh buffers were not available; final rendering needs decoded geometry.")
        case .metadataOnly:
            if summary.triangleCount > 0 {
                warnings.append("Import has triangle metadata but no drawable preview geometry; final rendering needs a dedicated geometry loader.")
            }
        }
        let missingAssets = summary.assetReferences.filter { $0.exists == false }
        if !missingAssets.isEmpty {
            warnings.append("\(missingAssets.count) referenced import asset\(missingAssets.count == 1 ? "" : "s") missing on disk.")
        }
        return warnings
    }

    private func summarizeGLB(url: URL) throws -> CADBIMImportSummary {
        let container = try GLBContainerReader.read(url: url)
        return try summarizeGLTFJSON(container.jsonData,
                                     url: url,
                                     format: .gltf,
                                     glbBinChunk: container.binaryChunk)
    }

    private func summarizeGLTF(url: URL, format: ArchitecturalImportFormat) throws -> CADBIMImportSummary {
        try summarizeGLTFJSON(ArchitecturalImportFileIO.dataContents(of: url, maxBytes: architecturalTextImportByteLimit),
                              url: url,
                              format: format)
    }

    private func summarizeGLTFJSON(_ data: Data,
                                   url: URL,
                                   format: ArchitecturalImportFormat,
                                   glbBinChunk: Data? = nil) throws -> CADBIMImportSummary {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        let meshes = object["meshes"] as? [[String: Any]] ?? []
        let nodes = object["nodes"] as? [[String: Any]] ?? []
        let materials = object["materials"] as? [[String: Any]] ?? []
        let textures = object["textures"] as? [[String: Any]] ?? []
        let images = object["images"] as? [[String: Any]] ?? []
        let accessors = object["accessors"] as? [[String: Any]] ?? []
        let bufferViews = object["bufferViews"] as? [[String: Any]] ?? []
        let buffers = object["buffers"] as? [[String: Any]] ?? []
        let activeNodeIndices = GltfSceneTopology.visibleActiveNodeIndices(object, nodes: nodes)
        let reachableNodeIndices = GltfSceneTopology.reachableNodeIndices(object, nodes: nodes)
        let activeMeshIndices = nodes.isEmpty
            ? Array(meshes.indices)
            : GltfSceneTopology.activeMeshIndices(nodes: nodes, activeNodeIndices: activeNodeIndices)
        let activeMeshes = activeMeshIndices.map { meshIndex in
            meshes.indices.contains(meshIndex) ? meshes[meshIndex] : nil
        }.compactMap { $0 }
        let activeNodes = activeNodeIndices.map { nodeIndex in
            nodes.indices.contains(nodeIndex) ? nodes[nodeIndex] : nil
        }.compactMap { $0 }
        let activeMaterialIndices = GltfMaterialCollector.activeMaterialIndices(meshes: activeMeshes)
        let lightPreviews = GltfLightCollector.lights(object,
                                                      nodes: nodes,
                                                      activeNodeIndices: activeNodeIndices,
                                                      worldTransforms: gltfWorldTransforms(nodes))
        let assetReferences = gltfAssetReferences(object,
                                                  activeMeshes: activeMeshes,
                                                  activeNodes: activeNodes,
                                                  activeMaterialIndices: activeMaterialIndices,
                                                  accessors: accessors,
                                                  bufferViews: bufferViews,
                                                  buffers: buffers,
                                                  relativeTo: url.deletingLastPathComponent())
        let triangleCount = GltfTriangleCounter.count(meshes: activeMeshes, accessors: accessors)
        let materialPreviews = GltfMaterialCollector.materials(materials,
                                                               activeMaterialIndices: activeMaterialIndices,
                                                               textures: textures,
                                                               images: images)
        let materialNameLookup = GltfMaterialCollector.materialNameLookup(materials,
                                                                          activeMaterialIndices: activeMaterialIndices)
        let glassCandidates = GltfMaterialCollector.glassMaterialCandidateCount(materials,
                                                                                activeMaterialIndices: activeMaterialIndices)
        let previewMeshes = gltfPreviewMeshes(nodes: nodes,
                                              activeNodeIndices: activeNodeIndices,
                                              meshes: meshes,
                                              materialNameLookup: materialNameLookup,
                                              accessors: accessors,
                                              bufferViews: bufferViews,
                                              buffers: buffers,
                                              directory: url.deletingLastPathComponent(),
                                              glbBinChunk: glbBinChunk)
        let proxyPreviewRequired = gltfProxyPreviewRequired(meshes: activeMeshes,
                                                            accessors: accessors,
                                                            bufferViews: bufferViews,
                                                            buffers: buffers,
                                                            directory: url.deletingLastPathComponent(),
                                                            glbBinChunk: glbBinChunk)
            || (gltfCompressedGeometryPresent(meshes: activeMeshes) && previewMeshes.isEmpty)
        let bounds = gltfSceneBounds(nodes: nodes,
                                     activeNodeIndices: activeNodeIndices,
                                     meshes: meshes,
                                     accessors: accessors,
                                     bufferViews: bufferViews,
                                     buffers: buffers,
                                     directory: url.deletingLastPathComponent(),
                                     glbBinChunk: glbBinChunk)
            ?? previewBounds(previewMeshes)
            ?? gltfBounds(meshes: activeMeshes, accessors: accessors)

        return CADBIMImportSummary(
            format: format,
            sourceName: url.lastPathComponent,
            detectedUnit: .meters,
            geometryFidelity: gltfGeometryFidelity(previewMeshes: previewMeshes,
                                                   triangleCount: triangleCount,
                                                   proxyPreviewRequired: proxyPreviewRequired),
            bounds: bounds,
            materialPreviews: materialPreviews,
            lightPreviews: lightPreviews,
            assetReferences: assetReferences,
            objectPreviews: GltfObjectCollector.objects(nodes: nodes,
                                                        activeNodeIndices: activeNodeIndices,
                                                        meshes: meshes,
                                                        accessors: accessors),
            previewMeshes: previewMeshes,
            meshCount: activeMeshIndices.count,
            triangleCount: triangleCount,
            materialCount: activeMaterialIndices.count,
            lightCount: lightPreviews.count,
            hiddenObjectCount: GltfSceneTopology.hiddenRootCount(reachableNodeIndices: reachableNodeIndices,
                                                                 nodes: nodes),
            repeatedGeometryCandidateCount: GltfSceneTopology.repeatedMeshReferenceCount(nodes,
                                                                                        activeNodeIndices: activeNodeIndices),
            glassMaterialCandidateCount: glassCandidates
        )
    }

    private func gltfGeometryFidelity(previewMeshes: [CADBIMPreviewMesh],
                                      triangleCount: Int,
                                      proxyPreviewRequired: Bool) -> CADBIMImportGeometryFidelity {
        if proxyPreviewRequired {
            return .proxyPreview
        }
        guard !previewMeshes.isEmpty else {
            return .metadataOnly
        }
        return previewGeometryFidelity(previewMeshes: previewMeshes, triangleCount: triangleCount)
    }

    private func previewGeometryFidelity(previewMeshes: [CADBIMPreviewMesh],
                                         triangleCount: Int) -> CADBIMImportGeometryFidelity {
        let previewTriangleCount = previewMeshes.reduce(0) { $0 + $1.triangleCount }
        guard previewTriangleCount > 0 else {
            return .metadataOnly
        }
        guard triangleCount > 0 else {
            return .exactPreview
        }
        return previewTriangleCount >= triangleCount ? .exactPreview : .partialPreview
    }

    private func gltfProxyPreviewRequired(meshes: [[String: Any]],
                                          accessors: [[String: Any]],
                                          bufferViews: [[String: Any]],
                                          buffers: [[String: Any]],
                                          directory: URL,
                                          glbBinChunk: Data?) -> Bool {
        let resolver = GltfPreviewBufferResolver(buffers: buffers,
                                                 bufferViews: bufferViews,
                                                 accessors: accessors,
                                                 directory: directory,
                                                 glbBinChunk: glbBinChunk)
        for mesh in meshes {
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                if gltfPrimitiveUsesCompressedGeometry(primitive) {
                    continue
                }
                guard let attributes = primitive["attributes"] as? [String: Any],
                      let positionAccessor = attributes["POSITION"] as? Int,
                      accessors.indices.contains(positionAccessor) else {
                    continue
                }
                let accessor = accessors[positionAccessor]
                guard gltfAccessorBounds(accessor) != nil else {
                    continue
                }
                guard let resolver,
                      let positions = try? resolver.positions(accessorIndex: positionAccessor),
                      !positions.isEmpty else {
                    return true
                }
            }
        }
        return false
    }

    private func gltfCompressedGeometryPresent(meshes: [[String: Any]]) -> Bool {
        meshes.contains { mesh in
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            return primitives.contains { gltfPrimitiveUsesCompressedGeometry($0) }
        }
    }

    private func gltfPreviewMeshes(nodes: [[String: Any]],
                                   activeNodeIndices: Set<Int>,
                                   meshes: [[String: Any]],
                                   materialNameLookup: [Int: String],
                                   accessors: [[String: Any]],
                                   bufferViews: [[String: Any]],
                                   buffers: [[String: Any]],
                                   directory: URL,
                                   glbBinChunk: Data?) -> [CADBIMPreviewMesh] {
        guard let resolver = GltfPreviewBufferResolver(buffers: buffers,
                                                       bufferViews: bufferViews,
                                                       accessors: accessors,
                                                       directory: directory,
                                                       glbBinChunk: glbBinChunk) else {
            return []
        }

        var previewMeshes: [CADBIMPreviewMesh] = []
        var triangleBudget = Self.objPreviewTriangleBudget
        let worldTransforms = gltfWorldTransforms(nodes)
        let meshNodes = nodes.enumerated().filter { index, node in
            activeNodeIndices.contains(index) && node["mesh"] is Int
        }
        let nodeSource = meshNodes.isEmpty
            ? meshes.indices.map { (index: $0, node: ["mesh": $0, "name": meshes[$0]["name"] as? String ?? "Mesh \($0 + 1)"], transform: GltfPreviewTransform.identity) }
            : meshNodes.map { (index: $0.offset, node: $0.element, transform: worldTransforms[$0.offset] ?? .identity) }

        for entry in nodeSource {
            guard triangleBudget > 0,
                  let meshIndex = entry.node["mesh"] as? Int,
                  meshes.indices.contains(meshIndex) else {
                continue
            }
            let mesh = meshes[meshIndex]
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            var triangles: [CADBIMPreviewTriangle] = []
            let nodeName = entry.node["name"] as? String
                ?? mesh["name"] as? String
                ?? "Node \(entry.index + 1)"
            let visible = !GltfNodeVisibility.isHidden(entry.node)
            let instanceTransforms = gltfInstanceTransforms(node: entry.node, resolver: resolver)

            for primitive in primitives {
                guard triangleBudget > 0,
                      let attributes = primitive["attributes"] as? [String: Any],
                      let positionAccessor = attributes["POSITION"] as? Int else {
                    continue
                }
                let materialName = (primitive["material"] as? Int).flatMap { materialIndex in
                    materialNameLookup[materialIndex]
                }
                let primitiveTriangles: (GltfPreviewTransform, Int) -> [CADBIMPreviewTriangle]
                if let positions = try? resolver.positions(accessorIndex: positionAccessor),
                   !positions.isEmpty {
                    let indices = (primitive["indices"] as? Int).flatMap { try? resolver.indices(accessorIndex: $0) }
                    let texcoords = (attributes["TEXCOORD_0"] as? Int).flatMap { try? resolver.vector2s(accessorIndex: $0) }
                    let normals = (attributes["NORMAL"] as? Int).flatMap { try? resolver.vector3s(accessorIndex: $0) }
                    primitiveTriangles = { transform, budget in
                        gltfPreviewTriangles(positions: positions,
                                             texcoords: texcoords,
                                             normals: normals,
                                             indices: indices,
                                             mode: primitive["mode"] as? Int ?? 4,
                                             materialName: materialName,
                                             transform: transform,
                                             remainingBudget: budget)
                    }
                } else if let decoded = gltfDracoPreviewGeometry(primitive: primitive,
                                                                  resolver: resolver) {
                    primitiveTriangles = { transform, budget in
                        gltfPreviewTriangles(positions: decoded.positions,
                                             texcoords: nil,
                                             normals: nil,
                                             indices: decoded.indices,
                                             mode: primitive["mode"] as? Int ?? 4,
                                             materialName: materialName,
                                             transform: transform,
                                             remainingBudget: budget)
                    }
                } else if !gltfPrimitiveUsesCompressedGeometry(primitive),
                          accessors.indices.contains(positionAccessor),
                          let bounds = gltfAccessorBounds(accessors[positionAccessor]) {
                    primitiveTriangles = { transform, budget in
                        gltfPreviewBoxTriangles(bounds: bounds,
                                                materialName: materialName,
                                                transform: transform,
                                                remainingBudget: budget)
                    }
                } else {
                    primitiveTriangles = { _, _ in [] }
                }
                for instanceTransform in instanceTransforms {
                    guard triangleBudget > 0 else { break }
                    let transformedTriangles = primitiveTriangles(entry.transform * instanceTransform, triangleBudget)
                    triangles.append(contentsOf: transformedTriangles)
                    triangleBudget -= transformedTriangles.count
                }
            }

            if !triangles.isEmpty {
                previewMeshes.append(CADBIMPreviewMesh(name: nodeName,
                                                       objectKind: .mesh,
                                                       visible: visible,
                                                       triangles: triangles))
            }
        }

        return previewMeshes
    }

    private func gltfSceneBounds(nodes: [[String: Any]],
                                 activeNodeIndices: Set<Int>,
                                 meshes: [[String: Any]],
                                 accessors: [[String: Any]],
                                 bufferViews: [[String: Any]],
                                 buffers: [[String: Any]],
                                 directory: URL,
                                 glbBinChunk: Data?) -> CADBIMImportBounds? {
        let resolver = GltfPreviewBufferResolver(buffers: buffers,
                                                 bufferViews: bufferViews,
                                                 accessors: accessors,
                                                 directory: directory,
                                                 glbBinChunk: glbBinChunk)
        var builder = CADBIMBoundsBuilder()
        let worldTransforms = gltfWorldTransforms(nodes)
        let meshNodes = nodes.enumerated().filter { index, node in
            activeNodeIndices.contains(index) && node["mesh"] is Int
        }
        let nodeSource = meshNodes.isEmpty
            ? meshes.indices.map { (node: ["mesh": $0, "name": meshes[$0]["name"] as? String ?? "Mesh \($0 + 1)"], transform: GltfPreviewTransform.identity) }
            : meshNodes.map { (node: $0.element, transform: worldTransforms[$0.offset] ?? .identity) }

        for entry in nodeSource {
            guard let meshIndex = entry.node["mesh"] as? Int,
                  meshes.indices.contains(meshIndex) else {
                continue
            }
            let instanceTransforms = gltfInstanceTransforms(node: entry.node, resolver: resolver)
            let primitives = meshes[meshIndex]["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                guard let attributes = primitive["attributes"] as? [String: Any],
                      let positionAccessor = attributes["POSITION"] as? Int,
                      accessors.indices.contains(positionAccessor),
                      let bounds = gltfAccessorBounds(accessors[positionAccessor]) else {
                    continue
                }
                for instanceTransform in instanceTransforms {
                    builder.include(transformedBounds(bounds, transform: entry.transform * instanceTransform))
                }
            }
        }
        return builder.bounds
    }

    private func gltfPreviewTriangles(positions: [CADBIMPreviewVertex],
                                      texcoords: [(Double, Double)]? = nil,
                                      normals: [(Double, Double, Double)]? = nil,
                                      indices: [Int]?,
                                      mode: Int,
                                      materialName: String?,
                                      transform: GltfPreviewTransform,
                                      remainingBudget: Int) -> [CADBIMPreviewTriangle] {
        guard remainingBudget > 0 else { return [] }
        let vertexIndices = indices ?? Array(positions.indices)
        var triangles: [CADBIMPreviewTriangle] = []

        func appendTriangle(_ a: Int, _ b: Int, _ c: Int) {
            guard triangles.count < remainingBudget,
                  positions.indices.contains(a),
                  positions.indices.contains(b),
                  positions.indices.contains(c) else {
                return
            }
            triangles.append(CADBIMPreviewTriangle(a: transform.apply(vertex(positions[a], texcoords: texcoords, normals: normals, index: a)),
                                                   b: transform.apply(vertex(positions[b], texcoords: texcoords, normals: normals, index: b)),
                                                   c: transform.apply(vertex(positions[c], texcoords: texcoords, normals: normals, index: c)),
                                                   materialName: materialName))
        }

        switch mode {
        case 4:
            var index = 0
            while index + 2 < vertexIndices.count, triangles.count < remainingBudget {
                appendTriangle(vertexIndices[index], vertexIndices[index + 1], vertexIndices[index + 2])
                index += 3
            }
        case 5:
            for index in 0..<(max(0, vertexIndices.count - 2)) {
                if index.isMultiple(of: 2) {
                    appendTriangle(vertexIndices[index], vertexIndices[index + 1], vertexIndices[index + 2])
                } else {
                    appendTriangle(vertexIndices[index + 1], vertexIndices[index], vertexIndices[index + 2])
                }
            }
        case 6:
            guard let first = vertexIndices.first else { break }
            for index in 1..<(max(1, vertexIndices.count - 1)) {
                appendTriangle(first, vertexIndices[index], vertexIndices[index + 1])
            }
        default:
            break
        }
        return triangles
    }

    private func vertex(_ vertex: CADBIMPreviewVertex,
                        texcoords: [(Double, Double)]?,
                        normals: [(Double, Double, Double)]?,
                        index: Int) -> CADBIMPreviewVertex {
        let texcoord = texcoords?[safe: index]
        let normal = normals?[safe: index]
        return CADBIMPreviewVertex(x: vertex.x,
                                   y: vertex.y,
                                   z: vertex.z,
                                   textureU: texcoord?.0 ?? vertex.textureU,
                                   textureV: texcoord?.1 ?? vertex.textureV,
                                   normalX: normal?.0 ?? vertex.normalX,
                                   normalY: normal?.1 ?? vertex.normalY,
                                   normalZ: normal?.2 ?? vertex.normalZ)
    }

    private func gltfInstanceTransforms(node: [String: Any],
                                        resolver: GltfPreviewBufferResolver?) -> [GltfPreviewTransform] {
        guard let extensions = node["extensions"] as? [String: Any],
              let instancing = extensions["EXT_mesh_gpu_instancing"] as? [String: Any],
              let attributes = instancing["attributes"] as? [String: Any],
              let resolver else {
            return [.identity]
        }

        let translations = (attributes["TRANSLATION"] as? Int).flatMap { try? resolver.vector3s(accessorIndex: $0) }
        let rotations = (attributes["ROTATION"] as? Int).flatMap { try? resolver.vector4s(accessorIndex: $0) }
        let scales = (attributes["SCALE"] as? Int).flatMap { try? resolver.vector3s(accessorIndex: $0) }
        let counts = [translations?.count, rotations?.count, scales?.count].compactMap { $0 }.filter { $0 > 0 }
        guard let count = counts.min(), count > 0 else {
            return [.identity]
        }

        return (0..<count).map { index in
            let translation = translations?[index] ?? (0, 0, 0)
            let rotation = rotations?[index] ?? (0, 0, 0, 1)
            let scale = scales?[index] ?? (1, 1, 1)
            return GltfPreviewTransform.trs(translation: translation,
                                            rotation: rotation,
                                            scale: scale)
        }
    }

    private func gltfPreviewBoxTriangles(bounds: CADBIMImportBounds,
                                         materialName: String?,
                                         transform: GltfPreviewTransform,
                                         remainingBudget: Int) -> [CADBIMPreviewTriangle] {
        guard remainingBudget > 0 else { return [] }
        let vertices = [
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.minY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.minY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.maxY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.maxY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.minY, z: bounds.maxZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.minY, z: bounds.maxZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.maxY, z: bounds.maxZ),
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.maxY, z: bounds.maxZ)
        ].map(transform.apply)
        let faces = [
            (0, 1, 2), (0, 2, 3),
            (4, 6, 5), (4, 7, 6),
            (0, 4, 5), (0, 5, 1),
            (1, 5, 6), (1, 6, 2),
            (2, 6, 7), (2, 7, 3),
            (3, 7, 4), (3, 4, 0)
        ]
        return faces.prefix(remainingBudget).map { face in
            CADBIMPreviewTriangle(a: vertices[face.0],
                                  b: vertices[face.1],
                                  c: vertices[face.2],
                                  materialName: materialName)
        }
    }

    private func gltfDracoPreviewGeometry(primitive: [String: Any],
                                          resolver: GltfPreviewBufferResolver) -> (positions: [CADBIMPreviewVertex], indices: [Int])? {
        guard let extensions = primitive["extensions"] as? [String: Any],
              let draco = extensions["KHR_draco_mesh_compression"] as? [String: Any],
              let bufferViewIndex = draco["bufferView"] as? Int,
              let dracoAttributes = draco["attributes"] as? [String: Any] else {
            return nil
        }
        let positionAttributeID = dracoAttributes["POSITION"] as? Int ?? -1
        guard let compressedData = try? resolver.bufferViewData(at: bufferViewIndex),
              !compressedData.isEmpty else {
            return nil
        }

        var decodedMesh = RayLoomDracoDecodedMesh()
        let decodeStatus: Int32 = compressedData.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return -1
            }
            return RayLoomDracoDecodeMesh(baseAddress,
                                          compressedData.count,
                                          Int32(positionAttributeID),
                                          &decodedMesh)
        }
        guard decodeStatus == 0,
              decodedMesh.vertexCount > 0,
              decodedMesh.indexCount > 0,
              decodedMesh.vertexCount <= gltfPreviewAccessorElementLimit,
              decodedMesh.indexCount <= gltfPreviewIndexElementLimit,
              decodedMesh.indexCount % 3 == 0,
              let positionBuffer = decodedMesh.positions,
              let indexBuffer = decodedMesh.indices else {
            RayLoomDracoReleaseMesh(&decodedMesh)
            return nil
        }
        defer { RayLoomDracoReleaseMesh(&decodedMesh) }

        let vertexCount = Int(decodedMesh.vertexCount)
        var positions: [CADBIMPreviewVertex] = []
        positions.reserveCapacity(vertexCount)
        for vertexIndex in 0..<vertexCount {
            let offset = vertexIndex * 3
            positions.append(CADBIMPreviewVertex(x: Double(positionBuffer[offset]),
                                                 y: Double(positionBuffer[offset + 1]),
                                                 z: Double(positionBuffer[offset + 2])))
        }

        let indexCount = Int(decodedMesh.indexCount)
        var indices: [Int] = []
        indices.reserveCapacity(indexCount)
        for index in 0..<indexCount {
            indices.append(Int(indexBuffer[index]))
        }
        return (positions, indices)
    }

    private func gltfPrimitiveUsesCompressedGeometry(_ primitive: [String: Any]) -> Bool {
        guard let extensions = primitive["extensions"] as? [String: Any] else {
            return false
        }
        return extensions["KHR_draco_mesh_compression"] != nil
    }

    private func transformedBounds(_ bounds: CADBIMImportBounds,
                                   transform: GltfPreviewTransform) -> CADBIMImportBounds {
        var builder = CADBIMBoundsBuilder()
        let vertices = [
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.minY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.minY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.maxY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.maxY, z: bounds.minZ),
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.minY, z: bounds.maxZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.minY, z: bounds.maxZ),
            CADBIMPreviewVertex(x: bounds.maxX, y: bounds.maxY, z: bounds.maxZ),
            CADBIMPreviewVertex(x: bounds.minX, y: bounds.maxY, z: bounds.maxZ)
        ].map(transform.apply)
        for vertex in vertices {
            builder.include(x: vertex.x, y: vertex.y, z: vertex.z)
        }
        return builder.bounds ?? bounds
    }

    private func gltfWorldTransforms(_ nodes: [[String: Any]]) -> [Int: GltfPreviewTransform] {
        let localTransforms = nodes.map(gltfLocalTransform)
        var parents: [Int: Int] = [:]
        for (parentIndex, node) in nodes.enumerated() {
            let children = node["children"] as? [Int] ?? []
            for childIndex in children where nodes.indices.contains(childIndex) {
                parents[childIndex] = parentIndex
            }
        }

        var cache: [Int: GltfPreviewTransform] = [:]
        func worldTransform(for index: Int) -> GltfPreviewTransform {
            if let cached = cache[index] {
                return cached
            }
            let local = localTransforms.indices.contains(index) ? localTransforms[index] : .identity
            let world: GltfPreviewTransform
            if let parentIndex = parents[index] {
                world = worldTransform(for: parentIndex) * local
            } else {
                world = local
            }
            cache[index] = world
            return world
        }

        for index in nodes.indices {
            _ = worldTransform(for: index)
        }
        return cache
    }

    private func gltfLocalTransform(_ node: [String: Any]) -> GltfPreviewTransform {
        if let values = GltfJSONValue.numericArray(node["matrix"]), values.count == 16 {
            return GltfPreviewTransform(values)
        }

        let translation = GltfJSONValue.numericArray(node["translation"]) ?? [0, 0, 0]
        let rotation = GltfJSONValue.numericArray(node["rotation"]) ?? [0, 0, 0, 1]
        let scale = GltfJSONValue.numericArray(node["scale"]) ?? [1, 1, 1]
        return GltfPreviewTransform.trs(
            translation: (
                translation.indices.contains(0) ? translation[0] : 0,
                translation.indices.contains(1) ? translation[1] : 0,
                translation.indices.contains(2) ? translation[2] : 0
            ),
            rotation: (
                rotation.indices.contains(0) ? rotation[0] : 0,
                rotation.indices.contains(1) ? rotation[1] : 0,
                rotation.indices.contains(2) ? rotation[2] : 0,
                rotation.indices.contains(3) ? rotation[3] : 1
            ),
            scale: (
                scale.indices.contains(0) ? scale[0] : 1,
                scale.indices.contains(1) ? scale[1] : 1,
                scale.indices.contains(2) ? scale[2] : 1
            )
        )
    }

    private func gltfAssetReferences(_ object: [String: Any],
                                     activeMeshes: [[String: Any]],
                                     activeNodes: [[String: Any]],
                                     activeMaterialIndices: Set<Int>,
                                     accessors: [[String: Any]],
                                     bufferViews: [[String: Any]],
                                     buffers: [[String: Any]],
                                     relativeTo directory: URL) -> [CADBIMImportAssetReference] {
        let assetResolver = ArchitecturalImportAssetResolver(relativeTo: directory)
        let materials = object["materials"] as? [[String: Any]] ?? []
        let textures = object["textures"] as? [[String: Any]] ?? []
        let images = object["images"] as? [[String: Any]] ?? []
        let referencedImageIndices = GltfTextureReferenceCollector.referencedImageIndices(materials: materials,
                                                                                          textures: textures,
                                                                                          activeMaterialIndices: activeMaterialIndices)
        let imageEntries = referencedImageIndices.isEmpty && !images.isEmpty
            ? Array(images.enumerated())
            : images.enumerated().filter { referencedImageIndices.contains($0.offset) }
        let references = imageEntries.map { index, image in
            if let uri = image["uri"] as? String {
                if uri.hasPrefix("data:") {
                    return CADBIMImportAssetReference(kind: .embedded,
                                                      path: image["name"] as? String ?? "Embedded image \(index + 1)",
                                                      exists: true)
                }
                return assetResolver.reference(kind: .image, path: uri)
            }
            if image["bufferView"] != nil {
                return CADBIMImportAssetReference(kind: .embedded,
                                                  path: image["name"] as? String ?? "Embedded image \(index + 1)",
                                                  exists: true)
            }
            return CADBIMImportAssetReference(kind: .unknown,
                                              path: image["name"] as? String ?? "Image \(index + 1)",
                                              exists: nil)
        }
        let bufferReferences = GltfReferencedBufferCollector.bufferIndices(meshes: activeMeshes,
                                                                           nodes: activeNodes,
                                                                           accessors: accessors,
                                                                           bufferViews: bufferViews).compactMap { bufferIndex -> CADBIMImportAssetReference? in
            guard buffers.indices.contains(bufferIndex),
                  let uri = buffers[bufferIndex]["uri"] as? String,
                  !uri.hasPrefix("data:") else {
                return nil
            }
            return assetResolver.reference(kind: .buffer, path: uri)
        }
        return ArchitecturalImportAssetResolver.uniqueReferences(references + bufferReferences)
    }

    private func gltfBounds(meshes: [[String: Any]], accessors: [[String: Any]]) -> CADBIMImportBounds? {
        var builder = CADBIMBoundsBuilder()
        for mesh in meshes {
            let primitives = mesh["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                guard let attributes = primitive["attributes"] as? [String: Any],
                      let position = attributes["POSITION"] as? Int,
                      accessors.indices.contains(position),
                      let bounds = gltfAccessorBounds(accessors[position]) else {
                    continue
                }
                builder.include(bounds)
            }
        }
        return builder.bounds
    }

    private func previewBounds(_ meshes: [CADBIMPreviewMesh]) -> CADBIMImportBounds? {
        var builder = CADBIMBoundsBuilder()
        for mesh in meshes {
            for triangle in mesh.triangles {
                builder.include(x: triangle.a.x, y: triangle.a.y, z: triangle.a.z)
                builder.include(x: triangle.b.x, y: triangle.b.y, z: triangle.b.z)
                builder.include(x: triangle.c.x, y: triangle.c.y, z: triangle.c.z)
            }
        }
        return builder.bounds
    }

    private func gltfAccessorBounds(_ accessor: [String: Any]) -> CADBIMImportBounds? {
        guard let minValues = GltfJSONValue.numericArray(accessor["min"]),
              let maxValues = GltfJSONValue.numericArray(accessor["max"]),
              minValues.count >= 3,
              maxValues.count >= 3 else {
            return nil
        }
        return CADBIMImportBounds(
            minX: minValues[0],
            minY: minValues[1],
            minZ: minValues[2],
            maxX: maxValues[0],
            maxY: maxValues[1],
            maxZ: maxValues[2]
        )
    }

}

private struct OBJSceneSummarizer {
    private static let previewTriangleBudget = 50_000

    func summarize(url: URL) throws -> CADBIMImportSummary {
        var meshNames = Set<String>()
        var materialNames = Set<String>()
        var materialPreviews: [String: CADBIMImportedMaterial] = [:]
        var assetReferences: [CADBIMImportAssetReference] = []
        var objectBuilders: [String: OBJObjectBuilder] = [:]
        var previewMeshBuilders: [String: OBJPreviewMeshBuilder] = [:]
        var currentObjectName = url.deletingPathExtension().lastPathComponent
        var currentObjectKind = CADBIMImportedObjectKind.object
        var currentMaterialName: String?
        var vertices: [CADBIMPreviewVertex] = []
        var previewTriangleCount = 0
        var vertexCount = 0
        var triangleCount = 0
        var detectedUnit: ArchitecturalUnit?
        var boundsBuilder = CADBIMBoundsBuilder()
        let assetResolver = ArchitecturalImportAssetResolver(relativeTo: url.deletingLastPathComponent())

        try ArchitecturalImportFileIO.forEachTextLine(in: url, maxBytes: architecturalTextImportByteLimit) { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                detectedUnit = detectedUnit ?? unitHint(in: line)
                return
            }
            guard !line.isEmpty else { return }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let keyword = parts.first else { return }
            switch keyword {
            case "v":
                vertexCount += 1
                if let vertex = objVertex(from: parts) {
                    vertices.append(CADBIMPreviewVertex(x: vertex.x, y: vertex.y, z: vertex.z))
                    boundsBuilder.include(x: vertex.x, y: vertex.y, z: vertex.z)
                }
            case "f":
                let corners = max(0, parts.count - 1)
                let triangles = max(0, corners - 2)
                triangleCount += triangles
                var builder = objectBuilders[currentObjectName] ?? OBJObjectBuilder(name: currentObjectName, kind: currentObjectKind)
                builder.triangleCount += triangles
                builder.materialName = builder.materialName ?? currentMaterialName
                objectBuilders[currentObjectName] = builder
                if previewTriangleCount < Self.previewTriangleBudget {
                    let previewTriangles = objPreviewTriangles(from: parts,
                                                               vertices: vertices,
                                                               materialName: currentMaterialName,
                                                               remainingBudget: Self.previewTriangleBudget - previewTriangleCount)
                    if !previewTriangles.isEmpty {
                        previewMeshBuilders[currentObjectName, default: OBJPreviewMeshBuilder(
                            name: currentObjectName, kind: currentObjectKind
                        )].triangles.append(contentsOf: previewTriangles)
                        previewTriangleCount += previewTriangles.count
                    }
                }
            case "o", "g":
                if parts.count > 1 {
                    currentObjectName = parts.dropFirst().joined(separator: " ")
                    currentObjectKind = keyword == "g" ? .group : .object
                    meshNames.insert(currentObjectName)
                    if objectBuilders[currentObjectName] == nil {
                        objectBuilders[currentObjectName] = OBJObjectBuilder(name: currentObjectName, kind: currentObjectKind)
                    }
                    if previewMeshBuilders[currentObjectName] == nil {
                        previewMeshBuilders[currentObjectName] = OBJPreviewMeshBuilder(name: currentObjectName, kind: currentObjectKind)
                    }
                }
            case "usemtl":
                if parts.count > 1 {
                    let name = parts.dropFirst().joined(separator: " ")
                    currentMaterialName = name
                    materialNames.insert(name)
                    if materialPreviews[name] == nil {
                        materialPreviews[name] = CADBIMImportedMaterial(name: name)
                    }
                }
            case "mtllib":
                if parts.count > 1 {
                    let fileName = parts.dropFirst().joined(separator: " ")
                    let mtlURL = assetResolver.resolve(path: fileName)
                    assetReferences.append(assetResolver.reference(kind: .materialLibrary, path: fileName))
                    if let mtlURL {
                        for material in MTLMaterialReader.readMaterials(in: mtlURL) {
                            materialNames.insert(material.name)
                            materialPreviews[material.name] = material
                        }
                    }
                }
            default:
                break
            }
        }

        let meshCount = meshNames.isEmpty ? (vertexCount > 0 || triangleCount > 0 ? 1 : 0) : meshNames.count
        let sortedMaterials = materialPreviews.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let textureReferences = sortedMaterials.flatMap(\.textureReferences).map {
            assetResolver.reference(kind: .texture, path: $0)
        }
        assetReferences.append(contentsOf: textureReferences)

        let previewMeshes = previewMeshBuilders.values
            .map(\.mesh)
            .filter { !$0.triangles.isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        return CADBIMImportSummary(
            format: .obj,
            sourceName: url.lastPathComponent,
            detectedUnit: detectedUnit,
            geometryFidelity: previewGeometryFidelity(previewMeshes: previewMeshes,
                                                      triangleCount: triangleCount),
            bounds: boundsBuilder.bounds,
            materialPreviews: sortedMaterials,
            assetReferences: ArchitecturalImportAssetResolver.uniqueReferences(assetReferences),
            objectPreviews: objectBuilders.values.map(\.object).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
            previewMeshes: previewMeshes,
            meshCount: meshCount,
            triangleCount: triangleCount,
            materialCount: materialNames.count,
            lightCount: 0,
            repeatedGeometryCandidateCount: repeatedNameCandidateCount(meshNames),
            glassMaterialCandidateCount: materialNames.filter { isGlassName($0) }.count
        )
    }

    private func objVertex(from parts: [Substring]) -> (x: Double, y: Double, z: Double)? {
        guard parts.count >= 4,
              let x = Double(parts[1]),
              let y = Double(parts[2]),
              let z = Double(parts[3]) else {
            return nil
        }
        return (x, y, z)
    }

    private func objPreviewTriangles(from parts: [Substring],
                                     vertices: [CADBIMPreviewVertex],
                                     materialName: String?,
                                     remainingBudget: Int) -> [CADBIMPreviewTriangle] {
        guard parts.count >= 4, remainingBudget > 0 else {
            return []
        }
        let faceVertices = parts.dropFirst().compactMap { objVertexIndex(from: $0, vertexCount: vertices.count) }
        guard faceVertices.count >= 3 else {
            return []
        }
        var triangles: [CADBIMPreviewTriangle] = []
        for index in 1..<(faceVertices.count - 1) {
            guard triangles.count < remainingBudget else { break }
            let aIndex = faceVertices[0]
            let bIndex = faceVertices[index]
            let cIndex = faceVertices[index + 1]
            guard vertices.indices.contains(aIndex),
                  vertices.indices.contains(bIndex),
                  vertices.indices.contains(cIndex) else {
                continue
            }
            triangles.append(CADBIMPreviewTriangle(a: vertices[aIndex],
                                                   b: vertices[bIndex],
                                                   c: vertices[cIndex],
                                                   materialName: materialName))
        }
        return triangles
    }

    private func objVertexIndex(from token: Substring, vertexCount: Int) -> Int? {
        guard let vertexToken = token.split(separator: "/").first,
              let rawIndex = Int(vertexToken),
              rawIndex != 0 else {
            return nil
        }
        if rawIndex > 0 {
            return rawIndex - 1
        }
        return vertexCount + rawIndex
    }

    private func previewGeometryFidelity(previewMeshes: [CADBIMPreviewMesh],
                                         triangleCount: Int) -> CADBIMImportGeometryFidelity {
        let previewTriangleCount = previewMeshes.reduce(0) { $0 + $1.triangleCount }
        guard previewTriangleCount > 0 else {
            return .metadataOnly
        }
        guard triangleCount > 0 else {
            return .exactPreview
        }
        return previewTriangleCount >= triangleCount ? .exactPreview : .partialPreview
    }

    private func unitHint(in line: String) -> ArchitecturalUnit? {
        let normalized = line.lowercased()
        let likelyUnitComment = normalized.contains("unit")
            || normalized.contains("scale")
            || normalized.contains("meters")
            || normalized.contains("centimeters")
            || normalized.contains("millimeters")
            || normalized.contains("inches")
            || normalized.contains("feet")
        guard likelyUnitComment else {
            return nil
        }

        if normalized.contains("millimeter") || normalized.contains(" mm") {
            return .millimeters
        }
        if normalized.contains("centimeter") || normalized.contains(" cm") {
            return .centimeters
        }
        if normalized.contains("inch") || normalized.contains(" inches") || normalized.contains(" in") {
            return .inches
        }
        if normalized.contains("feet") || normalized.contains("foot") || normalized.contains(" ft") {
            return .feet
        }
        if normalized.contains("meter") || normalized.contains(" metre") || normalized.contains(" m") {
            return .meters
        }
        return nil
    }

    private func repeatedNameCandidateCount(_ names: Set<String>) -> Int {
        var bases: [String: Int] = [:]
        for name in names {
            let base = name.replacingOccurrences(of: #"[._ -]?\d+$"#, with: "", options: .regularExpression)
            bases[base.lowercased(), default: 0] += 1
        }
        return bases.values.reduce(0) { $0 + max(0, $1 - 1) }
    }

    private func isGlassName(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("glass")
            || name.localizedCaseInsensitiveContains("glazing")
            || name.localizedCaseInsensitiveContains("window")
    }
}

private enum MTLMaterialReader {
    static func readMaterials(in url: URL) -> [CADBIMImportedMaterial] {
        var materials: [CADBIMImportedMaterial] = []
        var current: MTLMaterialBuilder?

        func finishCurrent() {
            if let material = current?.material {
                materials.append(material)
            }
            current = nil
        }

        do {
            try ArchitecturalImportFileIO.forEachTextLine(in: url, maxBytes: architecturalMaterialLibraryByteLimit) { rawLine in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { return }
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard let keyword = parts.first else { return }

                switch keyword {
                case "newmtl":
                    finishCurrent()
                    if parts.count > 1 {
                        current = MTLMaterialBuilder(name: parts.dropFirst().joined(separator: " "))
                    }
                case "Kd":
                    if let color = color(from: parts) {
                        current?.baseColor = color
                    }
                case "d":
                    if parts.count > 1, let opacity = Double(parts[1]) {
                        current?.opacity = opacity
                    }
                case "Tr":
                    if parts.count > 1, let transparency = Double(parts[1]) {
                        current?.opacity = 1 - transparency
                    }
                case "Ns":
                    if parts.count > 1, let shininess = Double(parts[1]) {
                        current?.roughness = roughness(fromMTLShininess: shininess)
                    }
                case "Pm":
                    if parts.count > 1, let metallic = Double(parts[1]) {
                        current?.metallic = metallic
                    }
                case "Pr":
                    if parts.count > 1, let roughness = Double(parts[1]) {
                        current?.roughness = roughness
                    }
                case "map_Kd", "map_d", "map_Pr", "map_Pm", "map_Bump", "bump", "map_Ns":
                    if parts.count > 1 {
                        current?.textureReferences.append(parts.dropFirst().joined(separator: " "))
                    }
                default:
                    break
                }
            }
        } catch {
            return []
        }
        finishCurrent()
        return materials
    }

    private static func color(from parts: [Substring]) -> CADBIMLinearColor? {
        guard parts.count >= 4,
              let red = Double(parts[1]),
              let green = Double(parts[2]),
              let blue = Double(parts[3]) else {
            return nil
        }
        return CADBIMLinearColor(red: red, green: green, blue: blue)
    }

    private static func roughness(fromMTLShininess shininess: Double) -> Double {
        sqrt(2 / (max(0, shininess) + 2))
    }
}

private struct MTLMaterialBuilder {
    var name: String
    var baseColor = CADBIMLinearColor()
    var roughness: Double?
    var metallic: Double?
    var opacity: Double?
    var textureReferences: [String] = []

    var material: CADBIMImportedMaterial {
        CADBIMImportedMaterial(name: name,
                               baseColor: CADBIMLinearColor(red: baseColor.red,
                                                            green: baseColor.green,
                                                            blue: baseColor.blue,
                                                            alpha: opacity ?? baseColor.alpha),
                               roughness: roughness,
                               metallic: metallic,
                               opacity: opacity,
                               textureReferences: textureReferences)
    }
}

private struct OBJObjectBuilder {
    var name: String
    var kind: CADBIMImportedObjectKind
    var triangleCount: Int = 0
    var materialName: String?

    var object: CADBIMImportedObject {
        CADBIMImportedObject(name: name,
                             kind: kind,
                             triangleCount: triangleCount,
                             materialName: materialName)
    }
}

private struct OBJPreviewMeshBuilder {
    var name: String
    var kind: CADBIMImportedObjectKind
    var triangles: [CADBIMPreviewTriangle] = []

    var mesh: CADBIMPreviewMesh {
        CADBIMPreviewMesh(name: name,
                          objectKind: kind,
                          triangles: triangles)
    }
}

private struct GltfPreviewTransform {
    var m: [Double]

    static let identity = GltfPreviewTransform([
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1
    ])

    init(_ values: [Double]) {
        if values.count == 16 {
            self.m = values
        } else {
            self.m = Self.identity.m
        }
    }

    static func trs(translation: (Double, Double, Double),
                    rotation: (Double, Double, Double, Double),
                    scale: (Double, Double, Double)) -> GltfPreviewTransform {
        let x = rotation.0
        let y = rotation.1
        let z = rotation.2
        let w = rotation.3
        let length = max(0.000_001, sqrt(x * x + y * y + z * z + w * w))
        let qx = x / length
        let qy = y / length
        let qz = z / length
        let qw = w / length

        let xx = qx * qx
        let yy = qy * qy
        let zz = qz * qz
        let xy = qx * qy
        let xz = qx * qz
        let yz = qy * qz
        let wx = qw * qx
        let wy = qw * qy
        let wz = qw * qz
        let sx = scale.0
        let sy = scale.1
        let sz = scale.2

        return GltfPreviewTransform([
            (1 - 2 * (yy + zz)) * sx,
            (2 * (xy + wz)) * sx,
            (2 * (xz - wy)) * sx,
            0,
            (2 * (xy - wz)) * sy,
            (1 - 2 * (xx + zz)) * sy,
            (2 * (yz + wx)) * sy,
            0,
            (2 * (xz + wy)) * sz,
            (2 * (yz - wx)) * sz,
            (1 - 2 * (xx + yy)) * sz,
            0,
            translation.0,
            translation.1,
            translation.2,
            1
        ])
    }

    func apply(_ vertex: CADBIMPreviewVertex) -> CADBIMPreviewVertex {
        let transformedNormal = transformedNormal(vertex)
        return CADBIMPreviewVertex(
            x: m[0] * vertex.x + m[4] * vertex.y + m[8] * vertex.z + m[12],
            y: m[1] * vertex.x + m[5] * vertex.y + m[9] * vertex.z + m[13],
            z: m[2] * vertex.x + m[6] * vertex.y + m[10] * vertex.z + m[14],
            textureU: vertex.textureU,
            textureV: vertex.textureV,
            normalX: transformedNormal?.0,
            normalY: transformedNormal?.1,
            normalZ: transformedNormal?.2
        )
    }

    var translationArray: [Double] {
        [m[12], m[13], m[14]]
    }

    func directionArray(localDirection: (Double, Double, Double)) -> [Double] {
        let x = m[0] * localDirection.0 + m[4] * localDirection.1 + m[8] * localDirection.2
        let y = m[1] * localDirection.0 + m[5] * localDirection.1 + m[9] * localDirection.2
        let z = m[2] * localDirection.0 + m[6] * localDirection.1 + m[10] * localDirection.2
        let length = sqrt(x * x + y * y + z * z)
        guard length > 0.000_001 else {
            return [localDirection.0, localDirection.1, localDirection.2]
        }
        return [x / length, y / length, z / length]
    }

    private func transformedNormal(_ vertex: CADBIMPreviewVertex) -> (Double, Double, Double)? {
        guard let normalX = vertex.normalX,
              let normalY = vertex.normalY,
              let normalZ = vertex.normalZ else {
            return nil
        }
        let x = m[0] * normalX + m[4] * normalY + m[8] * normalZ
        let y = m[1] * normalX + m[5] * normalY + m[9] * normalZ
        let z = m[2] * normalX + m[6] * normalY + m[10] * normalZ
        let length = sqrt(x * x + y * y + z * z)
        guard length > 0.000_001 else {
            return (normalX, normalY, normalZ)
        }
        return (x / length, y / length, z / length)
    }

    static func * (lhs: GltfPreviewTransform, rhs: GltfPreviewTransform) -> GltfPreviewTransform {
        var result = Array(repeating: 0.0, count: 16)
        for column in 0..<4 {
            for row in 0..<4 {
                var value = 0.0
                for k in 0..<4 {
                    value += lhs.m[k * 4 + row] * rhs.m[column * 4 + k]
                }
                result[column * 4 + row] = value
            }
        }
        return GltfPreviewTransform(result)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private struct GltfPreviewBufferResolver {
    let buffers: [Data]
    let bufferViews: [[String: Any]]
    let accessors: [[String: Any]]

    init?(buffers: [[String: Any]],
          bufferViews: [[String: Any]],
          accessors: [[String: Any]],
          directory: URL,
          glbBinChunk: Data?) {
        var loadedBuffers: [Data] = []
        loadedBuffers.reserveCapacity(buffers.count)
        for (index, buffer) in buffers.enumerated() {
            if let uri = buffer["uri"] as? String {
                if let data = Self.data(fromURI: uri, directory: directory) {
                    loadedBuffers.append(data)
                } else {
                    return nil
                }
            } else if index == 0, let glbBinChunk {
                loadedBuffers.append(glbBinChunk)
            } else {
                return nil
            }
        }
        self.buffers = loadedBuffers
        self.bufferViews = bufferViews
        self.accessors = accessors
    }

    func positions(accessorIndex: Int) throws -> [CADBIMPreviewVertex] {
        try vector3s(accessorIndex: accessorIndex).map {
            CADBIMPreviewVertex(x: $0.0, y: $0.1, z: $0.2)
        }
    }

    func vector3s(accessorIndex: Int) throws -> [(Double, Double, Double)] {
        try componentVectors(accessorIndex: accessorIndex, expectedType: "VEC3", componentCount: 3).map {
            ($0[0], $0[1], $0[2])
        }
    }

    func vector2s(accessorIndex: Int) throws -> [(Double, Double)] {
        try componentVectors(accessorIndex: accessorIndex, expectedType: "VEC2", componentCount: 2).map {
            ($0[0], $0[1])
        }
    }

    func vector4s(accessorIndex: Int) throws -> [(Double, Double, Double, Double)] {
        try componentVectors(accessorIndex: accessorIndex, expectedType: "VEC4", componentCount: 4).map {
            ($0[0], $0[1], $0[2], $0[3])
        }
    }

    func indices(accessorIndex: Int) throws -> [Int] {
        let accessor = try accessor(at: accessorIndex)
        guard accessor["type"] as? String == "SCALAR" else {
            return []
        }
        guard let count = Self.previewAccessorCount(accessor["count"]) else {
            return []
        }
        let componentType = accessor["componentType"] as? Int ?? 5123
        guard [5121, 5123, 5125].contains(componentType) else {
            return []
        }
        let sparse = accessor["sparse"] as? [String: Any]
        let layout = try dataLayoutIfPresent(for: accessor)
        guard layout != nil || sparse != nil else {
            return []
        }
        var indices = Array(repeating: 0, count: count)
        if let layout {
            for index in 0..<count {
                guard let offset = Self.checkedOffset(base: layout.offset, index: index, stride: layout.stride) else {
                    return Array(indices.prefix(index))
                }
                guard let value = readIndexComponent(layout.data,
                                                     offset: offset,
                                                     componentType: componentType) else {
                    return Array(indices.prefix(index))
                }
                indices[index] = value
            }
        }

        if let sparse {
            guard let sparseCount = Self.previewAccessorCount(sparse["count"]) else {
                return indices
            }
            let sparseIndices = try sparseIndices(sparse, count: sparseCount)
            let sparseValues = try sparseScalarValues(sparse,
                                                      count: sparseCount,
                                                      componentType: componentType)
            for (sparseIndex, targetIndex) in sparseIndices.enumerated() where indices.indices.contains(targetIndex) {
                if sparseValues.indices.contains(sparseIndex) {
                    indices[targetIndex] = sparseValues[sparseIndex]
                }
            }
        }
        return indices
    }

    func bufferViewData(at index: Int) throws -> Data {
        guard bufferViews.indices.contains(index) else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        let view = bufferViews[index]
        let bufferIndex = view["buffer"] as? Int ?? 0
        guard buffers.indices.contains(bufferIndex) else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        let data = buffers[bufferIndex]
        let offset = view["byteOffset"] as? Int ?? 0
        let length: Int
        if let declaredLength = view["byteLength"] as? Int {
            length = declaredLength
        } else if offset >= 0, offset <= data.count {
            length = data.count - offset
        } else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        guard let range = Self.checkedRange(offset: offset, length: length, limit: data.count) else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        return data.subdata(in: range)
    }

    private func accessor(at index: Int) throws -> [String: Any] {
        guard accessors.indices.contains(index) else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        return accessors[index]
    }

    private func dataLayout(for accessor: [String: Any]) throws -> (data: Data, stride: Int, offset: Int) {
        guard let layout = try dataLayoutIfPresent(for: accessor) else {
            throw ArchitecturalSceneImportError.unreadableGLTF
        }
        return layout
    }

    private func dataLayoutIfPresent(for accessor: [String: Any]) throws -> (data: Data, stride: Int, offset: Int)? {
        guard let bufferViewIndex = accessor["bufferView"] as? Int,
              bufferViews.indices.contains(bufferViewIndex) else {
            return nil
        }
        let view = bufferViews[bufferViewIndex]
        let data = try bufferViewData(at: bufferViewIndex)
        let accessorOffset = accessor["byteOffset"] as? Int ?? 0
        let componentSize = Self.componentSize(accessor["componentType"] as? Int ?? 5126)
        let elementSize = componentSize * Self.componentCount(accessor["type"] as? String ?? "SCALAR")
        let stride = view["byteStride"] as? Int ?? elementSize
        guard accessorOffset >= 0,
              stride >= elementSize else {
            return nil
        }
        return (data, stride, accessorOffset)
    }

    private func componentVectors(accessorIndex: Int,
                                  expectedType: String,
                                  componentCount: Int) throws -> [[Double]] {
        let accessor = try accessor(at: accessorIndex)
        guard accessor["type"] as? String == expectedType,
              let componentType = accessor["componentType"] as? Int,
              Self.isSupportedPositionComponentType(componentType) else {
            return []
        }
        guard let count = Self.previewAccessorCount(accessor["count"]) else {
            return []
        }
        let componentSize = Self.componentSize(componentType)
        let normalized = accessor["normalized"] as? Bool ?? false
        let sparse = accessor["sparse"] as? [String: Any]
        let layout = try dataLayoutIfPresent(for: accessor)
        guard layout != nil || sparse != nil else {
            return []
        }
        var vectors = Array(repeating: Array(repeating: 0.0, count: componentCount), count: count)
        if let layout {
            for index in 0..<count {
                guard let offset = Self.checkedOffset(base: layout.offset, index: index, stride: layout.stride),
                      Self.checkedEnd(offset: offset,
                                      length: componentSize * componentCount,
                                      limit: layout.data.count) != nil else {
                    return Array(vectors.prefix(index))
                }
                vectors[index] = (0..<componentCount).map { component in
                    readComponent(layout.data,
                                  offset: offset + componentSize * component,
                                  componentType: componentType,
                                  normalized: normalized)
                }
            }
        }

        if let sparse {
            guard let sparseCount = Self.previewAccessorCount(sparse["count"]) else {
                return vectors
            }
            let sparseIndices = try sparseIndices(sparse, count: sparseCount)
            let sparseValues = try sparseVectorValues(sparse,
                                                      count: sparseCount,
                                                      componentCount: componentCount,
                                                      componentType: componentType,
                                                      normalized: normalized)
            for (sparseIndex, targetIndex) in sparseIndices.enumerated() where vectors.indices.contains(targetIndex) {
                if sparseValues.indices.contains(sparseIndex) {
                    vectors[targetIndex] = sparseValues[sparseIndex]
                }
            }
        }
        return vectors
    }

    private func sparseIndices(_ sparse: [String: Any], count: Int) throws -> [Int] {
        guard let indices = sparse["indices"] as? [String: Any],
              let bufferViewIndex = indices["bufferView"] as? Int else {
            return []
        }
        let data = try bufferViewData(at: bufferViewIndex)
        let offset = indices["byteOffset"] as? Int ?? 0
        let componentType = indices["componentType"] as? Int ?? 5123
        let stride = Self.componentSize(componentType)
        guard offset >= 0,
              stride > 0 else {
            return []
        }
        var result: [Int] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            guard let valueOffset = Self.checkedOffset(base: offset, index: index, stride: stride) else {
                break
            }
            guard let value = readIndexComponent(data,
                                                 offset: valueOffset,
                                                 componentType: componentType) else {
                break
            }
            result.append(value)
        }
        return result
    }

    private func sparseVectorValues(_ sparse: [String: Any],
                                    count: Int,
                                    componentCount: Int,
                                    componentType: Int,
                                    normalized: Bool) throws -> [[Double]] {
        guard let values = sparse["values"] as? [String: Any],
              let bufferViewIndex = values["bufferView"] as? Int else {
            return []
        }
        let data = try bufferViewData(at: bufferViewIndex)
        let offset = values["byteOffset"] as? Int ?? 0
        let componentSize = Self.componentSize(componentType)
        let elementSize = componentSize * componentCount
        guard offset >= 0,
              elementSize > 0 else {
            return []
        }
        var result: [[Double]] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            guard let valueOffset = Self.checkedOffset(base: offset, index: index, stride: elementSize),
                  Self.checkedEnd(offset: valueOffset, length: elementSize, limit: data.count) != nil else {
                break
            }
            result.append((0..<componentCount).map { component in
                readComponent(data,
                              offset: valueOffset + component * componentSize,
                              componentType: componentType,
                              normalized: normalized)
            })
        }
        return result
    }

    private func sparseScalarValues(_ sparse: [String: Any],
                                    count: Int,
                                    componentType: Int) throws -> [Int] {
        guard let values = sparse["values"] as? [String: Any],
              let bufferViewIndex = values["bufferView"] as? Int else {
            return []
        }
        let data = try bufferViewData(at: bufferViewIndex)
        let offset = values["byteOffset"] as? Int ?? 0
        let stride = Self.componentSize(componentType)
        guard offset >= 0,
              stride > 0 else {
            return []
        }
        var result: [Int] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            guard let valueOffset = Self.checkedOffset(base: offset, index: index, stride: stride) else {
                break
            }
            guard let value = readIndexComponent(data,
                                                 offset: valueOffset,
                                                 componentType: componentType) else {
                break
            }
            result.append(value)
        }
        return result
    }

    private static func previewAccessorCount(_ value: Any?) -> Int? {
        let count = value as? Int ?? 0
        guard count >= 0,
              count <= gltfPreviewAccessorElementLimit else {
            return nil
        }
        return count
    }

    private static func checkedRange(offset: Int, length: Int, limit: Int) -> Range<Int>? {
        guard let end = checkedEnd(offset: offset, length: length, limit: limit) else {
            return nil
        }
        return offset..<end
    }

    private static func checkedEnd(offset: Int, length: Int, limit: Int) -> Int? {
        guard offset >= 0,
              length >= 0,
              offset <= limit,
              length <= limit - offset else {
            return nil
        }
        return offset + length
    }

    private static func checkedOffset(base: Int, index: Int, stride: Int) -> Int? {
        guard base >= 0,
              index >= 0,
              stride >= 0 else {
            return nil
        }
        let (scaled, multipliedOverflow) = index.multipliedReportingOverflow(by: stride)
        guard !multipliedOverflow else {
            return nil
        }
        let (offset, addedOverflow) = base.addingReportingOverflow(scaled)
        return addedOverflow ? nil : offset
    }

    private static func data(fromURI uri: String, directory: URL) -> Data? {
        if uri.hasPrefix("data:") {
            guard let comma = uri.firstIndex(of: ",") else { return nil }
            let header = uri[..<comma]
            let payload = uri[uri.index(after: comma)...]
            if header.contains(";base64") {
                return Data(base64Encoded: String(payload))
            }
            return String(payload).removingPercentEncoding?.data(using: .utf8)
        }
        guard let url = ArchitecturalImportAssetResolver(relativeTo: directory).resolve(path: uri) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    private static func componentSize(_ componentType: Int) -> Int {
        switch componentType {
        case 5120, 5121:
            return 1
        case 5122, 5123:
            return 2
        case 5125, 5126:
            return 4
        default:
            return 4
        }
    }

    private static func componentCount(_ type: String) -> Int {
        switch type {
        case "VEC2":
            return 2
        case "VEC3":
            return 3
        case "VEC4":
            return 4
        case "MAT4":
            return 16
        default:
            return 1
        }
    }

    private static func isSupportedPositionComponentType(_ componentType: Int) -> Bool {
        switch componentType {
        case 5120, 5121, 5122, 5123, 5125, 5126:
            return true
        default:
            return false
        }
    }

    private func readFloat32(_ data: Data, offset: Int) -> Float {
        data.withUnsafeBytes { raw in
            Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
    }

    private func readComponent(_ data: Data,
                               offset: Int,
                               componentType: Int,
                               normalized: Bool) -> Double {
        guard Self.checkedEnd(offset: offset,
                              length: Self.componentSize(componentType),
                              limit: data.count) != nil else {
            return 0
        }
        switch componentType {
        case 5120:
            let value = Int8(bitPattern: data[offset])
            return normalized ? max(-1, Double(value) / 127) : Double(value)
        case 5121:
            let value = data[offset]
            return normalized ? Double(value) / 255 : Double(value)
        case 5122:
            let value = readInt16(data, offset: offset)
            return normalized ? max(-1, Double(value) / 32_767) : Double(value)
        case 5123:
            let value = readUInt16(data, offset: offset)
            return normalized ? Double(value) / 65_535 : Double(value)
        case 5125:
            let value = readUInt32(data, offset: offset)
            return normalized ? Double(value) / 4_294_967_295 : Double(value)
        case 5126:
            return Double(readFloat32(data, offset: offset))
        default:
            return 0
        }
    }

    private func readIndexComponent(_ data: Data,
                                    offset: Int,
                                    componentType: Int) -> Int? {
        switch componentType {
        case 5121:
            guard Self.checkedEnd(offset: offset, length: 1, limit: data.count) != nil else { return nil }
            return Int(data[offset])
        case 5123:
            guard Self.checkedEnd(offset: offset, length: 2, limit: data.count) != nil else { return nil }
            return Int(readUInt16(data, offset: offset))
        case 5125:
            guard Self.checkedEnd(offset: offset, length: 4, limit: data.count) != nil else { return nil }
            return Int(readUInt32(data, offset: offset))
        default:
            return nil
        }
    }

    private func readUInt16(_ data: Data, offset: Int) -> UInt16 {
        data.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
    }

    private func readInt16(_ data: Data, offset: Int) -> Int16 {
        data.withUnsafeBytes { raw in
            Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))
        }
    }

    private func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }
}

private struct CADBIMBoundsBuilder {
    private var current: CADBIMImportBounds?

    var bounds: CADBIMImportBounds? { current }

    mutating func include(x: Double, y: Double, z: Double) {
        include(CADBIMImportBounds(minX: x, minY: y, minZ: z, maxX: x, maxY: y, maxZ: z))
    }

    mutating func include(_ bounds: CADBIMImportBounds) {
        if let current {
            self.current = current.merged(with: bounds)
        } else {
            self.current = bounds
        }
    }
}
