import Foundation

public protocol Material: AnyObject {
    var displacement: Texture<Float>? { get set }
    var alphaTexture: Texture<Float>? { get set }
    func computeBSDF(si: inout SurfaceInteraction)
}

public class DeferredNamedMaterial: Material {
    public let name: String
    public let fallback: Material
    public var resolved: Material?
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?

    public init(name: String, fallback: Material) {
        self.name = name
        self.fallback = fallback
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        (resolved ?? fallback).computeBSDF(si: &si)
    }
}

public enum MaterialNormalMapStore {
    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var textures: [ObjectIdentifier: Texture<Spectrumf>] = [:]

        func set(_ texture: Texture<Spectrumf>?, for material: Material) {
            lock.lock()
            defer { lock.unlock() }
            let id = ObjectIdentifier(material)
            if let texture {
                textures[id] = texture
            } else {
                textures.removeValue(forKey: id)
            }
        }

        func texture(for material: Material) -> Texture<Spectrumf>? {
            lock.lock()
            defer { lock.unlock() }
            return textures[ObjectIdentifier(material)]
        }
    }

    private static let store = Store()

    public static func set(_ texture: Texture<Spectrumf>?, for material: Material) {
        store.set(texture, for: material)
    }

    public static func texture(for material: Material) -> Texture<Spectrumf>? {
        store.texture(for: material)
    }
}

public class MatteMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var kd: Texture<Spectrumf> // Diffuse reflectivity
    public let sigma: Texture<Float>  // Roughness

    public init(kd: Texture<Spectrumf>, sigma: Texture<Float>) {
        self.kd = kd
        self.sigma = sigma
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        let r = kd.evaluate(si: si).clamped()
        let sig = min(max(sigma.evaluate(si: si), 0.0), 90.0)
        
        if sig == 0 {
            bsdf.add(LambertianReflection(r: r))
        } else {
            bsdf.add(OrenNayar(r: r, sigma: sig))
        }
        si.bsdf = bsdf
    }
}

public struct LambertianReflection: BxDF {
    public let type: [BxDFType] = [.reflection, .diffuse]
    private let r: Spectrumf

    public init(r: Spectrumf) {
        self.r = r
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        if !sameHemisphere(wo, wi) {
            return Spectrumf(constant: 0)
        }
        // Lambert's cosine law: f = R / pi
        return r * (1.0 / .pi)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        var wi = cosineSampleHemisphere(u)
        if wo.z < 0 {
            wi.z *= -1
        }
        let pdf = self.pdf(wo: wo, wi: wi)
        if pdf == 0 { return nil }
        return (f(wo: wo, wi: wi), wi, pdf)
    }
}

public struct DiffuseTransmissionBxDF: BxDF {
    public let type: [BxDFType] = [.reflection, .transmission, .diffuse]
    private let r: Spectrumf
    private let t: Spectrumf

    public init(r: Spectrumf, t: Spectrumf) {
        self.r = r
        self.t = t
    }

    private func maxComponent(_ s: Spectrumf) -> Float {
        max(s.values[0], max(s.values[1], s.values[2]))
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        let sameHemisphere = wo.z * wi.z > 0.0
        return (sameHemisphere ? r : t) * (1.0 / .pi)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        let pr = maxComponent(r)
        let pt = maxComponent(t)
        let total = pr + pt
        if total <= 0.0 { return nil }

        let reflectionProbability = pr / total
        var localU = u
        var wi: Vector3f
        if u.x < reflectionProbability {
            localU.x = min(max(u.x / max(reflectionProbability, 1e-8), 0.0), 0.999999)
            wi = cosineSampleHemisphere(localU)
            if wo.z < 0.0 { wi.z *= -1.0 }
        } else {
            localU.x = min(max((u.x - reflectionProbability) / max(1.0 - reflectionProbability, 1e-8), 0.0), 0.999999)
            wi = cosineSampleHemisphere(localU)
            if wo.z > 0.0 { wi.z *= -1.0 }
        }

        let pdf = self.pdf(wo: wo, wi: wi)
        if pdf == 0.0 { return nil }
        return (f(wo: wo, wi: wi), wi, pdf)
    }

