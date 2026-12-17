import Foundation
import simd

// MARK: - Low Discrepancy Math
// Ported from pbrt-v4/src/pbrt/util/lowdiscrepancy.h

fileprivate func RadicalInverse(baseIndex: Int,
                                a: UInt64,
                                randomization: SobolRandomization,
                                seed: UInt32) -> Float {
    let base = UInt64(Primes[baseIndex])
    let limit = (~0 as UInt64) / base - base
    let invBase = Float(1.0) / Float(base)
    var invBaseM = Float(1.0)
    var reversedDigits: UInt64 = 0
    var currentA = a
    if randomization == .owen {
        return owenScrambledRadicalInverse(base: base, a: a,
                                           hash: UInt32(truncatingIfNeeded: haltonMixBits(UInt64(seed) ^ (UInt64(baseIndex) &* 0x9E3779B97F4A7C15))))
    }
    let randomizeDigits = randomization != .none
    
    while currentA > 0 && reversedDigits < limit {
        let next = currentA / base
        var digit = currentA - next * base
        if randomizeDigits {
            digit = permuteHaltonDigit(digit: digit,
                                       base: base,
                                       baseIndex: baseIndex,
                                       position: invBaseM,
                                       seed: seed,
                                       randomization: randomization)
        }
        reversedDigits = reversedDigits * base + digit
        invBaseM *= invBase
        currentA = next
    }
    
    // In pbrt OneMinusEpsilon = 0x1.fffffep-1
    let OneMinusEpsilon: Float = 0.99999994
    return min(Float(reversedDigits) * invBaseM, OneMinusEpsilon)
}

/// PBRT v4 util/math.h PermutationElement: element `i` of a hashed permutation of [0, l).
fileprivate func permutationElement(_ iIn: UInt32, _ l: UInt32, _ p: UInt32) -> UInt32 {
    var i = iIn
    var w = l &- 1
    w |= w >> 1; w |= w >> 2; w |= w >> 4; w |= w >> 8; w |= w >> 16
    repeat {
        i ^= p
        i = i &* 0xe170893d
        i ^= p >> 16
        i ^= (i & w) >> 4
        i ^= p >> 8
        i = i &* 0x0929eb3f
        i ^= p >> 23
        i ^= (i & w) >> 1
        i = i &* (1 | p >> 27)
        i = i &* 0x6935fa69
        i ^= (i & w) >> 11
        i = i &* 0x74dcb303
        i ^= (i & w) >> 2
        i = i &* 0x9e501cc3
        i ^= (i & w) >> 2
        i = i &* 0xc860a3df
        i &= w
        i ^= i >> 5
    } while i >= l
    return (i &+ p) % l
}

/// PBRT v4 util/lowdiscrepancy.h OwenScrambledRadicalInverse. Each digit is
/// permuted by a true permutation that depends on the digits before it, and
/// trailing zero digits are scrambled too.
fileprivate func owenScrambledRadicalInverse(base: UInt64, a: UInt64, hash: UInt32) -> Float {
    let limit = (~0 as UInt64) / base - base
    let invBase = Float(1.0) / Float(base)
    var invBaseM = Float(1.0)
    var reversedDigits: UInt64 = 0
    var currentA = a
    while 1 - invBaseM < 1 && reversedDigits < limit {
        let next = currentA / base
        let digit = UInt32(currentA - next * base)
        // PBRT v4 util/hash.h MixBits
        var v = UInt64(hash) ^ reversedDigits
        v ^= v >> 31; v = v &* 0x7fb5d329728ea185
        v ^= v >> 27; v = v &* 0x81dadef4bc2dd44d
        v ^= v >> 33
        let permuted = permutationElement(digit, UInt32(base), UInt32(truncatingIfNeeded: v))
        reversedDigits = reversedDigits * base + UInt64(permuted)
        invBaseM *= invBase
        currentA = next
    }
    return min(invBaseM * Float(reversedDigits), 0.99999994)
}

fileprivate func permuteHaltonDigit(digit: UInt64,
                                    base: UInt64,
                                    baseIndex: Int,
                                    position: Float,
                                    seed: UInt32,
                                    randomization: SobolRandomization) -> UInt64 {
    guard base > 1 else { return digit }
    var x = UInt64(seed)
    x ^= UInt64(UInt32(truncatingIfNeeded: baseIndex)) &* 0x9E3779B97F4A7C15
    x ^= UInt64(position.bitPattern) &* 0xBF58476D1CE4E5B9
    if randomization == .owen {
        x ^= digit &* 0x94D049BB133111EB
    }
    let offset = haltonMixBits(x) % base
    return (digit + offset) % base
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

fileprivate func haltonMixBits(_ value: UInt64) -> UInt64 {
    var x = value
    x ^= x >> 30
    x &*= 0xBF58476D1CE4E5B9
    x ^= x >> 27
    x &*= 0x94D049BB133111EB
    x ^= x >> 31
    return x
}

// MARK: - Halton Sampler

public class HaltonSampler: Sampler {
    public let samplesPerPixel: Int
    public let seed: UInt32
    public let randomization: SobolRandomization
    private let MaxHaltonResolution: Int64 = 128
    private var baseScales = simd_int2(0, 0)
    private var baseExponents = simd_int2(0, 0)
    private var multInverse = [Int64](repeating: 0, count: 2)
    
    private var haltonIndex: UInt64 = 0
    private var dimension: Int = 0
    
    public init(samplesPerPixel: Int,
                fullResolution: simd_int2,
                randomization: SobolRandomization = .permuteDigits,
                seed: Int = 0) {
        self.samplesPerPixel = samplesPerPixel
        self.seed = UInt32(truncatingIfNeeded: seed)
        self.randomization = randomization
        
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

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        setPixelSample(p: p, sampleIndex: sampleIndex)
        self.dimension = max(2, dimension)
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
        let result = RadicalInverse(baseIndex: dimension,
                                    a: haltonIndex,
                                    randomization: randomization,
                                    seed: seed)
        dimension += 1
        return result
    }
    
    public func get2D() -> (x: Float, y: Float) {
        if dimension + 1 >= PrimeTableSize {
            dimension = 2
        }
        let dim = dimension
        dimension += 2
        return (RadicalInverse(baseIndex: dim,
                               a: haltonIndex,
                               randomization: randomization,
                               seed: seed),
                RadicalInverse(baseIndex: dim + 1,
                               a: haltonIndex,
                               randomization: randomization,
                               seed: seed))
    }

    public func getPixel2D() -> (x: Float, y: Float) {
        let xIndex = haltonIndex >> UInt64(baseExponents[0])
        let yIndex = haltonIndex / UInt64(max(1, baseScales[1]))
        return (RadicalInverse(baseIndex: 0,
                               a: xIndex,
                               randomization: .none,
                               seed: seed),
                RadicalInverse(baseIndex: 1,
                               a: yIndex,
                               randomization: .none,
                               seed: seed))
    }
}
