enum GPURenderOptions {
    static let disablePixelJitter: UInt32 = 1
    static let disableWavelengthJitter: UInt32 = 2
    static let regularizePathBSDFs: UInt32 = 4
    static let lightSamplerShift: UInt32 = 3
    static let lightSamplerMask: UInt32 = 3
    static let independentSampler: UInt32 = 32
    static let gpuDiagnostics: UInt32 = 64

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
                     enableGPUDiagnostics: Bool = false) -> UInt32 {
        var bits: UInt32 = 0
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
