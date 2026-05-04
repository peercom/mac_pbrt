import Foundation

public protocol Sampler {
    var samplesPerPixel: Int { get }
    func get1D() -> Float
    func get2D() -> (x: Float, y: Float)
    func startPixel(p: (x: Int, y: Int))
    func startNextSample(sampleIndex: Int)
}

public extension Sampler {
    func startNextSample(sampleIndex: Int) {}
}

public class IndependentSampler: Sampler {
    public let samplesPerPixel: Int
    private var rng = SystemRandomNumberGenerator()

    public init(samplesPerPixel: Int) {
        self.samplesPerPixel = samplesPerPixel
    }

    public func startPixel(p: (x: Int, y: Int)) {
        // No state needed for independent sampler
    }

    public func get1D() -> Float {
        Float.random(in: 0..<1, using: &rng)
    }

    public func get2D() -> (x: Float, y: Float) {
        (get1D(), get1D())
    }
}

public class StratifiedSampler: Sampler {
    public let samplesPerPixel: Int
    private let xSamples: Int
    private let ySamples: Int
    private let jitter: Bool
    private var rng = SystemRandomNumberGenerator()
    private var currentSample = 0
    private var dimension = 0

    public init(xSamples: Int, ySamples: Int, jitter: Bool = true) {
        self.xSamples = max(1, xSamples)
        self.ySamples = max(1, ySamples)
        self.samplesPerPixel = self.xSamples * self.ySamples
        self.jitter = jitter
    }

    public func startPixel(p: (x: Int, y: Int)) {
        currentSample = 0
        dimension = 0
    }

    public func startNextSample(sampleIndex: Int) {
        currentSample = sampleIndex % samplesPerPixel
        dimension = 0
    }

    public func get1D() -> Float {
        let stratum = (currentSample + dimension) % samplesPerPixel
        let delta = jitter ? Float.random(in: 0..<1, using: &rng) : 0.5
        dimension += 1
        return min((Float(stratum) + delta) / Float(samplesPerPixel), 0.99999994)
    }

    public func get2D() -> (x: Float, y: Float) {
        let x = currentSample % xSamples
        let y = (currentSample / xSamples) % ySamples
        let jx = jitter ? Float.random(in: 0..<1, using: &rng) : 0.5
        let jy = jitter ? Float.random(in: 0..<1, using: &rng) : 0.5
        dimension += 2
        return (min((Float(x) + jx) / Float(xSamples), 0.99999994),
                min((Float(y) + jy) / Float(ySamples), 0.99999994))
    }
}

public class SobolSampler: Sampler {
    public let samplesPerPixel: Int
    private let fullResolution: (x: Int, y: Int)
    private var pixel: (x: Int, y: Int) = (0, 0)
    private var currentSample = 0
    private var dimension = 0

    public init(samplesPerPixel: Int, fullResolution: (x: Int, y: Int)) {
        self.samplesPerPixel = max(1, samplesPerPixel)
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

    private func sample(dimension: Int) -> Float {
        let pixelIndex = UInt64(max(0, pixel.y) * fullResolution.x + max(0, pixel.x))
        let index = pixelIndex * UInt64(samplesPerPixel) + UInt64(currentSample)
        let scramble = sobolScramble(pixelIndex: pixelIndex, dimension: dimension)
        return min(sobolSample(index: index, dimension: dimension, scramble: scramble), 0.99999994)
    }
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
