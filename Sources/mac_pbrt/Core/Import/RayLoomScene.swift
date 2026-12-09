import Foundation
import simd

public struct RayLoomScene: Sendable {
    public var name: String
    public var rootNodeIndices: [Int]
    public var nodes: [RayLoomNode]
    public var meshes: [RayLoomMesh]
    public var materials: [RayLoomMaterial]
    public var textures: [RayLoomTextureBinding]
    public var cameras: [RayLoomCamera]
    public var lights: [RayLoomPunctualLight]

    public init(name: String,
                rootNodeIndices: [Int],
                nodes: [RayLoomNode],
                meshes: [RayLoomMesh],
                materials: [RayLoomMaterial],
                textures: [RayLoomTextureBinding],
                cameras: [RayLoomCamera],
                lights: [RayLoomPunctualLight]) {
        self.name = name
        self.rootNodeIndices = rootNodeIndices
        self.nodes = nodes
        self.meshes = meshes
        self.materials = materials
        self.textures = textures
        self.cameras = cameras
        self.lights = lights
    }
}

public struct RayLoomNode: Sendable {
    public var name: String
    public var children: [Int]
    public var localTransform: simd_float4x4
    public var meshIndex: Int?
    public var cameraIndex: Int?
    public var lightIndex: Int?
}

public struct RayLoomMesh: Sendable {
    public var name: String
    public var primitives: [RayLoomPrimitive]
}

public struct RayLoomPrimitive: Sendable {
    public var positions: [simd_float3]
    public var normals: [simd_float3]?
    public var tangents: [simd_float4]?
    public var uv0: [simd_float2]?
    public var uv1: [simd_float2]?
    public var colors: [simd_float4]?
    public var indices: [UInt32]
    public var materialIndex: Int?
}

public struct RayLoomUVTransform: Sendable {
    public var offset: simd_float2
    public var scale: simd_float2
    public var rotation: Float

    public init(offset: simd_float2 = simd_float2(0, 0),
                scale: simd_float2 = simd_float2(1, 1),
                rotation: Float = 0) {
        self.offset = offset
        self.scale = scale
        self.rotation = rotation
    }
}

public struct RayLoomTextureBinding: Sendable {
    public var name: String
    public var imagePath: String?
    public var embeddedImageData: Data?
    public var mimeType: String?
    public var texCoord: Int
    public var uvTransform: RayLoomUVTransform
    public var wrapS: Int
    public var wrapT: Int
    public var minFilter: Int?
    public var magFilter: Int?
}

public struct RayLoomMaterial: Sendable {
    public var name: String
    public var baseColor: simd_float4
    public var metallic: Float
    public var roughness: Float
    public var emissive: simd_float3
    public var alphaMode: String
    public var alphaCutoff: Float
    public var doubleSided: Bool

    public var baseColorTexCoord = 0
    public var baseColorUVTransform = RayLoomUVTransform()
    public var baseColorTexture: Int?
    public var metallicRoughnessTexture: Int?
    public var normalTexture: Int?
    public var occlusionTexture: Int?
    public var emissiveTexture: Int?
    public var measured: MeasuredMaterialReference?

    public init(name: String,
                baseColor: simd_float4 = simd_float4(1, 1, 1, 1),
                metallic: Float = 1,
                roughness: Float = 1,
                emissive: simd_float3 = simd_float3(0, 0, 0),
                alphaMode: String = "OPAQUE",
                alphaCutoff: Float = 0.5,
                doubleSided: Bool = false,
                baseColorTexture: Int? = nil,
                metallicRoughnessTexture: Int? = nil,
                normalTexture: Int? = nil,
                occlusionTexture: Int? = nil,
                emissiveTexture: Int? = nil,
                measured: MeasuredMaterialReference? = nil) {
        self.name = name
        self.baseColor = baseColor
        self.metallic = metallic
        self.roughness = roughness
        self.emissive = emissive
        self.alphaMode = alphaMode
        self.alphaCutoff = alphaCutoff
        self.doubleSided = doubleSided
        self.baseColorTexture = baseColorTexture
        self.metallicRoughnessTexture = metallicRoughnessTexture
        self.normalTexture = normalTexture
        self.occlusionTexture = occlusionTexture
        self.emissiveTexture = emissiveTexture
        self.measured = measured
    }
}

public struct RayLoomPerspectiveCamera: Sendable {
    public var yfovRadians: Float
    public var aspectRatio: Float?
    public var znear: Float
    public var zfar: Float?
}

public struct RayLoomCamera: Sendable {
    public var name: String
    public var type: String
    public var perspective: RayLoomPerspectiveCamera?
}

public struct RayLoomPunctualLight: Sendable {
    public var name: String
    public var type: String
    public var color: simd_float3
    public var intensity: Float
    public var range: Float?
    public var spotInnerCone: Float?
    public var spotOuterCone: Float?
}

public struct GltfImportResult {
    public let rayLoomScene: RayLoomScene
    public let pbrtScene: PBRTScene
    public let camera: Camera
    public let report: ImportReport
    public let summary: GltfImportSummary
}

public struct GltfImportSummary: Sendable {
    public let fileFormat: String
    public let selectedSceneIndex: Int
    public let sceneCount: Int
    public let nodeCount: Int
    public let meshCount: Int
    public let primitiveCount: Int
    public let materialCount: Int
    public let textureCount: Int
    public let imageCount: Int
    public let accessorCount: Int
    public let bufferCount: Int
    public let declaredBufferBytes: Int
    public let extensionCount: Int
}
