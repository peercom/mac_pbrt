import Foundation
import simd

/// Result of packing measured BRDF data for GPU upload.
public struct MeasuredBRDFGPUData {
    public let header: GPU_MeasuredBRDF
    public let floatData: [Float]
}

/// Builds PiecewiseLinear2D tables from raw BRDF data and packs them for GPU.
///
/// Follows the Dupuy-Jakob 2018 parameterization used by pbrt-v4.
/// Tables with CDFs (vndf, luminance) support Sample/Invert on GPU.
/// Tables without CDFs (ndf, sigma, rgb) support Evaluate only.
public struct MeasuredBRDFBuilder {

    /// Build GPU-ready data from loaded BRDF.
    public static func build(from bsdf: BSDFData) -> MeasuredBRDFGPUData {
        var floats: [Float] = []

        func appendData(_ arr: [Float]) -> UInt32 {
            let offset = UInt32(floats.count)
            floats.append(contentsOf: arr)
            return offset
        }

        // --- NDF (Dim=0, eval only) ---
        let ndfNorm = normalizeEvalOnly(data: bsdf.ndf, xSize: bsdf.ndfXSize, ySize: bsdf.ndfYSize, slices: 1)
        let ndfOffset = appendData(ndfNorm)

        // --- Sigma (Dim=0, eval only) ---
        let sigmaNorm = normalizeEvalOnly(data: bsdf.sigma, xSize: bsdf.ndfXSize, ySize: bsdf.ndfYSize, slices: 1)
        let sigmaOffset = appendData(sigmaNorm)

        // --- VNDF (Dim=2, with CDFs) ---
        let vndfSlices = bsdf.nPhi * bsdf.nTheta
        let _ = bsdf.vndfXSize * bsdf.vndfYSize
        let vndfCDF = buildCDFs(data: bsdf.vndf, xSize: bsdf.vndfXSize, ySize: bsdf.vndfYSize, slices: vndfSlices)
        let vndfDataOffset = appendData(vndfCDF.data)
        let vndfCondOffset = appendData(vndfCDF.conditionalCDF)
        let vndfMargOffset = appendData(vndfCDF.marginalCDF)

        // --- Luminance (Dim=2, with CDFs) ---
        let lumCDF = buildCDFs(data: bsdf.luminance, xSize: bsdf.lumXSize, ySize: bsdf.lumYSize, slices: vndfSlices)
        let lumDataOffset = appendData(lumCDF.data)
        let lumCondOffset = appendData(lumCDF.conditionalCDF)
        let lumMargOffset = appendData(lumCDF.marginalCDF)

        // --- RGB (Dim=3, eval only) ---
        // RGB has 3 channels as an extra parameter dimension.
        // Total slices = nPhi * nTheta * 3
        let rgbSlices = bsdf.nPhi * bsdf.nTheta * 3
        let rgbNorm = normalizeEvalOnly(data: bsdf.rgb, xSize: bsdf.rgbXSize, ySize: bsdf.rgbYSize, slices: rgbSlices)
        let rgbDataOffset = appendData(rgbNorm)

        // --- Spectra (Dim=3, eval only) ---
        // Spectral measured files are evaluated at render wavelengths on GPU.
        let hasSpectra = !bsdf.spectra.isEmpty && !bsdf.wavelengths.isEmpty
        let spectraDataOffset: UInt32
        let wavelengthsOffset: UInt32
        if hasSpectra {
            let spectraSlices = bsdf.nPhi * bsdf.nTheta * bsdf.wavelengths.count
            let spectraNorm = normalizeEvalOnly(
                data: bsdf.spectra,
                xSize: bsdf.spectraXSize,
                ySize: bsdf.spectraYSize,
                slices: spectraSlices)
            spectraDataOffset = appendData(spectraNorm)
            wavelengthsOffset = appendData(bsdf.wavelengths)
        } else {
            spectraDataOffset = 0
            wavelengthsOffset = 0
        }

        // --- Parameter values ---
        let thetaOffset = appendData(bsdf.thetaI)
        let phiOffset = appendData(bsdf.phiI)

        // Compute param strides for Dim=2 (vndf/luminance)
        // Iteration order: i = Dim-1 downto 0
        // For [phi_i, theta_i]: stride computed as in pbrt PiecewiseLinear2D ctor
        var slicesAcc: UInt32 = 1
        var thetaStride: UInt32 = 0
        var phiStride: UInt32 = 0

        // i=1 (theta_i, innermost)
        if bsdf.nTheta > 1 {
            thetaStride = slicesAcc
        }
        slicesAcc *= UInt32(bsdf.nTheta)
        // i=0 (phi_i, outermost)
        if bsdf.nPhi > 1 {
            phiStride = slicesAcc
        }

        let header = GPU_MeasuredBRDF(
            ndfDataOffset: ndfOffset,
            sigmaDataOffset: sigmaOffset,
            vndfDataOffset: vndfDataOffset,
            vndfCondCDFOffset: vndfCondOffset,
            vndfMargCDFOffset: vndfMargOffset,
            lumDataOffset: lumDataOffset,
            lumCondCDFOffset: lumCondOffset,
            lumMargCDFOffset: lumMargOffset,
            rgbDataOffset: rgbDataOffset,
            spectraDataOffset: spectraDataOffset,
            wavelengthsOffset: wavelengthsOffset,
            thetaParamsOffset: thetaOffset,
            phiParamsOffset: phiOffset,
            ndfXSize: UInt32(bsdf.ndfXSize),
            ndfYSize: UInt32(bsdf.ndfYSize),
            vndfXSize: UInt32(bsdf.vndfXSize),
            vndfYSize: UInt32(bsdf.vndfYSize),
            lumXSize: UInt32(bsdf.lumXSize),
            lumYSize: UInt32(bsdf.lumYSize),
            rgbXSize: UInt32(bsdf.rgbXSize),
            rgbYSize: UInt32(bsdf.rgbYSize),
            spectraXSize: UInt32(bsdf.spectraXSize),
            spectraYSize: UInt32(bsdf.spectraYSize),
            nTheta: UInt32(bsdf.nTheta),
            nPhi: UInt32(bsdf.nPhi),
            nWavelengths: UInt32(bsdf.wavelengths.count),
            hasSpectra: hasSpectra ? 1 : 0,
            isotropic: bsdf.isotropic ? 1 : 0,
            phiStride: phiStride,
            thetaStride: thetaStride,
            pad0: 0
        )

        return MeasuredBRDFGPUData(header: header, floatData: floats)
    }

