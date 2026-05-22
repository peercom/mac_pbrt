import Foundation
import simd

public protocol Sampler {
    var samplesPerPixel: Int { get }
    func get1D() -> Float
    func get2D() -> (x: Float, y: Float)
    func getPixel2D() -> (x: Float, y: Float)
    func startPixel(p: (x: Int, y: Int))
    func startNextSample(sampleIndex: Int)
    func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int)
}

public extension Sampler {
    func startNextSample(sampleIndex: Int) {}
    func getPixel2D() -> (x: Float, y: Float) {
        get2D()
    }
    func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        startPixel(p: p)
        startNextSample(sampleIndex: sampleIndex)
    }
}

private func isPowerOfTwo(_ value: Int) -> Bool {
    value > 0 && (value & (value - 1)) == 0
}

private func floorPowerOfTwo(_ value: Int) -> Int {
    guard value > 1 else { return 1 }
    var power = 1
    while power <= value / 2 {
        power <<= 1
    }
    return power
}

private func warnSuboptimalSobolSampleCount(_ samplesPerPixel: Int) {
    guard !isPowerOfTwo(samplesPerPixel) else { return }
    DiagnosticsLogger().log("Warning: Sobol samplers with non power-of-two sample counts (\(samplesPerPixel)) are suboptimal.")
}

// PBRT v4's PMJ02BN tables contain 65,536 samples.
let pbrtPMJ02BNMaxSamples = 65_536

public class IndependentSampler: Sampler {
    public let samplesPerPixel: Int
    public let seed: UInt32
    private var state: UInt64
    private var pixel: (x: Int, y: Int) = (0, 0)

    public init(samplesPerPixel: Int, seed: Int = 0) {
        self.samplesPerPixel = max(1, samplesPerPixel)
        self.seed = UInt32(truncatingIfNeeded: seed)
        self.state = mixBits(UInt64(UInt32(truncatingIfNeeded: seed)) ^ 0x9e3779b97f4a7c15)
    }

    public func startPixel(p: (x: Int, y: Int)) {
        pixel = p
        reseed(sampleIndex: 0)
    }

    public func startNextSample(sampleIndex: Int) {
        reseed(sampleIndex: sampleIndex)
    }

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        pixel = p
        reseed(sampleIndex: sampleIndex, dimension: dimension)
    }

    private func reseed(sampleIndex: Int) {
        reseed(sampleIndex: sampleIndex, dimension: 0)
    }

    private func reseed(sampleIndex: Int, dimension: Int) {
        state = mixBits(UInt64(seed) ^
                        (UInt64(max(0, pixel.x)) << 32) ^
                        UInt64(max(0, pixel.y)) ^
                        (UInt64(max(0, sampleIndex)) &* 0x9e3779b97f4a7c15) ^
                        (UInt64(max(0, dimension)) &* 0xD1B54A32D192ED03))
    }

    public func get1D() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let bits = UInt32(truncatingIfNeeded: state >> 32)
        return min(Float(bits) / 4_294_967_296.0, 0.99999994)
    }

    public func get2D() -> (x: Float, y: Float) {
        (get1D(), get1D())
    }
}

public class StratifiedSampler: Sampler {
    public let samplesPerPixel: Int
    public let xSamples: Int
    public let ySamples: Int
    public let jitter: Bool
    public let seed: UInt32
    private var state: UInt64
    private var pixel: (x: Int, y: Int) = (0, 0)
    private var currentSample = 0
    private var dimension = 0

    public init(xSamples: Int, ySamples: Int, jitter: Bool = true, seed: Int = 0) {
        self.xSamples = max(1, xSamples)
        self.ySamples = max(1, ySamples)
        self.samplesPerPixel = self.xSamples * self.ySamples
        self.jitter = jitter
        self.seed = UInt32(truncatingIfNeeded: seed)
        self.state = mixBits(UInt64(UInt32(truncatingIfNeeded: seed)) ^ 0x94d049bb133111eb)
    }

    public func startPixel(p: (x: Int, y: Int)) {
        pixel = p
        currentSample = 0
        dimension = 0
        reseed()
    }

