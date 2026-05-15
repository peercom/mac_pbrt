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

    enum LoadError: Error, CustomStringConvertible {
        case missingResource
        case truncated(expected: Int, actual: Int)
        case invalidResolution(Int32)
        case byteCountOverflow

        var description: String {
            switch self {
            case .missingResource:
                return "srgb_spectrum_table.bin was not found in app resources"
            case .truncated(let expected, let actual):
                return "srgb_spectrum_table.bin is truncated: expected at least \(expected) bytes, found \(actual)"
            case .invalidResolution(let resolution):
                return "srgb_spectrum_table.bin has invalid resolution \(resolution)"
            case .byteCountOverflow:
                return "srgb_spectrum_table.bin declared dimensions overflow byte-count validation"
            }
        }
    }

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
    
    private convenience init() {
        do {
            guard let url = Self.resourceURL() else { throw LoadError.missingResource }
            try self.init(data: Data(contentsOf: url))
        } catch {
            DiagnosticsLogger().log(.summary, "RGB-to-spectrum table unavailable; using grayscale fallback. \(error)")
            self.init(fallback: ())
        }
    }

    init(data: Data) throws {
        let decoded = try Self.decode(data: data)
        self.res = decoded.res
        self.zNodes = decoded.zNodes
        self.coeffs = decoded.coeffs
    }

    private init(fallback: Void) {
        self.res = 0
        self.zNodes = []
        self.coeffs = []
    }

    private static func decode(data: Data) throws -> (res: Int, zNodes: [Float], coeffs: [Float]) {
        let resSize = MemoryLayout<Int32>.size
        guard data.count >= resSize else {
            throw LoadError.truncated(expected: resSize, actual: data.count)
        }

        let rawResolution = data.withUnsafeBytes { bytes in
            bytes.loadUnaligned(fromByteOffset: 0, as: Int32.self)
        }
        guard rawResolution >= 2 && rawResolution <= 256 else {
            throw LoadError.invalidResolution(rawResolution)
        }

        let resolution = Int(rawResolution)
        let floatSize = MemoryLayout<Float>.size
        let zNodesSize = resolution.multipliedReportingOverflow(by: floatSize)
        guard !zNodesSize.overflow else { throw LoadError.byteCountOverflow }

        let resolutionSquared = resolution.multipliedReportingOverflow(by: resolution)
        guard !resolutionSquared.overflow else { throw LoadError.byteCountOverflow }
        let resolutionCubed = resolutionSquared.partialValue.multipliedReportingOverflow(by: resolution)
        guard !resolutionCubed.overflow else { throw LoadError.byteCountOverflow }
        let coeffsCountStep = resolutionCubed.partialValue.multipliedReportingOverflow(by: 9)
        guard !coeffsCountStep.overflow else { throw LoadError.byteCountOverflow }
        let coeffsSize = coeffsCountStep.partialValue.multipliedReportingOverflow(by: floatSize)
        guard !coeffsSize.overflow else { throw LoadError.byteCountOverflow }

        let payloadOffset = resSize + zNodesSize.partialValue
        let expectedByteCount = payloadOffset + coeffsSize.partialValue
        guard data.count >= expectedByteCount else {
            throw LoadError.truncated(expected: expectedByteCount, actual: data.count)
        }

        let zNodes = data.withUnsafeBytes { bytes in
            (0..<resolution).map { index in
                bytes.loadUnaligned(fromByteOffset: resSize + index * floatSize, as: Float.self)
            }
        }

        let coeffsCount = coeffsCountStep.partialValue
        let coeffs = data.withUnsafeBytes { bytes in
            (0..<coeffsCount).map { index in
                bytes.loadUnaligned(fromByteOffset: payloadOffset + index * floatSize, as: Float.self)
            }
        }

        return (resolution, zNodes, coeffs)
    }
    
    /// Computes the correct three sigmoid polynomial coefficients for the given bounded RGB color.
    public func callAsFunction(_ rgb: simd_float3) -> RGBSigmoidPolynomial {
        guard res >= 2, !zNodes.isEmpty, !coeffs.isEmpty else {
            return Self.grayscaleFallback(rgb)
        }

        // Handle uniform values quickly
        if rgb.x == rgb.y && rgb.y == rgb.z {
            return Self.grayscaleFallback(rgb)
        }
        
        // Find maximum component and compute remapped component values
        var maxc = 2 // assume z is max
        if rgb.x > rgb.y {
            if rgb.x > rgb.z { maxc = 0 }
        } else {
            if rgb.y > rgb.z { maxc = 1 }
        }
        
        let z = rgb[maxc]
        guard z > 0, z.isFinite else {
            return Self.grayscaleFallback(rgb)
        }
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

    private static func grayscaleFallback(_ rgb: simd_float3) -> RGBSigmoidPolynomial {
        let value = max(0, min(1, (rgb.x + rgb.y + rgb.z) / 3))
        if value <= 0 { return RGBSigmoidPolynomial(c0: 0, c1: 0, c2: -.infinity) }
        if value >= 1 { return RGBSigmoidPolynomial(c0: 0, c1: 0, c2: .infinity) }
        return RGBSigmoidPolynomial(c0: 0, c1: 0, c2: (value - 0.5) / sqrt(value * (1 - value)))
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
