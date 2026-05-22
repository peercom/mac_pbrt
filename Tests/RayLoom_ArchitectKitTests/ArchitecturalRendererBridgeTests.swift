import Foundation
import RayLoom_Core
import Testing
@testable import RayLoom_ArchitectKit

@Test func rendererBridgeBuildsSceneIntentFromProjectImportEnvironmentAndPreset() {
    let cameraID = UUID(uuidString: "00000000-0000-0000-0000-000000000401")!
    let presetID = UUID(uuidString: "00000000-0000-0000-0000-000000000402")!
    let project = ArchitecturalProject(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000403")!,
        name: "Museum Wing",
        location: GeoLocation(latitude: 48.2, longitude: 16.3, timeZoneIdentifier: "Europe/Vienna"),
        orientation: ProjectOrientation(trueNorthDegrees: 350, projectNorthOffsetDegrees: 25),
        units: .feet,
        cameras: [
            ArchitecturalCameraDescriptor(
                id: cameraID,
                name: "Interior",
                projection: .twoPointPerspective,
                focalLengthMillimeters: 32,
                verticalShift: 0.08,
                horizontalShift: -0.03
            )
        ],
        renderPresets: []
    )
    let summary = CADBIMImportSummary(
        format: .obj,
        sourceName: "museum.obj",
        geometryFidelity: .exactPreview,
        bounds: CADBIMImportBounds(minX: -2, minY: 0, minZ: -4, maxX: 8, maxY: 5, maxZ: 6),
        materialPreviews: [CADBIMImportedMaterial(name: "Concrete")],
        lightPreviews: [CADBIMImportedLight(name: "Pendant", type: .point)],
        assetReferences: [CADBIMImportAssetReference(kind: .texture, path: "concrete.png", exists: true)],
        objectPreviews: [CADBIMImportedObject(name: "Wall", kind: .object, triangleCount: 8, materialName: "Concrete")],
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Wall",
                objectKind: .object,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0),
                        b: CADBIMPreviewVertex(x: 1, y: 0, z: 0),
                        c: CADBIMPreviewVertex(x: 1, y: 1, z: 0),
                        materialName: "Concrete"
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 8,
        materialCount: 1,
        lightCount: 1
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "museum.obj",
        sourcePath: "/tmp/museum.obj",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(
            direction: SIMD3<Double>(0.2, 0.7, -0.68),
            illuminanceLux: 90_000,
            colorTemperatureKelvin: 5_600
        ),
        skyLuminanceCandelaPerSquareMeter: 6_500,
        groundAlbedo: 0.24,
        exposureEV: -0.5
    )
    let preset = ArchitecturalRenderPreset(
        id: presetID,
        name: "Interior Draft",
        quality: .draft,
        samplesPerPixel: 96,
        maxDepth: 8,
        denoisingEnabled: true,
        outputFormat: .png
    )

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: cameraID,
        importedScene: importedScene,
        environment: environment,
        preset: preset
    )

    #expect(intent.projectName == "Museum Wing")
    #expect(intent.unitScaleToMeters == ArchitecturalUnit.feet.metersPerUnit)
    #expect(intent.rendererNorthDegrees == 15)
    #expect(intent.camera?.verticalCorrectionEnabled == true)
    #expect(intent.camera?.focalLengthMillimeters == 32)
    #expect(intent.environment.sunIlluminanceLux == 90_000)
    #expect(intent.importSource?.sourcePath == "/tmp/museum.obj")
    #expect(intent.importSource?.geometryFidelity == .exactPreview)
    #expect(intent.importSource?.objects.first?.materialName == "Concrete")
    #expect(intent.importSource?.previewMeshes.first?.triangles.first?.materialName == "Concrete")
    #expect(intent.renderPreset.presetID == presetID)
    #expect(intent.renderPreset.samplesPerPixel == 96)
    #expect(intent.isRenderable)
}

