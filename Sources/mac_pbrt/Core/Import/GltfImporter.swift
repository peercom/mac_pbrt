import Foundation
import simd

public enum GltfImporterError: LocalizedError {
    case unsupportedFileExtension(String)
    case invalidJSON
    case noScenes
    case invalidNodeIndex(Int)
    case invalidMeshIndex(Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFileExtension(let ext): return "Unsupported glTF file extension: \(ext)"
        case .invalidJSON: return "Failed to decode glTF JSON"
        case .noScenes: return "glTF document has no scenes"
        case .invalidNodeIndex(let i): return "Invalid node index \(i)"
        case .invalidMeshIndex(let i): return "Invalid mesh index \(i)"
        }
    }
}

public final class GltfImporter {
    private let url: URL
    private let targetResolution: (x: Int, y: Int)
    private let debugLogging: Bool
    private var report = ImportReport()

    public init(url: URL, targetResolution: (x: Int, y: Int), debugLogging: Bool = false) {
        self.url = url
        self.targetResolution = targetResolution
        self.debugLogging = debugLogging
    }

    public func load() throws -> GltfImportResult {
        let ext = url.pathExtension.lowercased()
        let jsonData: Data
        let glbBinChunk: Data?
        debug("starting import for \(url.path)")

        switch ext {
        case "glb":
            let glb = try GlbReader.read(url: url)
            jsonData = glb.jsonData
            glbBinChunk = glb.binChunk
            debug("detected GLB file")
        case "gltf":
            jsonData = try Data(contentsOf: url)
            glbBinChunk = nil
            debug("detected GLTF file")
        default:
            throw GltfImporterError.unsupportedFileExtension(ext)
        }

        let decoder = JSONDecoder()
        guard let document = try? decoder.decode(GltfDocument.self, from: jsonData) else {
            throw GltfImporterError.invalidJSON
        }
        debug("decoded JSON: scenes=\(document.scenes?.count ?? 0) nodes=\(document.nodes?.count ?? 0) meshes=\(document.meshes?.count ?? 0)")

        if let extensionsUsed = document.extensionsUsed {
            for extName in extensionsUsed {
                switch extName {
                case "KHR_texture_transform", "KHR_lights_punctual",
                     "RAYLOOM_measured_material", "EXT_rayloom_measured_material":
                    break
                default:
                    report.warning("Extension \(extName) is not fully supported and may be ignored.", fileURL: url)
                }
            }
        }
        if let animations = document.animations, !animations.isEmpty {
            report.warning("Animations are not supported in this import path and were ignored.", fileURL: url)
        }
        if let skins = document.skins, !skins.isEmpty {
            report.warning("Skins are not supported in this import path and were ignored.", fileURL: url)
        }

        let resolver = GltfBufferResolver(document: document,
                                          baseURL: url.deletingLastPathComponent(),
                                          glbBinChunk: glbBinChunk,
                                          debugLogging: debugLogging)
        try resolver.loadAllBuffers(report: &report, sourceURL: url)

        let rlScene = try buildRayLoomScene(document: document, resolver: resolver)
        let (pbrtScene, camera) = buildPBRTScene(from: rlScene)
        let summary = buildImportSummary(document: document, fileFormat: ext.uppercased())

        if rlScene.nodes.isEmpty {
            report.warning("Imported scene has zero nodes.", fileURL: url)
        }
        debug("import completed: primitives=\(summary.primitiveCount) warnings=\(report.warnings.count) errors=\(report.errors.count)")

        return GltfImportResult(
            rayLoomScene: rlScene,
            pbrtScene: pbrtScene,
            camera: camera,
            report: report,
            summary: summary
        )
    }

    private func buildImportSummary(document: GltfDocument, fileFormat: String) -> GltfImportSummary {
        let sceneCount = document.scenes?.count ?? 0
        let nodeCount = document.nodes?.count ?? 0
        let meshCount = document.meshes?.count ?? 0
        let primitiveCount = document.meshes?.reduce(0, { $0 + $1.primitives.count }) ?? 0
        let materialCount = document.materials?.count ?? 0
        let textureCount = document.textures?.count ?? 0
        let imageCount = document.images?.count ?? 0
        let accessorCount = document.accessors?.count ?? 0
        let bufferCount = document.buffers?.count ?? 0
        let declaredBufferBytes = document.buffers?.reduce(0, { $0 + $1.byteLength }) ?? 0
        let extensionCount = document.extensionsUsed?.count ?? 0

        return GltfImportSummary(
            fileFormat: fileFormat,
            selectedSceneIndex: document.scene ?? 0,
            sceneCount: sceneCount,
            nodeCount: nodeCount,
            meshCount: meshCount,
            primitiveCount: primitiveCount,
            materialCount: materialCount,
            textureCount: textureCount,
            imageCount: imageCount,
            accessorCount: accessorCount,
            bufferCount: bufferCount,
            declaredBufferBytes: declaredBufferBytes,
            extensionCount: extensionCount
        )
    }