    // MARK: - CDF construction

    private struct CDFResult {
        let data: [Float]            // normalized grid data
        let conditionalCDF: [Float]  // same layout as data
        let marginalCDF: [Float]     // slices × ySize
    }

    /// Build conditional + marginal CDFs following pbrt's PiecewiseLinear2D constructor.
    private static func buildCDFs(data: [Float], xSize: Int, ySize: Int, slices: Int) -> CDFResult {
        let nValues = xSize * ySize
        var dataOut = [Float](repeating: 0, count: slices * nValues)
        var condCDF = [Float](repeating: 0, count: slices * nValues)
        var margCDF = [Float](repeating: 0, count: slices * ySize)
        MemoryTracker.shared.track("Marginal2D.CDF", bytes: (2 * slices * nValues + slices * ySize) * MemoryLayout<Float>.stride)

        for slice in 0..<slices {
            let srcBase = slice * nValues
            let dstData = slice * nValues
            let dstMarg = slice * ySize

            // Construct conditional CDF (trapezoidal integration along x for each row)
            for y in 0..<ySize {
                var sum: Double = 0
                let rowBase = srcBase + y * xSize
                condCDF[dstData + y * xSize] = 0
                for x in 0..<(xSize - 1) {
                    sum += 0.5 * (Double(data[rowBase + x]) + Double(data[rowBase + x + 1]))
                    condCDF[dstData + y * xSize + x + 1] = Float(sum)
                }
            }

            // Construct marginal CDF (trapezoidal integration of row totals along y)
            margCDF[dstMarg] = 0
            var margSum: Double = 0
            for y in 0..<(ySize - 1) {
                let rowEnd0 = condCDF[dstData + (y + 1) * xSize - 1]
                let rowEnd1 = condCDF[dstData + (y + 2) * xSize - 1]
                margSum += 0.5 * (Double(rowEnd0) + Double(rowEnd1))
                margCDF[dstMarg + y + 1] = Float(margSum)
            }

            // Normalize
            let norm = margCDF[dstMarg + ySize - 1]
            if norm > 0 {
                let invNorm = 1.0 / norm
                for i in 0..<nValues {
                    condCDF[dstData + i] *= invNorm
                    dataOut[dstData + i] = data[srcBase + i] * invNorm
                }
                for i in 0..<ySize {
                    margCDF[dstMarg + i] *= invNorm
                }
            } else {
                // Uniform fallback
                for i in 0..<nValues {
                    dataOut[dstData + i] = 1.0 / Float(nValues)
                }
            }
        }

        return CDFResult(data: dataOut, conditionalCDF: condCDF, marginalCDF: margCDF)
    }

    /// Normalize eval-only data: divide by (xSize-1)*(ySize-1) per pbrt's convention.
    /// The GPU eval function multiplies back by this factor.
    private static func normalizeEvalOnly(data: [Float], xSize: Int, ySize: Int, slices: Int) -> [Float] {
        let nValues = xSize * ySize
        let invPatchCount = 1.0 / Float((xSize - 1) * (ySize - 1))
        var out = [Float](repeating: 0, count: slices * nValues)
        for i in 0..<(slices * nValues) {
            out[i] = data[i] * invPatchCount
        }
        return out
    }
}