@Test func rendererSceneExporterWritesOBJMTLAndManifestForRenderableImports() throws {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Atrium")
    let solar = SolarPosition(altitudeDegrees: 35,
                              azimuthDegrees: 140,
                              projectAzimuthDegrees: 132,
                              direction: SIMD3<Double>(0.5, 0.57, -0.65))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let material = CADBIMImportedMaterial(name: "Low Iron Glass",
                                          baseColor: CADBIMLinearColor(red: 0.62, green: 0.8, blue: 0.9),
                                          roughness: 0.12,
                                          metallic: 0,
                                          opacity: 0.48,
                                          textureReferences: ["baseColor:textures/glass_base.png"])
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "atrium.glb",
        geometryFidelity: .exactPreview,
        materialPreviews: [material],
        objectPreviews: [CADBIMImportedObject(name: "Facade Bay", kind: .mesh, triangleCount: 2, materialName: material.name)],
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Facade Bay",
                objectKind: .mesh,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0, textureU: 0, textureV: 0, normalX: 0, normalY: 0, normalZ: 1),
                        b: CADBIMPreviewVertex(x: 2, y: 0, z: 0, textureU: 1, textureV: 0, normalX: 0, normalY: 0, normalZ: 1),
                        c: CADBIMPreviewVertex(x: 2, y: 3, z: 0, textureU: 1, textureV: 1, normalX: 0, normalY: 0, normalZ: 1),
                        materialName: material.name
                    ),
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0, textureU: 0, textureV: 0, normalX: 0, normalY: 0, normalZ: 1),
                        b: CADBIMPreviewVertex(x: 2, y: 3, z: 0, textureU: 1, textureV: 1, normalX: 0, normalY: 0, normalZ: 1),
                        c: CADBIMPreviewVertex(x: 0, y: 3, z: 0, textureU: 0, textureV: 1, normalX: 0, normalY: 0, normalZ: 1),
                        materialName: material.name
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 2,
        materialCount: 1
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "atrium.glb",
        sourcePath: "/tmp/atrium.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset
    )
    let frame = ArchitecturalRenderFrame(label: "2025-03-20 12:00",
                                         date: date,
                                         solarPosition: solar,
                                         environment: environment,
                                         renderIntent: intent)
    let job = ArchitecturalRenderJob(kind: .singleFrame,
                                     name: "Atrium Render",
                                     preset: preset,
                                     frames: [frame])
    let packet = try #require(ArchitecturalRenderQueue(jobs: [job]).nextExecutionPacket)
    let directory = try temporaryRendererExportDirectory()

    let artifact = try ArchitecturalRendererSceneExporter().export(packet: packet, to: directory)
    let obj = try String(contentsOf: artifact.objURL, encoding: .utf8)
    let mtl = try String(contentsOf: artifact.mtlURL, encoding: .utf8)
    let manifest = try String(contentsOf: artifact.manifestURL, encoding: .utf8)

    #expect(artifact.triangleCount == 2)
    #expect(artifact.materialCount == 1)
    #expect(obj.contains("mtllib Atrium-Render-2025-03-20-12-00.mtl"))
    #expect(obj.contains("o Facade_Bay"))
    #expect(obj.contains("usemtl Low_Iron_Glass"))
    #expect(obj.contains("v 2.000000 3.000000 0.000000"))
    #expect(obj.contains("vt 1.000000 1.000000"))
    #expect(obj.contains("vn 0.000000 0.000000 1.000000"))
    #expect(obj.contains("f 1/1/1 2/2/2 3/3/3"))
    #expect(obj.contains("f 4/4/4 5/5/5 6/6/6"))
    #expect(mtl.contains("newmtl Low_Iron_Glass"))
    #expect(mtl.contains("Kd 0.620000 0.800000 0.900000"))
    #expect(mtl.contains("map_Kd textures/glass_base.png"))
    #expect(mtl.contains("d 0.480000"))
    #expect(manifest.contains("\"outputBasename\" : \"Atrium-Render-2025-03-20-12-00\""))
}

@Test func rendererSceneExporterWritesPortableMaterialTexturePaths() throws {
    let textureURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("png")
    let packet = try renderableExecutionPacket(
        textureReference: "baseColor:\(textureURL.path)",
        assetReferencePath: textureURL.path
    )

    let artifact = try ArchitecturalRendererSceneExporter().export(packet: packet, to: temporaryRendererExportDirectory())
    let mtl = try String(contentsOf: artifact.mtlURL, encoding: .utf8)

    #expect(mtl.contains("map_Kd textures/\(textureURL.lastPathComponent)"))
    #expect(!mtl.contains("map_Kd \(textureURL.path)"))
}

