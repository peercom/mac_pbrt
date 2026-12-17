import Foundation
import simd

/// Voxels that can influence a majorant cell. The GPU DDA splits [0,1] into
/// `cellCount` equal cells, so cell `cell` spans voxel coordinates
/// [cell/cellCount * n, (cell+1)/cellCount * n]; as in PBRT v4's
/// SampledGrid::MaxValue the range is widened for trilinear interpolation,
/// plus one more voxel to cover half-voxel sampling offsets.
func majorantVoxelRange(cell: Int, cellCount: Int, voxelCount: Int) -> Range<Int> {
    let lo = Float(cell) / Float(cellCount) * Float(voxelCount) - 0.5
    let hi = Float(cell + 1) / Float(cellCount) * Float(voxelCount) - 0.5
    let lower = max(0, Int(lo.rounded(.down)) - 1)
    let upper = min(voxelCount - 1, Int(hi.rounded(.down)) + 2)
    return lower..<max(lower, upper + 1)
}

public protocol Medium {
    // Media parameters
}

public struct HomogeneousMedium: Medium {
    public let sigma_a: Spectrumf
    public let sigma_s: Spectrumf
    public let sigma_t: Spectrumf
    public let le: Spectrumf
    public let leScale: Float
    public let g: Float

    public init(sigma_a: Spectrumf, sigma_s: Spectrumf, le: Spectrumf = Spectrumf(constant: 0.0), leScale: Float = 1.0, g: Float) {
        self.sigma_a = sigma_a
        self.sigma_s = sigma_s
        self.sigma_t = sigma_a + sigma_s
        self.le = le
        self.leScale = leScale
        self.g = g
    }
}

/// Sampling geometry of a temperature field on a different voxel lattice.
public struct TemperatureGridMapping {
    public let dimensions: SIMD3<Int32>
    public let mediumToTexture: simd_float4x4
}

public struct GridMedium: Medium {
    public let sigma_a: Spectrumf
    public let sigma_s: Spectrumf
    public let le: Spectrumf
    public let leScale: Float
    public let leScaleGrid: [Float]
    public let temperatureGrid: [Float]
    public let temperatureMapping: TemperatureGridMapping?
    public let temperatureUsesDensityGrid: Bool
    public let temperatureScale: Float
    public let temperatureOffset: Float
    public let g: Float
    public let densityGrid: [Float]
    public let nx: Int, ny: Int, nz: Int
    public let maxDensity: Float
    public let mediumToWorld: simd_float4x4
    public let worldToMedium: simd_float4x4
    public let textureCoordOffset: simd_float3
    public let scale: Float
    public let majorantGrid: [Float]
    public let majorantRes: (Int, Int, Int)
    public let usesHomogeneousMajorant: Bool

