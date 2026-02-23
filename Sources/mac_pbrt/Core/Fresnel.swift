import Foundation

/// Fresnel interface for evaluating reflection coefficients
public protocol Fresnel {
    func evaluate(cosThetaI: Float) -> Spectrumf
}

/// Fresnel reflectance for conductors (metals) using exact equations
public struct FresnelConductor: Fresnel {
    public let etaI: Spectrumf
    public let etaT: Spectrumf
    public let k: Spectrumf

    public init(etaI: Spectrumf, etaT: Spectrumf, k: Spectrumf) {
        self.etaI = etaI
        self.etaT = etaT
        self.k = k
    }

    public func evaluate(cosThetaI: Float) -> Spectrumf {
        return MathFresnel.frConductor(cosThetaI: abs(cosThetaI), etaI: etaI, etaT: etaT, k: k)
    }
}

/// Fresnel reflectance for dielectrics (glass, plastic)
public struct FresnelDielectric: Fresnel {
    public let etaI: Float
    public let etaT: Float

    public init(etaI: Float, etaT: Float) {
        self.etaI = etaI
        self.etaT = etaT
    }

    public func evaluate(cosThetaI: Float) -> Spectrumf {
        let fr = MathFresnel.frDielectric(cosThetaI: cosThetaI, etaI: etaI, etaT: etaT)
        return Spectrumf(constant: fr)
    }
}

/// Constant Fresnel reflectance (used primarily for idealized diffuse/mirror surfaces)
public struct FresnelNoOp: Fresnel {
    public init() {}
    public func evaluate(cosThetaI: Float) -> Spectrumf {
        return Spectrumf(constant: 1.0)
    }
}

/// Math utilities for Fresnel equations
public struct MathFresnel {
    
    /// Evaluates the Fresnel equations for dielectrics (unpolarized light).
    public static func frDielectric(cosThetaI: Float, etaI: Float, etaT: Float) -> Float {
        var cosThetaI = min(max(cosThetaI, -1.0), 1.0)
        
        var ei = etaI
        var et = etaT
        // Potentially swap indices of refraction
        let entering = cosThetaI > 0.0
        if !entering {
            swap(&ei, &et)
            cosThetaI = abs(cosThetaI)
        }
        
        // Compute cosThetaT using Snell's law
        let sinThetaI = sqrt(max(0.0, 1.0 - cosThetaI * cosThetaI))
        let sinThetaT = ei / et * sinThetaI
        
        // Handle total internal reflection
        if sinThetaT >= 1.0 {
            return 1.0
        }
        
        let cosThetaT = sqrt(max(0.0, 1.0 - sinThetaT * sinThetaT))
        
        // Fresnel equations for parallel and perpendicular polarization
        let rParl = ((et * cosThetaI) - (ei * cosThetaT)) / ((et * cosThetaI) + (ei * cosThetaT))
        let rPerp = ((ei * cosThetaI) - (et * cosThetaT)) / ((ei * cosThetaI) + (et * cosThetaT))
        
        return (rParl * rParl + rPerp * rPerp) / 2.0
    }
    
    /// Evaluates exact Fresnel equations for conductors (metals).
    public static func frConductor(cosThetaI: Float, etaI: Spectrumf, etaT: Spectrumf, k: Spectrumf) -> Spectrumf {
        let cosThetaI2 = cosThetaI * cosThetaI
        let sinThetaI2 = max(0.0, 1.0 - cosThetaI2)
        let sinThetaI4 = sinThetaI2 * sinThetaI2
        
        var out = Spectrumf(constant: 0)
        
        for i in 0..<SampledSpectrum<Float>.nSpectralSamples {
            let eta = etaT.values[i] / etaI.values[i]
            let etak = k.values[i] / etaI.values[i]
            
            let eta2 = eta * eta
            let etak2 = etak * etak
            
            let t0 = eta2 - etak2 - sinThetaI2
            let a2plusb2 = sqrt(t0 * t0 + 4.0 * eta2 * etak2)
            let t1 = a2plusb2 + cosThetaI2
            let a = sqrt(0.5 * (a2plusb2 + t0))
            let t2 = 2.0 * cosThetaI * a
            let rs = (t1 - t2) / (t1 + t2)
            
            let t3 = cosThetaI2 * a2plusb2 + sinThetaI4 * sinThetaI4
            let t4 = t2 * sinThetaI2
            let rp = rs * (t3 - t4) / (t3 + t4)
            
            out.values[i] = 0.5 * (rp + rs)
        }
        
        return out
    }
}