@Test func rendererSceneExporterRejectsInspectionOnlyImports() throws {
    let project = ArchitecturalProject()
    let preset = ArchitecturalRenderPreset.defaults[0]
    let solar = SolarPosition(altitudeDegrees: 35,
                              azimuthDegrees: 140,
                              projectAzimuthDegrees: 132,
                              direction: SIMD3<Double>(0.5, 0.57, -0.65))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let summary = CADBIMImportSummary(format: .gltf,
                                      sourceName: "proxy.glb",
                                      geometryFidelity: .proxyPreview,
                                      previewMeshes: [],
                                      meshCount: 1,
                                      triangleCount: 12)
    let importedScene = ImportedArchitecturalScene(
        sourceName: "proxy.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset
    )
    let packet = ArchitecturalRenderExecutionPacket(jobID: UUID(),
                                                    frameID: UUID(),
                                                    jobKind: .singleFrame,
                                                    jobName: "Proxy",
                                                    frameLabel: "Frame",
                                                    presetName: preset.name,
                                                    outputBasename: "Proxy-Frame",
                                                    renderIntent: intent)

    #expect(throws: ArchitecturalRendererSceneExportError.missingRenderableGeometry) {
        try ArchitecturalRendererSceneExporter().export(packet: packet, to: temporaryRendererExportDirectory())
    }
}

@Test func rendererBridgeEnrichesMatchingImportedMaterialsFromArchitecturalLibrary() throws {
    let project = ArchitecturalProject()
    let preset = ArchitecturalRenderPreset.defaults[0]
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(direction: SIMD3<Double>(0.2, 0.7, -0.68),
                                      illuminanceLux: 82_000,
                                      colorTemperatureKelvin: 5_600),
        skyLuminanceCandelaPerSquareMeter: 7_000,
        groundAlbedo: 0.24,
        exposureEV: -0.25
    )
    let importedMaterial = CADBIMImportedMaterial(name: "Low Iron Glass",
                                                  roughness: 0.5,
                                                  textureReferences: ["baseColor:textures/glass.png"])
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "glass-room.glb",
        geometryFidelity: .exactPreview,
        materialPreviews: [importedMaterial],
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Pane",
                objectKind: .mesh,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0),
                        b: CADBIMPreviewVertex(x: 1, y: 0, z: 0),
                        c: CADBIMPreviewVertex(x: 0, y: 1, z: 0),
                        materialName: importedMaterial.name
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 1,
        materialCount: 1
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "glass-room.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let descriptor = ArchitecturalMaterialDescriptor(
        name: "low iron glass",
        category: .glass,
        realWorldWidthMeters: 1.25,
        realWorldHeightMeters: 2.5,
        textureRotationDegrees: 90,
        glass: .preset(.lowIron)
    )

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset,
        materialLibrary: ArchitecturalMaterialLibrary(materials: [descriptor])
    )
    let material = try #require(intent.importSource?.materialPreviews.first)

    #expect(material.name == "Low Iron Glass")
    #expect(material.realWorldWidthMeters == 1.25)
    #expect(material.realWorldHeightMeters == 2.5)
    #expect(material.textureRotationDegrees == 90)
    #expect(material.ior == ArchitecturalGlassProperties.preset(.lowIron).ior)
    #expect(material.transmission == ArchitecturalGlassProperties.preset(.lowIron).transmission)
    #expect(material.thicknessMeters == ArchitecturalGlassProperties.preset(.lowIron).thicknessMeters)
}

@Test func rendererBridgeAppliesExplicitImportedMaterialAssignments() throws {
    let project = ArchitecturalProject()
    let preset = ArchitecturalRenderPreset.defaults[0]
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(direction: SIMD3<Double>(0.2, 0.7, -0.68),
                                      illuminanceLux: 82_000,
                                      colorTemperatureKelvin: 5_600),
        skyLuminanceCandelaPerSquareMeter: 7_000,
        groundAlbedo: 0.24,
        exposureEV: -0.25
    )
    let sourceMaterial = CADBIMImportedMaterial(name: "Material_004",
                                                roughness: 0.7)
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "lobby.glb",
        geometryFidelity: .exactPreview,
        materialPreviews: [sourceMaterial],
        objectPreviews: [CADBIMImportedObject(name: "Lobby Floor", kind: .mesh, triangleCount: 1, materialName: sourceMaterial.name)],
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Lobby Floor",
                objectKind: .mesh,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0),
                        b: CADBIMPreviewVertex(x: 1, y: 0, z: 0),
                        c: CADBIMPreviewVertex(x: 0, y: 1, z: 0),
                        materialName: sourceMaterial.name
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 1,
        materialCount: 1
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "lobby.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let terrazzoID = UUID(uuidString: "00000000-0000-0000-0000-000000000741")!
    let terrazzo = ArchitecturalMaterialDescriptor(
        id: terrazzoID,
        name: "Polished Terrazzo",
        category: .terrazzo,
        realWorldWidthMeters: 1.2,
        realWorldHeightMeters: 1.2,
        textureRotationDegrees: 15
    )
    let assignments = ArchitecturalMaterialAssignmentSet(assignments: [
        ArchitecturalMaterialAssignment(scope: .importedMaterialName,
                                        sourceName: "material_004",
                                        materialID: terrazzoID)
    ])

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset,
        materialLibrary: ArchitecturalMaterialLibrary(materials: [terrazzo]),
        materialAssignments: assignments
    )
    let material = try #require(intent.importSource?.materialPreviews.first)

    #expect(material.name == "Polished Terrazzo")
    #expect(material.realWorldWidthMeters == 1.2)
    #expect(intent.importSource?.objects.first?.materialName == "Polished Terrazzo")
    #expect(intent.importSource?.previewMeshes.first?.triangles.first?.materialName == "Polished Terrazzo")
}

