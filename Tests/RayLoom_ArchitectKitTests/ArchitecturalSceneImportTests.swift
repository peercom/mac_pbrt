import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func objImportSummaryCountsGeometryMaterialsAndGlass() throws {
    let directory = try temporarySceneDirectory()
    let mtlURL = directory.appendingPathComponent("facade.mtl")
    let textureURL = directory.appendingPathComponent("low_iron_base.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureURL)
    try """
    newmtl LowIronGlass
    Kd 0.8 0.95 1.0
    d 0.72
    Ns 98
    map_Kd low_iron_base.png
    newmtl ConcretePanel
    Kd 0.5 0.5 0.5
    """.write(to: mtlURL, atomically: true, encoding: .utf8)
    let url = try temporarySceneURL(directory: directory, name: "Facade.obj", contents: """
    # Units: feet
    o Wall_001
    mtllib facade.mtl
    v 0 0 0
    v 1 0 0
    v 1 1 0
    v 0 1 0
    usemtl LowIronGlass
    f 1 2 3 4
    g Wall_002
    f 1 2 3
    """)

    let scene = try ArchitecturalSceneImportService().importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(scene.status == .imported)
    #expect(scene.summary.format == .obj)
    #expect(scene.summary.detectedUnit == .feet)
    #expect(scene.summary.meshCount == 2)
    #expect(scene.summary.triangleCount == 3)
    #expect(scene.summary.objectPreviews.contains(CADBIMImportedObject(name: "Wall_001", kind: .object, triangleCount: 2, materialName: "LowIronGlass")))
    #expect(scene.summary.objectPreviews.contains(CADBIMImportedObject(name: "Wall_002", kind: .group, triangleCount: 1, materialName: "LowIronGlass")))
    #expect(scene.summary.previewMeshes.count == 2)
    #expect(scene.summary.previewMeshes.first { $0.name == "Wall_001" }?.triangles.count == 2)
    #expect(scene.summary.previewMeshes.first { $0.name == "Wall_002" }?.triangles.first?.materialName == "LowIronGlass")
    #expect(scene.summary.previewMeshes.first { $0.name == "Wall_001" }?.triangles.first?.a.x == 0)
    #expect(scene.summary.materialCount == 2)
    #expect(scene.summary.materialPreviews.count == 2)
    let glass = try #require(scene.summary.materialPreviews.first { $0.name == "LowIronGlass" })
    #expect(glass.baseColor.red == 0.8)
    #expect(glass.opacity == 0.72)
    #expect(glass.roughness != nil)
    #expect(glass.textureReferences == ["low_iron_base.png"])
    #expect(scene.summary.assetReferences.contains(CADBIMImportAssetReference(kind: .materialLibrary, path: "facade.mtl", exists: true)))
    #expect(scene.summary.assetReferences.contains(CADBIMImportAssetReference(kind: .texture, path: "low_iron_base.png", exists: true)))
    #expect(scene.summary.glassMaterialCandidateCount == 1)
    #expect(scene.summary.bounds?.width == 1)
    #expect(scene.summary.bounds?.height == 1)
    #expect(scene.summary.bounds?.depth == 0)
    #expect((scene.sourceMetadata?.fileSizeBytes ?? 0) > 0)
    #expect(scene.sourceMetadata?.contentModificationDate != nil)
    #expect(scene.cleanupPlan.estimatedInstanceCount == 1)
}

@Test func objImportStreamsTextAcrossReadChunks() throws {
    let filler = String(repeating: "# chunk filler line for streaming importer coverage\n", count: 2_000)
    let url = try temporarySceneURL(name: "ChunkedFacade.obj", contents: """
    \(filler)
    o Chunked Wall
    v 0 0 0
    v 2 0 0
    v 0 1 0
    usemtl White Plaster
    f 1 2 3
    """)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.meshCount == 1)
    #expect(summary.triangleCount == 1)
    #expect(summary.previewMeshes.first?.name == "Chunked Wall")
    #expect(summary.previewMeshes.first?.triangles.first?.materialName == "White Plaster")
}

@Test func objImportDoesNotLoadEscapedMaterialLibraryPath() throws {
    let rootDirectory = try temporarySceneDirectory()
    let sceneDirectory = rootDirectory.appendingPathComponent("Scene", isDirectory: true)
    try FileManager.default.createDirectory(at: sceneDirectory, withIntermediateDirectories: true)
    let outsideMaterialURL = rootDirectory.appendingPathComponent("outside.mtl")
    try """
    newmtl EscapedMaterial
    Kd 0.1 0.2 0.3
    """.write(to: outsideMaterialURL, atomically: true, encoding: .utf8)
    let url = try temporarySceneURL(directory: sceneDirectory, name: "EscapedMaterial.obj", contents: """
    mtllib ../outside.mtl
    o Wall
    v 0 0 0
    v 1 0 0
    v 0 1 0
    usemtl EscapedMaterial
    f 1 2 3
    """)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .materialLibrary,
                                                                        path: "../outside.mtl",
                                                                        exists: false)))
    #expect(!summary.materialPreviews.contains { $0.name == "EscapedMaterial" && $0.baseColor.red == 0.1 })
    #expect(summary.previewMeshes.first?.triangles.first?.materialName == "EscapedMaterial")
}

