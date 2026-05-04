import Foundation
import simd

// MARK: - Low Discrepancy Math
// Ported from pbrt-v4/src/pbrt/util/lowdiscrepancy.h

fileprivate func RadicalInverse(baseIndex: Int, a: UInt64) -> Float {
    let base = UInt64(Primes[baseIndex])
    let limit = (~0 as UInt64) / base - base
    let invBase = Float(1.0) / Float(base)
    var invBaseM = Float(1.0)
    var reversedDigits: UInt64 = 0
    var currentA = a
    
    while currentA > 0 && reversedDigits < limit {
        let next = currentA / base
        let digit = currentA - next * base
        reversedDigits = reversedDigits * base + digit
        invBaseM *= invBase
        currentA = next
    }
    
    // In pbrt OneMinusEpsilon = 0x1.fffffep-1
    let OneMinusEpsilon: Float = 0.99999994
    return min(Float(reversedDigits) * invBaseM, OneMinusEpsilon)
}

fileprivate func InverseRadicalInverse(inverse: UInt64, base: UInt64, nDigits: Int) -> UInt64 {
    var index: UInt64 = 0
    var currentInverse = inverse
    for _ in 0..<nDigits {
        let digit = currentInverse % base
        currentInverse /= base
        index = index * base + digit
    }
    return index
}

fileprivate func extendedGCD(a: UInt64, b: UInt64, x: inout Int64, y: inout Int64) {
    if b == 0 {
        x = 1
        y = 0
        return
    }
    let d = Int64(a / b)
    var xp: Int64 = 0
    var yp: Int64 = 0
    extendedGCD(a: b, b: a % b, x: &xp, y: &yp)
    x = yp
    y = xp - (d * yp)
}

fileprivate func multiplicativeInverse(a: Int64, n: Int64) -> UInt64 {
    var x: Int64 = 0
    var y: Int64 = 0
    extendedGCD(a: UInt64(a), b: UInt64(n), x: &x, y: &y)
    return UInt64((x % n + n) % n)
}

// MARK: - Halton Sampler

public class HaltonSampler: Sampler {
    public let samplesPerPixel: Int
    private let MaxHaltonResolution: Int64 = 128
    private var baseScales = simd_int2(0, 0)
    private var baseExponents = simd_int2(0, 0)
    private var multInverse = [Int64](repeating: 0, count: 2)
    
    private var haltonIndex: UInt64 = 0
    private var dimension: Int = 0
    
    public init(samplesPerPixel: Int, fullResolution: simd_int2) {
        self.samplesPerPixel = samplesPerPixel
        
        let res = simd_int2(
            max(fullResolution.x, Int32(MaxHaltonResolution)),
            max(fullResolution.y, Int32(MaxHaltonResolution))
        )
        
        // Find base scales and exponents
        for i in 0..<2 {
            let base = (i == 0) ? 2 : 3
            var scale = 1
            var exp = 0
            while scale < min(res[i], Int32(MaxHaltonResolution)) {
                scale *= base
                exp += 1
            }
            baseScales[i] = Int32(scale)
            baseExponents[i] = Int32(exp)
        }
        
        // Compute multiplicative inverses for the base scale permutations
        multInverse[0] = Int64(multiplicativeInverse(a: Int64(baseScales[1]), n: Int64(baseScales[0])))
        multInverse[1] = Int64(multiplicativeInverse(a: Int64(baseScales[0]), n: Int64(baseScales[1])))
    }
    
    public func startPixel(p: (x: Int, y: Int)) {
        haltonIndex = 0
        // Currently treating sampleIndex as 0 since we're using a pixel loop over SamplesPerPixel internally
    }

    public func startNextSample(sampleIndex: Int) {
        haltonIndex += UInt64(sampleIndex == 0 ? 0 : 1)
        dimension = 2
    }
    
    // To maintain compatibility with our rendering loop, where we iterate `samplesPerPixel` times,
    // we introduce an offset to `startPixel` based on the internal sequence.
    public func setPixelSample(p: (x: Int, y: Int), sampleIndex: Int) {
        haltonIndex = 0
        let sampleStride = Int64(baseScales[0] * baseScales[1])
        if sampleStride > 1 {
            let pmX = Int64(p.x) % MaxHaltonResolution
            let pmY = Int64(p.y) % MaxHaltonResolution
            
            let dimOffset0 = InverseRadicalInverse(inverse: UInt64(pmX), base: 2, nDigits: Int(baseExponents[0]))
            let dimOffset1 = InverseRadicalInverse(inverse: UInt64(pmY), base: 3, nDigits: Int(baseExponents[1]))
            
            haltonIndex += dimOffset0 * UInt64((sampleStride / Int64(baseScales[0])) * multInverse[0])
            haltonIndex += dimOffset1 * UInt64((sampleStride / Int64(baseScales[1])) * multInverse[1])
            haltonIndex %= UInt64(sampleStride)
        }
        
        haltonIndex += UInt64(sampleIndex) * UInt64(sampleStride)
        dimension = 2
    }
    
    public func get1D() -> Float {
        if dimension >= PrimeTableSize {
            dimension = 2
        }
        let result = RadicalInverse(baseIndex: dimension, a: haltonIndex)
        dimension += 1
        return result
    }
    
    public func get2D() -> (x: Float, y: Float) {
        if dimension + 1 >= PrimeTableSize {
            dimension = 2
        }
        let dim = dimension
        dimension += 2
        return (RadicalInverse(baseIndex: dim, a: haltonIndex), RadicalInverse(baseIndex: dim + 1, a: haltonIndex))
    }
}