@Test func rendererBridgeAppliesExplicitImportedObjectAssignments() throws {
    let project = ArchitecturalProject()
    let preset = ArchitecturalRenderPreset.defaults[0]
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(direction: SIMD3<Double>(0.2, 0.7, -0.68),
                                      illuminanceLux: 82_000,
                                      colorTemperatureKelvin: 5_600),
        skyLuminanceCandelaPerSquareMeter: 7_000,
        groundAlbedo: 0.24,
        exposureEV: -0.25
    )
    let importedMaterial = CADBIMImportedMaterial(name: "Generic Wall")
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "room.glb",
        geometryFidelity: .exactPreview,
        materialPreviews: [importedMaterial],
        objectPreviews: [CADBIMImportedObject(name: "Feature Wall", kind: .mesh, triangleCount: 1, materialName: importedMaterial.name)],
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Feature Wall",
                objectKind: .mesh,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0),
                        b: CADBIMPreviewVertex(x: 1, y: 0, z: 0),
                        c: CADBIMPreviewVertex(x: 0, y: 1, z: 0),
                        materialName: importedMaterial.name
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 1,
        materialCount: 1
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "room.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let plasterID = UUID(uuidString: "00000000-0000-0000-0000-000000000742")!
    let plaster = ArchitecturalMaterialDescriptor(
        id: plasterID,
        name: "Acoustic Plaster",
        category: .plaster,
        realWorldWidthMeters: 2,
        realWorldHeightMeters: 2
    )
    let assignments = ArchitecturalMaterialAssignmentSet(assignments: [
        ArchitecturalMaterialAssignment(scope: .importedObjectName,
                                        sourceName: "feature wall",
                                        materialID: plasterID)
    ])

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset,
        materialLibrary: ArchitecturalMaterialLibrary(materials: [plaster]),
        materialAssignments: assignments
    )

    #expect(intent.importSource?.objects.first?.materialName == "Acoustic Plaster")
    #expect(intent.importSource?.previewMeshes.first?.triangles.first?.materialName == "Acoustic Plaster")
    #expect(intent.importSource?.materialPreviews.contains { $0.name == "Acoustic Plaster" } == true)
}

@Test func coreRenderAdapterWritesDomainAgnosticRequestForRenderablePacket() throws {
    let packet = try renderableExecutionPacket()
    let directory = try temporaryRendererExportDirectory()

    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: directory)
    let requestPath = try #require(request.requestPath)
    let requestURL = URL(fileURLWithPath: requestPath)
    let decoded = try JSONDecoder().decode(RayLoomCoreRenderRequest.self, from: Data(contentsOf: requestURL))

    #expect(request.schemaVersion == 1)
    #expect(request.scene.geometryFormat == .obj)
    #expect(request.scene.geometryPath.hasSuffix(".obj"))
    #expect(request.scene.materialPath?.hasSuffix(".mtl") == true)
    #expect(request.intentManifestPath.hasSuffix(".renderintent.json"))
    #expect(request.scene.triangleCount == 1)
    #expect(request.scene.materialCount == 1)
    #expect(request.scene.materials.count == 1)
    #expect(request.camera.name == "Camera 1")
    #expect(request.environment.sunDirection == [0.2, 0.7, -0.68])
    #expect(request.settings.samplesPerPixel == packet.renderIntent.renderPreset.samplesPerPixel)
    #expect(request.settings.maxDepth == packet.renderIntent.renderPreset.maxDepth)
    #expect(decoded == request)
    #expect(FileManager.default.fileExists(atPath: request.scene.geometryPath))
    #expect(FileManager.default.fileExists(atPath: request.intentManifestPath))
}