@Test func objImportReportsMissingMaterialTextureAsset() throws {
    let directory = try temporarySceneDirectory()
    let mtlURL = directory.appendingPathComponent("missing-texture.mtl")
    try """
    newmtl MissingTextureMaterial
    Kd 0.9 0.9 0.9
    map_Kd textures/missing-base.png
    """.write(to: mtlURL, atomically: true, encoding: .utf8)
    let url = try temporarySceneURL(directory: directory, name: "MissingTexture.obj", contents: """
    mtllib missing-texture.mtl
    o Wall
    v 0 0 0
    v 1 0 0
    v 0 1 0
    usemtl MissingTextureMaterial
    f 1 2 3
    """)

    let scene = try ArchitecturalSceneImportService().importScene(at: url, policy: CADBIMImportCleanupPolicy())
    let material = try #require(scene.summary.materialPreviews.first { $0.name == "MissingTextureMaterial" })

    #expect(material.textureReferences == ["textures/missing-base.png"])
    #expect(scene.summary.assetReferences.contains(CADBIMImportAssetReference(kind: .texture,
                                                                              path: "textures/missing-base.png",
                                                                              exists: false)))
    #expect(scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfImportSummaryCountsPunctualLightsHiddenNodesAndRepeatedMeshes() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "images": [
        { "uri": "textures/base.png" },
        { "name": "Packed Normal", "bufferView": 0 }
      ],
      "textures": [
        { "source": 0 },
        { "source": 1 },
        { "source": 0 }
      ],
      "accessors": [
        { "count": 6, "min": [-1, 0, -2], "max": [1, 2, 2] }
      ],
      "meshes": [
        { "name": "Chair", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }, {}] }
      ],
      "nodes": [
        { "name": "Chair A", "mesh": 0 },
        { "name": "Chair B", "mesh": 0 },
        { "name": "Hidden Construction Grid" },
        { "name": "Reading Lamp", "translation": [2, 3, 4], "extensions": { "KHR_lights_punctual": { "light": 0 } } }
      ],
      "materials": [
        {
          "name": "Architectural Glazing",
          "alphaMode": "BLEND",
          "pbrMetallicRoughness": {
            "baseColorFactor": [0.7, 0.85, 1.0, 0.42],
            "metallicFactor": 0.0,
            "roughnessFactor": 0.18,
            "baseColorTexture": { "index": 0 },
            "metallicRoughnessTexture": { "index": 1 }
          },
          "normalTexture": { "index": 2 }
        }
      ],
      "extensions": {
        "KHR_lights_punctual": {
          "lights": [
            {
              "name": "Warm Pendant",
              "type": "spot",
              "color": [1.0, 0.82, 0.62],
              "intensity": 450,
              "range": 9,
              "spot": {
                "innerConeAngle": 0.25,
                "outerConeAngle": 0.7
              }
            }
          ]
        }
      }
    }
    """
    let url = try temporarySceneURL(name: "Classroom.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.format == .gltf)
    #expect(summary.detectedUnit == .meters)
    #expect(summary.geometryFidelity == .proxyPreview)
    #expect(summary.meshCount == 1)
    #expect(summary.triangleCount == 2)
    #expect(summary.objectPreviews.contains(CADBIMImportedObject(name: "Chair A", kind: .mesh, triangleCount: 2)))
    #expect(!summary.objectPreviews.contains { $0.name == "Hidden Construction Grid" })
    #expect(summary.objectPreviews.contains(CADBIMImportedObject(name: "Reading Lamp", kind: .light)))
    #expect(summary.materialCount == 1)
    let material = try #require(summary.materialPreviews.first)
    #expect(material.name == "Architectural Glazing")
    #expect(material.baseColor.blue == 1.0)
    #expect(material.opacity == 0.42)
    #expect(material.roughness == 0.18)
    #expect(material.metallic == 0)
    #expect(material.textureReferences == ["baseColor:textures/base.png", "metallicRoughness:Packed Normal", "normal:textures/base.png"])
    #expect(summary.lightCount == 1)
    let light = try #require(summary.lightPreviews.first)
    #expect(light.name == "Warm Pendant")
    #expect(light.type == .spot)
    #expect(light.color.green == 0.82)
    #expect(light.intensity == 450)
    #expect(light.range == 9)
    #expect(light.innerConeAngle == 0.25)
    #expect(light.outerConeAngle == 0.7)
    #expect(light.position == [2, 3, 4])
    #expect(light.direction == [0, 0, -1])
    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .image, path: "textures/base.png", exists: false)))
    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .embedded, path: "Packed Normal", exists: true)))
    #expect(summary.hiddenObjectCount == 1)
    #expect(summary.repeatedGeometryCandidateCount == 1)
    #expect(summary.glassMaterialCandidateCount == 1)
    #expect(summary.bounds?.width == 2)
    #expect(summary.bounds?.height == 2)
    #expect(summary.bounds?.depth == 4)
}

@Test func gltfImportSummaryUsesSelectedSceneOnly() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "scene": 1,
      "scenes": [
        { "name": "Inactive Option", "nodes": [2] },
        { "name": "Selected Building", "nodes": [0] }
      ],
      "accessors": [
        { "count": 6, "min": [0, 0, 0], "max": [2, 3, 4] },
        { "count": 300, "min": [1000, 0, 0], "max": [1100, 20, 20] }
      ],
      "images": [
        { "uri": "textures/active.png" },
        { "uri": "textures/inactive.png" }
      ],
      "textures": [
        { "source": 0 },
        { "source": 1 }
      ],
      "materials": [
        { "name": "Active Concrete", "pbrMetallicRoughness": { "baseColorTexture": { "index": 0 } } },
        { "name": "Inactive Glass", "alphaMode": "BLEND", "pbrMetallicRoughness": { "baseColorTexture": { "index": 1 } } }
      ],
      "meshes": [
        { "name": "Selected Shell", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }] },
        { "name": "Dormant Tower", "primitives": [{ "attributes": { "POSITION": 1 }, "material": 1 }] }
      ],
      "nodes": [
        { "name": "Active Root", "children": [1] },
        { "name": "Active Shell", "mesh": 0, "extensions": { "KHR_lights_punctual": { "light": 0 } } },
        { "name": "Inactive Hidden Duplicate", "mesh": 1, "children": [3] },
        { "name": "Inactive Duplicate", "mesh": 1, "extensions": { "KHR_lights_punctual": { "light": 1 } } }
      ],
      "extensions": {
        "KHR_lights_punctual": {
          "lights": [
            { "name": "Active Sun", "type": "directional", "intensity": 10 },
            { "name": "Inactive Lamp", "type": "point", "intensity": 100 }
          ]
        }
      }
    }
    """
    let directory = try temporarySceneDirectory()
    let textureDirectory = directory.appendingPathComponent("textures", isDirectory: true)
    try FileManager.default.createDirectory(at: textureDirectory, withIntermediateDirectories: true)
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureDirectory.appendingPathComponent("active.png"), options: .atomic)
    let url = try temporarySceneURL(directory: directory, name: "MultiScene.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.meshCount == 1)
    #expect(summary.triangleCount == 2)
    #expect(summary.materialCount == 1)
    #expect(summary.materialPreviews.map(\.name) == ["Active Concrete"])
    #expect(summary.materialPreviews.first?.textureReferences == ["baseColor:textures/active.png"])
    #expect(summary.assetReferences == [CADBIMImportAssetReference(kind: .image, path: "textures/active.png", exists: true)])
    #expect(summary.objectPreviews.contains(CADBIMImportedObject(name: "Active Shell", kind: .mesh, triangleCount: 2)))
    #expect(!summary.objectPreviews.contains { $0.name == "Inactive Duplicate" })
    #expect(summary.lightCount == 1)
    #expect(summary.lightPreviews.first?.name == "Active Sun")
    #expect(summary.hiddenObjectCount == 0)
    #expect(summary.repeatedGeometryCandidateCount == 0)
    #expect(summary.glassMaterialCandidateCount == 0)
    #expect(!scene.warnings.contains { $0.contains("referenced import asset") })
    #expect(summary.bounds?.minX == 0)
    #expect(summary.bounds?.maxX == 2)
}

