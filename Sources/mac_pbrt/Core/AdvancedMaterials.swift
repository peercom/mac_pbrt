import Foundation
import simd

/// PBRT Metal Material evaluating physical conductor reflectance using a GGX Microfacet Distribution
public class MetalMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var eta: Texture<Spectrumf>
    public var k: Texture<Spectrumf>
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
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var kr: Texture<Spectrumf>
    public var kt: Texture<Spectrumf>
    public let uRoughness: Texture<Float>
    public let vRoughness: Texture<Float>
    public let index: Texture<Float>
    public let etaSpectrum: Texture<Spectrumf>?
    public let remapRoughness: Bool

    public init(kr: Texture<Spectrumf>, kt: Texture<Spectrumf>,
                uRoughness: Texture<Float>, vRoughness: Texture<Float>,
                index: Texture<Float>, etaSpectrum: Texture<Spectrumf>? = nil, remapRoughness: Bool) {
        self.kr = kr
        self.kt = kt
        self.uRoughness = uRoughness
        self.vRoughness = vRoughness
        self.index = index
        self.etaSpectrum = etaSpectrum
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
        if !R.isBlack() && !T.isBlack() {
            bsdf.add(DielectricBxDF(eta: eta, distrib: distrib, r: R, t: T))
        } else {
            if !R.isBlack() {
                if distrib.effectivelySmooth {
                    bsdf.add(SpecularReflection(r: R))
                } else {
                    let fr = FresnelDielectric(etaI: 1.0, etaT: eta)
                    bsdf.add(MicrofacetReflection(r: R, distribution: distrib, fresnel: fr))
                }
            }
            if !T.isBlack() {
                bsdf.add(SpecularTransmission(t: T, etaA: 1.0, etaB: eta))
            }
        }
        
        si.bsdf = bsdf
    }
}

/// PBRT-style thin dielectric (sheet) interface.
public class ThinDielectricMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    /// `eta` given as a spectrum (inline, named or from a file); nil for a float.
    public var etaSpectrum: Texture<Spectrumf>?
    public let index: Texture<Float>

    public init(index: Texture<Float>) {
        self.index = index
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let eta = index.evaluate(si: si)
        let bsdf = BSDF(si: si, eta: eta)
        // CPU path keeps behavior simple; GPU path has dedicated thin-dielectric sampling.
        let F = MathFresnel.frDielectric(cosThetaI: 1.0, etaI: 1.0, etaT: eta)
        bsdf.add(SpecularReflection(r: Spectrumf(constant: F)))
        bsdf.add(SpecularTransmission(t: Spectrumf(constant: max(0.0, 1.0 - F)), etaA: 1.0, etaB: 1.0))
        si.bsdf = bsdf
    }
}

// MARK: - CoatedDiffuseMaterial

public class CoatedDiffuseMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    /// `eta` given as a spectrum (inline, named or from a file); nil for a float.
    public var etaSpectrum: Texture<Spectrumf>?
    public var reflectance: Texture<Spectrumf>
    public let uRoughness: Texture<Float>
    public let vRoughness: Texture<Float>
    public let thickness: Texture<Float>
    public let eta: Texture<Float>
    public var albedo: Texture<Spectrumf>
    public let g: Texture<Float>
    public let maxDepth: Int
    public let nSamples: Int
    public let remapRoughness: Bool

    public init(reflectance: Texture<Spectrumf>, uRoughness: Texture<Float>, vRoughness: Texture<Float>, thickness: Texture<Float>, eta: Texture<Float>, albedo: Texture<Spectrumf>, g: Texture<Float>, maxDepth: Int, nSamples: Int, remapRoughness: Bool) {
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
        let bottom = LambertianReflection(r: reflectance.evaluate(si: si).clamped())
        
        let t = thickness.evaluate(si: si)
        let a = albedo.evaluate(si: si).clamped()
        
        let gg = min(max(g.evaluate(si: si), -1.0), 1.0)
        let layered = LayeredBxDF(top: top, bottom: bottom, thickness: t, albedo: a, g: gg, maxDepth: maxDepth, nSamples: nSamples)
        
        bsdf.add(layered)
        si.bsdf = bsdf
    }
}

// MARK: - CoatedConductorMaterial

