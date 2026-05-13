import Foundation
import Darwin
import simd

public protocol Filter {
    var radius: simd_float2 { get }
    var inverseRadius: simd_float2 { get }
    var integral: Float { get }
    func evaluate(p: simd_float2) -> Float
}

private func gaussianIntegral(_ x0: Float, _ x1: Float, sigma: Float) -> Float {
    let sigmaRoot2 = Double(sigma) * sqrt(2.0)
    return Float(0.5 * (Darwin.erf(Double(-x0) / sigmaRoot2) -
                        Darwin.erf(Double(-x1) / sigmaRoot2)))
}

private func estimateIntegral(_ filter: Filter, samplesPerAxis: Int = 128) -> Float {
    let rx = max(filter.radius.x, 1e-6)
    let ry = max(filter.radius.y, 1e-6)
    let dx = (2 * rx) / Float(samplesPerAxis)
    let dy = (2 * ry) / Float(samplesPerAxis)
    var sum: Float = 0
    for y in 0..<samplesPerAxis {
        let py = -ry + (Float(y) + 0.5) * dy
        for x in 0..<samplesPerAxis {
            let px = -rx + (Float(x) + 0.5) * dx
            sum += filter.evaluate(p: simd_float2(px, py))
        }
    }
    return sum * dx * dy
}

public class GaussianFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2
    public let sigma: Float
    public let alpha: Float
    private let expX: Float
    private let expY: Float
    private let norm: Float
    
    public init(radius: simd_float2, sigma: Float = 0.5) {
        let safeSigma = max(sigma, 1e-6)
        let alpha = 1.0 / (2.0 * safeSigma * safeSigma)
        let norm = 1.0 / (sqrt(2.0 * Float.pi) * safeSigma)
        self.radius = radius
        self.inverseRadius = simd_float2(1.0 / radius.x, 1.0 / radius.y)
        self.sigma = safeSigma
        self.alpha = alpha
        self.norm = norm
        self.expX = norm * exp(-alpha * radius.x * radius.x)
        self.expY = norm * exp(-alpha * radius.y * radius.y)
    }

    public convenience init(radius: simd_float2, alpha: Float) {
        let sigma = sqrt(1.0 / (2.0 * max(alpha, 1e-6)))
        self.init(radius: radius, sigma: sigma)
    }
    
    private func gaussianValue(_ d: Float) -> Float {
        norm * exp(-alpha * d * d)
    }

    private func gaussian(_ d: Float, _ expV: Float) -> Float {
        return max(Float(0), gaussianValue(d) - expV)
    }
    
    public func evaluate(p: simd_float2) -> Float {
        return gaussian(p.x, expX) * gaussian(p.y, expY)
    }

    public var integral: Float {
        let ix = gaussianIntegral(-radius.x, radius.x, sigma: sigma) - 2 * radius.x * expX
        let iy = gaussianIntegral(-radius.y, radius.y, sigma: sigma) - 2 * radius.y * expY
        return ix * iy
    }
}

public class TriangleFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2

    public init(radius: simd_float2) {
        self.radius = radius
        self.inverseRadius = simd_float2(1.0 / radius.x, 1.0 / radius.y)
    }

    public func evaluate(p: simd_float2) -> Float {
        return max(Float(0), radius.x - abs(p.x)) * max(Float(0), radius.y - abs(p.y))
    }

    public var integral: Float {
        radius.x * radius.x * radius.y * radius.y
    }
}

public class BoxFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2
    public init(radius: simd_float2) {
        self.radius = radius
        self.inverseRadius = simd_float2(1/radius.x, 1/radius.y)
    }
    public func evaluate(p: simd_float2) -> Float {
        abs(p.x) <= radius.x && abs(p.y) <= radius.y ? 1.0 : 0.0
    }

    public var integral: Float {
        4 * radius.x * radius.y
    }
}

private func mitchell1D(_ x: Float, _ B: Float, _ C: Float) -> Float {
    let ax = abs(x)
    if ax < 1 {
        return ((12 - 9*B - 6*C)*ax*ax*ax + (-18 + 12*B + 6*C)*ax*ax + (6 - 2*B)) / 6
    } else if ax < 2 {
        return ((-B - 6*C)*ax*ax*ax + (6*B + 30*C)*ax*ax + (-12*B - 48*C)*ax + (8*B + 24*C)) / 6
    }
    return 0
}

public class MitchellFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2
    public let B: Float
    public let C: Float
    public init(radius: simd_float2, B: Float = 1/3, C: Float = 1/3) {
        self.radius = radius
        self.inverseRadius = simd_float2(1/radius.x, 1/radius.y)
        self.B = B; self.C = C
    }
    public func evaluate(p: simd_float2) -> Float {
        return mitchell1D(2 * p.x / radius.x, B, C) *
               mitchell1D(2 * p.y / radius.y, B, C)
    }

    public var integral: Float {
        radius.x * radius.y / 4
    }
}

private func sincFunc(_ x: Float) -> Float {
    let ax = abs(x)
    if ax < 1e-5 { return 1 }
    let pix = Float.pi * ax
    return sin(pix) / pix
}

private func windowedSinc(_ x: Float, _ radius: Float, _ tau: Float) -> Float {
    let ax = abs(x)
    if ax > radius { return 0 }
    return sincFunc(ax) * sincFunc(ax / tau)
}

public class LanczosSincFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2
    public let tau: Float
    public init(radius: simd_float2, tau: Float = 3) {
        self.radius = radius
        self.inverseRadius = simd_float2(1/radius.x, 1/radius.y)
        self.tau = tau
    }
    public func evaluate(p: simd_float2) -> Float {
        return windowedSinc(p.x, radius.x, tau) * windowedSinc(p.y, radius.y, tau)
    }

    public var integral: Float {
        estimateIntegral(self)
    }
}