@Test func gltfImportSummaryExcludesHiddenMetadataSubtreesFromVisibleGeometry() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "scenes": [
        { "nodes": [0, 2] }
      ],
      "images": [
        { "uri": "textures/visible.png" },
        { "uri": "textures/hidden.png" }
      ],
      "textures": [
        { "source": 0 },
        { "source": 1 }
      ],
      "materials": [
        { "name": "Visible Concrete", "pbrMetallicRoughness": { "baseColorTexture": { "index": 0 } } },
        { "name": "Hidden Glass", "alphaMode": "BLEND", "pbrMetallicRoughness": { "baseColorTexture": { "index": 1 } } }
      ],
      "accessors": [
        { "count": 6, "min": [0, 0, 0], "max": [2, 2, 0] },
        { "count": 300, "min": [100, 0, 0], "max": [200, 20, 20] }
      ],
      "meshes": [
        { "name": "Visible Mesh", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }] },
        { "name": "Hidden Mesh", "primitives": [{ "attributes": { "POSITION": 1 }, "material": 1 }] }
      ],
      "nodes": [
        { "name": "Visible Root", "children": [1] },
        { "name": "Visible Shell", "mesh": 0 },
        { "name": "Hidden Export Layer", "extras": { "visible": false }, "children": [3] },
        { "name": "Hidden Shell", "mesh": 1 }
      ]
    }
    """
    let directory = try temporarySceneDirectory()
    let textureDirectory = directory.appendingPathComponent("textures", isDirectory: true)
    try FileManager.default.createDirectory(at: textureDirectory, withIntermediateDirectories: true)
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureDirectory.appendingPathComponent("visible.png"), options: .atomic)
    let url = try temporarySceneURL(directory: directory, name: "HiddenSubtree.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.meshCount == 1)
    #expect(summary.triangleCount == 2)
    #expect(summary.materialPreviews.map(\.name) == ["Visible Concrete"])
    #expect(summary.assetReferences == [CADBIMImportAssetReference(kind: .image, path: "textures/visible.png", exists: true)])
    #expect(summary.hiddenObjectCount == 1)
    #expect(summary.glassMaterialCandidateCount == 0)
    #expect(summary.bounds?.maxX == 2)
    #expect(!summary.objectPreviews.contains { $0.name == "Hidden Shell" })
    #expect(!scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfImportBuildsPreviewMeshFromEmbeddedBufferGeometry() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAACAPwAAgD8AAAAAAAAAAAAAgD8AAAAAAAABAAIAAAACAAMA",
          "byteLength": 60
        }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 48 },
        { "buffer": 0, "byteOffset": 48, "byteLength": 12 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 6, "type": "SCALAR" }
      ],
      "materials": [
        { "name": "Oak Floor", "pbrMetallicRoughness": { "baseColorFactor": [0.55, 0.38, 0.2, 1] } }
      ],
      "meshes": [
        { "name": "FloorMesh", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1, "material": 0 }] }
      ],
      "nodes": [
        { "name": "Floor", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "Floor.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)

    #expect(summary.triangleCount == 2)
    #expect(summary.geometryFidelity == .exactPreview)
    #expect(mesh.name == "Floor")
    #expect(mesh.triangles.count == 2)
    #expect(mesh.triangles[0].materialName == "Oak Floor")
    #expect(mesh.triangles[1].c.y == 1)
}

@Test func gltfPreviewDecodesSparsePositionAccessors() throws {
    var data = Data()
    for value: UInt8 in [0, 1, 2, 3] {
        data.append(value)
    }
    for vertex in [
        (Float(0), Float(0), Float(0)),
        (Float(3), Float(0), Float(0)),
        (Float(3), Float(2), Float(0)),
        (Float(0), Float(2), Float(0))
    ] {
        appendFloat32(&data, vertex.0)
        appendFloat32(&data, vertex.1)
        appendFloat32(&data, vertex.2)
    }
    for index: UInt16 in [0, 1, 2, 0, 2, 3] {
        appendUInt16(&data, index)
    }

    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "data:application/octet-stream;base64,\(data.base64EncodedString())", "byteLength": \(data.count) }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 4 },
        { "buffer": 0, "byteOffset": 4, "byteLength": 48 },
        { "buffer": 0, "byteOffset": 52, "byteLength": 12 }
      ],
      "accessors": [
        {
          "componentType": 5126,
          "count": 4,
          "type": "VEC3",
          "min": [0, 0, 0],
          "max": [3, 2, 0],
          "sparse": {
            "count": 4,
            "indices": { "bufferView": 0, "componentType": 5121 },
            "values": { "bufferView": 1 }
          }
        },
        { "bufferView": 2, "componentType": 5123, "count": 6, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "SparseFacade", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Sparse Facade", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "SparseFacade.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)

    #expect(summary.geometryFidelity == .exactPreview)
    #expect(mesh.triangles.count == 2)
    #expect(mesh.triangles[0].b.x == 3)
    #expect(mesh.triangles[0].c.y == 2)
    #expect(mesh.triangles[1].c.x == 0)
    #expect(mesh.triangles[1].c.y == 2)
}

@Test func gltfImportReportsMissingExternalGeometryBuffer() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "missing-geometry.bin", "byteLength": 42 }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 36 },
        { "buffer": 0, "byteOffset": 36, "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Missing Buffer Mesh", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Missing Buffer Node", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "MissingGeometryBuffer.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .buffer,
                                                                        path: "missing-geometry.bin",
                                                                        exists: false)))
    #expect(summary.previewMeshes.isEmpty)
    #expect(summary.triangleCount == 1)
    #expect(summary.bounds?.maxX == 1)
    #expect(scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfImportDoesNotLoadEscapedExternalGeometryBufferPath() throws {
    let rootDirectory = try temporarySceneDirectory()
    let sceneDirectory = rootDirectory.appendingPathComponent("Scene", isDirectory: true)
    try FileManager.default.createDirectory(at: sceneDirectory, withIntermediateDirectories: true)
    var geometry = Data()
    appendFloat32(&geometry, 0)
    appendFloat32(&geometry, 0)
    appendFloat32(&geometry, 0)
    appendFloat32(&geometry, 1)
    appendFloat32(&geometry, 0)
    appendFloat32(&geometry, 0)
    appendFloat32(&geometry, 0)
    appendFloat32(&geometry, 1)
    appendFloat32(&geometry, 0)
    appendUInt16(&geometry, 0)
    appendUInt16(&geometry, 1)
    appendUInt16(&geometry, 2)
    try geometry.write(to: rootDirectory.appendingPathComponent("outside.bin"))
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "../outside.bin", "byteLength": 42 }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 36 },
        { "buffer": 0, "byteOffset": 36, "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Escaped Buffer Mesh", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Escaped Buffer Node", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(directory: sceneDirectory, name: "EscapedBuffer.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .buffer,
                                                                        path: "../outside.bin",
                                                                        exists: false)))
    #expect(summary.previewMeshes.isEmpty)
    #expect(summary.triangleCount == 1)
    #expect(summary.bounds?.maxX == 1)
    #expect(scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfPreviewCarriesTextureCoordinatesForRendererHandoff() throws {
    var data = Data()
    for vertex in [
        (Float(0), Float(0), Float(0)),
        (Float(1), Float(0), Float(0)),
        (Float(1), Float(1), Float(0)),
        (Float(0), Float(1), Float(0))
    ] {
        appendFloat32(&data, vertex.0)
        appendFloat32(&data, vertex.1)
        appendFloat32(&data, vertex.2)
    }
    for texcoord in [
        (Float(0), Float(0)),
        (Float(1), Float(0)),
        (Float(1), Float(1)),
        (Float(0), Float(1))
    ] {
        appendFloat32(&data, texcoord.0)
        appendFloat32(&data, texcoord.1)
    }
    for _ in 0..<4 {
        appendFloat32(&data, 0)
        appendFloat32(&data, 0)
        appendFloat32(&data, 1)
    }
    for index: UInt16 in [0, 1, 2, 0, 2, 3] {
        appendUInt16(&data, index)
    }

    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "data:application/octet-stream;base64,\(data.base64EncodedString())", "byteLength": \(data.count) }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 48 },
        { "buffer": 0, "byteOffset": 48, "byteLength": 32 },
        { "buffer": 0, "byteOffset": 80, "byteLength": 48 },
        { "buffer": 0, "byteOffset": 128, "byteLength": 12 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5126, "count": 4, "type": "VEC2" },
        { "bufferView": 2, "componentType": 5126, "count": 4, "type": "VEC3" },
        { "bufferView": 3, "componentType": 5123, "count": 6, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "TexturedPanel", "primitives": [{ "attributes": { "POSITION": 0, "TEXCOORD_0": 1, "NORMAL": 2 }, "indices": 3 }] }
      ],
      "nodes": [
        { "name": "Textured Panel", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "TexturedPanel.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)

    #expect(mesh.triangles.count == 2)
    #expect(mesh.triangles[0].a.textureU == 0)
    #expect(mesh.triangles[0].b.textureU == 1)
    #expect(mesh.triangles[0].c.textureV == 1)
    #expect(mesh.triangles[0].c.normalZ == 1)
    #expect(mesh.triangles[1].c.textureU == 0)
    #expect(mesh.triangles[1].c.textureV == 1)
    #expect(mesh.triangles[1].c.normalX == 0)
}

@Test func gltfMaterialPreviewResolvesTextureImagesAndTransparencyExtensions() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "images": [
        { "uri": "textures/facade_base.png" },
        { "name": "Facade WebP", "bufferView": 0, "mimeType": "image/webp" },
        { "name": "Transmission Mask", "bufferView": 1, "mimeType": "image/png" }
      ],
      "textures": [
        { "source": 0 },
        { "source": 0, "extensions": { "EXT_texture_webp": { "source": 1 } } },
        { "source": 2 }
      ],
      "accessors": [
        { "count": 3, "min": [0, 0, 0], "max": [1, 1, 0] }
      ],
      "meshes": [
        { "name": "Facade", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }] }
      ],
      "nodes": [
        { "name": "Facade", "mesh": 0 }
      ],
      "materials": [
        {
          "name": "Facade Panel",
          "pbrMetallicRoughness": {
            "baseColorTexture": { "index": 1 },
            "metallicRoughnessTexture": { "index": 0 }
          },
          "extensions": {
            "KHR_materials_transmission": {
              "transmissionFactor": 0.65,
              "transmissionTexture": { "index": 2 }
            }
          }
        },
        {
          "name": "Matte Concrete",
          "pbrMetallicRoughness": {
            "baseColorFactor": [0.45, 0.45, 0.43, 1]
          }
        }
      ]
    }
    """
    let url = try temporarySceneURL(name: "Materials.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let facade = try #require(summary.materialPreviews.first { $0.name == "Facade Panel" })

    #expect(facade.textureReferences == [
        "baseColor:Facade WebP",
        "metallicRoughness:textures/facade_base.png",
        "transmission:Transmission Mask"
    ])
    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .image, path: "textures/facade_base.png", exists: false)))
    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .embedded, path: "Facade WebP", exists: true)))
    #expect(summary.glassMaterialCandidateCount == 1)
}

