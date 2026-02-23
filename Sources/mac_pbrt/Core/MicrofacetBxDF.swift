import Foundation

/// Microfacet Reflection BSDF
/// Evaluates: f(w_o, w_i) = D(w_h) * G(w_o, w_i) * F(w_o) / (4 * cos(theta_o) * cos(theta_i))
public struct MicrofacetReflection: BxDF {
    public let type: [BxDFType] = [.reflection, .glossy]
    private let r: Spectrumf
    private let distribution: MicrofacetDistribution
    private let fresnel: Fresnel

    public init(r: Spectrumf, distribution: MicrofacetDistribution, fresnel: Fresnel) {
        self.r = r
        self.distribution = distribution
        self.fresnel = fresnel
    }

    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        let cosThetaO = MicrofacetUtil.AbsCosTheta(wo)
        let cosThetaI = MicrofacetUtil.AbsCosTheta(wi)
        if cosThetaI == 0 || cosThetaO == 0 { return Spectrumf(constant: 0) }

        var wh = wo + wi
        if wh.lengthSquared == 0 { return Spectrumf(constant: 0) }
        wh = wh.normalized()

        let F = fresnel.evaluate(cosThetaI: wi.dot(wh))
        let D = distribution.D(wh: wh)
        let G = distribution.G(wo: wo, wi: wi)

        return r * F * (D * G / (4.0 * cosThetaI * cosThetaO))
    }

    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        if wo.z == 0 { return nil }

        let wh = distribution.sample_wh(wo: wo, u: u)
        let wi = Vector3f(
            -wo.x + 2.0 * wo.dot(wh) * wh.x,
            -wo.y + 2.0 * wo.dot(wh) * wh.y,
            -wo.z + 2.0 * wo.dot(wh) * wh.z
        ).normalized()

        if wo.z * wi.z <= 0 { return nil } // Must be in same hemisphere for reflection

        let pdf = distribution.pdf(wo: wo, wh: wh) / (4.0 * wo.dot(wh))
        if pdf <= 0.0 || pdf.isNaN { return nil }

        let fVal = f(wo: wo, wi: wi)
        return (fVal, wi, pdf)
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
        let entering = wo.z > 0
        let etaI = entering ? etaA : etaB
        let etaT = entering ? etaB : etaA

        guard let wi = refract(wo: wo, n: Normal3f(0, 0, 1), eta: etaI / etaT) else {
            return nil // Total Internal Reflection
        }

        let pdf: Float = 1.0
        let F = fresnel.evaluate(cosThetaI: wo.z).values[0]
        let ft = t * (1.0 - F)
        
        // Account for radiance scaling during solid angle compression across boundaries
        return (ft / abs(wi.z), wi, pdf)
    }
    
    private func refract(wo: Vector3f, n: Normal3f, eta: Float) -> Vector3f? {
        let cosThetaI = wo.dot(n.toVector())
        let sin2ThetaI = max(0.0, 1.0 - cosThetaI * cosThetaI)
        let sin2ThetaT = eta * eta * sin2ThetaI
        
        if sin2ThetaT >= 1 { return nil } // TIR
        let cosThetaT = sqrt(1.0 - sin2ThetaT)
        // Vector pointing into the surface
        let negWo = Vector3f(-wo.x, -wo.y, -wo.z)
        let scaledWo = Vector3f(eta * negWo.x, eta * negWo.y, eta * negWo.z)
        let scaledN = Vector3f((eta * cosThetaI - cosThetaT) * n.x,
                               (eta * cosThetaI - cosThetaT) * n.y,
                               (eta * cosThetaI - cosThetaT) * n.z)
                               
        return scaledWo + scaledN
    }
}