@Test func coreRenderAdapterCopiesReferencedTextureAssetsIntoHandoff() throws {
    let sourceDirectory = try temporaryRendererExportDirectory()
    let textureDirectory = sourceDirectory.appendingPathComponent("textures", isDirectory: true)
    try FileManager.default.createDirectory(at: textureDirectory, withIntermediateDirectories: true)
    let textureURL = textureDirectory.appendingPathComponent("concrete.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureURL)
    let packet = try renderableExecutionPacket(
        sourcePath: sourceDirectory.appendingPathComponent("scene.gltf").path,
        textureReference: "baseColor:textures/concrete.png",
        assetReferencePath: "textures/concrete.png",
        assetKind: .image
    )
    let outputDirectory = try temporaryRendererExportDirectory()

    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: outputDirectory)
    let copied = try #require(request.scene.copiedTexturePaths.first)

    #expect(request.scene.copiedTexturePaths.count == 1)
    #expect(copied.hasSuffix("/textures/concrete.png"))
    #expect(FileManager.default.fileExists(atPath: copied))
    #expect(request.scene.textureSearchPaths.contains(outputDirectory.path))
}

@Test func coreRenderAdapterCopiesSemanticTextureAssetReferencesIntoHandoff() throws {
    let sourceDirectory = try temporaryRendererExportDirectory()
    let textureDirectory = sourceDirectory.appendingPathComponent("textures", isDirectory: true)
    try FileManager.default.createDirectory(at: textureDirectory, withIntermediateDirectories: true)
    let textureURL = textureDirectory.appendingPathComponent("facade_specular.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureURL)
    let packet = try renderableExecutionPacket(
        sourcePath: sourceDirectory.appendingPathComponent("scene.gltf").path,
        textureReference: "specularColor:textures/facade_specular.png",
        assetReferencePath: "specularColor:textures/facade_specular.png",
        assetKind: .texture
    )
    let outputDirectory = try temporaryRendererExportDirectory()

    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: outputDirectory)
    let copied = try #require(request.scene.copiedTexturePaths.first)

    #expect(request.scene.copiedTexturePaths.count == 1)
    #expect(copied.hasSuffix("/textures/facade_specular.png"))
    #expect(FileManager.default.fileExists(atPath: copied))
    #expect(request.scene.materials.first?.textureReferences["specularColor"] == "textures/facade_specular.png")
}

@Test func coreRenderAdapterDoesNotCopyEscapedTextureAssetReferencesIntoHandoff() throws {
    let rootDirectory = try temporaryRendererExportDirectory()
    let sourceDirectory = rootDirectory.appendingPathComponent("Scene", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: rootDirectory.appendingPathComponent("outside.png"))
    let packet = try renderableExecutionPacket(
        sourcePath: sourceDirectory.appendingPathComponent("scene.gltf").path,
        textureReference: "baseColor:../outside.png",
        assetReferencePath: "../outside.png",
        assetKind: .image
    )
    let outputDirectory = try temporaryRendererExportDirectory()

    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: outputDirectory)
    let artifactDirectory = URL(fileURLWithPath: request.scene.geometryPath).deletingLastPathComponent()

    #expect(request.scene.copiedTexturePaths.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: artifactDirectory.appendingPathComponent("textures/outside.png").path))
    #expect(!request.scene.textureSearchPaths.contains(rootDirectory.path))
    #expect(request.scene.materials.first?.textureReferences["baseColor"] == "textures/outside.png")
}

@Test func coreRenderAdapterCarriesImportedPBRMaterialsIntoCoreRequest() throws {
    let packet = try renderableExecutionPacket(
        material: CADBIMImportedMaterial(
            name: "Tinted Low Iron Glass",
            baseColor: CADBIMLinearColor(red: 0.42, green: 0.71, blue: 0.82),
            roughness: 0.18,
            metallic: 0.03,
            opacity: 0.56,
            textureReferences: [
                "baseColor:textures/glass_base.png",
                "normal:textures/glass_normal.png",
                "metallicRoughness:textures/glass_mr.png"
            ],
            realWorldWidthMeters: 1.2,
            realWorldHeightMeters: 2.4,
            textureRotationDegrees: 45,
            ior: 1.52,
            transmission: 0.72,
            absorption: 0.08,
            thicknessMeters: 0.012,
            shadowTransparency: 0.64
        )
    )

    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: temporaryRendererExportDirectory())
    let material = try #require(request.scene.materials.first)

    #expect(request.scene.materials.count == 1)
    #expect(material.name == "Tinted Low Iron Glass")
    #expect(material.baseColor == [0.42, 0.71, 0.82])
    #expect(material.roughness == 0.18)
    #expect(material.metallic == 0.03)
    #expect(material.opacity == 0.56)
    #expect(material.textureReferences["baseColor"] == "textures/glass_base.png")
    #expect(material.textureReferences["normal"] == "textures/glass_normal.png")
    #expect(material.textureReferences["metallicRoughness"] == "textures/glass_mr.png")
    #expect(material.textureScaleMeters == [1.2, 2.4])
    #expect(material.textureRotationDegrees == 45)
    #expect(material.ior == 1.52)
    #expect(material.transmission == 0.72)
    #expect(material.absorption == 0.08)
    #expect(material.thicknessMeters == 0.012)
    #expect(material.shadowTransparency == 0.64)
}