@Test func gltfImportReportsMissingMaterialTextureAsset() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "images": [
        { "uri": "textures/missing-base.png" }
      ],
      "textures": [
        { "source": 0 }
      ],
      "accessors": [
        { "count": 3, "min": [0, 0, 0], "max": [1, 1, 0] }
      ],
      "meshes": [
        { "name": "Missing Texture Facade", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }] }
      ],
      "nodes": [
        { "name": "Missing Texture Facade", "mesh": 0 }
      ],
      "materials": [
        {
          "name": "Textured But Missing",
          "pbrMetallicRoughness": {
            "baseColorTexture": { "index": 0 }
          }
        }
      ]
    }
    """
    let url = try temporarySceneURL(name: "MissingMaterialTexture.gltf", contents: gltf)

    let scene = try ArchitecturalSceneImportService().importScene(at: url, policy: CADBIMImportCleanupPolicy())
    let material = try #require(scene.summary.materialPreviews.first { $0.name == "Textured But Missing" })

    #expect(material.textureReferences == ["baseColor:textures/missing-base.png"])
    #expect(scene.summary.assetReferences.contains(CADBIMImportAssetReference(kind: .image,
                                                                              path: "textures/missing-base.png",
                                                                              exists: false)))
    #expect(scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfPreviewPreservesOriginalMaterialIndicesAfterSceneFiltering() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "scene": 0,
      "scenes": [{ "nodes": [0] }],
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAACAPwAAgD8AAAAAAAAAAAAAgD8AAAAAAAABAAIAAAACAAMA",
          "byteLength": 60
        }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 48 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] }
      ],
      "materials": [
        { "name": "Dormant Red", "pbrMetallicRoughness": { "baseColorFactor": [1, 0, 0, 1] } },
        { "name": "Active Green", "pbrMetallicRoughness": { "baseColorFactor": [0, 0.8, 0.2, 1] } }
      ],
      "meshes": [
        { "name": "Filtered Material Mesh", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 1 }] }
      ],
      "nodes": [
        { "name": "Active Node", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "FilteredMaterial.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)
    let material = try #require(summary.materialPreviews.first)
    let triangle = try #require(mesh.triangles.first)

    #expect(summary.materialCount == 1)
    #expect(material.name == "Active Green")
    #expect(triangle.materialName == "Active Green")
}

@Test func gltfMaterialPreviewResolvesArchitecturalExtensionTextureReferences() throws {
    let directory = try temporarySceneDirectory()
    let textureDirectory = directory.appendingPathComponent("textures", isDirectory: true)
    try FileManager.default.createDirectory(at: textureDirectory, withIntermediateDirectories: true)
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureDirectory.appendingPathComponent("clearcoat.png"), options: .atomic)
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "images": [
        { "uri": "textures/clearcoat.png" },
        { "uri": "textures/inactive_sheen.png" },
        { "name": "Thickness Mask", "bufferView": 0 }
      ],
      "textures": [
        { "source": 0 },
        { "source": 1 },
        { "source": 2 }
      ],
      "accessors": [
        { "count": 3, "min": [0, 0, 0], "max": [1, 1, 0] },
        { "count": 3, "min": [10, 0, 0], "max": [11, 1, 0] }
      ],
      "meshes": [
        { "name": "Active Glazing", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }] },
        { "name": "Inactive Sofa", "primitives": [{ "attributes": { "POSITION": 1 }, "material": 1 }] }
      ],
      "nodes": [
        { "name": "Active Glazing", "mesh": 0 },
        { "name": "Inactive Sofa", "mesh": 1 }
      ],
      "scenes": [
        { "nodes": [0] }
      ],
      "materials": [
        {
          "name": "Coated Architectural Glass",
          "extensions": {
            "KHR_materials_clearcoat": {
              "clearcoatTexture": { "index": 0 }
            },
            "KHR_materials_volume": {
              "thicknessTexture": { "index": 2 }
            }
          }
        },
        {
          "name": "Inactive Sheen Fabric",
          "extensions": {
            "KHR_materials_sheen": {
              "sheenColorTexture": { "index": 1 }
            }
          }
        }
      ]
    }
    """
    let url = try temporarySceneURL(directory: directory, name: "ExtensionTextures.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())
    let material = try #require(summary.materialPreviews.first)

    #expect(summary.materialCount == 1)
    #expect(material.name == "Coated Architectural Glass")
    #expect(material.textureReferences == ["clearcoat:textures/clearcoat.png", "thickness:Thickness Mask"])
    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .image, path: "textures/clearcoat.png", exists: true)))
    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .embedded, path: "Thickness Mask", exists: true)))
    #expect(!summary.assetReferences.contains(CADBIMImportAssetReference(kind: .image, path: "textures/inactive_sheen.png", exists: false)))
    #expect(!scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfPreviewGeometryAppliesNodeTransformsAndHierarchy() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAACAPwAAgD8AAAAAAAAAAAAAgD8AAAAAAAABAAIAAAACAAMA",
          "byteLength": 60
        }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 48 },
        { "buffer": 0, "byteOffset": 48, "byteLength": 12 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 6, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "PanelMesh", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Bed Base", "translation": [2, 0, 0], "children": [1] },
        { "name": "Mattress", "mesh": 0, "translation": [0, 0.5, 3], "scale": [2, 1, 1] },
        { "name": "Pillow", "mesh": 0, "matrix": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -4, 0, 0, 1] }
      ]
    }
    """
    let url = try temporarySceneURL(name: "Bed.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mattress = try #require(summary.previewMeshes.first { $0.name == "Mattress" })
    let pillow = try #require(summary.previewMeshes.first { $0.name == "Pillow" })

    #expect(mattress.triangles[0].a.x == 2)
    #expect(mattress.triangles[0].a.y == 0.5)
    #expect(mattress.triangles[0].a.z == 3)
    #expect(mattress.triangles[0].b.x == 4)
    #expect(pillow.triangles[0].a.x == -4)
    #expect(summary.bounds?.minX == -4)
    #expect(summary.bounds?.maxX == 4)
    #expect(summary.bounds?.maxZ == 3)
}

@Test func gltfPreviewUsesTransformedAccessorBoundsWhenCompressedGeometryHasNoRawBufferView() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "extensionsUsed": ["KHR_draco_mesh_compression"],
      "accessors": [
        { "componentType": 5126, "count": 8, "type": "VEC3", "min": [-1, 0, -2], "max": [3, 4, 2] },
        { "componentType": 5123, "count": 36, "type": "SCALAR" }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 16 }
      ],
      "buffers": [
        { "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAAAAAA==", "byteLength": 16 }
      ],
      "materials": [
        { "name": "Facade Panel", "pbrMetallicRoughness": { "baseColorFactor": [0.4, 0.45, 0.5, 1] } }
      ],
      "meshes": [
        {
          "name": "Compressed Building",
          "primitives": [
            {
              "attributes": { "POSITION": 0 },
              "indices": 1,
              "material": 0,
              "extensions": {
                "KHR_draco_mesh_compression": {
                  "bufferView": 0,
                  "attributes": { "POSITION": 0 }
                }
              }
            }
          ]
        }
      ],
      "nodes": [
        { "name": "Building Shell", "mesh": 0, "translation": [10, 0, 5] }
      ]
    }
    """
    let url = try temporarySceneURL(name: "CompressedBuilding.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.triangleCount == 12)
    #expect(summary.geometryFidelity == .proxyPreview)
    #expect(summary.previewMeshes.isEmpty)
    #expect(summary.bounds?.minX == 9)
    #expect(summary.bounds?.maxX == 13)
    #expect(summary.bounds?.minZ == 3)
    #expect(summary.bounds?.maxZ == 7)
    #expect(scene.warnings.contains { $0.contains("proxy massing") })
}