    private func debug(_ message: String) {
        if debugLogging {
            DiagnosticsLogger().log(.debug, "[glTF Import] \(message)")
        }
    }

    private func buildRayLoomScene(document: GltfDocument, resolver: GltfBufferResolver) throws -> RayLoomScene {
        guard let scenes = document.scenes, !scenes.isEmpty else {
            throw GltfImporterError.noScenes
        }

        let selectedSceneIndex = document.scene ?? 0
        guard selectedSceneIndex >= 0, selectedSceneIndex < scenes.count else {
            throw GltfImporterError.noScenes
        }

        let sceneDef = scenes[selectedSceneIndex]
        let rootNodeIndices = sceneDef.nodes ?? []

        let textures = try buildTextures(document: document, resolver: resolver)
        let materials = buildMaterials(document: document, textures: textures)
        let lights = buildLightsFromDocument(document: document)
        let cameras = buildCameras(document: document)
        let meshes = try buildMeshes(document: document, resolver: resolver, materials: materials)

        let nodeDefs = document.nodes ?? []
        var nodes: [RayLoomNode] = []
        nodes.reserveCapacity(nodeDefs.count)

        for (idx, nodeDef) in nodeDefs.enumerated() {
            // Preserve glTF node-local transform exactly; world transforms are expanded later.
            let transform = nodeLocalTransform(nodeDef)
            let lightIndex = parseNodeLightExtension(nodeDef)
            if let lightIndex, lightIndex >= lights.count {
                report.warning("Node \(idx) references invalid KHR_lights_punctual light index \(lightIndex).")
            }

            nodes.append(RayLoomNode(
                name: nodeDef.name ?? "Node_\(idx)",
                children: nodeDef.children ?? [],
                localTransform: transform,
                meshIndex: nodeDef.mesh,
                cameraIndex: nodeDef.camera,
                lightIndex: lightIndex
            ))
        }

        for root in rootNodeIndices where root < 0 || root >= nodes.count {
            report.error("Scene references invalid root node index \(root)", fileURL: url)
            throw GltfImporterError.invalidNodeIndex(root)
        }

        for (idx, node) in nodes.enumerated() {
            for child in node.children where child < 0 || child >= nodes.count {
                report.error("Node \(idx) references invalid child node index \(child)", fileURL: url)
                throw GltfImporterError.invalidNodeIndex(child)
            }
            if let meshIndex = node.meshIndex, (meshIndex < 0 || meshIndex >= meshes.count) {
                report.error("Node \(idx) references invalid mesh index \(meshIndex)", fileURL: url)
                throw GltfImporterError.invalidMeshIndex(meshIndex)
            }
        }

        return RayLoomScene(
            name: sceneDef.name ?? url.deletingPathExtension().lastPathComponent,
            rootNodeIndices: rootNodeIndices,
            nodes: nodes,
            meshes: meshes,
            materials: materials,
            textures: textures,
            cameras: cameras,
            lights: lights
        )
    }

