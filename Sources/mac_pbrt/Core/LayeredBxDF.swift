import Foundation
import simd

// MARK: - Generic Math & Sampling Utilities for Volumetrics

public func PowerHeuristic(_ nf: Int, _ fPdf: Float, _ ng: Int, _ gPdf: Float) -> Float {
    let f = Float(nf) * fPdf
    let g = Float(ng) * gPdf
    let denom = (f * f + g * g)
    if denom == 0 { return 0 }
    return (f * f) / denom
}

public func SampleExponential(_ u: Float, _ a: Float) -> Float {
    return -log(1.0 - u) / a
}

// MARK: - LayeredBxDF Wrapper

public struct LayeredBxDF: BxDF {
    public let type: [BxDFType] = [.reflection, .transmission, .glossy, .diffuse]
    
    private let top: BxDF
    private let bottom: BxDF
    private let thickness: Float
    private let g: Float
    private let albedo: Spectrumf
    private let maxDepth: Int
    private let nSamples: Int
    private let twoSided: Bool

    public init(top: BxDF, bottom: BxDF, thickness: Float, albedo: Spectrumf, g: Float, maxDepth: Int, nSamples: Int = 1, twoSided: Bool = true) {
        self.top = top
        self.bottom = bottom
        self.thickness = max(thickness, .ulpOfOne)
        self.albedo = albedo
        self.g = g
        self.maxDepth = maxDepth
        self.nSamples = nSamples
        self.twoSided = twoSided
    }

    private func Tr(_ dz: Float, _ w: Vector3f) -> Float {
        if abs(dz) <= .ulpOfOne { return 1.0 }
        return exp(-abs(dz / w.z))
    }

    private func isSpecular(_ typeVars: [BxDFType]) -> Bool {
        return typeVars.contains(.specular)
    }

    public func f(wo woIn: Vector3f, wi wiIn: Vector3f) -> Spectrumf {
        var fResult = Spectrumf(constant: 0.0)
        var wo = woIn
        var wi = wiIn

        if twoSided && wo.z < 0 {
            wo = -wo
            wi = -wi
        }

        let enteredTop = twoSided || wo.z > 0
        let enterInterface = enteredTop ? top : bottom
        
        let sameHemisphere = wo.z * wi.z > 0
        let exitInterface = (sameHemisphere != enteredTop) ? bottom : top
        let nonExitInterface = (sameHemisphere != enteredTop) ? top : bottom
        let exitZ = (sameHemisphere != enteredTop) ? 0.0 : thickness
        
        if sameHemisphere {
            fResult = enterInterface.f(wo: wo, wi: wi) * Float(nSamples)
        }

        for _ in 0..<nSamples {
            let u1 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
            
            // Sample transmission direction through entrance interface
            guard let wos = enterInterface.sample_f(wo: wo, u: u1) else { continue }
            if wos.pdf == 0 || wos.f.isBlack() || wos.wi.z == 0 { continue }
            
            let u2 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))

            // Sample BSDF for virtual light from wi
            guard let wis = exitInterface.sample_f(wo: wi, u: u2) else { continue }
            if wis.pdf == 0 || wis.f.isBlack() || wis.wi.z == 0 { continue }
            
            var beta = wos.f * abs(wos.wi.z) / wos.pdf
            var z = enteredTop ? thickness : 0.0
            var w = wos.wi
            let phase = HGPhaseFunction(g: g)
            
