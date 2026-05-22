import Foundation

public enum BxDFType: Int {
    case reflection = 1
    case transmission = 2
    case diffuse = 3
    case glossy = 4
    case specular = 5
}

// MARK: - Local Shading Coordinate Math

public func cosTheta(_ w: Vector3f) -> Float { return w.z }
public func cos2Theta(_ w: Vector3f) -> Float { return w.z * w.z }
public func absCosTheta(_ w: Vector3f) -> Float { return abs(w.z) }
public func sin2Theta(_ w: Vector3f) -> Float { return max(0.0, 1.0 - cos2Theta(w)) }
public func sinTheta(_ w: Vector3f) -> Float { return sqrt(sin2Theta(w)) }
public func tanTheta(_ w: Vector3f) -> Float { return sinTheta(w) / cosTheta(w) }
public func tan2Theta(_ w: Vector3f) -> Float { return sin2Theta(w) / cos2Theta(w) }
public func cosPhi(_ w: Vector3f) -> Float { let st = sinTheta(w); return st == 0 ? 1 : min(max(w.x / st, -1.0), 1.0) }
public func sinPhi(_ w: Vector3f) -> Float { let st = sinTheta(w); return st == 0 ? 0 : min(max(w.y / st, -1.0), 1.0) }
public func cos2Phi(_ w: Vector3f) -> Float { let cp = cosPhi(w); return cp * cp }
public func sin2Phi(_ w: Vector3f) -> Float { let sp = sinPhi(w); return sp * sp }
public func sameHemisphere(_ w: Vector3f, _ wp: Vector3f) -> Bool { w.z * wp.z > 0 }

public func cosineSampleHemisphere(_ u: (x: Float, y: Float)) -> Vector3f {
    let r = sqrt(max(0, u.x))
    let theta = 2.0 * Float.pi * u.y
    let x = r * cos(theta)
    let y = r * sin(theta)
    let z = sqrt(max(0, 1.0 - x * x - y * y))
    return Vector3f(x, y, z)
}

public protocol BxDF {
    var type: [BxDFType] { get }
    func f(wo: Vector3f, wi: Vector3f) -> Spectrumf
    func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)?
    func pdf(wo: Vector3f, wi: Vector3f) -> Float
}

public extension BxDF {
    func pdf(wo: Vector3f, wi: Vector3f) -> Float {
        let sameHemi = wo.z * wi.z > 0
        return sameHemi ? abs(wi.z) * (1.0 / .pi) : 0.0
    }
}

public class BSDF {
    public let eta: Float
    public let ns: Normal3f
    public let ng: Normal3f
    public let ss, ts: Vector3f
    public private(set) var bxdfs: [BxDF] = []

    public init(si: SurfaceInteraction, eta: Float = 1.0) {
        self.eta = eta
        self.ns = si.base.n
        self.ng = si.base.n // simplify for now
        self.ss = si.dpdu.normalized()
        self.ts = ns.toVector().cross(ss)
    }

    public func add(_ bxdf: BxDF) {
        bxdfs.append(bxdf)
    }

    public func f(woW: Vector3f, wiW: Vector3f) -> Spectrumf {
        let wo = worldToLocal(woW)
        let wi = worldToLocal(wiW)
        var f = Spectrumf(constant: 0)
        for bxdf in bxdfs {
            f = f + bxdf.f(wo: wo, wi: wi)
        }
        return f
    }

    public func pdf(woW: Vector3f, wiW: Vector3f, type: BxDFType? = nil) -> Float {
        let matchingBxDFs = matchingBxDFs(type: type)
        guard !matchingBxDFs.isEmpty else { return 0 }

        let wo = worldToLocal(woW)
        let wi = worldToLocal(wiW)
        var pdf: Float = 0
        for bxdf in matchingBxDFs {
            pdf += bxdf.pdf(wo: wo, wi: wi)
        }
        return pdf / Float(matchingBxDFs.count)
    }

