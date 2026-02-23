import Foundation

public protocol Material: AnyObject {
    func computeBSDF(si: inout SurfaceInteraction)
}

public class MatteMaterial: Material {
    public let kd: Texture<Spectrumf> // Diffuse reflectivity

    public init(kd: Texture<Spectrumf>) {
        self.kd = kd
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        let r = kd.evaluate(si: si)
        bsdf.add(LambertianReflection(r: r))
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
        // Lambert's cosine law: f = R / pi
        return r * (1.0 / .pi)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        // Uniform hemisphere sampling placeholder (returning nil disables diffuse path tracing for now)
        return nil
    }
}

public class MirrorMaterial: Material {
    public let kr: Texture<Spectrumf> // Specular reflectivity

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
    public let kd: Texture<Spectrumf> // Diffuse reflectivity
    public let ks: Texture<Spectrumf> // Specular reflectivity
    public let roughness: Texture<Float> // Roughness

    public init(kd: Texture<Spectrumf>, ks: Texture<Spectrumf>, roughness: Texture<Float>) {
        self.kd = kd
        self.ks = ks
        self.roughness = roughness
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