            for depth in 0..<maxDepth {
                if depth > 3 {
                    // We need a Max Component Value
                    let betaMax = max(max(beta.values[0], beta.values[1]), beta.values[2])
                    if betaMax < 0.25 {
                        let q = max(0.0, 1.0 - betaMax)
                        if Float.random(in: 0..<1) < q { break }
                        beta = beta / (1.0 - q)
                    }
                }
                
                if albedo.isBlack() {
                    z = (z == thickness) ? 0.0 : thickness
                    beta = beta * Tr(thickness, w)
                } else {
                    let sigma_t: Float = 1.0
                    let dz = SampleExponential(Float.random(in: 0..<1), sigma_t / abs(w.z))
                    let zp = w.z > 0 ? (z + dz) : (z - dz)
                    if z == zp { continue }
                    
                    if zp > 0 && zp < thickness {
                        var wt: Float = 1.0
                        if !isSpecular(exitInterface.type) {
                            // wis.wi is technically outward facing from exitInterface
                            let pdfP = phase.pdf(wo: -w, wi: -wis.wi)
                            wt = PowerHeuristic(1, wis.pdf, 1, pdfP)
                        }
                        
                        fResult = fResult + beta * albedo * phase.p(wo: -w, wi: -wis.wi) * wt * Tr(zp - exitZ, wis.wi) * wis.f / wis.pdf
                        
                        let u_ps = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                        guard let ps = phase.sample_p(wo: -w, u: u_ps) else { continue }
                        if ps.pdf == 0 || ps.wi.z == 0 { continue }
                        
                        beta = beta * albedo * ps.p / ps.pdf
                        w = ps.wi
                        z = zp
                        
                        if ((z < exitZ && w.z > 0) || (z > exitZ && w.z < 0)) && !isSpecular(exitInterface.type) {
                            let fExit = exitInterface.f(wo: -w, wi: wi)
                            if !fExit.isBlack() {
                                // PDF approximation
                                let wtScale = PowerHeuristic(1, ps.pdf, 1, 1.0 / (4.0 * .pi))
                                fResult = fResult + beta * Tr(zp - exitZ, ps.wi) * fExit * wtScale
                            }
                        }
                        continue
                    }
                    z = min(max(zp, 0.0), thickness)
                }
                
                if z == exitZ {
                    let u3 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                    guard let bs = exitInterface.sample_f(wo: -w, u: u3) else { break }
                    if bs.pdf == 0 || bs.f.isBlack() || bs.wi.z == 0 { break }
                    beta = beta * bs.f * abs(bs.wi.z) / bs.pdf
                    w = bs.wi
                } else {
                    if !isSpecular(nonExitInterface.type) {
                        var wt: Float = 1.0
                        if !isSpecular(exitInterface.type) {
                            // Approx PDF
                            wt = PowerHeuristic(1, wis.pdf, 1, 1.0 / (4.0 * .pi))
                        }
                        fResult = fResult + beta * nonExitInterface.f(wo: -w, wi: -wis.wi) * abs(wis.wi.z) * wt * Tr(thickness, wis.wi) * wis.f / wis.pdf
                    }
                    
                    let u4 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                    guard let bs = nonExitInterface.sample_f(wo: -w, u: u4) else { break }
                    if bs.pdf == 0 || bs.f.isBlack() || bs.wi.z == 0 { break }
                    beta = beta * bs.f * abs(bs.wi.z) / bs.pdf
                    w = bs.wi
                    
                    if !isSpecular(exitInterface.type) {
                        let fExit = exitInterface.f(wo: -w, wi: wi)
                        if !fExit.isBlack() {
                            var wtExit: Float = 1.0
                            if !isSpecular(nonExitInterface.type) {
                                wtExit = PowerHeuristic(1, bs.pdf, 1, 1.0 / (4.0 * .pi))
                            }
                            fResult = fResult + beta * Tr(thickness, bs.wi) * fExit * wtExit
                        }
                    }
                }
            }
        }

        return fResult / Float(nSamples)
    }

    public func sample_f(wo woIn: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        var wo = woIn
        var flipWi = false
        if twoSided && wo.z < 0 {
            wo = -wo
            flipWi = true
        }

        let enteredTop = twoSided || wo.z > 0
        let interfaceStart = enteredTop ? top : bottom
        
        guard var bs = interfaceStart.sample_f(wo: wo, u: u) else { return nil }
        if bs.pdf == 0 || bs.f.isBlack() || bs.wi.z == 0 { return nil }
        
        let sameHemi = wo.z * bs.wi.z > 0
        // If it's pure reflection off the top (or bottom) interface, we exit early
        if sameHemi {
            if flipWi {
                bs = (f: bs.f, wi: -bs.wi, pdf: bs.pdf)
            }
            return bs
        }

        var w = bs.wi
        var f = bs.f * abs(bs.wi.z)
        var pdf = bs.pdf
        var z = enteredTop ? thickness : 0.0
        let phase = HGPhaseFunction(g: g)
        
        for depth in 0..<maxDepth {
            // Russian Roulette
            let fMax = max(max(f.values[0], f.values[1]), f.values[2])
            let rrBeta = fMax / pdf
            if depth > 3 && rrBeta < 0.25 {
                let q = max(0.0, 1.0 - rrBeta)
                if Float.random(in: 0..<1) < q { return nil }
                pdf = pdf * (1.0 - q)
            }
            if w.z == 0 { return nil }
            
            if !albedo.isBlack() {
                let sigma_t: Float = 1.0
                let dz = SampleExponential(Float.random(in: 0..<1), sigma_t / abs(w.z))
                let zp = w.z > 0 ? (z + dz) : (z - dz)
                if zp == z { return nil }
                
                if zp > 0 && zp < thickness {
                    let u_ps = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                    guard let ps = phase.sample_p(wo: -w, u: u_ps) else { return nil }
                    if ps.pdf == 0 || ps.wi.z == 0 { return nil }
                    f = f * albedo * ps.p
                    pdf = pdf * ps.pdf
                    w = ps.wi
                    z = zp
                    continue
                }
                
                z = min(max(zp, 0.0), thickness)
            } else {
                z = (z == thickness) ? 0.0 : thickness
                f = f * Tr(thickness, w)
            }
            
            let currentInterface = (z == 0.0) ? bottom : top
            let uInter = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
            guard let bsInt = currentInterface.sample_f(wo: -w, u: uInter) else { return nil }
            if bsInt.pdf == 0 || bsInt.f.isBlack() || bsInt.wi.z == 0 { return nil }
            
            f = f * bsInt.f
            pdf = pdf * bsInt.pdf
            w = bsInt.wi
            
            let sameHemiInt = (-w).z * bsInt.wi.z > 0
            if !sameHemiInt {
                // Escaped transmission out of the layer
                let resultWi = flipWi ? -w : w
                return (f: f, wi: resultWi, pdf: pdf)
            }
            // Inner reflection
            f = f * abs(bsInt.wi.z)
        }
        return nil
    }

    public func pdf(wo woIn: Vector3f, wi wiIn: Vector3f) -> Float {
        var wo = woIn
        var wi = wiIn
        if twoSided && wo.z < 0 {
            wo = -wo
            wi = -wi
        }

        let enteredTop = twoSided || wo.z > 0
        var pdfSum: Float = 0

        let sameHemi = wo.z * wi.z > 0
        if sameHemi {
            pdfSum += enteredTop ? Float(nSamples) * top.pdf(wo: wo, wi: wi) : Float(nSamples) * bottom.pdf(wo: wo, wi: wi)
        }

        for _ in 0..<nSamples {
            if sameHemi {
                let rInterface = enteredTop ? bottom : top
                let tInterface = enteredTop ? top : bottom
                
                let u2 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                let u3 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))

                let wos = tInterface.sample_f(wo: wo, u: u2)
                let wis = tInterface.sample_f(wo: wi, u: u3)
                
                if let wos = wos, !wos.f.isBlack(), wos.pdf > 0, let wis = wis, !wis.f.isBlack(), wis.pdf > 0 {
                    if !isSpecular(tInterface.type) {
                        pdfSum += rInterface.pdf(wo: -wos.wi, wi: -wis.wi)
                    } else {
                        let u4 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                        if let rs = rInterface.sample_f(wo: -wos.wi, u: u4), !rs.f.isBlack(), rs.pdf > 0 {
                            if !isSpecular(rInterface.type) {
                                pdfSum += tInterface.pdf(wo: -rs.wi, wi: wi)
                            } else {
                                let rPDF = rInterface.pdf(wo: -wos.wi, wi: -wis.wi)
                                let wt1 = PowerHeuristic(1, wis.pdf, 1, rPDF)
                                pdfSum += wt1 * rPDF
                                
                                let tPDF = tInterface.pdf(wo: -rs.wi, wi: wi)
                                let wt2 = PowerHeuristic(1, rs.pdf, 1, tPDF)
                                pdfSum += wt2 * tPDF
                            }
                        }
                    }
                }
            } else {
                let toInterface = enteredTop ? top : bottom
                let tiInterface = enteredTop ? bottom : top
                
                let u2 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                if let wos = toInterface.sample_f(wo: wo, u: u2), !wos.f.isBlack(), wos.pdf > 0, wos.wi.z != 0, wo.z * wos.wi.z <= 0 {
                    let u3 = (x: Float.random(in: 0..<1), y: Float.random(in: 0..<1))
                    if let wis = tiInterface.sample_f(wo: wi, u: u3), !wis.f.isBlack(), wis.pdf > 0, wis.wi.z != 0, wi.z * wis.wi.z <= 0 {
                        
                        if isSpecular(toInterface.type) {
                            pdfSum += tiInterface.pdf(wo: -wos.wi, wi: wi)
                        } else if isSpecular(tiInterface.type) {
                            pdfSum += toInterface.pdf(wo: wo, wi: -wis.wi)
                        } else {
                            pdfSum += (toInterface.pdf(wo: wo, wi: -wis.wi) + tiInterface.pdf(wo: -wos.wi, wi: wi)) / 2.0
                        }
                    }
                }
            }
        }
        
        let lerpVal = pdfSum / Float(nSamples)
        return 0.9 * lerpVal + 0.1 * (1.0 / (4.0 * .pi))
    }
}