@Test func coreRenderAdapterCarriesImportedLightsIntoCoreRequest() throws {
    let light = CADBIMImportedLight(name: "Warm Pendant",
                                    type: .spot,
                                    color: CADBIMLinearColor(red: 1, green: 0.82, blue: 0.58),
                                    intensity: 450,
                                    range: 9,
                                    innerConeAngle: 0.25,
                                    outerConeAngle: 0.7,
                                    position: [2, 3, 4],
                                    direction: [0, -1, 0])
    let packet = try renderableExecutionPacket(lightPreviews: [light])
    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: temporaryRendererExportDirectory())
    let coreLight = try #require(request.scene.lights.first)

    #expect(request.scene.lights.count == 1)
    #expect(coreLight.name == "Warm Pendant")
    #expect(coreLight.type == "spot")
    #expect(coreLight.color == [1, 0.82, 0.58])
    #expect(coreLight.intensity == 450)
    #expect(coreLight.range == 9)
    #expect(coreLight.innerConeAngle == 0.25)
    #expect(coreLight.outerConeAngle == 0.7)
    #expect(coreLight.position == [2, 3, 4])
    #expect(coreLight.direction == [0, -1, 0])
}

@Test func coreRenderAdapterCarriesArchitecturalLightingFixturesIntoCoreRequest() throws {
    let iesURL = try temporaryIESFile()
    let fixture = ArchitecturalLightFixture(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000652")!,
        name: "Gallery Downlight",
        type: .iesFixture,
        group: .interiorLighting,
        positionMeters: SIMD3<Double>(1.5, 2.9, -0.75),
        direction: SIMD3<Double>(0.2, -1, 0),
        rangeMeters: 9.5,
        beamAngleDegrees: 58,
        intensityValue: 950,
        intensityUnit: .lumens,
        kelvin: 3000,
        dimming: 0.5,
        iesProfile: IESProfileReference(displayName: "Wide Beam",
                                         fileBookmark: iesURL.path,
                                         manufacturer: "Acme")
    )
    let packet = try renderableExecutionPacket(lightingPlan: ArchitecturalLightingPlan(fixtures: [fixture]))

    let request = try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: temporaryRendererExportDirectory())
    let coreLight = try #require(request.scene.lights.first)

    #expect(request.scene.lights.count == 1)
    #expect(coreLight.name == "Gallery Downlight")
    #expect(coreLight.type == "iesFixture")
    #expect(coreLight.intensity == 950)
    #expect(coreLight.intensityUnit == "lumens")
    #expect(coreLight.effectiveLumens == 475)
    #expect(coreLight.colorTemperatureKelvin == 3000)
    #expect(coreLight.color[0] > coreLight.color[2])
    #expect(coreLight.group == "Interior Lighting")
    #expect(coreLight.iesProfileName == "Wide Beam")
    #expect(coreLight.iesProfilePath == iesURL.path)
    #expect(coreLight.manufacturer == "Acme")
    #expect(coreLight.range == 9.5)
    #expect(abs((coreLight.outerConeAngle ?? 0) - (58 * Double.pi / 180)) < 0.0001)
    #expect(coreLight.position == [1.5, 2.9, -0.75])
    #expect(abs((coreLight.direction?[0] ?? 0) - 0.1961161351) < 0.0001)
    #expect(abs((coreLight.direction?[1] ?? 0) + 0.9805806757) < 0.0001)
    #expect(coreLight.photometricDistribution?.format == "IES")
    #expect(coreLight.photometricDistribution?.sourceName == iesURL.lastPathComponent)
    #expect(coreLight.photometricDistribution?.verticalAngles == [0, 45, 90])
    #expect(coreLight.photometricDistribution?.horizontalAngles == [0, 90])
    #expect(coreLight.photometricDistribution?.candelaValues == [200, 160, 80, 180, 120, 60])
    #expect(coreLight.photometricDistribution?.maxCandela == 200)
    #expect(coreLight.photometricDistribution?.hasValidCandelaTable == true)
    #expect(coreLight.photometricDistribution?.candela(horizontalDegrees: 45, verticalDegrees: 22.5) == 165)
}

