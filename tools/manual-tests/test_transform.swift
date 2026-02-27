import Foundation
import simd

let m: [Float] = [
    0.872027, 0.135655, 0.470284, -0,
    -0, 0.960826, -0.277154, -0,
    0.489459, -0.241686, -0.837866, -0,
    0.549931, -0.876605, 18.0241, 1
]
let mat = simd_float4x4(
    simd_float4(m[0], m[1], m[2], m[3]),
    simd_float4(m[4], m[5], m[6], m[7]),
    simd_float4(m[8], m[9], m[10], m[11]),
    simd_float4(m[12], m[13], m[14], m[15])
)
print("Determinant: \(mat.determinant)")
print("Origin mapped: \(mat * simd_float4(0,0,0,1))")