    private func buildTextures(document: GltfDocument, resolver: GltfBufferResolver) throws -> [RayLoomTextureBinding] {
        let images = document.images ?? []
        let textures = document.textures ?? []
        let samplers = document.samplers ?? []

        var output: [RayLoomTextureBinding] = []
        output.reserveCapacity(textures.count)

        for (index, texture) in textures.enumerated() {
            let sampler = texture.sampler.flatMap { $0 >= 0 && $0 < samplers.count ? samplers[$0] : nil }
            if let samplerIndex = texture.sampler, sampler == nil {
                report.warning("Texture \(index) references missing sampler \(samplerIndex).")
            }

            var imagePath: String?
            var embeddedImageData: Data?
            var mimeType: String?

            if let sourceIndex = texture.source {
                if sourceIndex >= 0 && sourceIndex < images.count {
                    let image = images[sourceIndex]
                    mimeType = image.mimeType
                    if let uri = image.uri {
                        if uri.hasPrefix("data:") {
                            embeddedImageData = try decodeDataURI(uri)
                        } else {
                            if let resolvedURL = resolver.resolveExternalResourceURL(uri: uri) {
                                imagePath = resolvedURL.path
                            } else {
                                report.warning("Image \(sourceIndex) URI could not be resolved: \(uri)")
                            }
                        }
                    } else if let viewIndex = image.bufferView {
                        embeddedImageData = try resolver.bufferViewData(at: viewIndex)
                    } else {
                        report.warning("Image \(sourceIndex) has no URI and no bufferView.")
                    }
                } else {
                    report.warning("Texture \(index) references invalid image source \(sourceIndex).")
                }
            }

            output.append(RayLoomTextureBinding(
                name: texture.name ?? "Texture_\(index)",
                imagePath: imagePath,
                embeddedImageData: embeddedImageData,
                mimeType: mimeType,
                texCoord: 0,
                uvTransform: RayLoomUVTransform(),
                wrapS: sampler?.wrapS ?? 10497,
                wrapT: sampler?.wrapT ?? 10497,
                minFilter: sampler?.minFilter,
                magFilter: sampler?.magFilter
            ))
        }

        return output
    }

    private func buildMaterials(document: GltfDocument, textures: [RayLoomTextureBinding]) -> [RayLoomMaterial] {
        let materials = document.materials ?? []
        var output: [RayLoomMaterial] = []
        output.reserveCapacity(max(1, materials.count))

        if materials.isEmpty {
            output.append(RayLoomMaterial(name: "DefaultMaterial"))
            return output
        }

        for (idx, material) in materials.enumerated() {
            let pbr = material.pbrMetallicRoughness
            let baseColorFactor = pbr?.baseColorFactor ?? [1, 1, 1, 1]
            let emissive = material.emissiveFactor ?? [0, 0, 0]

            var rl = RayLoomMaterial(
                name: material.name ?? "Material_\(idx)",
                baseColor: simd_float4(
                    baseColorFactor.count > 0 ? baseColorFactor[0] : 1,
                    baseColorFactor.count > 1 ? baseColorFactor[1] : 1,
                    baseColorFactor.count > 2 ? baseColorFactor[2] : 1,
                    baseColorFactor.count > 3 ? baseColorFactor[3] : 1
                ),
                metallic: pbr?.metallicFactor ?? 1.0,
                roughness: pbr?.roughnessFactor ?? 1.0,
                emissive: simd_float3(
                    emissive.count > 0 ? emissive[0] : 0,
                    emissive.count > 1 ? emissive[1] : 0,
                    emissive.count > 2 ? emissive[2] : 0
                ),
                alphaMode: material.alphaMode ?? "OPAQUE",
                alphaCutoff: material.alphaCutoff ?? 0.5,
                doubleSided: material.doubleSided ?? false,
                baseColorTexture: pbr?.baseColorTexture?.index,
                metallicRoughnessTexture: pbr?.metallicRoughnessTexture?.index,
                normalTexture: material.normalTexture?.index,
                occlusionTexture: material.occlusionTexture?.index,
                emissiveTexture: material.emissiveTexture?.index
            )

            if let measured = measuredMaterialReference(from: material.extensions) {
                rl.measured = measured
            }

            if let info = pbr?.baseColorTexture {
                let transform = textureTransform(from: info.extensions)
                if transform.rotation != 0 {
                    report.warning("KHR_texture_transform rotation is parsed but renderer-side UV rotation is not fully supported yet.")
                }
                if info.index >= 0 && info.index < textures.count {
                    rl.baseColorTexture = info.index
                }
            }
            output.append(rl)
        }

        return output
    }