// MARK: - DielectricBxDF

public struct DielectricBxDF: BxDF {
    public let type: [BxDFType] = [.reflection, .transmission, .glossy, .specular]
    
    private let eta: Float
    private let distrib: TrowbridgeReitzDistribution
    private let R: Spectrumf
    private let T: Spectrumf
    
    public init(eta: Float, distrib: TrowbridgeReitzDistribution, r: Spectrumf = Spectrumf(constant: 1.0), t: Spectrumf = Spectrumf(constant: 1.0)) {
        self.eta = eta
        self.distrib = distrib
        self.R = r
        self.T = t
    }
    
    public func f(wo: Vector3f, wi: Vector3f) -> Spectrumf {
        if distrib.effectivelySmooth { return Spectrumf(constant: 0.0) }
        
        let cosThetaI = cosTheta(wo)
        let cosThetaO = cosTheta(wi)
        if cosThetaI == 0 || cosThetaO == 0 { return Spectrumf(constant: 0.0) }
        let reflect = wo.z * wi.z > 0
        
        let etap: Float = reflect ? 1.0 : (cosThetaI > 0 ? eta : (1.0 / eta))
        var wh = reflect ? (wo + wi) : (wo + wi * etap)
        if wh.lengthSquared == 0 { return Spectrumf(constant: 0.0) }
        wh = wh.normalized()
        if wh.z < 0 { wh = -wh }
        if wh.dot(wi) * cosThetaO < 0 || wh.dot(wo) * cosThetaI < 0 {
            return Spectrumf(constant: 0.0)
        }

        let F = FresnelDielectric(etaI: 1.0, etaT: eta).evaluate(cosThetaI: wo.dot(wh))
        let microfacetTerm = distrib.D(wh: wh) * distrib.G(wo: wo, wi: wi)
        if reflect {
            let denom = abs(4.0 * cosThetaI * cosThetaO)
            return R * F * (microfacetTerm / denom)
        } else {
            let denomBase = wi.dot(wh) + wo.dot(wh) / etap
            let denom = denomBase * denomBase * cosThetaI * cosThetaO
            if denom == 0 { return Spectrumf(constant: 0.0) }
            var ft = microfacetTerm *
                abs(wi.dot(wh) * wo.dot(wh) / denom)
            ft /= etap * etap
            return T * (Spectrumf(constant: 1.0) - F) * ft
        }
    }
    
