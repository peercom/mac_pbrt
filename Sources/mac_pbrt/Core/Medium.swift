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

public struct GridMedium: Medium {
    public let sigma_a: Spectrumf
    public let sigma_s: Spectrumf
    public let g: Float
    public let densityGrid: [Float]
    public let nx: Int, ny: Int, nz: Int
    public let maxDensity: Float
    public let mediumToWorld: simd_float4x4
    public let worldToMedium: simd_float4x4
    public let scale: Float

    public init(sigma_a: Spectrumf, sigma_s: Spectrumf, g: Float,
                densityGrid: [Float], nx: Int, ny: Int, nz: Int,
                mediumToWorld: simd_float4x4, worldToMedium: simd_float4x4, scale: Float) {
        self.sigma_a = sigma_a
        self.sigma_s = sigma_s
        self.g = g
        self.densityGrid = densityGrid
        self.nx = nx; self.ny = ny; self.nz = nz
        self.maxDensity = (densityGrid.max() ?? 1.0) * scale
        self.scale = scale
        self.mediumToWorld = mediumToWorld
        self.worldToMedium = worldToMedium
    }
}
