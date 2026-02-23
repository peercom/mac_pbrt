import simd

// Binary-compatible with ShaderTypes.h
public struct GPU_Ray {
    public var origin: simd_float3
    public var direction: simd_float3
    public var throughput: simd_float3
    public var tMax: Float
    public var active: Bool
    
    public init(origin: simd_float3, direction: simd_float3, throughput: simd_float3, tMax: Float, active: Bool) {
        self.origin = origin
        self.direction = direction
        self.throughput = throughput
        self.tMax = tMax
        self.active = active
    }
}

public struct GPU_Intersection {
    public var p: simd_float3
    public var n: simd_float3
    public var uv: simd_float2
    public var barycentrics: simd_float2
    public var distance: Float
    public var primitiveIndex: Int32
    public var materialIndex: Int32
    
    public init(p: simd_float3, n: simd_float3, uv: simd_float2, barycentrics: simd_float2, distance: Float, primitiveIndex: Int32, materialIndex: Int32) {
        self.p = p
        self.n = n
        self.uv = uv
        self.barycentrics = barycentrics
        self.distance = distance
        self.primitiveIndex = primitiveIndex
        self.materialIndex = materialIndex
    }
}

public struct GPU_InstanceData {
    public var vertexOffset: UInt32
    public var indexOffset: UInt32
    public var materialIndex: Int32
    public var objectToWorld: simd_float4x3
    
    public init(vertexOffset: UInt32, indexOffset: UInt32, materialIndex: Int32, objectToWorld: simd_float4x3) {
        self.vertexOffset = vertexOffset
        self.indexOffset = indexOffset
        self.materialIndex = materialIndex
        self.objectToWorld = objectToWorld
    }
}

public struct GPU_Light {
    public var color: simd_float3
    public var position: simd_float3
    public var direction: simd_float3
    public var type: Int32 // 0: Point, 1: Distant, 2: Infinite
    
    public init(color: simd_float3, position: simd_float3, direction: simd_float3, type: Int32) {
        self.color = color
        self.position = position
        self.direction = direction
        self.type = type
    }
}

public struct GPU_Material {
    public var albedo: simd_float3
    public var type: Int32 // 0: Matte, 1: Mirror, 2: Glass, 3: Metal
    public var albedoTexIndex: Int32
    public var roughness: simd_float2
    public var eta: simd_float3
    public var k: simd_float3
    
    public init(albedo: simd_float3, type: Int32, albedoTexIndex: Int32 = -1, roughness: simd_float2 = .zero, eta: simd_float3 = .zero, k: simd_float3 = .zero) {
        self.albedo = albedo
        self.type = type
        self.albedoTexIndex = albedoTexIndex
        self.roughness = roughness
        self.eta = eta
        self.k = k
    }
}

public struct GPU_FilmPixel {
    public var color: simd_float4
    public var samplesPerPixel: Int32
    
    public init(color: simd_float4, samplesPerPixel: Int32) {
        self.color = color
        self.samplesPerPixel = samplesPerPixel
    }
}