    private func measuredMaterialReference(from extensions: [String: JSONValue]?) -> MeasuredMaterialReference? {
        guard let extensions else { return nil }
        let ext = extensions["RAYLOOM_measured_material"]
            ?? extensions["EXT_rayloom_measured_material"]
            ?? extensions["measuredMaterial"]
        guard let obj = ext?.objectValue else { return nil }

        let catalog = obj["catalog"]?.stringValue ?? "rgl"
        let id = obj["id"]?.stringValue
            ?? obj["name"]?.stringValue
            ?? obj["material"]?.stringValue
        guard let id else {
            report.warning("Measured material extension is missing an id/name; falling back to PBR material.", fileURL: url)
            return nil
        }

        let variantRaw = obj["variant"]?.stringValue
            ?? obj["color"]?.stringValue
            ?? "spectral"
        let variant = MeasuredMaterialVariant(rawValue: variantRaw.lowercased()) ?? .spectral
        let localPath = resolveSceneRelativePath(obj["localPath"]?.stringValue ?? obj["filename"]?.stringValue)
        let remoteURL = obj["url"]?.stringValue
        let downloadIfNeeded = obj["downloadIfNeeded"]?.boolValue ?? true

        return MeasuredMaterialReference(
            catalog: catalog,
            id: id,
            variant: variant,
            localPath: localPath,
            remoteURL: remoteURL,
            downloadIfNeeded: downloadIfNeeded
        )
    }

