import Foundation
import simd

public struct GPU_Material {
    public var albedo: simd_float3
    public var type: Int32 
    public var albedoTexIndex: Int32
    public var _pad1: Int32
    public var _pad2: Int32
}

print("Size of GPU_Material: \(MemoryLayout<GPU_Material>.size)")
print("Stride of GPU_Material: \(MemoryLayout<GPU_Material>.stride)")
print("Alignment of GPU_Material: \(MemoryLayout<GPU_Material>.alignment)")
print("Offset of albedo: \(MemoryLayout<GPU_Material>.offset(of: \.albedo)!)")
print("Offset of type: \(MemoryLayout<GPU_Material>.offset(of: \.type)!)")
print("Offset of albedoTexIndex: \(MemoryLayout<GPU_Material>.offset(of: \.albedoTexIndex)!)")