    public func sample_f(woW: Vector3f, u: (x: Float, y: Float), type: BxDFType? = nil) -> (f: Spectrumf, wiW: Vector3f, pdf: Float, sampledType: [BxDFType])? {
        let matchingBxDFs = matchingBxDFs(type: type)
        guard !matchingBxDFs.isEmpty else { return nil }
        
        let index = Int(min(u.x * Float(matchingBxDFs.count), Float(matchingBxDFs.count - 1)))
        let chosen = matchingBxDFs[index]
        let remappedU = (
            x: min(max(u.x * Float(matchingBxDFs.count) - Float(index), 0), 0.999999),
            y: u.y
        )
        
        let wo = worldToLocal(woW)
        guard let sample = chosen.sample_f(wo: wo, u: remappedU) else { return nil }
        if sample.pdf == 0 || sample.f.isBlack() { return nil }
        
        let wiW = localToWorld(sample.wi).normalized()
        if chosen.type.contains(.specular) {
            return (f: sample.f, wiW: wiW, pdf: sample.pdf, sampledType: chosen.type)
        }

        let pdf = self.pdf(woW: woW, wiW: wiW, type: type)
        if pdf == 0 { return nil }
        return (f: f(woW: woW, wiW: wiW), wiW: wiW, pdf: pdf, sampledType: chosen.type)
    }

    public func worldToLocal(_ v: Vector3f) -> Vector3f {
        Vector3f(v.dot(ss), v.dot(ts), v.dot(ns.toVector()))
    }

    public func localToWorld(_ v: Vector3f) -> Vector3f {
        Vector3f(ss.x * v.x + ts.x * v.y + ns.x * v.z,
                ss.y * v.x + ts.y * v.y + ns.y * v.z,
                ss.z * v.x + ts.z * v.y + ns.z * v.z)
    }

    private func matchingBxDFs(type: BxDFType?) -> [BxDF] {
        guard let type else { return bxdfs }
        return bxdfs.filter { $0.type.contains(type) }
    }
}

// Add Normal to Vector helper if not present
extension Normal3f {
    func toVector() -> Vector3f {
        Vector3f(x, y, z)
    }
}

// MARK: - Phase Functions

public struct PhaseFunctionSample {
    public let p: Float
    public let wi: Vector3f
    public let pdf: Float
}

public struct HGPhaseFunction {
    public let g: Float

    public init(g: Float) {
        self.g = g
    }

    public func p(wo: Vector3f, wi: Vector3f) -> Float {
        return HGPhaseFunction.HenyeyGreenstein(cosTheta: wo.dot(wi), g: g)
    }

    public func sample_p(wo: Vector3f, u: (x: Float, y: Float)) -> PhaseFunctionSample? {
        var pdf: Float = 0.0
        let wi = HGPhaseFunction.SampleHenyeyGreenstein(wo: wo, g: g, u: u, pdf: &pdf)
        return PhaseFunctionSample(p: pdf, wi: wi, pdf: pdf)
    }

    public func pdf(wo: Vector3f, wi: Vector3f) -> Float {
        return p(wo: wo, wi: wi)
    }

    public static func HenyeyGreenstein(cosTheta: Float, g: Float) -> Float {
        let clampedG = min(max(g, -0.99), 0.99)
        let denom = 1.0 + clampedG * clampedG + 2.0 * clampedG * cosTheta
        return (1.0 / (4.0 * .pi)) * (1.0 - clampedG * clampedG) / (denom * sqrt(max(0.0, denom)))
    }

    public static func SampleHenyeyGreenstein(wo: Vector3f, g: Float, u: (x: Float, y: Float), pdf: inout Float) -> Vector3f {
        let clampedG = min(max(g, -0.99), 0.99)

        let cosTheta: Float
        if abs(clampedG) < 1e-3 {
            cosTheta = 1.0 - 2.0 * u.x
        } else {
            let sqrG = clampedG * clampedG
            let term = (1.0 - sqrG) / (1.0 + clampedG - 2.0 * clampedG * u.x)
            cosTheta = -1.0 / (2.0 * clampedG) * (1.0 + sqrG - term * term)
        }

        let sinTheta = sqrt(max(0.0, 1.0 - cosTheta * cosTheta))
        let phi = 2.0 * .pi * u.y
        
        let z = wo
        let x: Vector3f
        if abs(z.x) > abs(z.y) {
            let invLen = 1.0 / sqrt(z.x * z.x + z.z * z.z)
            x = Vector3f(-z.z * invLen, 0.0, z.x * invLen)
        } else {
            let invLen = 1.0 / sqrt(z.y * z.y + z.z * z.z)
            x = Vector3f(0.0, z.z * invLen, -z.y * invLen)
        }
        let y = z.cross(x)
        
        let wiLocal = Vector3f(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta)
        let wi = x * wiLocal.x + y * wiLocal.y + z * wiLocal.z

        pdf = HenyeyGreenstein(cosTheta: cosTheta, g: clampedG)
        return wi
    }
}