    public init(sigma_a: Spectrumf, sigma_s: Spectrumf,
                le: Spectrumf = Spectrumf(constant: 0.0), leScale: Float = 1.0, leScaleGrid: [Float] = [],
                temperatureGrid: [Float] = [], temperatureMapping: TemperatureGridMapping? = nil,
                temperatureUsesDensityGrid: Bool = false,
                temperatureScale: Float = 1.0, temperatureOffset: Float = 0.0,
                g: Float,
                densityGrid: [Float], nx: Int, ny: Int, nz: Int,
                mediumToWorld: simd_float4x4, worldToMedium: simd_float4x4, scale: Float,
                homogeneousMajorantDensity: Float? = nil,
                textureCoordOffset: simd_float3 = .zero) {
        self.sigma_a = sigma_a
        self.sigma_s = sigma_s
        self.le = le
        self.leScale = leScale
        self.leScaleGrid = leScaleGrid
        self.temperatureGrid = temperatureGrid
        self.temperatureMapping = temperatureMapping
        self.temperatureUsesDensityGrid = temperatureUsesDensityGrid
        self.temperatureScale = temperatureScale
        self.temperatureOffset = temperatureOffset
        self.g = g
        self.densityGrid = densityGrid
        self.nx = nx; self.ny = ny; self.nz = nz
        self.usesHomogeneousMajorant = homogeneousMajorantDensity != nil
        self.maxDensity = (homogeneousMajorantDensity ?? (densityGrid.max() ?? 1.0)) * scale
        self.scale = scale
        self.mediumToWorld = mediumToWorld
        self.worldToMedium = worldToMedium
        self.textureCoordOffset = textureCoordOffset

        // Build per-block majorant grid (8³ voxel blocks)
        let blockSize = 8
        let mx = (nx + blockSize - 1) / blockSize
        let my = (ny + blockSize - 1) / blockSize
        let mz = (nz + blockSize - 1) / blockSize
        var grid = [Float](repeating: 0, count: mx * my * mz)
        for bz in 0..<mz {
            // Pad by 1 voxel on each side to cover trilinear interpolation at block boundaries
            let zRange = majorantVoxelRange(cell: bz, cellCount: mz, voxelCount: nz)
            let z0 = zRange.lowerBound
            let z1 = zRange.upperBound
            for by in 0..<my {
                let yRange = majorantVoxelRange(cell: by, cellCount: my, voxelCount: ny)
                let y0 = yRange.lowerBound
                let y1 = yRange.upperBound
                for bx in 0..<mx {
                    let xRange = majorantVoxelRange(cell: bx, cellCount: mx, voxelCount: nx)
                    let x0 = xRange.lowerBound
                    let x1 = xRange.upperBound
                    if let homogeneousMajorantDensity {
                        grid[bx + mx * (by + my * bz)] = homogeneousMajorantDensity * scale
                    } else {
                        var dMax: Float = 0
                        for z in z0..<z1 {
                            for y in y0..<y1 {
                                for x in x0..<x1 {
                                    let d = densityGrid[x + nx * (y + ny * z)]
                                    if d > dMax { dMax = d }
                                }
                            }
                        }
                        grid[bx + mx * (by + my * bz)] = dMax * scale
                    }
                }
            }
        }
        self.majorantGrid = grid
        self.majorantRes = (mx, my, mz)
    }
}

public struct RGBGridMedium: Medium {
    public let sigmaAGrid: [Spectrumf]
    public let sigmaSGrid: [Spectrumf]
    public let leGrid: [Spectrumf]
    public let leScale: Float
    public let g: Float
    public let nx: Int, ny: Int, nz: Int
    public let maxSigmaT: Float
    public let mediumToWorld: simd_float4x4
    public let worldToMedium: simd_float4x4
    public let scale: Float
    public let majorantGrid: [Float]
    public let majorantRes: (Int, Int, Int)

    public init(sigmaAGrid: [Spectrumf], sigmaSGrid: [Spectrumf], leGrid: [Spectrumf] = [], leScale: Float = 1.0, g: Float,
                nx: Int, ny: Int, nz: Int,
                mediumToWorld: simd_float4x4, worldToMedium: simd_float4x4, scale: Float) {
        self.sigmaAGrid = sigmaAGrid
        self.sigmaSGrid = sigmaSGrid
        self.leGrid = leGrid
        self.leScale = leScale
        self.g = g
        self.nx = nx; self.ny = ny; self.nz = nz
        self.scale = scale
        self.mediumToWorld = mediumToWorld
        self.worldToMedium = worldToMedium

        let blockSize = 8
        let mx = (nx + blockSize - 1) / blockSize
        let my = (ny + blockSize - 1) / blockSize
        let mz = (nz + blockSize - 1) / blockSize
        // pbrt-v4 RGBGridMedium: the majorant of a cell is the largest value the
        // sigma_a spectrum takes plus the largest value the sigma_s spectrum takes.
        // An RGBUnboundedSpectrum can reach up to twice its largest RGB component at
        // some wavelength, so the RGB maximum alone is not a bound.
        func spectrumMax(_ rgb: SIMD3<Float>) -> Float {
            let m = max(rgb.x, max(rgb.y, rgb.z))
            if m <= 0 { return 0 }
            if rgb.x == rgb.y && rgb.y == rgb.z { return m }
            let unitScale = 2 * m
            return unitScale * RGBToSpectrumTable.shared(rgb / unitScale).maxValue()
        }
        let voxelCount = nx * ny * nz
        var voxelMaxA = [Float](repeating: 0, count: voxelCount)
        var voxelMaxS = [Float](repeating: 0, count: voxelCount)
        for i in 0..<min(voxelCount, min(sigmaAGrid.count, sigmaSGrid.count)) {
            voxelMaxA[i] = spectrumMax(sigmaAGrid[i].toSIMD3())
            voxelMaxS[i] = spectrumMax(sigmaSGrid[i].toSIMD3())
        }
        var maxSigmaT: Float = 0
        var grid = [Float](repeating: 0, count: mx * my * mz)
        for bz in 0..<mz {
            let zRange = majorantVoxelRange(cell: bz, cellCount: mz, voxelCount: nz)
            let z0 = zRange.lowerBound
            let z1 = zRange.upperBound
            for by in 0..<my {
                let yRange = majorantVoxelRange(cell: by, cellCount: my, voxelCount: ny)
                let y0 = yRange.lowerBound
                let y1 = yRange.upperBound
                for bx in 0..<mx {
                    let xRange = majorantVoxelRange(cell: bx, cellCount: mx, voxelCount: nx)
                    let x0 = xRange.lowerBound
                    let x1 = xRange.upperBound
                    var blockMaxA: Float = 0
                    var blockMaxS: Float = 0
                    for z in z0..<z1 {
                        for y in y0..<y1 {
                            for x in x0..<x1 {
                                let i = x + nx * (y + ny * z)
                                blockMaxA = max(blockMaxA, voxelMaxA[i])
                                blockMaxS = max(blockMaxS, voxelMaxS[i])
                            }
                        }
                    }
                    let blockMax = (blockMaxA + blockMaxS) * scale
                    maxSigmaT = max(maxSigmaT, blockMax)
                    grid[bx + mx * (by + my * bz)] = blockMax
                }
            }
        }
        self.maxSigmaT = maxSigmaT
        self.majorantGrid = grid
        self.majorantRes = (mx, my, mz)
    }
}

