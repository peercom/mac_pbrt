import Foundation
import simd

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
            let z0 = max(0, bz * blockSize - 1)
            let z1 = min(bz * blockSize + blockSize + 1, nz)
            for by in 0..<my {
                let y0 = max(0, by * blockSize - 1)
                let y1 = min(by * blockSize + blockSize + 1, ny)
                for bx in 0..<mx {
                    let x0 = max(0, bx * blockSize - 1)
                    let x1 = min(bx * blockSize + blockSize + 1, nx)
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
        var maxSigmaT: Float = 0
        var grid = [Float](repeating: 0, count: mx * my * mz)
        for bz in 0..<mz {
            let z0 = max(0, bz * blockSize - 1)
            let z1 = min(bz * blockSize + blockSize + 1, nz)
            for by in 0..<my {
                let y0 = max(0, by * blockSize - 1)
                let y1 = min(by * blockSize + blockSize + 1, ny)
                for bx in 0..<mx {
                    let x0 = max(0, bx * blockSize - 1)
                    let x1 = min(bx * blockSize + blockSize + 1, nx)
                    var blockMax: Float = 0
                    for z in z0..<z1 {
                        for y in y0..<y1 {
                            for x in x0..<x1 {
                                let i = x + nx * (y + ny * z)
                                let a = sigmaAGrid[i].toSIMD3()
                                let s = sigmaSGrid[i].toSIMD3()
                                let t = a + s
                                let m = max(t.x, max(t.y, t.z)) * scale
                                blockMax = max(blockMax, m)
                                maxSigmaT = max(maxSigmaT, m)
                            }
                        }
                    }
                    grid[bx + mx * (by + my * bz)] = blockMax
                }
            }
        }
        self.maxSigmaT = maxSigmaT
        self.majorantGrid = grid
        self.majorantRes = (mx, my, mz)
    }
}