    public func sample_f(wo: Vector3f, u: (x: Float, y: Float)) -> (f: Spectrumf, wi: Vector3f, pdf: Float)? {
        let F = FresnelDielectric(etaI: 1.0, etaT: eta).evaluate(cosThetaI: cosTheta(wo))
        let uc = u.x
        let sampleReflect = uc < F.values[0] // Approximation since we need a float
        
        if distrib.effectivelySmooth {
            if sampleReflect {
                let wi = Vector3f(-wo.x, -wo.y, wo.z)
                let fVal = R * F / abs(cosTheta(wi))
                return (f: fVal, wi: wi, pdf: F.values[0])
            } else {
                guard let refraction = refract(wo: wo, n: Vector3f(0, 0, 1), eta: eta) else { return nil }
                let wi = refraction.wi
                let fVal = T * (Spectrumf(constant: 1.0) - F) / (abs(cosTheta(wi)) * refraction.etap * refraction.etap)
                return (f: fVal, wi: wi, pdf: 1.0 - F.values[0])
            }
        } else {
            let wh = distrib.sample_wh(wo: wo, u: u)
            let pdfWh = distrib.pdf(wo: wo, wh: wh)
            if pdfWh == 0 { return nil }
            
            let Fh = FresnelDielectric(etaI: 1.0, etaT: eta).evaluate(cosThetaI: wo.dot(wh))
            let sc = u.x
            
            if sc < Fh.values[0] {
                let scalarTerm = 2.0 * wo.dot(wh)
                let term2 = wh * scalarTerm
                let wi = -wo + term2
                if wo.z * wi.z <= 0 { return nil }
                
                let pdfVal = Fh.values[0] * pdfWh / (4.0 * wo.dot(wh))
                if pdfVal == 0 { return nil }
                return (f: self.f(wo: wo, wi: wi), wi: wi, pdf: pdfVal)
            } else {
                guard let refraction = refract(wo: wo, n: wh, eta: eta) else { return nil }
                let wi = refraction.wi
                if wo.z * wi.z >= 0 { return nil }
                let denom = wi.dot(wh) + wo.dot(wh) / refraction.etap
                if denom == 0 { return nil }
                let dwmDwi = abs(wi.dot(wh)) / (denom * denom)
                let pdfVal = (1.0 - Fh.values[0]) * pdfWh * dwmDwi
                return (f: self.f(wo: wo, wi: wi), wi: wi, pdf: pdfVal)
            }
        }
    }
    
