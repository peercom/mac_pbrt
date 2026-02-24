import Foundation

/// PBRT Metal Material evaluating physical conductor reflectance using a GGX Microfacet Distribution
public class MetalMaterial: Material {
    public let eta: Texture<Spectrumf>
    public let k: Texture<Spectrumf>
    public let uRoughness: Texture<Float>
    public let vRoughness: Texture<Float>
    public let remapRoughness: Bool

    public init(eta: Texture<Spectrumf>, k: Texture<Spectrumf>,
                uRoughness: Texture<Float>, vRoughness: Texture<Float>,
                remapRoughness: Bool) {
        self.eta = eta
        self.k = k
        self.uRoughness = uRoughness
        self.vRoughness = vRoughness
        self.remapRoughness = remapRoughness
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let bsdf = BSDF(si: si)
        
        var ur = uRoughness.evaluate(si: si)
        var vr = vRoughness.evaluate(si: si)
        if remapRoughness {
            ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
            vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
        }
        
        let etaVal = eta.evaluate(si: si)
        let kVal = k.evaluate(si: si)
        
        let fr = FresnelConductor(etaI: Spectrumf(constant: 1), etaT: etaVal, k: kVal)
        let distrib = TrowbridgeReitzDistribution(alphax: ur, alphay: vr)
        
        bsdf.add(MicrofacetReflection(r: Spectrumf(constant: 1), distribution: distrib, fresnel: fr))
        si.bsdf = bsdf
    }
}

/// Physically-based Glass material simulating specular or microfacet dielectric refraction
public class GlassMaterial: Material {
    public let kr: Texture<Spectrumf>
    public let kt: Texture<Spectrumf>
    public let uRoughness: Texture<Float>
    public let vRoughness: Texture<Float>
    public let index: Texture<Float>
    public let remapRoughness: Bool

    public init(kr: Texture<Spectrumf>, kt: Texture<Spectrumf>,
                uRoughness: Texture<Float>, vRoughness: Texture<Float>,
                index: Texture<Float>, remapRoughness: Bool) {
        self.kr = kr
        self.kt = kt
        self.uRoughness = uRoughness
        self.vRoughness = vRoughness
        self.index = index
        self.remapRoughness = remapRoughness
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let eta = index.evaluate(si: si)
        let bsdf = BSDF(si: si, eta: eta)
        
        let R = kr.evaluate(si: si)
        let T = kt.evaluate(si: si)
        
        if R.isBlack() && T.isBlack() {
            si.bsdf = bsdf
            return
        }
        
        var ur = uRoughness.evaluate(si: si)
        var vr = vRoughness.evaluate(si: si)
        if remapRoughness {
            ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
            vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
        }
        
        let distrib = TrowbridgeReitzDistribution(alphax: ur, alphay: vr)
        
        if distrib.effectivelySmooth {
            if !R.isBlack() {
                bsdf.add(SpecularReflection(r: R)) // We still need to pass Fresnel for spec reflection
            }
            if !T.isBlack() {
                bsdf.add(SpecularTransmission(t: T, etaA: 1.0, etaB: eta))
            }
        } else {
            // Rough Glass (requires MicrofacetTransmission implementation which is complex)
            // For now, mapping rough glass to fallback transmission
            if !R.isBlack() {
                let fr = FresnelDielectric(etaI: 1.0, etaT: eta)
                bsdf.add(MicrofacetReflection(r: R, distribution: distrib, fresnel: fr))
            }
            if !T.isBlack() {
                bsdf.add(SpecularTransmission(t: T, etaA: 1.0, etaB: eta))
            }
        }
        
        si.bsdf = bsdf
    }
}

// MARK: - CoatedDiffuseMaterial

public class CoatedDiffuseMaterial: Material {
    public let reflectance: Texture<Spectrumf>
    public let uRoughness: Texture<Float>
    public let vRoughness: Texture<Float>
    public let thickness: Texture<Float>
    public let eta: Texture<Float>
    public let albedo: Texture<Spectrumf>
    public let g: Float
    public let maxDepth: Int
    public let nSamples: Int
    public let remapRoughness: Bool

    public init(reflectance: Texture<Spectrumf>, uRoughness: Texture<Float>, vRoughness: Texture<Float>, thickness: Texture<Float>, eta: Texture<Float>, albedo: Texture<Spectrumf>, g: Float, maxDepth: Int, nSamples: Int, remapRoughness: Bool) {
        self.reflectance = reflectance
        self.uRoughness = uRoughness
        self.vRoughness = vRoughness
        self.thickness = thickness
        self.eta = eta
        self.albedo = albedo
        self.g = g
        self.maxDepth = maxDepth
        self.nSamples = nSamples
        self.remapRoughness = remapRoughness
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let e = eta.evaluate(si: si)
        let bsdf = BSDF(si: si, eta: e)
        
        var ur = uRoughness.evaluate(si: si)
        var vr = vRoughness.evaluate(si: si)
        if remapRoughness {
            ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
            vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
        }
        let distrib = TrowbridgeReitzDistribution(alphax: ur, alphay: vr)
        
        let top = DielectricBxDF(eta: e, distrib: distrib)
        let bottom = LambertianReflection(r: reflectance.evaluate(si: si))
        
        let t = thickness.evaluate(si: si)
        let a = albedo.evaluate(si: si)
        
        let layered = LayeredBxDF(top: top, bottom: bottom, thickness: t, albedo: a, g: g, maxDepth: maxDepth, nSamples: nSamples)
        
        bsdf.add(layered)
        si.bsdf = bsdf
    }
}
