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