@Test func gltfMalformedDracoPayloadFallsBackToProxyWithoutCrashing() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "extensionsUsed": ["KHR_draco_mesh_compression"],
      "buffers": [
        { "uri": "data:application/octet-stream;base64,AQIDBAUG", "byteLength": 6 }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 6 }
      ],
      "accessors": [
        { "count": 36, "min": [-1, -2, -3], "max": [3, 4, 5] }
      ],
      "meshes": [
        {
          "name": "Malformed Draco Shell",
          "primitives": [
            {
              "attributes": { "POSITION": 0 },
              "extensions": {
                "KHR_draco_mesh_compression": {
                  "bufferView": 0,
                  "attributes": { "POSITION": 0 }
                }
              }
            }
          ]
        }
      ],
      "nodes": [
        { "name": "Shell", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "MalformedDraco.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.triangleCount == 12)
    #expect(summary.geometryFidelity == .proxyPreview)
    #expect(summary.previewMeshes.isEmpty)
    #expect(summary.bounds?.minX == -1)
    #expect(summary.bounds?.maxZ == 5)
}

@Test func gltfMalformedAccessorCountsDoNotTerminateImport() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "data:application/octet-stream;base64,AAAAAA==", "byteLength": 4 }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 4 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": -1, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 1] },
        { "bufferView": 0, "componentType": 5123, "count": -3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Bad Counts", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Bad Counts Node", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "BadCounts.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.triangleCount == 0)
    #expect(summary.geometryFidelity == .proxyPreview)
    #expect(summary.previewMeshes.first?.triangleCount == 12)
    #expect(summary.bounds?.maxX == 1)
}

