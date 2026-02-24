import Foundation

public enum BxDFType: Int {
    case reflection = 1
    case transmission = 2
    case diffuse = 3
    case glossy = 4
    case specular = 5
}

public protocol BxDF {
    var type: [BxDFType] { get }
    func f(wo: Vector3f, wi: Vector3f) -> Spectrumf
    func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)?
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

    public func sample_f(woW: Vector3f, u: (x: Float, y: Float), type: BxDFType? = nil) -> (f: Spectrumf, wiW: Vector3f, pdf: Float, sampledType: [BxDFType])? {
        let matchingBxDFs = bxdfs.filter { type == nil || $0.type.contains(type!) }
        guard !matchingBxDFs.isEmpty else { return nil }
        
        let index = Int(min(u.x * Float(matchingBxDFs.count), Float(matchingBxDFs.count - 1)))
        let chosen = matchingBxDFs[index]
        
        let wo = worldToLocal(woW)
        guard let sample = chosen.sample_f(wo: wo, u: u) else { return nil }
        if sample.pdf == 0 || sample.f.isBlack() { return nil }
        
        let wiW = localToWorld(sample.wi).normalized()
        return (f: sample.f, wiW: wiW, pdf: sample.pdf, sampledType: chosen.type)
    }

    public func worldToLocal(_ v: Vector3f) -> Vector3f {
        Vector3f(v.dot(ss), v.dot(ts), v.dot(ns.toVector()))
    }

    public func localToWorld(_ v: Vector3f) -> Vector3f {
        Vector3f(ss.x * v.x + ts.x * v.y + ns.x * v.z,
                ss.y * v.x + ts.y * v.y + ns.y * v.z,
                ss.z * v.x + ts.z * v.y + ns.z * v.z)
    }
}

// Add Normal to Vector helper if not present
extension Normal3f {
    func toVector() -> Vector3f {
        Vector3f(x, y, z)
    }
}
