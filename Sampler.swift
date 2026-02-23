import Foundation

public protocol Sampler {
    var samplesPerPixel: Int { get }
    func get1D() -> Float
    func get2D() -> (x: Float, y: Float)
    func startPixel(p: (x: Int, y: Int))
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