    public func startNextSample(sampleIndex: Int) {
        currentSample = sampleIndex % samplesPerPixel
        dimension = 0
        reseed()
    }

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        pixel = p
        currentSample = sampleIndex % samplesPerPixel
        self.dimension = max(0, dimension)
        reseed()
    }

    private func reseed() {
        state = samplerHash(pixel: pixel, dimension: 0, seed: seed) ^
                mixBits(UInt64(max(0, currentSample)) &* 0x9e3779b97f4a7c15)
    }

    private func uniform() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let bits = UInt32(truncatingIfNeeded: state >> 32)
        return min(Float(bits) / 4_294_967_296.0, 0.99999994)
    }

    public func get1D() -> Float {
        let hash = samplerHash(pixel: pixel, dimension: dimension, seed: seed)
        let stratum = permuteSampleIndex(currentSample, count: samplesPerPixel, hash: hash)
        let delta = jitter ? uniform() : 0.5
        dimension += 1
        return min((Float(stratum) + delta) / Float(samplesPerPixel), 0.99999994)
    }

    public func get2D() -> (x: Float, y: Float) {
        let hash = samplerHash(pixel: pixel, dimension: dimension, seed: seed)
        let stratum = permuteSampleIndex(currentSample, count: samplesPerPixel, hash: hash)
        let x = stratum % xSamples
        let y = stratum / xSamples
        let jx = jitter ? uniform() : 0.5
        let jy = jitter ? uniform() : 0.5
        dimension += 2
        return (min((Float(x) + jx) / Float(xSamples), 0.99999994),
                min((Float(y) + jy) / Float(ySamples), 0.99999994))
    }
}

public class SobolSampler: Sampler {
    public let samplesPerPixel: Int
    public let seed: UInt32
    public let randomization: SobolRandomization
    private let fullResolution: (x: Int, y: Int)
    private var pixel: (x: Int, y: Int) = (0, 0)
    private var currentSample = 0
    private var dimension = 0

    public init(samplesPerPixel: Int,
                fullResolution: (x: Int, y: Int),
                randomization: SobolRandomization = .fastOwen,
                seed: Int = 0) {
        let requestedSamples = max(1, samplesPerPixel)
        warnSuboptimalSobolSampleCount(requestedSamples)
        self.samplesPerPixel = requestedSamples
        self.randomization = randomization
        self.seed = UInt32(truncatingIfNeeded: seed)
        self.fullResolution = (max(1, fullResolution.x), max(1, fullResolution.y))
    }

    public func startPixel(p: (x: Int, y: Int)) {
        pixel = p
        currentSample = 0
        dimension = 0
    }

    public func startNextSample(sampleIndex: Int) {
        currentSample = sampleIndex % samplesPerPixel
        dimension = 0
    }

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        pixel = p
        currentSample = sampleIndex % samplesPerPixel
        self.dimension = max(2, dimension)
    }

    public func get1D() -> Float {
        let value = sample(dimension: dimension)
        dimension += 1
        return value
    }

    public func get2D() -> (x: Float, y: Float) {
        let x = sample(dimension: dimension)
        let y = sample(dimension: dimension + 1)
        dimension += 2
        return (x, y)
    }

    public func getPixel2D() -> (x: Float, y: Float) {
        // PBRT samples Sobol pixel dimensions without advancing the regular
        // stream. Full parity still needs SobolIntervalToIndex plus PBRT's
        // pixel-cell remap.
        (sample(dimension: 0, randomized: false),
         sample(dimension: 1, randomized: false))
    }

    private func sample(dimension: Int, randomized: Bool = true) -> Float {
        let pixelIndex = UInt64(max(0, pixel.y) * fullResolution.x + max(0, pixel.x))
        let index = pixelIndex * UInt64(samplesPerPixel) + UInt64(currentSample)
        let hash = sobolScramble(pixelIndex: pixelIndex ^ UInt64(seed), dimension: dimension)
        return min(sobolSample(index: index,
                               dimension: dimension,
                               scramble: randomized ? scramble(hash: hash, randomization: randomization) : 0),
                   0.99999994)
    }
}

public class PaddedSobolSampler: Sampler {
    public let samplesPerPixel: Int
    public let seed: UInt32
    public let randomization: SobolRandomization
    private var pixel: (x: Int, y: Int) = (0, 0)
    private var currentSample = 0
    private var dimension = 0

    public init(samplesPerPixel: Int, randomization: SobolRandomization = .fastOwen, seed: Int = 0) {
        let requestedSamples = max(1, samplesPerPixel)
        warnSuboptimalSobolSampleCount(requestedSamples)
        self.samplesPerPixel = requestedSamples
        self.randomization = randomization
        self.seed = UInt32(truncatingIfNeeded: seed)
    }

