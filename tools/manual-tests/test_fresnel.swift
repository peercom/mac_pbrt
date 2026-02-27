import Foundation
import simd

func fresnel_conductor(_ cosThetaI: Float, _ etaI: simd_float3, _ etaT: simd_float3, _ k: simd_float3) -> simd_float3 {
    let cosI = min(max(cosThetaI, -1.0), 1.0)
    let eta = etaT / etaI
    let etak = k / etaI
    
    let cosThetaI2 = cosI * cosI
    let sinThetaI2 = max(0.0, 1.0 - cosThetaI2)
    let sinThetaI4 = sinThetaI2 * sinThetaI2
    
    let eta2 = eta * eta
    let etak2 = etak * etak
    
    let t0 = eta2 - etak2 - simd_float3(repeating: sinThetaI2)
    
    let inner1 = t0 * t0 + 4.0 * eta2 * etak2
    let clamped1 = simd_max(simd_float3(repeating: 0.0), inner1)
    let a2plusb2 = simd_float3(sqrt(clamped1.x), sqrt(clamped1.y), sqrt(clamped1.z))
    
    let t1 = a2plusb2 + simd_float3(repeating: cosThetaI2)
    
    let inner2 = 0.5 * (a2plusb2 + t0)
    let clamped2 = simd_max(simd_float3(repeating: 0.0), inner2)
    let a = simd_float3(sqrt(clamped2.x), sqrt(clamped2.y), sqrt(clamped2.z))
    
    let t2 = (2.0 * cosI) * a
    let rs = (t1 - t2) / (t1 + t2)
    
    let t3 = cosThetaI2 * a2plusb2 + simd_float3(repeating: sinThetaI4)
    let t4 = t2 * sinThetaI2
    let rp = rs * (t3 - t4) / (t3 + t4)
    
    print("t0=", t0)
    print("a2plusb2=", a2plusb2)
    print("a=", a)
    print("t1=", t1)
    print("t2=", t2)
    print("rs=", rs)
    print("rp=", rp)
    
    return 0.5 * (rp + rs)
}

let al_eta = simd_float3(1.4747701, 0.958569, 0.6179529)
let al_k = simd_float3(7.7941093, 6.6869674, 5.469423)
print("ALUMINUM:")
let F_al = fresnel_conductor(1.0, simd_float3(1.0, 1.0, 1.0), al_eta, al_k)
print(F_al)

let au_eta = simd_float3(0.16778952, 0.35040882, 1.5084581)
let au_k = simd_float3(3.1378162, 2.714063, 1.8788499)
print("\nGOLD:")
let F_au = fresnel_conductor(1.0, simd_float3(1.0, 1.0, 1.0), au_eta, au_k)
print(F_au)

let cu_eta = simd_float3(0.21656062, 0.95816183, 1.1658078)
let cu_k = simd_float3(3.637741, 2.5770648, 2.3938568)
print("\nCOPPER:")
let F_cu = fresnel_conductor(1.0, simd_float3(1.0, 1.0, 1.0), cu_eta, cu_k)
print(F_cu)
