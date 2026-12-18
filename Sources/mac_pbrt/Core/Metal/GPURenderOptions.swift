import Foundation

enum GPURenderOptions {
    static let disablePixelJitter: UInt32 = 1
    static let disableWavelengthJitter: UInt32 = 2
    static let regularizePathBSDFs: UInt32 = 4
    static let lightSamplerShift: UInt32 = 3
    static let lightSamplerMask: UInt32 = 3
    static let independentSampler: UInt32 = 32
    static let gpuDiagnostics: UInt32 = 64
    /// Bits 24-29: n, where the shaders' fixed ray offsets are multiplied by 2^-n.
    static let rayEpsilonShift: UInt32 = 24
    static let rayEpsilonMask: UInt32 = 63

    /// The shaders offset spawned rays by small constants chosen for scenes about a
    /// unit or more across. pbrt-v4 offsets by the hit's floating-point error bounds,
    /// which scale with the coordinates, so a scene modelled at a much smaller scale
    /// needs proportionally smaller offsets. `extent` is the largest coordinate
    /// magnitude of the scene and camera; the result is n with 2^-n <= extent, 0 for
    /// extents of one unit or more.
    static func rayEpsilonExponent(sceneExtent extent: Float) -> UInt32 {
        guard extent.isFinite, extent > 0, extent < 1 else { return 0 }
        let n = (-log2(extent)).rounded(.up)
        return UInt32(min(max(n, 0), 40))
    }

    static func lightSamplerModeBits(_ strategy: String) -> UInt32 {
        switch strategy.lowercased() {
        case "uniform":
            return 1
        case "power":
            return 2
        case "bvh", "exhaustive":
            return 0
        default:
            return 0
        }
    }

    static func pack(_ options: RenderOptions,
                     usesIndependentSampler: Bool,
                     enableGPUDiagnostics: Bool = false,
                     rayEpsilonExponent: UInt32 = 0) -> UInt32 {
        var bits: UInt32 = (min(rayEpsilonExponent, rayEpsilonMask)) << rayEpsilonShift
        if options.disablePixelJitter {
            bits |= disablePixelJitter
        }
        if options.disableWavelengthJitter {
            bits |= disableWavelengthJitter
        }
        if options.regularizePathBSDFs {
            bits |= regularizePathBSDFs
        }
        bits |= lightSamplerModeBits(options.lightSamplerStrategy) << lightSamplerShift
        if usesIndependentSampler {
            bits |= independentSampler
        }
        if enableGPUDiagnostics {
            bits |= gpuDiagnostics
        }
        return bits
    }
}