    public func startPixel(p: (x: Int, y: Int)) {
        pixel = p
        currentSample = 0
        dimension = 0
    }

    public func startNextSample(sampleIndex: Int) {
        currentSample = sampleIndex % samplesPerPixel
        dimension = 0
    }

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        pixel = p
        currentSample = sampleIndex % samplesPerPixel
        self.dimension = max(0, dimension)
    }

    public func get1D() -> Float {
        let hash = samplerHash(pixel: pixel, dimension: dimension, seed: seed)
        let index = permuteSampleIndex(currentSample, count: samplesPerPixel, hash: hash)
        let value = sobolSample(index: UInt64(index), dimension: 0, scramble: scramble(hash: UInt32(truncatingIfNeeded: hash >> 32), randomization: randomization))
        dimension += 1
        return value
    }

    public func get2D() -> (x: Float, y: Float) {
        let hash = samplerHash(pixel: pixel, dimension: dimension, seed: seed)
        let index = permuteSampleIndex(currentSample, count: samplesPerPixel, hash: hash)
        let x = sobolSample(index: UInt64(index), dimension: 0, scramble: scramble(hash: UInt32(truncatingIfNeeded: hash), randomization: randomization))
        let y = sobolSample(index: UInt64(index), dimension: 1, scramble: scramble(hash: UInt32(truncatingIfNeeded: hash >> 32), randomization: randomization))
        dimension += 2
        return (x, y)
    }
}

public class ZSobolSampler: Sampler {
    public let samplesPerPixel: Int
    public let seed: UInt32
    public let randomization: SobolRandomization
    private var mortonIndex: UInt64 = 0
    private var dimension = 0

    public init(samplesPerPixel: Int, fullResolution: (x: Int, y: Int), randomization: SobolRandomization = .fastOwen, seed: Int = 0) {
        let requestedSamples = max(1, samplesPerPixel)
        warnSuboptimalSobolSampleCount(requestedSamples)
        self.samplesPerPixel = floorPowerOfTwo(requestedSamples)
        self.randomization = randomization
        self.seed = UInt32(truncatingIfNeeded: seed)
        _ = fullResolution
    }

    public func startPixel(p: (x: Int, y: Int)) {
        mortonIndex = encodeMorton2(x: max(0, p.x), y: max(0, p.y)) * UInt64(samplesPerPixel)
        dimension = 0
    }

    public func startNextSample(sampleIndex: Int) {
        mortonIndex = (mortonIndex / UInt64(samplesPerPixel)) * UInt64(samplesPerPixel) + UInt64(sampleIndex % samplesPerPixel)
        dimension = 0
    }

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        mortonIndex = encodeMorton2(x: max(0, p.x), y: max(0, p.y)) * UInt64(samplesPerPixel) +
            UInt64(sampleIndex % samplesPerPixel)
        self.dimension = max(0, dimension)
    }

    public func get1D() -> Float {
        let index = zSobolSampleIndex(mortonIndex: mortonIndex, dimension: dimension)
        dimension += 1
        let hash = mixBits(UInt64(dimension) ^ UInt64(seed))
        let value = sobolSample(index: index, dimension: 0, scramble: scramble(hash: UInt32(truncatingIfNeeded: hash), randomization: randomization))
        return value
    }

    public func get2D() -> (x: Float, y: Float) {
        let index = zSobolSampleIndex(mortonIndex: mortonIndex, dimension: dimension)
        dimension += 2
        let hash = mixBits(UInt64(dimension) ^ (UInt64(seed) << 32))
        let x = sobolSample(index: index, dimension: 0, scramble: scramble(hash: UInt32(truncatingIfNeeded: hash), randomization: randomization))
        let y = sobolSample(index: index, dimension: 1, scramble: scramble(hash: UInt32(truncatingIfNeeded: hash >> 32), randomization: randomization))
        return (x, y)
    }
}

public class PMJ02BNSampler: Sampler {
    public let samplesPerPixel: Int
    public let seed: UInt32
    private var pixel: (x: Int, y: Int) = (0, 0)
    private var currentSample = 0
    private var dimension = 2

    public init(samplesPerPixel: Int, seed: Int = 0) {
        self.samplesPerPixel = min(max(1, samplesPerPixel), pbrtPMJ02BNMaxSamples)
        self.seed = UInt32(truncatingIfNeeded: seed)
    }