/// Measured scattering coefficients (mm^-1), ported from PBRT v4's
/// `GetMediumScatteringProperties` (media.cpp). PBRT uses the values as-is.
public enum MediumScatteringPresets {
    private static let table: [String: (sigmaPrimeS: SIMD3<Float>, sigmaA: SIMD3<Float>)] = [
        "Apple": (sigmaPrimeS: SIMD3<Float>(2.29, 2.39, 1.97), sigmaA: SIMD3<Float>(0.0030, 0.0034, 0.046)),
        "Chicken1": (sigmaPrimeS: SIMD3<Float>(0.15, 0.21, 0.38), sigmaA: SIMD3<Float>(0.015, 0.077, 0.19)),
        "Chicken2": (sigmaPrimeS: SIMD3<Float>(0.19, 0.25, 0.32), sigmaA: SIMD3<Float>(0.018, 0.088, 0.20)),
        "Cream": (sigmaPrimeS: SIMD3<Float>(7.38, 5.47, 3.15), sigmaA: SIMD3<Float>(0.0002, 0.0028, 0.0163)),
        "Ketchup": (sigmaPrimeS: SIMD3<Float>(0.18, 0.07, 0.03), sigmaA: SIMD3<Float>(0.061, 0.97, 1.45)),
        "Marble": (sigmaPrimeS: SIMD3<Float>(2.19, 2.62, 3.00), sigmaA: SIMD3<Float>(0.0021, 0.0041, 0.0071)),
        "Potato": (sigmaPrimeS: SIMD3<Float>(0.68, 0.70, 0.55), sigmaA: SIMD3<Float>(0.0024, 0.0090, 0.12)),
        "Skimmilk": (sigmaPrimeS: SIMD3<Float>(0.70, 1.22, 1.90), sigmaA: SIMD3<Float>(0.0014, 0.0025, 0.0142)),
        "Skin1": (sigmaPrimeS: SIMD3<Float>(0.74, 0.88, 1.01), sigmaA: SIMD3<Float>(0.032, 0.17, 0.48)),
        "Skin2": (sigmaPrimeS: SIMD3<Float>(1.09, 1.59, 1.79), sigmaA: SIMD3<Float>(0.013, 0.070, 0.145)),
        "Spectralon": (sigmaPrimeS: SIMD3<Float>(11.6, 20.4, 14.9), sigmaA: SIMD3<Float>(0.00, 0.00, 0.00)),
        "Wholemilk": (sigmaPrimeS: SIMD3<Float>(2.55, 3.21, 3.77), sigmaA: SIMD3<Float>(0.0011, 0.0024, 0.014)),
        "Lowfat Milk": (sigmaPrimeS: SIMD3<Float>(0.89187, 1.5136, 2.532), sigmaA: SIMD3<Float>(0.002875, 0.00575, 0.0115)),
        "Reduced Milk": (sigmaPrimeS: SIMD3<Float>(2.4858, 3.1669, 4.5214), sigmaA: SIMD3<Float>(0.0025556, 0.0051111, 0.012778)),
        "Regular Milk": (sigmaPrimeS: SIMD3<Float>(4.5513, 5.8294, 7.136), sigmaA: SIMD3<Float>(0.0015333, 0.0046, 0.019933)),
        "Espresso": (sigmaPrimeS: SIMD3<Float>(0.72378, 0.84557, 1.0247), sigmaA: SIMD3<Float>(4.7984, 6.5751, 8.8493)),
        "Mint Mocha Coffee": (sigmaPrimeS: SIMD3<Float>(0.31602, 0.38538, 0.48131), sigmaA: SIMD3<Float>(3.772, 5.8228, 7.82)),
        "Lowfat Soy Milk": (sigmaPrimeS: SIMD3<Float>(0.30576, 0.34233, 0.61664), sigmaA: SIMD3<Float>(0.0014375, 0.0071875, 0.035937)),
        "Regular Soy Milk": (sigmaPrimeS: SIMD3<Float>(0.59223, 0.73866, 1.4693), sigmaA: SIMD3<Float>(0.0019167, 0.0095833, 0.065167)),
        "Lowfat Chocolate Milk": (sigmaPrimeS: SIMD3<Float>(0.64925, 0.83916, 1.1057), sigmaA: SIMD3<Float>(0.0115, 0.0368, 0.1564)),
        "Regular Chocolate Milk": (sigmaPrimeS: SIMD3<Float>(1.4585, 2.1289, 2.9527), sigmaA: SIMD3<Float>(0.010063, 0.043125, 0.14375)),
        "Coke": (sigmaPrimeS: SIMD3<Float>(8.9053e-05, 8.372e-05, 0), sigmaA: SIMD3<Float>(0.10014, 0.16503, 0.2468)),
        "Pepsi": (sigmaPrimeS: SIMD3<Float>(6.1697e-05, 4.2564e-05, 0), sigmaA: SIMD3<Float>(0.091641, 0.14158, 0.20729)),
        "Sprite": (sigmaPrimeS: SIMD3<Float>(6.0306e-06, 6.4139e-06, 6.5504e-06), sigmaA: SIMD3<Float>(0.001886, 0.0018308, 0.0020025)),
        "Gatorade": (sigmaPrimeS: SIMD3<Float>(0.0024574, 0.003007, 0.0037325), sigmaA: SIMD3<Float>(0.024794, 0.019289, 0.008878)),
        "Chardonnay": (sigmaPrimeS: SIMD3<Float>(1.7982e-05, 1.3758e-05, 1.2023e-05), sigmaA: SIMD3<Float>(0.010782, 0.011855, 0.023997)),
        "White Zinfandel": (sigmaPrimeS: SIMD3<Float>(1.7501e-05, 1.9069e-05, 1.288e-05), sigmaA: SIMD3<Float>(0.012072, 0.016184, 0.019843)),
        "Merlot": (sigmaPrimeS: SIMD3<Float>(2.1129e-05, 0, 0), sigmaA: SIMD3<Float>(0.11632, 0.25191, 0.29434)),
        "Budweiser Beer": (sigmaPrimeS: SIMD3<Float>(2.4356e-05, 2.4079e-05, 1.0564e-05), sigmaA: SIMD3<Float>(0.011492, 0.024911, 0.057786)),
        "Coors Light Beer": (sigmaPrimeS: SIMD3<Float>(5.0922e-05, 4.301e-05, 0), sigmaA: SIMD3<Float>(0.006164, 0.013984, 0.034983)),
        "Clorox": (sigmaPrimeS: SIMD3<Float>(0.0024035, 0.0031373, 0.003991), sigmaA: SIMD3<Float>(0.0033542, 0.014892, 0.026297)),
        "Apple Juice": (sigmaPrimeS: SIMD3<Float>(0.00013612, 0.00015836, 0.000227), sigmaA: SIMD3<Float>(0.012957, 0.023741, 0.052184)),
        "Cranberry Juice": (sigmaPrimeS: SIMD3<Float>(0.00010402, 0.00011646, 7.8139e-05), sigmaA: SIMD3<Float>(0.039437, 0.094223, 0.12426)),
        "Grape Juice": (sigmaPrimeS: SIMD3<Float>(5.382e-05, 0, 0), sigmaA: SIMD3<Float>(0.10404, 0.23958, 0.29325)),
        "Ruby Grapefruit Juice": (sigmaPrimeS: SIMD3<Float>(0.011002, 0.010927, 0.011036), sigmaA: SIMD3<Float>(0.085867, 0.18314, 0.25262)),
        "White Grapefruit Juice": (sigmaPrimeS: SIMD3<Float>(0.22826, 0.23998, 0.32748), sigmaA: SIMD3<Float>(0.0138, 0.018831, 0.056781)),
        "Shampoo": (sigmaPrimeS: SIMD3<Float>(0.0007176, 0.0008303, 0.0009016), sigmaA: SIMD3<Float>(0.014107, 0.045693, 0.061717)),
        "Strawberry Shampoo": (sigmaPrimeS: SIMD3<Float>(0.00015671, 0.00015947, 1.518e-05), sigmaA: SIMD3<Float>(0.01449, 0.05796, 0.075823)),
        "Head & Shoulders Shampoo": (sigmaPrimeS: SIMD3<Float>(0.023805, 0.028804, 0.034306), sigmaA: SIMD3<Float>(0.084621, 0.15688, 0.20365)),
        "Lemon Tea Powder": (sigmaPrimeS: SIMD3<Float>(0.040224, 0.045264, 0.051081), sigmaA: SIMD3<Float>(2.4288, 4.5757, 7.2127)),
        "Orange Powder": (sigmaPrimeS: SIMD3<Float>(0.00015617, 0.00017482, 0.0001762), sigmaA: SIMD3<Float>(0.001449, 0.003441, 0.007863)),
        "Pink Lemonade Powder": (sigmaPrimeS: SIMD3<Float>(0.00012103, 0.00013073, 0.00012528), sigmaA: SIMD3<Float>(0.001165, 0.002366, 0.003195)),
        "Cappuccino Powder": (sigmaPrimeS: SIMD3<Float>(1.8436, 2.5851, 2.1662), sigmaA: SIMD3<Float>(35.844, 49.547, 61.084)),
        "Salt Powder": (sigmaPrimeS: SIMD3<Float>(0.027333, 0.032451, 0.031979), sigmaA: SIMD3<Float>(0.28415, 0.3257, 0.34148)),
        "Sugar Powder": (sigmaPrimeS: SIMD3<Float>(0.00022272, 0.00025513, 0.000271), sigmaA: SIMD3<Float>(0.012638, 0.031051, 0.050124)),
        "Suisse Mocha Powder": (sigmaPrimeS: SIMD3<Float>(2.7979, 3.5452, 4.3365), sigmaA: SIMD3<Float>(17.502, 27.004, 35.433)),
        "Pacific Ocean Surface Water": (sigmaPrimeS: SIMD3<Float>(0.0001764, 0.00032095, 0.00019617), sigmaA: SIMD3<Float>(0.031845, 0.031324, 0.030147)),
    ]

    /// Returns (sigma_a, sigma_s) for a named preset, or nil if it is unknown.
    public static func lookup(_ name: String) -> (sigmaA: Spectrumf, sigmaS: Spectrumf)? {
        guard let entry = table[name] else { return nil }
        return (Spectrumf(values: [entry.sigmaA.x, entry.sigmaA.y, entry.sigmaA.z, 1.0]),
                Spectrumf(values: [entry.sigmaPrimeS.x, entry.sigmaPrimeS.y, entry.sigmaPrimeS.z, 1.0]))
    }

    /// PBRT's `Spectrum::Scale` for a medium coefficient: scales the RGB
    /// components and any tabulated spectral values, leaving alpha untouched.
    public static func scaled(_ spectrum: Spectrumf, by scale: Float) -> Spectrumf {
        guard scale != 1 else { return spectrum }
        var result = spectrum
        for i in 0..<3 { result.values[i] *= scale }
        if let pairs = spectrum.spectralPairs {
            var scaledPairs = pairs
            var i = 1
            while i < scaledPairs.count {
                scaledPairs[i] *= scale
                i += 2
            }
            result.spectralPairs = scaledPairs
        }
        return result
    }
}