    private func refract(wo: Vector3f, n normal: Vector3f, eta: Float) -> (wi: Vector3f, etap: Float)? {
        var n = normal
        var etap = eta
        var cosThetaI = wo.dot(n)
        if cosThetaI < 0 {
            etap = 1.0 / etap
            cosThetaI = -cosThetaI
            n = -n
        }
        let sin2ThetaI = max(0.0, 1.0 - cosThetaI * cosThetaI)
        let sin2ThetaT = sin2ThetaI / (etap * etap)
        if sin2ThetaT >= 1.0 { return nil }
        let cosThetaT = sqrt(1.0 - sin2ThetaT)

        let wi = -wo / etap + n * (cosThetaI / etap - cosThetaT)
        return (wi, etap)
    }
    
    public func pdf(wo: Vector3f, wi: Vector3f) -> Float {
        if distrib.effectivelySmooth { return 0.0 }
        
        let reflect = wo.z * wi.z > 0
        let etap: Float = reflect ? 1.0 : (cosTheta(wo) > 0 ? eta : (1.0 / eta))
        var wh = reflect ? (wo + wi) : (wo + wi * etap)
        if wh.lengthSquared == 0 { return 0.0 }
        wh = wh.normalized()
        if wh.z < 0 { wh = -wh }
        if wh.dot(wi) * cosTheta(wi) < 0 || wh.dot(wo) * cosTheta(wo) < 0 {
            return 0.0
        }

        let F = FresnelDielectric(etaI: 1.0, etaT: eta).evaluate(cosThetaI: wo.dot(wh)).values[0]
        if reflect {
            let denom = 4.0 * abs(wo.dot(wh))
            return denom > 0 ? F * distrib.pdf(wo: wo, wh: wh) / denom : 0.0
        }

        let denom = wi.dot(wh) + wo.dot(wh) / etap
        if denom == 0 { return 0.0 }
        let dwmDwi = abs(wi.dot(wh)) / (denom * denom)
        return (1.0 - F) * distrib.pdf(wo: wo, wh: wh) * dwmDwi
    }
}