    public func startPixel(p: (x: Int, y: Int)) {
        pixel = p
        currentSample = 0
        dimension = 2
    }

    public func startNextSample(sampleIndex: Int) {
        currentSample = sampleIndex % samplesPerPixel
        dimension = 2
    }

    public func startPixelSample(p: (x: Int, y: Int), sampleIndex: Int, dimension: Int) {
        pixel = p
        currentSample = sampleIndex % samplesPerPixel
        self.dimension = max(2, dimension)
    }

    public func get1D() -> Float {
        let hash = samplerHash(pixel: pixel, dimension: dimension, seed: seed)
        let index = permuteSampleIndex(currentSample, count: samplesPerPixel, hash: hash)
        let delta = blueNoise(pixel: pixel, dimension: dimension, seed: seed)
        dimension += 1
        return min((Float(index) + delta) / Float(samplesPerPixel), 0.99999994)
    }

    public func get2D() -> (x: Float, y: Float) {
        let instance = dimension / 2
        let hash = samplerHash(pixel: pixel, dimension: dimension, seed: seed)
        let index = instance < 5 ? currentSample : permuteSampleIndex(currentSample, count: samplesPerPixel, hash: hash)
        var sample = pmj02Sample(index: index, count: samplesPerPixel, instance: instance)
        sample.x = fract(sample.x + blueNoise(pixel: pixel, dimension: dimension, seed: seed))
        sample.y = fract(sample.y + blueNoise(pixel: pixel, dimension: dimension + 1, seed: seed))
        dimension += 2
        return (min(sample.x, 0.99999994), min(sample.y, 0.99999994))
    }

    public func getPixel2D() -> (x: Float, y: Float) {
        // PBRT uses a dedicated tiled PMJ pixel-sample table here. RayLoom's
        // compact approximation keeps the important sampler contract: pixel
        // samples do not advance the regular time/lens dimension stream.
        var sample = pmj02Sample(index: currentSample, count: samplesPerPixel, instance: 0)
        sample.x = fract(sample.x + blueNoise(pixel: pixel, dimension: 0, seed: seed))
        sample.y = fract(sample.y + blueNoise(pixel: pixel, dimension: 1, seed: seed))
        return (min(sample.x, 0.99999994), min(sample.y, 0.99999994))
    }
}

public enum SobolRandomization: String {
    case none
    case permuteDigits = "permutedigits"
    case fastOwen = "fastowen"
    case owen

    public init(sceneValue: String?) {
        switch sceneValue?.lowercased() {
        case "none":
            self = .none
        case "permutedigits":
            self = .permuteDigits
        case "owen":
            self = .owen
        default:
            self = .fastOwen
        }
    }
}

public func samplerLike(_ prototype: Sampler?,
                        samplesPerPixel: Int,
                        fullResolution: (x: Int, y: Int),
                        preserveStratifiedShape: Bool = false,
                        defaultSeed: Int = 0) -> Sampler {
    let spp = max(1, samplesPerPixel)
    if let halton = prototype as? HaltonSampler {
        return HaltonSampler(samplesPerPixel: spp,
                             fullResolution: simd_int2(Int32(fullResolution.x), Int32(fullResolution.y)),
                             randomization: halton.randomization,
                             seed: Int(halton.seed))
    }
    if prototype is SobolSampler {
        let sobol = prototype as? SobolSampler
        return SobolSampler(samplesPerPixel: spp,
                            fullResolution: fullResolution,
                            randomization: sobol?.randomization ?? .fastOwen,
                            seed: Int(sobol?.seed ?? 0))
    }
    if let padded = prototype as? PaddedSobolSampler {
        return PaddedSobolSampler(samplesPerPixel: spp,
                                  randomization: padded.randomization,
                                  seed: Int(padded.seed))
    }
    if let zsobol = prototype as? ZSobolSampler {
        return ZSobolSampler(samplesPerPixel: spp,
                             fullResolution: fullResolution,
                             randomization: zsobol.randomization,
                             seed: Int(zsobol.seed))
    }
    if let pmj = prototype as? PMJ02BNSampler {
        return PMJ02BNSampler(samplesPerPixel: spp, seed: Int(pmj.seed))
    }
    if let stratified = prototype as? StratifiedSampler {
        if preserveStratifiedShape && stratified.samplesPerPixel == spp {
            return StratifiedSampler(xSamples: stratified.xSamples,
                                     ySamples: stratified.ySamples,
                                     jitter: stratified.jitter,
                                     seed: Int(stratified.seed))
        }
        let side = max(1, Int((Float(spp).squareRoot()).rounded(.down)))
        return StratifiedSampler(xSamples: side,
                                 ySamples: max(1, spp / side),
                                 jitter: stratified.jitter,
                                 seed: Int(stratified.seed))
    }
    if let independent = prototype as? IndependentSampler {
        return IndependentSampler(samplesPerPixel: spp, seed: Int(independent.seed))
    }
    return ZSobolSampler(samplesPerPixel: spp, fullResolution: fullResolution, seed: defaultSeed)
}

