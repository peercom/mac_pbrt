import Foundation
import simd

public protocol Filter {
    var radius: simd_float2 { get }
    var inverseRadius: simd_float2 { get }
    func evaluate(p: simd_float2) -> Float
}

public class GaussianFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2
    private let alpha: Float
    private let expX: Float
    private let expY: Float
    
    public init(radius: simd_float2, alpha: Float) {
        self.radius = radius
        self.inverseRadius = simd_float2(1.0 / radius.x, 1.0 / radius.y)
        self.alpha = alpha
        self.expX = exp(-alpha * radius.x * radius.x)
        self.expY = exp(-alpha * radius.y * radius.y)
    }
    
    private func gaussian(_ d: Float, _ expV: Float) -> Float {
        return max(Float(0), Float(exp(-alpha * d * d)) - expV)
    }
    
    public func evaluate(p: simd_float2) -> Float {
        return gaussian(p.x, expX) * gaussian(p.y, expY)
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
}

public class BoxFilter: Filter {
    public let radius: simd_float2
    public let inverseRadius: simd_float2
    public init(radius: simd_float2) {
        self.radius = radius
        self.inverseRadius = simd_float2(1/radius.x, 1/radius.y)
    }
    public func evaluate(p: simd_float2) -> Float { return 1.0 }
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
}
