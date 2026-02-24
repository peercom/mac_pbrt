import Foundation

public protocol Spectrum {
    associatedtype T: PBRTFloat
    func toRGB() -> (r: T, g: T, b: T)
}

public struct SampledSpectrum<T: PBRTFloat>: Spectrum {
    public static var nSpectralSamples: Int { 4 } // Simplified for now
    public var values: [T]

    public init(constant: T) {
        self.values = Array(repeating: constant, count: Self.nSpectralSamples)
    }

    public init(values: [T]) {
        self.values = values
    }

    public func toRGB() -> (r: T, g: T, b: T) {
        // Simple conversion for now
        return (values[0], values[1], values[2])
    }

    public static func + (lhs: SampledSpectrum, rhs: SampledSpectrum) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] += rhs.values[i] }
        return res
    }

    public static func - (lhs: SampledSpectrum, rhs: SampledSpectrum) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] -= rhs.values[i] }
        return res
    }

    public static func * (lhs: SampledSpectrum, rhs: SampledSpectrum) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] *= rhs.values[i] }
        return res
    }

    public static func * (lhs: SampledSpectrum, rhs: T) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] *= rhs }
        return res
    }

    public static func / (lhs: SampledSpectrum, rhs: T) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] /= rhs }
        return res
    }

    public func isBlack() -> Bool {
        for v in values { if v > 0 { return false } }
        return true
    }
}

public typealias Spectrumf = SampledSpectrum<Float>

public struct RGBSpectrum<T: PBRTFloat>: Spectrum {
    public var r, g, b: T

    public init(_ r: T, _ g: T, _ b: T) {
        self.r = r
        self.g = g
        self.b = b
    }

    public func toRGB() -> (r: T, g: T, b: T) {
        (r, g, b)
    }
}

import simd

extension Spectrum where T == Float {
    public func toSIMD3() -> simd_float3 {
        let rgb = toRGB()
        return simd_float3(rgb.r, rgb.g, rgb.b)
    }
}