private struct SobolDirectionSeed {
    let degree: Int
    let a: UInt32
    let m: [UInt32]
}

private let sobolDirectionSeeds: [SobolDirectionSeed] = [
    SobolDirectionSeed(degree: 1, a: 0, m: [1]),
    SobolDirectionSeed(degree: 2, a: 1, m: [1, 3]),
    SobolDirectionSeed(degree: 3, a: 1, m: [1, 3, 1]),
    SobolDirectionSeed(degree: 3, a: 2, m: [1, 1, 1]),
    SobolDirectionSeed(degree: 4, a: 1, m: [1, 1, 3, 3]),
    SobolDirectionSeed(degree: 4, a: 4, m: [1, 3, 5, 13]),
    SobolDirectionSeed(degree: 5, a: 2, m: [1, 1, 5, 5, 17]),
    SobolDirectionSeed(degree: 5, a: 4, m: [1, 1, 5, 5, 5]),
    SobolDirectionSeed(degree: 5, a: 7, m: [1, 1, 7, 11, 19]),
    SobolDirectionSeed(degree: 5, a: 11, m: [1, 1, 5, 1, 1]),
    SobolDirectionSeed(degree: 5, a: 13, m: [1, 1, 1, 3, 11]),
    SobolDirectionSeed(degree: 5, a: 14, m: [1, 3, 5, 5, 31]),
    SobolDirectionSeed(degree: 6, a: 1, m: [1, 3, 3, 9, 7, 49]),
    SobolDirectionSeed(degree: 6, a: 13, m: [1, 1, 1, 15, 21, 21]),
    SobolDirectionSeed(degree: 6, a: 16, m: [1, 3, 1, 13, 27, 49])
]

private let sobolDirectionCache: [[UInt32]] = {
    var dimensions = [[UInt32]]()
    dimensions.append((0..<32).map { UInt32(1) << UInt32(31 - $0) })

    for seed in sobolDirectionSeeds {
        var v = [UInt32](repeating: 0, count: 32)
        for i in 1...seed.degree {
            v[i - 1] = seed.m[i - 1] << UInt32(32 - i)
        }
        if seed.degree < 32 {
            for i in (seed.degree + 1)...32 {
                var value = v[i - seed.degree - 1] ^ (v[i - seed.degree - 1] >> UInt32(seed.degree))
                if seed.degree > 1 {
                    for k in 1..<seed.degree {
                        if ((seed.a >> UInt32(seed.degree - 1 - k)) & 1) != 0 {
                            value ^= v[i - k - 1]
                        }
                    }
                }
                v[i - 1] = value
            }
        }
        dimensions.append(v)
    }

    return dimensions
}()

private func sobolSample(index: UInt64, dimension: Int, scramble: UInt32) -> Float {
    let directions = sobolDirectionCache[dimension % sobolDirectionCache.count]
    var i = index
    var bit = 0
    var value = scramble

    while i != 0 && bit < directions.count {
        if (i & 1) != 0 {
            value ^= directions[bit]
        }
        i >>= 1
        bit += 1
    }

    return Float(value) * (1.0 / 4294967296.0)
}

private func sobolScramble(pixelIndex: UInt64, dimension: Int) -> UInt32 {
    let dim = UInt64(UInt32(truncatingIfNeeded: dimension))
    var x = (dim &* 0x9E3779B1) ^ (pixelIndex &* 0xBF58476D1CE4E5B9)
    x ^= x >> 30
    x &*= 0xBF58476D1CE4E5B9
    x ^= x >> 27
    x &*= 0x94D049BB133111EB
    x ^= x >> 31
    return UInt32(truncatingIfNeeded: x)
}