@Test func gltfMalformedBufferViewRangesDoNotTerminateImport() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "data:application/octet-stream;base64,AAAAAA==", "byteLength": 4 }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": -1, "byteLength": 12 },
        { "buffer": 0, "byteOffset": 9223372036854775807, "byteLength": 4 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Bad Ranges", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Bad Ranges Node", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "BadRanges.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.triangleCount == 1)
    #expect(summary.geometryFidelity == .proxyPreview)
    #expect(summary.previewMeshes.first?.triangleCount == 12)
    #expect(summary.bounds?.maxY == 1)
}

@Test func gltfSceneBoundsIncludeGeometryOutsidePreviewBudget() throws {
    let accessors = (0..<5_000).map { index in
        """
        { "componentType": 5126, "count": 8, "type": "VEC3", "min": [\(index * 10), 0, 0], "max": [\(index * 10 + 1), 1, 1] }
        """
    }.joined(separator: ",\n")
    let primitives = (0..<5_000).map { index in
        """
        { "attributes": { "POSITION": \(index) } }
        """
    }.joined(separator: ",\n")
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "accessors": [
        \(accessors)
      ],
      "meshes": [
        {
          "name": "Large Campus",
          "primitives": [
            \(primitives)
          ]
        }
      ],
      "nodes": [
        { "name": "Campus", "mesh": 0, "translation": [100, 0, 0] }
      ]
    }
    """
    let url = try temporarySceneURL(name: "LargeCampus.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.previewMeshes.first?.triangleCount == 50_000)
    #expect(summary.bounds?.minX == 100)
    #expect(summary.bounds?.maxX == 50_091)
}

@Test func gltfExactGeometryOverPreviewBudgetIsPartialPreviewAndInspectionOnly() throws {
    let directory = try temporarySceneDirectory()
    var binary = Data()
    let triangleCount = 50_001
    for index in 0..<triangleCount {
        let x = Float(index)
        appendFloat32(&binary, x)
        appendFloat32(&binary, 0)
        appendFloat32(&binary, 0)
        appendFloat32(&binary, x + 0.5)
        appendFloat32(&binary, 0)
        appendFloat32(&binary, 0)
        appendFloat32(&binary, x)
        appendFloat32(&binary, 0.5)
        appendFloat32(&binary, 0)
    }
    let indexByteOffset = binary.count
    for index in 0..<(triangleCount * 3) {
        appendUInt32(&binary, UInt32(index))
    }
    try binary.write(to: directory.appendingPathComponent("LargeExact.bin"))
    let vertexByteLength = indexByteOffset
    let indexByteLength = binary.count - indexByteOffset
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "LargeExact.bin", "byteLength": \(binary.count) }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": \(vertexByteLength) },
        { "buffer": 0, "byteOffset": \(indexByteOffset), "byteLength": \(indexByteLength) }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": \(triangleCount * 3), "type": "VEC3", "min": [0, 0, 0], "max": [2000.5, 0.5, 0] },
        { "bufferView": 1, "componentType": 5125, "count": \(triangleCount * 3), "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Large Exact Mesh", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Large Exact Object", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(directory: directory, name: "LargeExact.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.triangleCount == triangleCount)
    #expect(summary.previewMeshes.first?.triangleCount == 50_000)
    #expect(summary.geometryFidelity == .partialPreview)
    #expect(scene.warnings.contains { $0.contains("budgeted subset") })
}

@Test func gltfPreviewDecodesQuantizedPositionAccessors() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "extensionsUsed": ["KHR_mesh_quantization"],
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AAAAAAAAyAAAAAAAAABkAAAAAAABAAIA",
          "byteLength": 24
        }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 18 },
        { "buffer": 0, "byteOffset": 18, "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5122, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [200, 100, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Quantized Facade", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Facade Panel", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "QuantizedFacade.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let triangle = try #require(summary.previewMeshes.first?.triangles.first)

    #expect(summary.triangleCount == 1)
    #expect(summary.geometryFidelity == .exactPreview)
    #expect(triangle.b.x == 200)
    #expect(triangle.c.y == 100)
    #expect(summary.bounds?.maxX == 200)
    #expect(summary.bounds?.maxY == 100)
}

@Test func gltfPreviewDecodesNormalizedQuantizedPositionAccessors() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "extensionsUsed": ["KHR_mesh_quantization"],
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AYAAAAAA/38AAAAAAAD/fwAAAAABAAIA",
          "byteLength": 24
        }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 18 },
        { "buffer": 0, "byteOffset": 18, "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5122, "count": 3, "type": "VEC3", "normalized": true, "min": [-1, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Normalized Quantized Facade", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Normalized Facade Panel", "mesh": 0, "translation": [2, 0, 0] }
      ]
    }
    """
    let url = try temporarySceneURL(name: "NormalizedQuantizedFacade.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let triangle = try #require(summary.previewMeshes.first?.triangles.first)

    #expect(summary.triangleCount == 1)
    #expect(summary.geometryFidelity == .exactPreview)
    #expect(triangle.a.x == 1)
    #expect(triangle.b.x == 3)
    #expect(triangle.c.y == 1)
    #expect(summary.bounds?.minX == 1)
    #expect(summary.bounds?.maxX == 3)
}

@Test func gltfPreviewDecodesInterleavedPositionAccessors() throws {
    var binary = Data()
    for vertex in [
        (position: (Float(0), Float(0), Float(0)), normal: (Float(0), Float(0), Float(1))),
        (position: (Float(2), Float(0), Float(0)), normal: (Float(0), Float(0), Float(1))),
        (position: (Float(0), Float(1), Float(0)), normal: (Float(0), Float(0), Float(1)))
    ] {
        appendFloat32(&binary, vertex.position.0)
        appendFloat32(&binary, vertex.position.1)
        appendFloat32(&binary, vertex.position.2)
        appendFloat32(&binary, vertex.normal.0)
        appendFloat32(&binary, vertex.normal.1)
        appendFloat32(&binary, vertex.normal.2)
    }
    let indexOffset = binary.count
    for index: UInt16 in [0, 1, 2] {
        appendUInt16(&binary, index)
    }
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "data:application/octet-stream;base64,\(binary.base64EncodedString())", "byteLength": \(binary.count) }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 72, "byteStride": 24 },
        { "buffer": 0, "byteOffset": \(indexOffset), "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "byteOffset": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [2, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Interleaved Facade", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Interleaved Facade", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "InterleavedFacade.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)

    #expect(summary.geometryFidelity == .exactPreview)
    #expect(mesh.triangles.count == 1)
    #expect(mesh.triangles[0].b.x == 2)
    #expect(mesh.triangles[0].c.y == 1)
    #expect(summary.bounds?.maxX == 2)
}

