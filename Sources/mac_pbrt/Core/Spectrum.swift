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

extension SampledSpectrum where T == Float {
    public static func getNamedSpectrum(_ name: String) -> Spectrumf? {
        guard let data = Spectra.namedSpectra[name] else { return nil }
        
        func interpolate(wavelength: Float) -> Float {
            if data.isEmpty { return 0.0 }
            if wavelength <= data[0] { return data[1] }
            let lastW = data[data.count - 2]
            let lastV = data[data.count - 1]
            if wavelength >= lastW { return lastV }
            
            for i in stride(from: 0, to: data.count - 2, by: 2) {
                let w0 = data[i]
                let v0 = data[i+1]
                let w1 = data[i+2]
                let v1 = data[i+3]
                if wavelength >= w0 && wavelength <= w1 {
                    let t = (wavelength - w0) / (w1 - w0)
                    return v0 + t * (v1 - v0)
                }
            }
            return 0.0
        }
        
        // Sample at typical RGB centroid wavelengths to convert physical spectrum into RGB.
        let r = interpolate(wavelength: 650.0)
        let g = interpolate(wavelength: 550.0)
        let b = interpolate(wavelength: 450.0)
        
        return Spectrumf(values: [r, g, b, 1.0])
    }
}