@Test func coreRenderAdapterRejectsMissingCamera() throws {
    var intent = try renderableExecutionPacket().renderIntent
    intent.camera = nil
    let packet = ArchitecturalRenderExecutionPacket(jobID: UUID(),
                                                    frameID: UUID(),
                                                    jobKind: .singleFrame,
                                                    jobName: "No Camera",
                                                    frameLabel: "Frame",
                                                    presetName: intent.renderPreset.name,
                                                    outputBasename: "No-Camera-Frame",
                                                    renderIntent: intent)

    #expect(throws: ArchitecturalCoreRenderAdapterError.missingCamera) {
        try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: temporaryRendererExportDirectory())
    }
}

@Test func coreRenderAdapterRejectsProxyAndPartialGeometry() throws {
    for fidelity in [CADBIMImportGeometryFidelity.proxyPreview, .partialPreview, .metadataOnly] {
        var intent = try renderableExecutionPacket().renderIntent
        let importSource = try #require(intent.importSource)
        intent.importSource = ArchitecturalRendererImportIntent(
            sourceName: importSource.sourceName,
            sourcePath: importSource.sourcePath,
            format: importSource.format,
            geometryFidelity: fidelity,
            meshCount: importSource.meshCount,
            triangleCount: importSource.triangleCount,
            materialCount: importSource.materialCount,
            lightCount: importSource.lightCount,
            bounds: importSource.bounds,
            objects: importSource.objects,
            previewMeshes: importSource.previewMeshes,
            materialPreviews: importSource.materialPreviews,
            lightPreviews: importSource.lightPreviews,
            assetReferences: importSource.assetReferences
        )
        let packet = ArchitecturalRenderExecutionPacket(jobID: UUID(),
                                                        frameID: UUID(),
                                                        jobKind: .singleFrame,
                                                        jobName: "Unsupported",
                                                        frameLabel: fidelity.rawValue,
                                                        presetName: intent.renderPreset.name,
                                                        outputBasename: "Unsupported-\(fidelity.rawValue)",
                                                        renderIntent: intent)

        #expect(throws: ArchitecturalCoreRenderAdapterError.unsupportedGeometryFidelity(fidelity)) {
            try ArchitecturalCoreRenderAdapter().makeRequest(packet: packet, in: temporaryRendererExportDirectory())
        }
    }
}

@Test func rendererBridgeMarksIntentUnrenderableWithoutGeometryOrCamera() {
    let project = ArchitecturalProject(cameras: [])
    let preset = ArchitecturalRenderPreset.defaults[0]
    let environment = PhysicalSkyEngine().environment(
        for: SolarPosition(altitudeDegrees: 30,
                           azimuthDegrees: 120,
                           projectAzimuthDegrees: 120,
                           direction: SIMD3<Double>(0.75, 0.5, -0.43)),
        settings: PhysicalSkySettings()
    )
    let summary = CADBIMImportSummary(format: .obj,
                                      sourceName: "empty.obj",
                                      meshCount: 0,
                                      triangleCount: 0)
    let importedScene = ImportedArchitecturalScene(
        sourceName: "empty.obj",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset
    )

    #expect(intent.camera == nil)
    #expect(intent.importSource?.triangleCount == 0)
    #expect(!intent.isRenderable)
}

@Test func rendererBridgeTreatsProxyPreviewAsInspectionOnly() {
    let project = ArchitecturalProject()
    let preset = ArchitecturalRenderPreset.defaults[0]
    let environment = PhysicalSkyEngine().environment(
        for: SolarPosition(altitudeDegrees: 30,
                           azimuthDegrees: 120,
                           projectAzimuthDegrees: 120,
                           direction: SIMD3<Double>(0.75, 0.5, -0.43)),
        settings: PhysicalSkySettings()
    )
    let summary = CADBIMImportSummary(format: .gltf,
                                      sourceName: "compressed-building.glb",
                                      geometryFidelity: .proxyPreview,
                                      meshCount: 1,
                                      triangleCount: 1200,
                                      materialCount: 2)
    let importedScene = ImportedArchitecturalScene(
        sourceName: "compressed-building.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset
    )

    #expect(intent.camera != nil)
    #expect(intent.importSource?.geometryFidelity == .proxyPreview)
    #expect(intent.importSource?.triangleCount == 1200)
    #expect(!intent.isRenderable)
}