@Test func gltfMalformedInterleavedStrideDoesNotTerminateImport() throws {
    var binary = Data()
    for value: Float in [0, 0, 0, 1, 0, 0, 0, 1, 0] {
        appendFloat32(&binary, value)
    }
    let indexOffset = binary.count
    for index: UInt16 in [0, 1, 2] {
        appendUInt16(&binary, index)
    }
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "buffers": [
        { "uri": "data:application/octet-stream;base64,\(binary.base64EncodedString())", "byteLength": \(binary.count) }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 36, "byteStride": 8 },
        { "buffer": 0, "byteOffset": \(indexOffset), "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "meshes": [
        { "name": "Bad Interleaved Stride", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        { "name": "Bad Interleaved Stride", "mesh": 0 }
      ]
    }
    """
    let url = try temporarySceneURL(name: "BadInterleavedStride.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.triangleCount == 1)
    #expect(summary.geometryFidelity == .proxyPreview)
    #expect(summary.previewMeshes.first?.triangleCount == 12)
    #expect(summary.bounds?.maxX == 1)
}

@Test func gltfPreviewExpandsMeshGpuInstancingTransforms() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "extensionsUsed": ["EXT_mesh_gpu_instancing"],
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAABAAIAAAAAAAAAAAAAAAAAAACgQAAAAAAAAAAAAACAPwAAgD8AAIA/AAAAQAAAgD8AAIA/",
          "byteLength": 90
        }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 36 },
        { "buffer": 0, "byteOffset": 36, "byteLength": 6 },
        { "buffer": 0, "byteOffset": 42, "byteLength": 24 },
        { "buffer": 0, "byteOffset": 66, "byteLength": 24 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" },
        { "bufferView": 2, "componentType": 5126, "count": 2, "type": "VEC3" },
        { "bufferView": 3, "componentType": 5126, "count": 2, "type": "VEC3" }
      ],
      "meshes": [
        { "name": "Facade Module", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        {
          "name": "Repeated Facade Modules",
          "mesh": 0,
          "translation": [1, 0, 0],
          "extensions": {
            "EXT_mesh_gpu_instancing": {
              "attributes": {
                "TRANSLATION": 2,
                "SCALE": 3
              }
            }
          }
        }
      ]
    }
    """
    let url = try temporarySceneURL(name: "InstancedFacade.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)

    #expect(summary.triangleCount == 1)
    #expect(summary.geometryFidelity == .exactPreview)
    #expect(mesh.triangles.count == 2)
    #expect(mesh.triangles[0].a.x == 1)
    #expect(mesh.triangles[1].a.x == 6)
    #expect(mesh.triangles[1].b.x == 8)
    #expect(summary.bounds?.minX == 1)
    #expect(summary.bounds?.maxX == 8)
}

@Test func gltfImportReportsMissingInstancingBufferAsset() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "extensionsUsed": ["EXT_mesh_gpu_instancing"],
      "buffers": [
        {
          "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAABAAIA",
          "byteLength": 42
        },
        { "uri": "missing-instances.bin", "byteLength": 12 }
      ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 36 },
        { "buffer": 0, "byteOffset": 36, "byteLength": 6 },
        { "buffer": 1, "byteOffset": 0, "byteLength": 12 }
      ],
      "accessors": [
        { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0] },
        { "bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR" },
        { "bufferView": 2, "componentType": 5126, "count": 1, "type": "VEC3" }
      ],
      "meshes": [
        { "name": "Instanced But Missing Buffer", "primitives": [{ "attributes": { "POSITION": 0 }, "indices": 1 }] }
      ],
      "nodes": [
        {
          "name": "Instanced But Missing Buffer",
          "mesh": 0,
          "extensions": {
            "EXT_mesh_gpu_instancing": {
              "attributes": {
                "TRANSLATION": 2
              }
            }
          }
        }
      ]
    }
    """
    let url = try temporarySceneURL(name: "MissingInstanceBuffer.gltf", contents: gltf)

    let service = ArchitecturalSceneImportService()
    let summary = try service.summarize(url: url)
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(summary.assetReferences.contains(CADBIMImportAssetReference(kind: .buffer,
                                                                        path: "missing-instances.bin",
                                                                        exists: false)))
    #expect(summary.previewMeshes.isEmpty)
    #expect(summary.triangleCount == 1)
    #expect(summary.bounds?.maxX == 1)
    #expect(scene.warnings.contains { $0.contains("referenced import asset") })
}

@Test func gltfImportSummaryComputesTriangleCountsFromAccessorsAndPrimitiveModes() throws {
    let gltf = """
    {
      "asset": { "version": "2.0" },
      "accessors": [
        { "count": 6 },
        { "count": 5 },
        { "count": 4 }
      ],
      "meshes": [
        {
          "name": "Mixed Geometry",
          "primitives": [
            { "indices": 0 },
            { "mode": 5, "attributes": { "POSITION": 1 } },
            { "mode": 1, "indices": 2 }
          ]
        }
      ]
    }
    """
    let url = try temporarySceneURL(name: "Triangles.gltf", contents: gltf)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)

    #expect(summary.triangleCount == 5)
}

@Test func importSummaryDecodesLegacyJSONWithoutBounds() throws {
    let json = """
    {
      "format": "OBJ",
      "sourceName": "Legacy.obj",
      "meshCount": 1,
      "triangleCount": 2,
      "materialCount": 1,
      "lightCount": 0,
      "hiddenObjectCount": 0,
      "repeatedGeometryCandidateCount": 0,
      "glassMaterialCandidateCount": 0
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(CADBIMImportSummary.self, from: json)

    #expect(decoded.sourceName == "Legacy.obj")
    #expect(decoded.bounds == nil)
    #expect(decoded.geometryFidelity == .metadataOnly)
    #expect(decoded.triangleCount == 2)
    #expect(decoded.previewMeshes.isEmpty)
}

@Test func objPreviewGeometrySupportsNegativeVertexIndices() throws {
    let url = try temporarySceneURL(name: "NegativeIndices.obj", contents: """
    o Roof
    v 0 0 0
    v 2 0 0
    v 2 1 0
    v 0 1 0
    usemtl StandingSeam
    f -4 -3 -2 -1
    """)

    let summary = try ArchitecturalSceneImportService().summarize(url: url)
    let mesh = try #require(summary.previewMeshes.first)

    #expect(mesh.name == "Roof")
    #expect(mesh.triangles.count == 2)
    #expect(mesh.triangles[0].a.x == 0)
    #expect(mesh.triangles[1].c.x == 0)
    #expect(mesh.triangles[1].materialName == "StandingSeam")
}

@Test func objImportRejectsOversizedFileBeforeLoadingText() throws {
    let directory = try temporarySceneDirectory()
    let url = directory.appendingPathComponent("Huge.obj")
    FileManager.default.createFile(atPath: url.path, contents: Data())
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: 300 * 1024 * 1024)
    try handle.close()

    #expect(throws: ArchitecturalSceneImportError.self) {
        try ArchitecturalSceneImportService().summarize(url: url)
    }
}