    private func resolveSceneRelativePath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("/") { return path }
        return url.deletingLastPathComponent().appendingPathComponent(path).path
    }

    private func buildCameras(document: GltfDocument) -> [RayLoomCamera] {
        let cameras = document.cameras ?? []
        var output: [RayLoomCamera] = []
        output.reserveCapacity(cameras.count)

        for (index, camera) in cameras.enumerated() {
            if camera.type == "perspective", let p = camera.perspective {
                output.append(RayLoomCamera(
                    name: camera.name ?? "Camera_\(index)",
                    type: camera.type,
                    perspective: RayLoomPerspectiveCamera(
                        yfovRadians: p.yfov,
                        aspectRatio: p.aspectRatio,
                        znear: p.znear,
                        zfar: p.zfar
                    )
                ))
            } else {
                report.warning("Camera type \(camera.type) is not supported for rendering and will be ignored.")
            }
        }

        return output
    }

    private func buildLightsFromDocument(document: GltfDocument) -> [RayLoomPunctualLight] {
        guard let rootExtensions = document.extensions,
              let ext = rootExtensions["KHR_lights_punctual"]?.objectValue,
              let lights = ext["lights"]?.arrayValue else {
            return []
        }

        var output: [RayLoomPunctualLight] = []
        output.reserveCapacity(lights.count)

        for (idx, lightJSON) in lights.enumerated() {
            guard let light = GltfKHRLightsPunctualLight(json: lightJSON) else {
                report.warning("Invalid KHR_lights_punctual light at index \(idx).")
                continue
            }
            output.append(RayLoomPunctualLight(
                name: light.name ?? "Light_\(idx)",
                type: light.type,
                color: light.color,
                intensity: light.intensity,
                range: light.range,
                spotInnerCone: light.spotInnerCone,
                spotOuterCone: light.spotOuterCone
            ))
        }

        return output
    }

    private func buildMeshes(document: GltfDocument,
                             resolver: GltfBufferResolver,
                             materials: [RayLoomMaterial]) throws -> [RayLoomMesh] {
        let meshDefs = document.meshes ?? []
        var output: [RayLoomMesh] = []
        output.reserveCapacity(meshDefs.count)

        for (meshIndex, meshDef) in meshDefs.enumerated() {
            var primitives: [RayLoomPrimitive] = []

            for (primitiveIndex, primitiveDef) in meshDef.primitives.enumerated() {
                if let targets = primitiveDef.targets, !targets.isEmpty {
                    report.warning("Mesh \(meshIndex) primitive \(primitiveIndex) has morph targets which are not supported and were ignored.")
                }
                let mode = primitiveDef.mode ?? 4
                guard mode == 4 else {
                    report.warning("Mesh \(meshIndex) primitive \(primitiveIndex) has unsupported mode \(mode); only TRIANGLES (4) is imported.")
                    continue
                }

                guard let positionAccessor = primitiveDef.attributes["POSITION"] else {
                    report.warning("Mesh \(meshIndex) primitive \(primitiveIndex) has no POSITION attribute and was skipped.")
                    continue
                }

                let positions = try resolver.decodeVec3(accessorIndex: positionAccessor)
                var normals = primitiveDef.attributes["NORMAL"].flatMap { try? resolver.decodeVec3(accessorIndex: $0) }
                let tangents = primitiveDef.attributes["TANGENT"].flatMap { try? resolver.decodeVec4(accessorIndex: $0) }
                let uv0 = primitiveDef.attributes["TEXCOORD_0"].flatMap { try? resolver.decodeVec2(accessorIndex: $0) }
                let uv1 = primitiveDef.attributes["TEXCOORD_1"].flatMap { try? resolver.decodeVec2(accessorIndex: $0) }
                let colors = primitiveDef.attributes["COLOR_0"].flatMap { try? resolver.decodeVec4(accessorIndex: $0) }

                if primitiveDef.attributes["JOINTS_0"] != nil || primitiveDef.attributes["WEIGHTS_0"] != nil {
                    report.warning("Skinned mesh attributes (JOINTS_0/WEIGHTS_0) are parsed but ignored in this static importer.")
                }

                let indices: [UInt32]
                if let indexAccessor = primitiveDef.indices {
                    indices = try resolver.decodeIndices(accessorIndex: indexAccessor)
                } else {
                    indices = (0..<UInt32(positions.count)).map { $0 }
                }

                if indices.contains(where: { Int($0) >= positions.count }) {
                    report.error("Mesh \(meshIndex) primitive \(primitiveIndex) has indices outside POSITION bounds.", fileURL: url)
                    continue
                }

                if normals == nil {
                    normals = computeVertexNormals(positions: positions, indices: indices)
                }

                let materialIndex = primitiveDef.material
                if let materialIndex, (materialIndex < 0 || materialIndex >= materials.count) {
                    report.warning("Primitive references invalid material index \(materialIndex); default material will be used.")
                }

                var finalTangents = tangents
                if finalTangents == nil,
                   let uv0,
                   let normals,
                   let validMaterialIndex = materialIndex,
                   validMaterialIndex >= 0,
                   validMaterialIndex < materials.count,
                   materials[validMaterialIndex].normalTexture != nil {
                    finalTangents = computeTangents(positions: positions, normals: normals, uv: uv0, indices: indices)
                }

                primitives.append(RayLoomPrimitive(
                    positions: positions,
                    normals: normals,
                    tangents: finalTangents,
                    uv0: uv0,
                    uv1: uv1,
                    colors: colors,
                    indices: indices,
                    materialIndex: materialIndex
                ))
            }

            output.append(RayLoomMesh(name: meshDef.name ?? "Mesh_\(meshIndex)", primitives: primitives))
        }

        return output
    }

    private func buildPBRTScene(from rlScene: RayLoomScene) -> (PBRTScene, Camera) {
        // Convert DAG/hierarchy into per-node world matrices once, then consume for mesh/camera/light conversion.
        let worldMatrices = computeWorldMatrices(nodes: rlScene.nodes, roots: rlScene.rootNodeIndices)

        var primitives: [Primitive] = []
        var lights: [Light] = []

        for (nodeIndex, node) in rlScene.nodes.enumerated() {
            let worldMatrix = worldMatrices[nodeIndex] ?? matrix_identity_float4x4
            let objectToWorld = simdToTransform(worldMatrix)
            let worldToObject = objectToWorld.inverse()

            if let meshIndex = node.meshIndex,
               meshIndex >= 0,
               meshIndex < rlScene.meshes.count {
                let mesh = rlScene.meshes[meshIndex]

                for primitive in mesh.primitives {
                    guard !primitive.positions.isEmpty, !primitive.indices.isEmpty else { continue }

                    let points = primitive.positions.map { Point3f($0.x, $0.y, $0.z) }
                    let indices = primitive.indices.map { Int($0) }
                    let normals = primitive.normals?.map { Normal3f($0.x, $0.y, $0.z) }
                    let uv = primitive.uv0?.map { (u: $0.x, v: $0.y) }

                    let triangleMesh = TriangleMesh(
                        nTriangles: indices.count / 3,
                        nVertices: points.count,
                        vertexIndices: indices,
                        p: points,
                        n: normals,
                        uv: uv,
                        reverseOrientation: false
                    )

                    let material = materialForPrimitive(primitive, in: rlScene)

                    primitives.append(MeshPrimitive(
                        mesh: triangleMesh,
                        material: material,
                        objectToWorld: objectToWorld,
                        worldToObject: worldToObject
                    ))
                }
            }

            if let lightIndex = node.lightIndex,
               lightIndex >= 0,
               lightIndex < rlScene.lights.count {
                let l = rlScene.lights[lightIndex]
                let color = Spectrumf(values: [l.color.x * l.intensity, l.color.y * l.intensity, l.color.z * l.intensity, 1.0])
                let position = Point3f(worldMatrix.columns.3.x, worldMatrix.columns.3.y, worldMatrix.columns.3.z)

                switch l.type {
                case "point":
                    lights.append(PointLight(pLight: position, i: color))
                case "directional":
                    let dir = simd_normalize(simd_make_float3(-worldMatrix.columns.2.x, -worldMatrix.columns.2.y, -worldMatrix.columns.2.z))
                    lights.append(DistantLight(wLight: Vector3f(dir.x, dir.y, dir.z), l: color))
                case "spot":
                    let lightTransform = simdToTransform(worldMatrix)
                    let cone = l.spotOuterCone ?? 0.7853982
                    let inner = l.spotInnerCone ?? cone * 0.5
                    lights.append(SpotLight(
                        pObjToWorld: lightTransform,
                        I: color,
                        totalWidth: cone * 180.0 / Float.pi,
                        falloffStart: inner * 180.0 / Float.pi
                    ))
                default:
                    report.warning("Unsupported punctual light type \(l.type); skipping.")
                }
            }
        }

        if primitives.isEmpty {
            // Keep rendering stable even for empty glTF files.
            let identity = Transform()
            let fallbackSphere = Sphere(
                objectToWorld: identity,
                worldToObject: identity,
                reverseOrientation: false,
                radius: 1,
                zMin: -1,
                zMax: 1,
                phiMax: 360
            )
            let fallbackMaterial = MatteMaterial(
                kd: ConstantTexture(value: Spectrumf(values: [0.5, 0.5, 0.5, 1])),
                sigma: ConstantTexture(value: 0)
            )
            primitives.append(GeometricPrimitive(shape: fallbackSphere, material: fallbackMaterial))
            report.warning("glTF scene had no renderable primitives; inserted fallback sphere.")
        }

        let aggregate = BVHAccel(primitives: primitives)
        let dedup = deduplicateMaterials(aggregate: aggregate, existingNamedMaterials: [:])
        let scene = PBRTScene(aggregate: aggregate, lights: lights, namedMaterials: dedup.namedMaterials)
        let camera = cameraForScene(rlScene: rlScene, worldMatrices: worldMatrices)
        return (scene, camera)
    }

    private func cameraForScene(rlScene: RayLoomScene, worldMatrices: [Int: simd_float4x4]) -> Camera {
        if let nodeIndex = rlScene.nodes.indices.first(where: { idx in
            guard let cameraIndex = rlScene.nodes[idx].cameraIndex else {
                return false
            }
            return cameraIndex >= 0 && cameraIndex < rlScene.cameras.count
        }),
        let cameraIndex = rlScene.nodes[nodeIndex].cameraIndex {
            let cameraDef = rlScene.cameras[cameraIndex]
            if cameraDef.type == "perspective", let p = cameraDef.perspective {
                let world = worldMatrices[nodeIndex] ?? matrix_identity_float4x4
                let cameraToWorld = simdToTransform(world)
                let aspect = p.aspectRatio ?? (Float(targetResolution.x) / max(1, Float(targetResolution.y)))
                let screenWindow = makeScreenWindow(aspect: aspect)
                return PerspectiveCamera(
                    cameraToWorld: cameraToWorld,
                    screenWindow: screenWindow,
                    shutterOpen: 0,
                    shutterClose: 1,
                    lensRadius: 0,
                    focalDistance: 10,
                    fov: p.yfovRadians * 180.0 / Float.pi,
                    fullResolution: targetResolution
                )
            }
        }

        // Fallback camera looking at origin.
        let cameraToWorld = Transform(Matrix4x4([
            [1, 0, 0, 0],
            [0, 1, 0, 1],
            [0, 0, 1, 5],
            [0, 0, 0, 1]
        ]))
        let aspect = Float(targetResolution.x) / max(1, Float(targetResolution.y))
        let screenWindow = makeScreenWindow(aspect: aspect)
        return PerspectiveCamera(
            cameraToWorld: cameraToWorld,
            screenWindow: screenWindow,
            shutterOpen: 0,
            shutterClose: 1,
            lensRadius: 0,
            focalDistance: 10,
            fov: 60,
            fullResolution: targetResolution
        )
    }

    private func makeScreenWindow(aspect: Float) -> Bounds3f {
        if aspect > 1 {
            return Bounds3f(Point3f(-aspect, -1, 0), Point3f(aspect, 1, 0))
        }
        return Bounds3f(Point3f(-1, -1/aspect, 0), Point3f(1, 1/aspect, 0))
    }

    private func materialForPrimitive(_ primitive: RayLoomPrimitive, in scene: RayLoomScene) -> Material {
        guard let materialIndex = primitive.materialIndex,
              materialIndex >= 0,
              materialIndex < scene.materials.count else {
            return MatteMaterial(
                kd: ConstantTexture(value: Spectrumf(values: [0.7, 0.7, 0.7, 1])),
                sigma: ConstantTexture(value: 0)
            )
        }

        let m = scene.materials[materialIndex]

        if let measured = m.measured {
            do {
                return try MeasuredMaterialResolver.shared.material(for: measured)
            } catch {
                report.warning("Failed to resolve measured material '\(measured.catalog)/\(measured.id)': \(error.localizedDescription). Falling back to PBR material.", fileURL: url)
            }
        }

        // Compatibility-first mapping to existing renderer materials.
        let kd = ConstantTexture(value: Spectrumf(values: [m.baseColor.x, m.baseColor.y, m.baseColor.z, 1]))
        let roughness = ConstantTexture(value: max(0.0001, m.roughness))

        if m.metallic > 0.7 {
            let eta = ConstantTexture(value: Spectrumf(values: [max(0.01, m.baseColor.x), max(0.01, m.baseColor.y), max(0.01, m.baseColor.z), 1]))
            let k = ConstantTexture(value: Spectrumf(values: [1.5, 1.5, 1.5, 1]))
            return MetalMaterial(eta: eta, k: k, uRoughness: roughness, vRoughness: roughness, remapRoughness: true)
        }

        let ks = ConstantTexture(value: Spectrumf(values: [0.04, 0.04, 0.04, 1]))
        return PlasticMaterial(kd: kd, ks: ks, roughness: roughness)
    }

    private func computeWorldMatrices(nodes: [RayLoomNode], roots: [Int]) -> [Int: simd_float4x4] {
        var result: [Int: simd_float4x4] = [:]

        func dfs(_ idx: Int, _ parent: simd_float4x4) {
            guard idx >= 0, idx < nodes.count else { return }
            let node = nodes[idx]
            // glTF composes child world as parent * local (column-major convention).
            let world = simd_mul(parent, node.localTransform)
            result[idx] = world
            for child in node.children {
                dfs(child, world)
            }
        }

        for root in roots {
            dfs(root, matrix_identity_float4x4)
        }
        if roots.isEmpty {
            for i in nodes.indices where result[i] == nil {
                dfs(i, matrix_identity_float4x4)
            }
        }

        return result
    }

    private func nodeLocalTransform(_ node: GltfNodeDef) -> simd_float4x4 {
        if let matrix = node.matrix, matrix.count == 16 {
            return simd_float4x4(
                simd_float4(matrix[0], matrix[1], matrix[2], matrix[3]),
                simd_float4(matrix[4], matrix[5], matrix[6], matrix[7]),
                simd_float4(matrix[8], matrix[9], matrix[10], matrix[11]),
                simd_float4(matrix[12], matrix[13], matrix[14], matrix[15])
            )
        }

        let t = node.translation ?? [0, 0, 0]
        let r = node.rotation ?? [0, 0, 0, 1]
        let s = node.scale ?? [1, 1, 1]

        let translation = simd_float4x4(
            simd_float4(1, 0, 0, 0),
            simd_float4(0, 1, 0, 0),
            simd_float4(0, 0, 1, 0),
            simd_float4(t[0], t[1], t[2], 1)
        )

        let q = simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3])
        let rotation = simd_float4x4(q)

        let scale = simd_float4x4(
            simd_float4(s[0], 0, 0, 0),
            simd_float4(0, s[1], 0, 0),
            simd_float4(0, 0, s[2], 0),
            simd_float4(0, 0, 0, 1)
        )

        // glTF TRS order is T * R * S.
        return simd_mul(simd_mul(translation, rotation), scale)
    }

    private func simdToTransform(_ m: simd_float4x4) -> Transform {
        let matrix = Matrix4x4([
            [m.columns.0.x, m.columns.1.x, m.columns.2.x, m.columns.3.x],
            [m.columns.0.y, m.columns.1.y, m.columns.2.y, m.columns.3.y],
            [m.columns.0.z, m.columns.1.z, m.columns.2.z, m.columns.3.z],
            [m.columns.0.w, m.columns.1.w, m.columns.2.w, m.columns.3.w],
        ])
        return Transform(matrix)
    }

    private func parseNodeLightExtension(_ node: GltfNodeDef) -> Int? {
        guard let ext = node.extensions?["KHR_lights_punctual"]?.objectValue else {
            return nil
        }
        return ext["light"]?.intValue
    }

    private func textureTransform(from extensions: [String: JSONValue]?) -> GltfKHRTextureTransform {
        guard let ext = extensions?["KHR_texture_transform"],
              let transform = GltfKHRTextureTransform(json: ext) else {
            return GltfKHRTextureTransform()
        }
        return transform
    }

    private func decodeDataURI(_ uri: String) throws -> Data {
        guard let comma = uri.firstIndex(of: ",") else {
            throw GltfImporterError.invalidJSON
        }
        let meta = uri[..<comma]
        let payload = String(uri[uri.index(after: comma)...])
        if meta.contains(";base64"), let data = Data(base64Encoded: payload) {
            return data
        }
        return Data(payload.utf8)
    }

    private func computeVertexNormals(positions: [simd_float3], indices: [UInt32]) -> [simd_float3] {
        var normals = [simd_float3](repeating: simd_float3(0, 0, 0), count: positions.count)

        var i = 0
        while i + 2 < indices.count {
            let i0 = Int(indices[i])
            let i1 = Int(indices[i + 1])
            let i2 = Int(indices[i + 2])
            if i0 < positions.count && i1 < positions.count && i2 < positions.count {
                let e1 = positions[i1] - positions[i0]
                let e2 = positions[i2] - positions[i0]
                // Face normal weighted by triangle area (magnitude of cross product).
                let n = simd_cross(e1, e2)
                normals[i0] += n
                normals[i1] += n
                normals[i2] += n
            }
            i += 3
        }

        for idx in normals.indices {
            let len = simd_length(normals[idx])
            normals[idx] = len > 0 ? (normals[idx] / len) : simd_float3(0, 1, 0)
        }

        return normals
    }

    private func computeTangents(positions: [simd_float3],
                                 normals: [simd_float3],
                                 uv: [simd_float2],
                                 indices: [UInt32]) -> [simd_float4] {
        guard positions.count == normals.count, positions.count == uv.count else {
            return []
        }

        var tan1 = [simd_float3](repeating: .zero, count: positions.count)
        var tan2 = [simd_float3](repeating: .zero, count: positions.count)

        var i = 0
        while i + 2 < indices.count {
            let i0 = Int(indices[i])
            let i1 = Int(indices[i + 1])
            let i2 = Int(indices[i + 2])
            if i0 < positions.count && i1 < positions.count && i2 < positions.count {
                let p0 = positions[i0]
                let p1 = positions[i1]
                let p2 = positions[i2]

                let w0 = uv[i0]
                let w1 = uv[i1]
                let w2 = uv[i2]

                let e1 = p1 - p0
                let e2 = p2 - p0

                let x1 = w1.x - w0.x
                let x2 = w2.x - w0.x
                let y1 = w1.y - w0.y
                let y2 = w2.y - w0.y

                let denom = (x1 * y2 - x2 * y1)
                let r: Float = abs(denom) > 1e-8 ? (1.0 / denom) : 0

                // Standard UV gradient tangent basis accumulation (MikkTSpace-style shape).
                let sdir = (e1 * y2 - e2 * y1) * r
                let tdir = (e2 * x1 - e1 * x2) * r

                tan1[i0] += sdir
                tan1[i1] += sdir
                tan1[i2] += sdir

                tan2[i0] += tdir
                tan2[i1] += tdir
                tan2[i2] += tdir
            }
            i += 3
        }

        var tangents = [simd_float4](repeating: simd_float4(1, 0, 0, 1), count: positions.count)

        for idx in positions.indices {
            let n = normals[idx]
            let t = tan1[idx]
            // Gram-Schmidt orthogonalize T against N, then encode handedness in .w.
            let tangent = simd_normalize(t - n * simd_dot(n, t))
            let handedness: Float = simd_dot(simd_cross(n, t), tan2[idx]) < 0 ? -1 : 1
            tangents[idx] = simd_float4(tangent.x, tangent.y, tangent.z, handedness)
        }

        return tangents
    }
}
