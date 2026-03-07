import Foundation

/// Core protocol describing a statistical distribution of micro-mirrors on a rough surface
public protocol MicrofacetDistribution {
    /// True if the distribution should apply an exact specular bounce calculation
    var effectivelySmooth: Bool { get }
    
    /// Normal distribution function $D(\omega_h)$ describing the fraction of microfacets with normal $\omega_h$.
    func D(wh: Vector3f) -> Float
    
    /// Shadowing-masking function $\Lambda(\omega)$ giving the invisible fraction of microfacets.
    func Lambda(w: Vector3f) -> Float
    
    /// Combined geometric masking / shadowing $G(\omega_o, \omega_i)$.
    func G(wo: Vector3f, wi: Vector3f) -> Float
    
    /// Draw a microfacet normal $\omega_h$ from the distribution for importance sampling.
    func sample_wh(wo: Vector3f, u: (Float, Float)) -> Vector3f
    
    /// PDF for sampling the given normal $\omega_h$.
    func pdf(wo: Vector3f, wh: Vector3f) -> Float
}

extension MicrofacetDistribution {
    public func G(wo: Vector3f, wi: Vector3f) -> Float {
        return 1.0 / (1.0 + Lambda(w: wo) + Lambda(w: wi))
    }
    
    public func pdf(wo: Vector3f, wh: Vector3f) -> Float {
        if sampleVisibleArea {
            // PDF of sampling visible area: D(wh) * G1(wo) * abs(cos(wo, wh)) / abs(cosTheta(wo))
            return D(wh: wh) * G1(w: wo) * abs(wo.dot(wh)) / abs(wo.z)
        } else {
            return D(wh: wh) * abs(wh.z)
        }
    }
    
    // G1 is the masking logic derived from Lambda
    public func G1(w: Vector3f) -> Float {
        return 1.0 / (1.0 + Lambda(w: w))
    }
    
    public var sampleVisibleArea: Bool { return true }
}

// Utility coordinate functions for microfacets in local BSDF space (z is normal)
public struct MicrofacetUtil {
    public static func CosTheta(_ w: Vector3f) -> Float { return w.z }
    public static func Cos2Theta(_ w: Vector3f) -> Float { return w.z * w.z }
    public static func AbsCosTheta(_ w: Vector3f) -> Float { return abs(w.z) }
    
    public static func Sin2Theta(_ w: Vector3f) -> Float {
        return max(0.0, 1.0 - Cos2Theta(w))
    }
    public static func SinTheta(_ w: Vector3f) -> Float {
        return sqrt(Sin2Theta(w))
    }
    public static func TanTheta(_ w: Vector3f) -> Float {
        return SinTheta(w) / CosTheta(w)
    }
    public static func Tan2Theta(_ w: Vector3f) -> Float {
        return Sin2Theta(w) / Cos2Theta(w)
    }
    public static func CosPhi(_ w: Vector3f) -> Float {
        let sinTheta = SinTheta(w)
        return (sinTheta == 0) ? 1 : clamp(w.x / sinTheta, -1, 1)
    }
    public static func SinPhi(_ w: Vector3f) -> Float {
        let sinTheta = SinTheta(w)
        return (sinTheta == 0) ? 0 : clamp(w.y / sinTheta, -1, 1)
    }
    public static func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        return Swift.max(lo, Swift.min(v, hi))
    }
}

/// The Trowbridge-Reitz (GGX) distribution parameterized by alpha\_x and alpha\_y.
public struct TrowbridgeReitzDistribution: MicrofacetDistribution {
    public let alphax: Float
    public let alphay: Float
    
    public init(alphax: Float, alphay: Float) {
        self.alphax = max(0.001, alphax)
        self.alphay = max(0.001, alphay)
    }
    
    public static func roughnessToAlpha(roughness: Float) -> Float {
        // pbrt-v4 polynomial fit (TrowbridgeReitzDistribution::RoughnessToAlpha)
        let r = max(roughness, Float(1e-3))
        let x = log(r)
        return 1.62142 + 0.819955 * x + 0.1734 * x * x +
               0.0171201 * x * x * x + 0.000640711 * x * x * x * x
    }
    
    public var effectivelySmooth: Bool {
        return max(alphax, alphay) < 1e-3
    }
    
    public func D(wh: Vector3f) -> Float {
        let tan2Theta = MicrofacetUtil.Tan2Theta(wh)
        if tan2Theta.isInfinite || tan2Theta.isNaN { return 0 }
        
        let cos4Theta = MicrofacetUtil.Cos2Theta(wh) * MicrofacetUtil.Cos2Theta(wh)
        let e = (MicrofacetUtil.CosPhi(wh) * MicrofacetUtil.CosPhi(wh) / (alphax * alphax) +
                 MicrofacetUtil.SinPhi(wh) * MicrofacetUtil.SinPhi(wh) / (alphay * alphay)) * tan2Theta
        return 1.0 / (.pi * alphax * alphay * cos4Theta * (1 + e) * (1 + e))
    }
    
    public func Lambda(w: Vector3f) -> Float {
        let absTanTheta = abs(MicrofacetUtil.TanTheta(w))
        if absTanTheta.isInfinite || absTanTheta.isNaN { return 0 }
        
        let alpha = sqrt(MicrofacetUtil.CosPhi(w) * MicrofacetUtil.CosPhi(w) * alphax * alphax +
                         MicrofacetUtil.SinPhi(w) * MicrofacetUtil.SinPhi(w) * alphay * alphay)
        let alpha2Tan2Theta = (alpha * absTanTheta) * (alpha * absTanTheta)
        return (-1 + sqrt(1.0 + alpha2Tan2Theta)) / 2
    }
    
    public func sample_wh(wo: Vector3f, u: (Float, Float)) -> Vector3f {
        // Simple uniform spherical sampling of GGX (visible area sampling can be added later for optimized variance)
        let phi: Float = (2 * .pi) * u.1
        let u0 = u.0
        
        let tanTheta2 = alphax * alphax * u0 / (1.0 - u0)
        let cosTheta = 1.0 / sqrt(1.0 + tanTheta2)
        let sinTheta = sqrt(max(0.0, 1.0 - cosTheta * cosTheta))
        
        let wh = Vector3f(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta)
        if !sameHemisphere(w: wo, wp: wh) { return -wh }
        return wh
    }
    
    private func sameHemisphere(w: Vector3f, wp: Vector3f) -> Bool {
        return w.z * wp.z > 0
    }
}