private func scramble(hash: UInt32, randomization: SobolRandomization) -> UInt32 {
    randomization == .none ? 0 : hash
}

private func samplerHash(pixel: (x: Int, y: Int), dimension: Int, seed: UInt32) -> UInt64 {
    var x = UInt64(UInt32(truncatingIfNeeded: pixel.x))
    x ^= UInt64(UInt32(truncatingIfNeeded: pixel.y)) << 32
    x ^= UInt64(UInt32(truncatingIfNeeded: dimension)) &* 0x9E3779B97F4A7C15
    x ^= UInt64(seed) &* 0xBF58476D1CE4E5B9
    return mixBits(x)
}

private func permuteSampleIndex(_ index: Int, count: Int, hash: UInt64) -> Int {
    guard count > 1 else { return 0 }
    let offset = Int(hash % UInt64(count))
    let stride = Int((hash >> 32) % UInt64(count)) | 1
    return (index &* stride + offset) % count
}

private func encodeMorton2(x: Int, y: Int) -> UInt64 {
    var xx = UInt64(UInt32(truncatingIfNeeded: x))
    var yy = UInt64(UInt32(truncatingIfNeeded: y))
    xx = (xx | (xx << 16)) & 0x0000FFFF0000FFFF
    xx = (xx | (xx << 8)) & 0x00FF00FF00FF00FF
    xx = (xx | (xx << 4)) & 0x0F0F0F0F0F0F0F0F
    xx = (xx | (xx << 2)) & 0x3333333333333333
    xx = (xx | (xx << 1)) & 0x5555555555555555
    yy = (yy | (yy << 16)) & 0x0000FFFF0000FFFF
    yy = (yy | (yy << 8)) & 0x00FF00FF00FF00FF
    yy = (yy | (yy << 4)) & 0x0F0F0F0F0F0F0F0F
    yy = (yy | (yy << 2)) & 0x3333333333333333
    yy = (yy | (yy << 1)) & 0x5555555555555555
    return xx | (yy << 1)
}

private func zSobolSampleIndex(mortonIndex: UInt64, dimension: Int) -> UInt64 {
    mortonIndex ^ (mixBits((mortonIndex >> 2) ^ (UInt64(dimension) &* 0x55555555)) & 0xFFFF)
}

private func pmj02Sample(index: Int, count: Int, instance: Int) -> (x: Float, y: Float) {
    let side = max(1, Int(ceil(sqrt(Double(count)))))
    let permuted = permuteSampleIndex(index, count: max(1, count), hash: mixBits(UInt64(instance + 1) &* 0xD1B54A32D192ED03))
    let sx = permuted % side
    let sy = (permuted / side) % side
    let jx = radicalInverseBase2(UInt32(truncatingIfNeeded: permuted ^ (instance &* 0x45d9f3b)))
    let jy = radicalInverseBase2(UInt32(truncatingIfNeeded: permuted &* 0x27d4eb2d ^ instance))
    return ((Float(sx) + jx) / Float(side), (Float(sy) + jy) / Float(side))
}

private func radicalInverseBase2(_ value: UInt32) -> Float {
    var x = value
    x = (x << 16) | (x >> 16)
    x = ((x & 0x00ff00ff) << 8) | ((x & 0xff00ff00) >> 8)
    x = ((x & 0x0f0f0f0f) << 4) | ((x & 0xf0f0f0f0) >> 4)
    x = ((x & 0x33333333) << 2) | ((x & 0xcccccccc) >> 2)
    x = ((x & 0x55555555) << 1) | ((x & 0xaaaaaaaa) >> 1)
    return Float(x) * (1.0 / 4294967296.0)
}

private func blueNoise(pixel: (x: Int, y: Int), dimension: Int, seed: UInt32) -> Float {
    Float(UInt32(truncatingIfNeeded: samplerHash(pixel: pixel, dimension: dimension, seed: seed))) * (1.0 / 4294967296.0)
}

private func fract(_ value: Float) -> Float {
    value - floor(value)
}

private func mixBits(_ value: UInt64) -> UInt64 {
    var x = value
    x ^= x >> 30
    x &*= 0xBF58476D1CE4E5B9
    x ^= x >> 27
    x &*= 0x94D049BB133111EB
    x ^= x >> 31
    return x
}