    public func pdf(wo: Vector3f, wi: Vector3f) -> Float {
        let pr = maxComponent(r)
        let pt = maxComponent(t)
        let total = pr + pt
        if total <= 0.0 { return 0.0 }

        let sameHemisphere = wo.z * wi.z > 0.0
        let probability = sameHemisphere ? pr / total : pt / total
        return probability * abs(wi.z) * (1.0 / .pi)
    }
}

public struct OrenNayar: BxDF {
    public let type: [BxDFType] = [.reflection, .diffuse]
    private let r: Spectrumf
    private let a, b: Float

    public init(r: Spectrumf, sigma: Float) {
        self.r = r
        let sigmaRad = sigma * .pi / 180.0
        let sigma2 = sigmaRad * sigmaRad
        self.a = 1.0 - (sigma2 / (2.0 * (sigma2 + 0.33)))
        self.b = 0.45 * sigma2 / (sigma2 + 0.09)
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        if !sameHemisphere(wo, wi) {
            return Spectrumf(constant: 0)
        }
        let sinThetaI = MicrofacetUtil.SinTheta(wi)
        let sinThetaO = MicrofacetUtil.SinTheta(wo)

        var maxCos: Float = 0
        if sinThetaI > 1e-4 && sinThetaO > 1e-4 {
            let sinPhiI = MicrofacetUtil.SinPhi(wi)
            let cosPhiI = MicrofacetUtil.CosPhi(wi)
            let sinPhiO = MicrofacetUtil.SinPhi(wo)
            let cosPhiO = MicrofacetUtil.CosPhi(wo)
            let dCos = cosPhiI * cosPhiO + sinPhiI * sinPhiO
            maxCos = max(0.0, dCos)
        }

        let sinAlpha: Float
        let tanBeta: Float
        if MicrofacetUtil.AbsCosTheta(wi) > MicrofacetUtil.AbsCosTheta(wo) {
            sinAlpha = sinThetaO
            tanBeta = sinThetaI / MicrofacetUtil.AbsCosTheta(wi)
        } else {
            sinAlpha = sinThetaI
            tanBeta = sinThetaO / MicrofacetUtil.AbsCosTheta(wo)
        }

        return r * (1.0 / .pi) * (a + b * maxCos * sinAlpha * tanBeta)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        var wi = cosineSampleHemisphere(u)
        if wo.z < 0 {
            wi.z *= -1
        }
        let pdf = self.pdf(wo: wo, wi: wi)
        if pdf == 0 { return nil }
        return (f(wo: wo, wi: wi), wi, pdf)
    }
}

public class MirrorMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var kr: Texture<Spectrumf> // Specular reflectivity

    public init(kr: Texture<Spectrumf>) {
        self.kr = kr
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        let r = kr.evaluate(si: si)
        bsdf.add(SpecularReflection(r: r))
        si.bsdf = bsdf
    }
}

public struct SpecularReflection: BxDF {
    public let type: [BxDFType] = [.reflection, .specular]
    private let r: Spectrumf

    public init(r: Spectrumf) {
        self.r = r
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        // Dirac delta distribution: 0 except at reflection direction
        return Spectrumf(constant: 0)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        // Perfect specular reflection
        let wi = Vector3f(-wo.x, -wo.y, wo.z)
        let pdf: Float = 1.0
        let f = r / abs(wi.z)
        return (f, wi, pdf)
    }
}

public class PlasticMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var kd: Texture<Spectrumf> // Diffuse reflectivity
    public var ks: Texture<Spectrumf> // Specular reflectivity
    public let roughness: Texture<Float> // Roughness
    public let remapRoughness: Bool

    public init(kd: Texture<Spectrumf>, ks: Texture<Spectrumf>, roughness: Texture<Float>, remapRoughness: Bool = true) {
        self.kd = kd
        self.ks = ks
        self.roughness = roughness
        self.remapRoughness = remapRoughness
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        // Add diffuse base
        let r = kd.evaluate(si: si)
        if !r.isBlack() {
            bsdf.add(LambertianReflection(r: r))
        }
        // Specular coat evaluation is handled in the GPU shader explicitly for performance
        // (we just map this class to type 4 in WavefrontIntegrator).
        si.bsdf = bsdf
    }
}

