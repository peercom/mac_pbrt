import Foundation

/// Microfacet Reflection BSDF
/// Evaluates: f(w_o, w_i) = D(w_h) * G(w_o, w_i) * F(w_o) / (4 * cos(theta_o) * cos(theta_i))
public struct MicrofacetReflection: BxDF {
    public var type: [BxDFType] {
        distribution.effectivelySmooth ? [.reflection, .specular] : [.reflection, .glossy]
    }
    private let r: Spectrumf
    private let distribution: MicrofacetDistribution
    private let fresnel: Fresnel

    public init(r: Spectrumf, distribution: MicrofacetDistribution, fresnel: Fresnel) {
        self.r = r
        self.distribution = distribution
        self.fresnel = fresnel
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        if !sameHemisphere(wo, wi) {
            return Spectrumf(constant: 0)
        }
        if distribution.effectivelySmooth {
            return Spectrumf(constant: 0)
        }
        let cosThetaO = MicrofacetUtil.AbsCosTheta(wo)
        let cosThetaI = MicrofacetUtil.AbsCosTheta(wi)
        if cosThetaI == 0 || cosThetaO == 0 { return Spectrumf(constant: 0) }

        var wh = wo + wi
        if wh.lengthSquared == 0 { return Spectrumf(constant: 0) }
        wh = wh.normalized()

        let F = fresnel.evaluate(cosThetaI: abs(wo.dot(wh)))
        let D = distribution.D(wh: wh)
        let G = distribution.G(wo: wo, wi: wi)

        return r * F * (D * G / (4.0 * cosThetaI * cosThetaO))
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        if wo.z == 0 { return nil }
        if distribution.effectivelySmooth {
            let wi = Vector3f(-wo.x, -wo.y, wo.z)
            let absCos = MicrofacetUtil.AbsCosTheta(wi)
            if absCos == 0 { return nil }
            let fVal = r * fresnel.evaluate(cosThetaI: absCos) / absCos
            return (fVal, wi, 1.0)
        }

        let wh = distribution.sample_wh(wo: wo, u: u)
        let wi = Vector3f(
            -wo.x + 2.0 * wo.dot(wh) * wh.x,
            -wo.y + 2.0 * wo.dot(wh) * wh.y,
            -wo.z + 2.0 * wo.dot(wh) * wh.z
        ).normalized()

        if wo.z * wi.z <= 0 { return nil } // Must be in same hemisphere for reflection

        let pdf = distribution.pdf(wo: wo, wh: wh) / (4.0 * abs(wo.dot(wh)))
        if pdf <= 0.0 || pdf.isNaN { return nil }

        let fVal = f(wo: wo, wi: wi)
        return (fVal, wi, pdf)
    }

    public func pdf(wo: Vector3f, wi: Vector3f) -> Float {
        if distribution.effectivelySmooth || !sameHemisphere(wo, wi) {
            return 0.0
        }

        var wh = wo + wi
        if wh.lengthSquared == 0 {
            return 0.0
        }
        wh = wh.normalized()

        let denom = 4.0 * abs(wo.dot(wh))
        if denom == 0 {
            return 0.0
        }
        return distribution.pdf(wo: wo, wh: wh) / denom
    }
}

/// Perfect Specular Transmission (Glass) fallback
/// Evaluates physical Snell's Law refraction for optically smooth dielectric surfaces.
public struct SpecularTransmission: BxDF {
    public let type: [BxDFType] = [.transmission, .specular]
    private let t: Spectrumf
    private let etaA: Float // Index of refraction above (usually 1.0 for Air)
    private let etaB: Float // Index of refraction below (e.g. 1.5 for Glass)
    private let fresnel: FresnelDielectric

    public init(t: Spectrumf, etaA: Float, etaB: Float) {
        self.t = t
        self.etaA = etaA
        self.etaB = etaB
        self.fresnel = FresnelDielectric(etaI: etaA, etaT: etaB)
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        return Spectrumf(constant: 0)
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        guard let refraction = refract(wo: wo, n: Normal3f(0, 0, 1), eta: etaB / etaA) else {
            return nil // Total Internal Reflection
        }
        let wi = refraction.wi

        let pdf: Float = 1.0
        let F = fresnel.evaluate(cosThetaI: wo.z).values[0]
        let ft = t * (1.0 - F) / (refraction.etap * refraction.etap)
        
        // Account for radiance scaling during solid angle compression across boundaries
        return (ft / abs(wi.z), wi, pdf)
    }
    
    private func refract(wo: Vector3f, n normal: Normal3f, eta: Float) -> (wi: Vector3f, etap: Float)? {
        var eta = eta
        var n = normal.toVector()
        var cosThetaI = wo.dot(n)
        if cosThetaI < 0 {
            eta = 1.0 / eta
            cosThetaI = -cosThetaI
            n = -n
        }
        let sin2ThetaI = max(0.0, 1.0 - cosThetaI * cosThetaI)
        let sin2ThetaT = sin2ThetaI / (eta * eta)
        
        if sin2ThetaT >= 1 { return nil } // TIR
        let cosThetaT = sqrt(1.0 - sin2ThetaT)
        let wi = -wo / eta + n * (cosThetaI / eta - cosThetaT)
        return (wi, eta)
    }
}