@Test func importedSceneDecodesLegacyJSONWithoutSourceMetadata() throws {
    let summary = CADBIMImportSummary(format: .obj,
                                      sourceName: "Legacy.obj",
                                      meshCount: 1,
                                      triangleCount: 2,
                                      materialCount: 1)
    let plan = CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    let imported = ImportedArchitecturalScene(sourceName: "Legacy.obj",
                                             sourceMetadata: ImportedSceneSourceMetadata(fileSizeBytes: 24),
                                             importedAt: Date(timeIntervalSince1970: 1_742_473_600),
                                             summary: summary,
                                             cleanupPlan: plan)
    let data = try JSONEncoder().encode(imported)
    let object = try jsonObjectDictionary(from: data)
    var legacyObject = object
    legacyObject.removeValue(forKey: "sourceMetadata")
    let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)

    let decoded = try JSONDecoder().decode(ImportedArchitecturalScene.self, from: legacyData)

    #expect(decoded.sourceName == "Legacy.obj")
    #expect(decoded.sourceMetadata == nil)
    #expect(decoded.summary.triangleCount == 2)
}

@Test func importServiceReportsCurrentModifiedMissingAndUnknownSourceStates() throws {
    let url = try temporarySceneURL(name: "State.obj", contents: """
    v 0 0 0
    v 1 0 0
    v 0 1 0
    usemtl White
    f 1 2 3
    """)
    let service = ArchitecturalSceneImportService()
    let scene = try service.importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(service.sourceState(for: scene) == .current)

    try """
    v 0 0 0
    v 1 0 0
    v 0 1 0
    v 0 0 1
    usemtl White
    f 1 2 3
    f 1 3 4
    """.write(to: url, atomically: true, encoding: .utf8)

    #expect(service.sourceState(for: scene) == .modified)

    try FileManager.default.removeItem(at: url)

    #expect(service.sourceState(for: scene) == .missing)

    let unknown = ImportedArchitecturalScene(sourceName: "Unknown.obj",
                                            summary: scene.summary,
                                            cleanupPlan: scene.cleanupPlan)
    #expect(service.sourceState(for: unknown) == .unknown)
}

@Test func sourceMetadataComparisonToleratesSmallModificationDateDifferences() {
    let base = Date(timeIntervalSince1970: 1_742_473_600)
    let lhs = ImportedSceneSourceMetadata(fileSizeBytes: 128, contentModificationDate: base)
    let near = ImportedSceneSourceMetadata(fileSizeBytes: 128, contentModificationDate: base.addingTimeInterval(0.5))
    let far = ImportedSceneSourceMetadata(fileSizeBytes: 128, contentModificationDate: base.addingTimeInterval(5))
    let differentSize = ImportedSceneSourceMetadata(fileSizeBytes: 129, contentModificationDate: base)

    #expect(lhs.matches(near))
    #expect(!lhs.matches(far))
    #expect(!lhs.matches(differentSize))
}

@Test func blenderImportIsAcceptedAsUnsupportedSummaryForRendererBridge() throws {
    let url = try temporarySceneURL(name: "Atrium.blend", contents: "BLENDER")

    let scene = try ArchitecturalSceneImportService().importScene(at: url, policy: CADBIMImportCleanupPolicy())

    #expect(scene.status == .unsupported)
    #expect(scene.summary.format == .blender)
    #expect(scene.warnings.contains { $0.contains("headless conversion") })
}

@Test func packagePersistsLastImportedScene() throws {
    let summary = CADBIMImportSummary(format: .obj,
                                      sourceName: "Room.obj",
                                      meshCount: 3,
                                      triangleCount: 120,
                                      materialCount: 4)
    let plan = CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    let imported = ImportedArchitecturalScene(sourceName: "Room.obj",
                                             importedAt: Date(timeIntervalSince1970: 1_742_473_600),
                                             summary: summary,
                                             cleanupPlan: plan)
    let package = ArchitecturalProjectPackage(importedScene: imported)

    let decoded = try ArchitecturalProjectPackage.decode(from: package.encodedData())

    #expect(decoded.importedScene == imported)
    #expect(decoded.importedScenes == [imported])
}

@Test func packagePersistsImportHistoryAndPromotesLegacySingleImport() throws {
    let first = importedSceneFixture(name: "Room.obj", timestamp: 1_742_473_600)
    let second = importedSceneFixture(name: "Atrium.glb", timestamp: 1_742_477_200)
    let package = ArchitecturalProjectPackage(importedScene: second,
                                              importedScenes: [second, first])

    let decoded = try ArchitecturalProjectPackage.decode(from: package.encodedData())

    #expect(decoded.importedScene == second)
    #expect(decoded.importedScenes == [second, first])
}

@Test func packageDecodesLegacySingleImportIntoHistory() throws {
    let imported = importedSceneFixture(name: "Legacy.obj", timestamp: 1_742_473_600)
    let package = ArchitecturalProjectPackage(importedScene: imported)
    let data = try package.encodedData()
    let object = try jsonObjectDictionary(from: data)
    var legacyObject = object
    legacyObject.removeValue(forKey: "importedScenes")
    let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)

    let decoded = try ArchitecturalProjectPackage.decode(from: legacyData)

    #expect(decoded.importedScene == imported)
    #expect(decoded.importedScenes == [imported])
}

private func temporarySceneURL(name: String, contents: String) throws -> URL {
    try temporarySceneURL(directory: temporarySceneDirectory(), name: name, contents: contents)
}

private func temporarySceneURL(directory: URL, name: String, contents: String) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return url
}

private func temporarySceneDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func importedSceneFixture(name: String, timestamp: TimeInterval) -> ImportedArchitecturalScene {
    let format: ArchitecturalImportFormat = name.hasSuffix(".glb") ? .gltf : .obj
    let summary = CADBIMImportSummary(format: format,
                                      sourceName: name,
                                      meshCount: 2,
                                      triangleCount: 12,
                                      materialCount: 3)
    let plan = CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    return ImportedArchitecturalScene(sourceName: name,
                                      importedAt: Date(timeIntervalSince1970: timestamp),
                                      summary: summary,
                                      cleanupPlan: plan)
}

private enum ArchitecturalSceneImportTestError: Error {
    case expectedJSONObject
}

private func jsonObjectDictionary(from data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw ArchitecturalSceneImportTestError.expectedJSONObject
    }
    return object
}

private func appendFloat32(_ data: inout Data, _ value: Float) {
    var bits = value.bitPattern.littleEndian
    withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
}

private func appendUInt16(_ data: inout Data, _ value: UInt16) {
    var littleEndian = value.littleEndian
    withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
}

private func appendUInt32(_ data: inout Data, _ value: UInt32) {
    var littleEndian = value.littleEndian
    withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
}
