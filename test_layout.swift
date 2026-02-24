import Foundation
import simd

public struct GPU_Material {
    public var albedo: simd_float3
    public var type: Int32
    public var albedoTexIndex: Int32
    public var roughness: simd_float2
    public var eta: simd_float3
    public var k: simd_float3
    public var emission: simd_float3
}

print("Size: \(MemoryLayout<GPU_Material>.size)")
print("Stride: \(MemoryLayout<GPU_Material>.stride)")
print("Alignment: \(MemoryLayout<GPU_Material>.alignment)")
print("Offset type: \(MemoryLayout<GPU_Material>.offset(of: \.type)!)")
print("Offset albedoTexIndex: \(MemoryLayout<GPU_Material>.offset(of: \.albedoTexIndex)!)")
print("Offset roughness: \(MemoryLayout<GPU_Material>.offset(of: \.roughness)!)")
print("Offset eta: \(MemoryLayout<GPU_Material>.offset(of: \.eta)!)")
print("Offset k: \(MemoryLayout<GPU_Material>.offset(of: \.k)!)")
print("Offset emission: \(MemoryLayout<GPU_Material>.offset(of: \.emission)!)")
