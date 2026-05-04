import Foundation
import simd

private final class RGBSpectrumResourceLocator: NSObject {}

/// `RGBSigmoidPolynomial` represents a continuous spectrum polynomial `s(w)`
/// defined by three coefficients. It is used to smoothly "lift" an RGB color
/// back into a continuous physical spectrum for evaluation.
public struct RGBSigmoidPolynomial {
    public let c0: Float
    public let c1: Float
    public let c2: Float
    
    public init(c0: Float, c1: Float, c2: Float) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
    }
    
    /// Evaluates the sigmoid polynomial at a given wavelength `lambda`
    public func evaluate(lambda: Float) -> Float {
        return RGBSigmoidPolynomial.s(evaluatePolynomial(lambda, c2, c1, c0))
    }
    
    /// Returns the highest possible value this polynomial can reach in the visible spectrum [360, 830]
    public func maxValue() -> Float {
        var result = max(evaluate(lambda: 360), evaluate(lambda: 830))
        let lambda = -c1 / (2 * c0)
        if lambda >= 360 && lambda <= 830 {
            result = max(result, evaluate(lambda: lambda))
        }
        return result
    }
    
    private static func s(_ x: Float) -> Float {
        if x.isInfinite {
            return x > 0 ? 1 : 0
        }
        return 0.5 + x / (2 * sqrt(1 + x * x))
    }
    
    /// Evaluates c0 * t^2 + c1 * t + c2 using FMA logic.
    private func evaluatePolynomial(_ t: Float, _ c2: Float, _ c1: Float, _ c0: Float) -> Float {
        let fma1 = t * c0 + c1
        let fma2 = t * fma1 + c2
        return fma2
    }
}

/// A pre-computed dataset for converting from sRGB to the `RGBSigmoidPolynomial` representation.
public final class RGBToSpectrumTable: @unchecked Sendable {
    public static let shared = RGBToSpectrumTable()
    
    public let res: Int
    fileprivate let zNodes: [Float]
    fileprivate let coeffs: [Float] // 1D array of size 3x64x64x64x3

    private static func resourceURL() -> URL? {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "srgb_spectrum_table", withExtension: "bin") {
            return url
        }
        #endif
        if let url = Bundle.main.url(forResource: "srgb_spectrum_table", withExtension: "bin") {
            return url
        }
        return Bundle(for: RGBSpectrumResourceLocator.self).url(forResource: "srgb_spectrum_table", withExtension: "bin")
    }
    
    private init() {
        // Load the binary payload from resources
        guard let url = Self.resourceURL() else {
            fatalError("Could not find srgb_spectrum_table.bin in resources")
        }
        
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            fatalError("Failed to load srgb_spectrum_table.bin: \(error)")
        }
        
        // binary structure:
        // [0..3]: Int32 res
        // [4..259]: Float32[res] zNodes
        // [260...]: Float32[3][res][res][res][3] data
        
        var _res: Int32 = 0
        let resSize = MemoryLayout<Int32>.size
        let start = data.withUnsafeBytes { $0.baseAddress! }
        
        memcpy(&_res, start, resSize)
        self.res = Int(_res)
        
        let zNodesCount = self.res
        let zNodesSize = zNodesCount * MemoryLayout<Float>.size
        var _zNodes = [Float](repeating: 0, count: zNodesCount)
        memcpy(&_zNodes, start.advanced(by: resSize), zNodesSize)
        self.zNodes = _zNodes
        
        let coeffsCount = 3 * self.res * self.res * self.res * 3
        let coeffsSize = coeffsCount * MemoryLayout<Float>.size
        var _coeffs = [Float](repeating: 0, count: coeffsCount)
        memcpy(&_coeffs, start.advanced(by: resSize + zNodesSize), coeffsSize)
        self.coeffs = _coeffs
    }
    
    /// Computes the correct three sigmoid polynomial coefficients for the given bounded RGB color.
    public func callAsFunction(_ rgb: simd_float3) -> RGBSigmoidPolynomial {
        // Handle uniform values quickly
        if rgb.x == rgb.y && rgb.y == rgb.z {
            return RGBSigmoidPolynomial(c0: 0, c1: 0, c2: (rgb.x - 0.5) / sqrt(rgb.x * (1 - rgb.x)))
        }
        
        // Find maximum component and compute remapped component values
        var maxc = 2 // assume z is max
        if rgb.x > rgb.y {
            if rgb.x > rgb.z { maxc = 0 }
        } else {
            if rgb.y > rgb.z { maxc = 1 }
        }
        
        let z = rgb[maxc]
        let x = rgb[(maxc + 1) % 3] * Float(res - 1) / z
        let y = rgb[(maxc + 2) % 3] * Float(res - 1) / z
        
        let x_int = Int(x)
        let y_int = Int(y)
        let xi = min(x_int, res - 2)
        let yi = min(y_int, res - 2)
        
        let zi = findInterval(size: res) { i in zNodes[i] < z }
        
        let dx = x - Float(xi)
        let dy = y - Float(yi)
        let dz = (z - zNodes[zi]) / (zNodes[zi + 1] - zNodes[zi])
        
        var c = simd_float3(0, 0, 0)
        
        // Pre-compute stride indices to index directly into exactly 1D array
        // Dimensions native C++: [3][res][res][res][3]
        // This maps to [maxc][zi+dz][yi+dy][xi+dx][i]
        // offset = maxc * (res*res*res*3) + (zi+dz) * (res*res*3) + (yi+dy) * (res*3) + (xi+dx) * 3 + i
        let stride_zi = res * res * res * 3
        let stride_yi = res * res * 3
        let stride_xi = res * 3
        let baseOffset = maxc * stride_zi
        
        func co(_ idx: Int, _ idy: Int, _ idz: Int) -> simd_float3 {
            let z_idx = zi + idz
            let y_idx = yi + idy
            let x_idx = xi + idx
            
            let offset = baseOffset + z_idx * stride_yi + y_idx * stride_xi + x_idx * 3
            return simd_float3(coeffs[offset], coeffs[offset + 1], coeffs[offset + 2])
        }
        
        let v000 = co(0, 0, 0)
        let v100 = co(1, 0, 0)
        let v010 = co(0, 1, 0)
        let v110 = co(1, 1, 0)
        let v001 = co(0, 0, 1)
        let v101 = co(1, 0, 1)
        let v011 = co(0, 1, 1)
        let v111 = co(1, 1, 1)
        
        // Trilinearly interpolate sigmoid polynomial coefficients _c_
        let lr00 = mix(v000, v100, t: dx)
        let lr10 = mix(v010, v110, t: dx)
        let lr01 = mix(v001, v101, t: dx)
        let lr11 = mix(v011, v111, t: dx)
        
        let lry0 = mix(lr00, lr10, t: dy)
        let lry1 = mix(lr01, lr11, t: dy)
        
        c = mix(lry0, lry1, t: dz)
        
        return RGBSigmoidPolynomial(c0: c.x, c1: c.y, c2: c.z)
    }
    
    private func findInterval(size: Int, predicate: (Int) -> Bool) -> Int {
        var first = 0
        var len = size
        while len > 0 {
            let half = len >> 1
            let middle = first + half
            if predicate(middle) {
                first = middle + 1
                len -= half + 1
            } else {
                len = half
            }
        }
        return max(0, min(first - 1, size - 2))
    }
}
