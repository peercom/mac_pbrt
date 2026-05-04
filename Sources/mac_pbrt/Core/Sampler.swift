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