public class CoatedConductorMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    /// `interface.eta` given as a spectrum (inline, named or from a file); nil for a float.
    public var interfaceEtaSpectrum: Texture<Spectrumf>?
    public var conductorEta: Texture<Spectrumf>
    public var conductorK: Texture<Spectrumf>
    public let conductorURoughness: Texture<Float>
    public let conductorVRoughness: Texture<Float>
    public let interfaceURoughness: Texture<Float>
    public let interfaceVRoughness: Texture<Float>
    public let thickness: Texture<Float>
    public let interfaceEta: Texture<Float>
    public var albedo: Texture<Spectrumf>
    public let g: Texture<Float>
    public let maxDepth: Int
    public let nSamples: Int
    public let remapRoughness: Bool

    public init(conductorEta: Texture<Spectrumf>, conductorK: Texture<Spectrumf>,
                conductorURoughness: Texture<Float>, conductorVRoughness: Texture<Float>,
                interfaceURoughness: Texture<Float>, interfaceVRoughness: Texture<Float>,
                thickness: Texture<Float>, interfaceEta: Texture<Float>,
                albedo: Texture<Spectrumf>, g: Texture<Float>,
                maxDepth: Int, nSamples: Int, remapRoughness: Bool) {
        self.conductorEta = conductorEta
        self.conductorK = conductorK
        self.conductorURoughness = conductorURoughness
        self.conductorVRoughness = conductorVRoughness
        self.interfaceURoughness = interfaceURoughness
        self.interfaceVRoughness = interfaceVRoughness
        self.thickness = thickness
        self.interfaceEta = interfaceEta
        self.albedo = albedo
        self.g = g
        self.maxDepth = maxDepth
        self.nSamples = nSamples
        self.remapRoughness = remapRoughness
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let e = interfaceEta.evaluate(si: si)
        let bsdf = BSDF(si: si, eta: e)

        var iur = interfaceURoughness.evaluate(si: si)
        var ivr = interfaceVRoughness.evaluate(si: si)
        if remapRoughness {
            iur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: iur)
            ivr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ivr)
        }
        let topDistrib = TrowbridgeReitzDistribution(alphax: iur, alphay: ivr)
        let top = DielectricBxDF(eta: e, distrib: topDistrib)

        var cur = conductorURoughness.evaluate(si: si)
        var cvr = conductorVRoughness.evaluate(si: si)
        if remapRoughness {
            cur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: cur)
            cvr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: cvr)
        }
        let bottomDistrib = TrowbridgeReitzDistribution(alphax: cur, alphay: cvr)
        let etaVal = conductorEta.evaluate(si: si)
        let kVal = conductorK.evaluate(si: si)
        let fr = FresnelConductor(etaI: Spectrumf(constant: 1), etaT: etaVal, k: kVal)
        let bottom = MicrofacetReflection(r: Spectrumf(constant: 1), distribution: bottomDistrib, fresnel: fr)

        let t = thickness.evaluate(si: si)
        let a = albedo.evaluate(si: si).clamped()
        let gg = min(max(g.evaluate(si: si), -1.0), 1.0)
        let layered = LayeredBxDF(top: top, bottom: bottom, thickness: t, albedo: a, g: gg, maxDepth: maxDepth, nSamples: nSamples)

        bsdf.add(layered)
        si.bsdf = bsdf
    }
}

// MARK: - HairMaterial

public class HairMaterial: Material {
    public var displacement: Texture<Float>?
    public var alphaTexture: Texture<Float>?
    public var sigmaA: Texture<Spectrumf>?
    public var color: Texture<Spectrumf>?
    public let eumelanin: Texture<Float>?
    public let pheomelanin: Texture<Float>?
    public let eta: Texture<Float>
    public let betaM: Texture<Float>
    public let betaN: Texture<Float>
    public let alpha: Texture<Float>

    public init(sigmaA: Texture<Spectrumf>?, color: Texture<Spectrumf>?, eumelanin: Texture<Float>?, pheomelanin: Texture<Float>?, eta: Texture<Float>, betaM: Texture<Float>, betaN: Texture<Float>, alpha: Texture<Float>) {
        self.sigmaA = sigmaA
        self.color = color
        self.eumelanin = eumelanin
        self.pheomelanin = pheomelanin
        self.eta = eta
        self.betaM = betaM
        self.betaN = betaN
        self.alpha = alpha
    }

    public static func sigmaAFromConcentration(ce: Float, cp: Float) -> Spectrumf {
        let eumelaninSigmaA = Spectrumf(values: [0.419, 0.697, 1.37, 1.0])
        let pheomelaninSigmaA = Spectrumf(values: [0.187, 0.4, 1.05, 1.0])
        return (eumelaninSigmaA * ce) + (pheomelaninSigmaA * cp)
    }

    public static func sigmaAFromReflectance(c: Spectrumf, betaN: Float) -> Spectrumf {
        let bn = min(max(betaN, 1e-2), 1.0)
        let denom = 5.969
            - 0.215 * bn
            + 2.532 * bn * bn
            - 10.73 * bn * bn * bn
            + 5.574 * bn * bn * bn * bn
            + 0.245 * bn * bn * bn * bn * bn
        return Spectrumf(values: [
            pow(log(max(c.values[0], 1e-5)) / denom, 2),
            pow(log(max(c.values[1], 1e-5)) / denom, 2),
            pow(log(max(c.values[2], 1e-5)) / denom, 2),
            1.0
        ])
    }
    
    public func getSigmaA(si: SurfaceInteraction) -> simd_float3 {
        // Defaults fallbacks handling based on pbrt-v4
        let bn = max(1e-2, min(1.0, betaN.evaluate(si: si)))
        
        if let sA = sigmaA {
            let val = sA.evaluate(si: si)
            return simd_float3(max(0, val.values[0]), max(0, val.values[1]), max(0, val.values[2]))
        } else if let c = color {
            var col = c.evaluate(si: si)
            col.values[0] = max(0, min(1, col.values[0]))
            col.values[1] = max(0, min(1, col.values[1]))
            col.values[2] = max(0, min(1, col.values[2]))
            let sigA = HairMaterial.sigmaAFromReflectance(c: col, betaN: bn)
            return sigA.toSIMD3()
        } else {
            let ce = max(0, eumelanin?.evaluate(si: si) ?? 0.0)
            let cp = max(0, pheomelanin?.evaluate(si: si) ?? 0.0)
            let sigA = HairMaterial.sigmaAFromConcentration(ce: ce, cp: cp)
            return sigA.toSIMD3()
        }
    }

    public func computeBSDF(si: inout SurfaceInteraction) {
        let e = eta.evaluate(si: si)
        let bsdf = BSDF(si: si, eta: e)
        let sigA = getSigmaA(si: si)
        let reflectance = Spectrumf(values: [
            exp(-2.0 * sigA.x),
            exp(-2.0 * sigA.y),
            exp(-2.0 * sigA.z),
            1.0
        ]).clamped()
        bsdf.add(LambertianReflection(r: reflectance))
        si.bsdf = bsdf
    }
}