@Test func rendererBridgeTreatsPartialPreviewAsInspectionOnly() {
    let project = ArchitecturalProject()
    let preset = ArchitecturalRenderPreset.defaults[0]
    let environment = PhysicalSkyEngine().environment(
        for: SolarPosition(altitudeDegrees: 30,
                           azimuthDegrees: 120,
                           projectAzimuthDegrees: 120,
                           direction: SIMD3<Double>(0.75, 0.5, -0.43)),
        settings: PhysicalSkySettings()
    )
    let summary = CADBIMImportSummary(format: .gltf,
                                      sourceName: "large-building.glb",
                                      geometryFidelity: .partialPreview,
                                      meshCount: 1,
                                      triangleCount: 80_000,
                                      materialCount: 12)
    let importedScene = ImportedArchitecturalScene(
        sourceName: "large-building.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )

    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: nil,
        importedScene: importedScene,
        environment: environment,
        preset: preset
    )

    #expect(intent.camera != nil)
    #expect(intent.importSource?.geometryFidelity == .partialPreview)
    #expect(!intent.isRenderable)
}

private func temporaryRendererExportDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func temporaryIESFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("ies")
    try """
    IESNA:LM-63-2002
    [TEST] RayLoom Fixture
    TILT=NONE
    1 950 2 3 2 1 1 0.2 0.2 0.1
    1 1 50
    0 45 90
    0 90
    100 80 40
    90 60 30
    """.write(to: url, atomically: true, encoding: .utf8)
    return url
}

private func renderableExecutionPacket(sourcePath: String = "/tmp/adapter-fixture.glb",
                                       textureReference: String = "baseColor:textures/concrete.png",
                                       assetReferencePath: String = "textures/concrete.png",
                                       assetKind: CADBIMImportAssetKind = .texture,
                                       material: CADBIMImportedMaterial? = nil,
                                       lightPreviews: [CADBIMImportedLight] = [],
                                       lightingPlan: ArchitecturalLightingPlan? = nil) throws -> ArchitecturalRenderExecutionPacket {
    let cameraID = UUID(uuidString: "00000000-0000-0000-0000-000000000501")!
    let project = ArchitecturalProject(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000502")!,
        name: "Adapter Fixture",
        cameras: [
            ArchitecturalCameraDescriptor(id: cameraID,
                                          name: "Camera 1",
                                          projection: .twoPointPerspective,
                                          focalLengthMillimeters: 28)
        ]
    )
    let material = material ?? CADBIMImportedMaterial(name: "Concrete",
                                                      textureReferences: [textureReference])
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "adapter-fixture.glb",
        geometryFidelity: .exactPreview,
        materialPreviews: [material],
        lightPreviews: lightPreviews,
        assetReferences: [CADBIMImportAssetReference(kind: assetKind, path: assetReferencePath, exists: true)],
        objectPreviews: [CADBIMImportedObject(name: "Wall", kind: .mesh, triangleCount: 1, materialName: material.name)],
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Wall",
                objectKind: .mesh,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0, textureU: 0, textureV: 0, normalX: 0, normalY: 0, normalZ: 1),
                        b: CADBIMPreviewVertex(x: 1, y: 0, z: 0, textureU: 1, textureV: 0, normalX: 0, normalY: 0, normalZ: 1),
                        c: CADBIMPreviewVertex(x: 0, y: 1, z: 0, textureU: 0, textureV: 1, normalX: 0, normalY: 0, normalZ: 1),
                        materialName: material.name
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 1,
        materialCount: 1,
        lightCount: lightPreviews.count
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "adapter-fixture.glb",
        sourcePath: sourcePath,
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(
            direction: SIMD3<Double>(0.2, 0.7, -0.68),
            illuminanceLux: 82_000,
            colorTemperatureKelvin: 5_600
        ),
        skyLuminanceCandelaPerSquareMeter: 7_000,
        groundAlbedo: 0.24,
        exposureEV: -0.25
    )
    let preset = ArchitecturalRenderPreset(name: "Adapter Preview",
                                           quality: .preview,
                                           samplesPerPixel: 32,
                                           maxDepth: 5,
                                           denoisingEnabled: true,
                                           outputFormat: .png)
    let intent = ArchitecturalRendererBridge().sceneIntent(
        project: project,
        selectedCameraID: cameraID,
        importedScene: importedScene,
        environment: environment,
        preset: preset,
        lightingPlan: lightingPlan
    )
    return ArchitecturalRenderExecutionPacket(jobID: UUID(uuidString: "00000000-0000-0000-0000-000000000503")!,
                                              frameID: UUID(uuidString: "00000000-0000-0000-0000-000000000504")!,
                                              jobKind: .singleFrame,
                                              jobName: "Adapter Render",
                                              frameLabel: "Frame",
                                              presetName: preset.name,
                                              outputBasename: "Adapter-Render-Frame",
                                              renderIntent: intent)
}
