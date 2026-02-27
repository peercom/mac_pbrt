import Foundation
import simd

public struct GPU_Material {
    public var albedo: simd_float3
    public var type: Int32
    public var albedoTexIndex: Int32
    public var roughness: simd_float2
    public var eta: simd_float3
    public var k: simd_float3
}

print("Size: \(MemoryLayout<GPU_Material>.size)")
print("Stride: \(MemoryLayout<GPU_Material>.stride)")
print("Alignment: \(MemoryLayout<GPU_Material>.alignment)")