public struct ScaledBxDF: BxDF {
    public let type: [BxDFType]
    private let bxdf: BxDF
    private let scale: Spectrumf

    public init(bxdf: BxDF, scale: Spectrumf) {
        self.bxdf = bxdf
        self.scale = scale
        self.type = bxdf.type
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        return scale * bxdf.f(wo: wo, wi: wi)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        if let sample = bxdf.sample_f(wo: wo, u: u) {
            return (scale * sample.f, sample.wi, sample.pdf)
        }
        return nil
    }
}

public class SubsurfaceMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var reflectance: Texture<Spectrumf>
    public let mfp: Texture<Spectrumf>
    public let eta: Texture<Float>
    public let uRoughness: Texture<Float>
    public let vRoughness: Texture<Float>
    public let remapRoughness: Bool
    public let scale: Float

    public init(reflectance: Texture<Spectrumf>, mfp: Texture<Spectrumf>, eta: Texture<Float>,
                uRoughness: Texture<Float>, vRoughness: Texture<Float>,
                remapRoughness: Bool, scale: Float) {
        self.reflectance = reflectance
        self.mfp = mfp
        self.eta = eta
        self.uRoughness = uRoughness
        self.vRoughness = vRoughness
        self.remapRoughness = remapRoughness
        self.scale = scale
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        let r = reflectance.evaluate(si: si)
        bsdf.add(LambertianReflection(r: r))
        si.bsdf = bsdf
    }
}

public class DiffuseTransmissionMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var reflectance: Texture<Spectrumf>
    public var transmittance: Texture<Spectrumf>
    public let scale: Texture<Float>

    public init(reflectance: Texture<Spectrumf>, transmittance: Texture<Spectrumf>, scale: Texture<Float>) {
        self.reflectance = reflectance
        self.transmittance = transmittance
        self.scale = scale
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        let s = scale.evaluate(si: si)
        let r = (reflectance.evaluate(si: si) * s).clamped()
        let t = (transmittance.evaluate(si: si) * s).clamped()
        bsdf.add(DiffuseTransmissionBxDF(r: r, t: t))
        si.bsdf = bsdf
    }
}

public class MeasuredMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public let filename: String
    public let brdfData: BSDFData

    public init(filename: String, brdfData: BSDFData) {
        self.filename = filename
        self.brdfData = brdfData
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        // GPU-only material; CPU path falls back to grey Lambertian
        let bsdf = BSDF(si: si)
        bsdf.add(LambertianReflection(r: Spectrumf(constant: 0.5)))
        si.bsdf = bsdf
    }
}

public class MixMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public let m1: Material
    public let m2: Material
    public let amount: Texture<Float>

    public init(m1: Material, m2: Material, amount: Texture<Float>) {
        self.m1 = m1
        self.m2 = m2
        self.amount = amount
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let amt = min(max(amount.evaluate(si: si), 0.0), 1.0)
        
        var si1 = si
        var si2 = si
        
        m1.computeBSDF(si: &si1)
        m2.computeBSDF(si: &si2)
        
        let bsdf1 = si1.bsdf
        let bsdf2 = si2.bsdf
        
        let mixedBSDF = BSDF(si: si)
        
        if let bsdf1 = bsdf1 {
            let s1 = Spectrumf(constant: 1.0 - amt)
            if !s1.isBlack() {
                for bxdf in bsdf1.bxdfs {
                    mixedBSDF.add(ScaledBxDF(bxdf: bxdf, scale: s1))
                }
            }
        }
        
        if let bsdf2 = bsdf2 {
            let s2 = Spectrumf(constant: amt)
            if !s2.isBlack() {
                for bxdf in bsdf2.bxdfs {
                    mixedBSDF.add(ScaledBxDF(bxdf: bxdf, scale: s2))
                }
            }
        }
        
        si.bsdf = mixedBSDF
    }
}
