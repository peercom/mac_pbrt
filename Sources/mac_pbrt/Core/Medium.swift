import Foundation
import simd

public protocol Medium {
    // Media parameters
}

public struct HomogeneousMedium: Medium {
    public let sigma_a: Spectrumf
    public let sigma_s: Spectrumf
    public let sigma_t: Spectrumf
    public let g: Float

    public init(sigma_a: Spectrumf, sigma_s: Spectrumf, g: Float) {
        self.sigma_a = sigma_a
        self.sigma_s = sigma_s
        self.sigma_t = sigma_a + sigma_s
        self.g = g
    }
}
