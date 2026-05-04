import Foundation

/// Raw data loaded from an RGL .bsdf tensor file (Dupuy-Jakob 2018 format).
public struct BSDFData {
    public let phiI: [Float]        // phi_i parameter values
    public let thetaI: [Float]      // theta_i parameter values
    public let wavelengths: [Float] // spectral wavelengths (nm), empty if rgb variant

    // 2D grids (flat, row-major). Shape: [ySize, xSize]
    public let ndf: [Float]         // microfacet normal distribution
    public let sigma: [Float]       // projected surface area
    public let ndfXSize: Int
    public let ndfYSize: Int

    // 4D: [nPhi, nTheta, ySize, xSize] stored flat
    public let vndf: [Float]        // visible normal distribution
    public let vndfXSize: Int
    public let vndfYSize: Int

    // 4D: [nPhi, nTheta, ySize, xSize] stored flat
    public let luminance: [Float]
    public let lumXSize: Int
    public let lumYSize: Int

    // RGB data: [nPhi, nTheta, 3, ySize, xSize] stored flat.
    // For _spec.bsdf files this is only a preview/fallback; rendering uses spectra.
    public let rgb: [Float]
    public let rgbXSize: Int
    public let rgbYSize: Int

    // Spectral data: [nPhi, nTheta, nWavelengths, ySize, xSize] stored flat.
    // Empty for legacy RGB-only measured BSDFs.
    public let spectra: [Float]
    public let spectraXSize: Int
    public let spectraYSize: Int

    public var isotropic: Bool { phiI.count <= 2 }
    public var nPhi: Int { phiI.count }
    public var nTheta: Int { thetaI.count }
}

/// Loads RGL .bsdf (tensor_file) binary files.
public final class BSDFLoader {

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var _cache: [String: BSDFData] = [:]

    public static func clearCache() {
        cacheLock.lock()
        let count = _cache.count
        _cache.removeAll()
        cacheLock.unlock()
        if count > 0 {
            print("[Memory] Cleared \(count) cached BSDF datasets")
        }
    }

    public static func load(path: String) -> BSDFData? {
        cacheLock.lock()
        let cached = _cache[path]
        cacheLock.unlock()
        if let cached = cached { return cached }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            print("  [Measured] ERROR: Cannot read file: \(path)")
            return nil
        }
        guard let result = parse(data: data, path: path) else { return nil }
        cacheLock.lock()
        _cache[path] = result
        cacheLock.unlock()
        return result
    }

    // MARK: - Tensor file parsing

    private struct TensorField {
        let name: String
        let ndim: Int
        let shape: [Int]
        let dtype: UInt8  // 9=Float32 in Mitsuba Struct::Type enum
        let offset: UInt64
    }

    private static func parse(data: Data, path: String) -> BSDFData? {
        var pos = 0

        // Magic: "tensor_file\0" (12 bytes)
        guard data.count > 18 else { print("  [Measured] ERROR: File too small"); return nil }
        let magic = String(data: data[0..<11], encoding: .ascii)
        guard magic == "tensor_file" else {
            print("  [Measured] ERROR: Bad magic: \(magic ?? "nil")")
            return nil
        }
        pos = 12

        // Version: 2 bytes
        let vMajor = data[pos]; let vMinor = data[pos+1]
        guard vMajor == 1 && vMinor == 0 else {
            print("  [Measured] ERROR: Unsupported version \(vMajor).\(vMinor)")
            return nil
        }
        pos += 2

        // Field count: uint32
        let nFields = readUInt32(data, &pos)

        // Read field directory
        var fields: [String: TensorField] = [:]
        for _ in 0..<nFields {
            let nameLen = Int(readUInt16(data, &pos))
            let name = String(data: data[pos..<pos+nameLen], encoding: .ascii) ?? ""
            pos += nameLen
            let ndim = Int(readUInt16(data, &pos))
            let dtype = data[pos]; pos += 1
            let offset = readUInt64(data, &pos)
            var shape: [Int] = []
            for _ in 0..<ndim {
                shape.append(Int(readUInt64(data, &pos)))
            }
            fields[name] = TensorField(name: name, ndim: ndim, shape: shape, dtype: dtype, offset: offset)
        }

        // Extract required fields
        guard let phiField = fields["phi_i"],
              let thetaField = fields["theta_i"],
              let ndfField = fields["ndf"],
              let sigmaField = fields["sigma"],
              let vndfField = fields["vndf"],
              let lumField = fields["luminance"] else {
            print("  [Measured] ERROR: Missing required fields in \(path)")
            return nil
        }

        let phiI = readFloats(data, offset: Int(phiField.offset), count: product(phiField.shape))
        let thetaI = readFloats(data, offset: Int(thetaField.offset), count: product(thetaField.shape))

        let ndfData = readFloats(data, offset: Int(ndfField.offset), count: product(ndfField.shape))
        let sigmaData = readFloats(data, offset: Int(sigmaField.offset), count: product(sigmaField.shape))
        let vndfData = readFloats(data, offset: Int(vndfField.offset), count: product(vndfField.shape))
        let lumData = readFloats(data, offset: Int(lumField.offset), count: product(lumField.shape))

        let ndfXSize = ndfField.shape[1]
        let ndfYSize = ndfField.shape[0]
        let vndfXSize = vndfField.shape[3]
        let vndfYSize = vndfField.shape[2]
        let lumXSize = lumField.shape[3]
        let lumYSize = lumField.shape[2]

        // RGB data: either from 'rgb' field or converted from 'spectra'
        let rgbData: [Float]
        let spectraData: [Float]
        let rgbXSize: Int
        let rgbYSize: Int
        let spectraXSize: Int
        let spectraYSize: Int
        var wavelengths: [Float] = []

        if let rgbField = fields["rgb"] {
            // Direct RGB variant
            rgbData = readFloats(data, offset: Int(rgbField.offset), count: product(rgbField.shape))
            rgbXSize = rgbField.shape[3]
            rgbYSize = rgbField.shape[2]
            spectraData = []
            spectraXSize = 0
            spectraYSize = 0
        } else if let specField = fields["spectra"], let wlField = fields["wavelengths"] {
            // Spectral variant: keep raw spectra for rendering, plus RGB fallback for previews.
            wavelengths = readFloats(data, offset: Int(wlField.offset), count: product(wlField.shape))
            spectraData = readFloats(data, offset: Int(specField.offset), count: product(specField.shape))
            let nWl = specField.shape[2]
            let sXSize = specField.shape[4]
            let sYSize = specField.shape[3]
            let nPhi = specField.shape[0]
            let nTheta = specField.shape[1]

            rgbData = convertSpectraToRGB(
                spectra: spectraData, wavelengths: wavelengths,
                nPhi: nPhi, nTheta: nTheta, nWavelengths: nWl,
                xSize: sXSize, ySize: sYSize)
            rgbXSize = sXSize
            rgbYSize = sYSize
            spectraXSize = sXSize
            spectraYSize = sYSize
        } else {
            print("  [Measured] ERROR: No 'rgb' or 'spectra' field in \(path)")
            return nil
        }

        let result = BSDFData(
            phiI: phiI, thetaI: thetaI, wavelengths: wavelengths,
            ndf: ndfData, sigma: sigmaData, ndfXSize: ndfXSize, ndfYSize: ndfYSize,
            vndf: vndfData, vndfXSize: vndfXSize, vndfYSize: vndfYSize,
            luminance: lumData, lumXSize: lumXSize, lumYSize: lumYSize,
            rgb: rgbData, rgbXSize: rgbXSize, rgbYSize: rgbYSize,
            spectra: spectraData, spectraXSize: spectraXSize, spectraYSize: spectraYSize)

        let totalFloats = ndfData.count + sigmaData.count + vndfData.count + lumData.count + rgbData.count
        print("  [Measured] Loaded '\((path as NSString).lastPathComponent)': " +
              "ndf=\(ndfYSize)×\(ndfXSize), vndf=\(vndfYSize)×\(vndfXSize), " +
              "lum=\(lumYSize)×\(lumXSize), phi=\(phiI.count), theta=\(thetaI.count), " +
              "isotropic=\(result.isotropic), totalFloats=\(totalFloats)")

        return result
    }

    // MARK: - Binary helpers

    private static func readUInt16(_ data: Data, _ pos: inout Int) -> UInt16 {
        let v = data[pos...].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self) }
        pos += 2
        return UInt16(littleEndian: v)
    }

    private static func readUInt32(_ data: Data, _ pos: inout Int) -> UInt32 {
        let v = data[pos...].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        pos += 4
        return UInt32(littleEndian: v)
    }

    private static func readUInt64(_ data: Data, _ pos: inout Int) -> UInt64 {
        let v = data[pos...].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self) }
        pos += 8
        return UInt64(littleEndian: v)
    }

    private static func readFloats(_ data: Data, offset: Int, count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: Float.self)
            for i in 0..<count {
                result[i] = src[i]
            }
        }
        return result
    }

    private static func product(_ arr: [Int]) -> Int {
        arr.reduce(1, *)
    }

    // MARK: - Spectra → RGB conversion

    /// Convert spectral BRDF data to RGB using CIE XYZ → sRGB.
    private static func convertSpectraToRGB(
        spectra: [Float], wavelengths: [Float],
        nPhi: Int, nTheta: Int, nWavelengths: Int,
        xSize: Int, ySize: Int
    ) -> [Float] {
        let gridSize = xSize * ySize
        let _ = nPhi * nTheta * nWavelengths
        let nSlicesOut = nPhi * nTheta * 3

        // Precompute CIE XYZ weights for each wavelength
        var xWeights = [Float](repeating: 0, count: nWavelengths)
        var yWeights = [Float](repeating: 0, count: nWavelengths)
        var zWeights = [Float](repeating: 0, count: nWavelengths)

        for i in 0..<nWavelengths {
            let lambda = wavelengths[i]
            let (xb, yb, zb) = cieXYZ(wavelength: lambda)
            // Trapezoidal integration weight
            let dlambda: Float
            if i == 0 {
                dlambda = (wavelengths[1] - wavelengths[0]) * 0.5
            } else if i == nWavelengths - 1 {
                dlambda = (wavelengths[nWavelengths-1] - wavelengths[nWavelengths-2]) * 0.5
            } else {
                dlambda = (wavelengths[i+1] - wavelengths[i-1]) * 0.5
            }
            xWeights[i] = xb * dlambda
            yWeights[i] = yb * dlambda
            zWeights[i] = zb * dlambda
        }

        // XYZ → linear sRGB matrix
        let m: [[Float]] = [
            [ 3.2406, -1.5372, -0.4986],
            [-0.9689,  1.8758,  0.0415],
            [ 0.0557, -0.2040,  1.0570]
        ]

        // CIE Y integral for normalization (matches pbrt-v4's CIE_Y_integral)
        var cieYIntegral: Float = 0
        for i in 0..<CIE_Y.count {
            let _ = 360.0 + Float(i) * 5.0
            let dl: Float
            if i == 0 { dl = 2.5 }
            else if i == CIE_Y.count - 1 { dl = 2.5 }
            else { dl = 5.0 }
            cieYIntegral += CIE_Y[i] * dl
        }
        let invCIEY = 1.0 / max(1e-10, cieYIntegral)

        var rgbOut = [Float](repeating: 0, count: nSlicesOut * gridSize)

        for phi in 0..<nPhi {
            for theta in 0..<nTheta {
                let inBase = (phi * nTheta + theta) * nWavelengths * gridSize
                let outBase = (phi * nTheta + theta) * 3 * gridSize

                for cell in 0..<gridSize {
                    var X: Float = 0, Y: Float = 0, Z: Float = 0
                    for wl in 0..<nWavelengths {
                        let val = spectra[inBase + wl * gridSize + cell]
                        X += val * xWeights[wl]
                        Y += val * yWeights[wl]
                        Z += val * zWeights[wl]
                    }
                    // Normalize by CIE Y integral (matches pbrt-v4 SpectrumToXYZ)
                    X *= invCIEY
                    Y *= invCIEY
                    Z *= invCIEY
                    // XYZ → linear sRGB
                    let r = max(0, m[0][0]*X + m[0][1]*Y + m[0][2]*Z)
                    let g = max(0, m[1][0]*X + m[1][1]*Y + m[1][2]*Z)
                    let b = max(0, m[2][0]*X + m[2][1]*Y + m[2][2]*Z)
                    rgbOut[outBase + 0 * gridSize + cell] = r
                    rgbOut[outBase + 1 * gridSize + cell] = g
                    rgbOut[outBase + 2 * gridSize + cell] = b
                }
            }
        }

        return rgbOut
    }

    /// CIE 1931 2° observer color matching functions, linearly interpolated.
    private static func cieXYZ(wavelength: Float) -> (Float, Float, Float) {
        // Sampled every 5nm from 360nm to 830nm (95 entries)
        let lambdaMin: Float = 360, lambdaMax: Float = 830, step: Float = 5

        if wavelength < lambdaMin || wavelength > lambdaMax { return (0, 0, 0) }

        let t = (wavelength - lambdaMin) / step
        let i = min(Int(t), CIE_X.count - 2)
        let f = t - Float(i)

        let x = CIE_X[i] * (1 - f) + CIE_X[i+1] * f
        let y = CIE_Y[i] * (1 - f) + CIE_Y[i+1] * f
        let z = CIE_Z[i] * (1 - f) + CIE_Z[i+1] * f
        return (x, y, z)
    }

    // CIE 1931 2° observer, 360-830nm, 5nm steps (95 entries)
    private static let CIE_X: [Float] = [
        0.0001299, 0.0002321, 0.0004149, 0.0007416, 0.001368, 0.002236, 0.004243, 0.00765,
        0.01431, 0.02319, 0.04351, 0.07763, 0.13438, 0.21477, 0.2839, 0.3285, 0.34828,
        0.34806, 0.3362, 0.3187, 0.2908, 0.2511, 0.19536, 0.1421, 0.09564, 0.05795001,
        0.03201, 0.0147, 0.0049, 0.0024, 0.0093, 0.0291, 0.06327, 0.1096, 0.1655,
        0.2257499, 0.2904, 0.3597, 0.4334499, 0.5120501, 0.5945, 0.6784, 0.7621, 0.8425,
        0.9163, 0.9786, 1.0263, 1.0567, 1.0622, 1.0456, 1.0026, 0.9384, 0.8544499,
        0.7514, 0.6424, 0.5419, 0.4479, 0.3608, 0.2835, 0.2187, 0.1649, 0.1212,
        0.0874, 0.0636, 0.04677, 0.0329, 0.0227, 0.01584, 0.01136, 0.00811, 0.00579,
        0.004109, 0.002899, 0.002049, 0.001440, 0.0010, 0.000690, 0.000476, 0.000332,
        0.000235, 0.000166, 0.000117, 0.0000830, 0.0000590, 0.0000420, 0.0000300, 0.0000212,
        0.0000150, 0.0000106, 0.0000075, 0.0000053, 0.0000037, 0.0000026, 0.0000018, 0.0000013,
        0.0000009
    ]

    private static let CIE_Y: [Float] = [
        0.000004, 0.000007, 0.000014, 0.000025, 0.000048, 0.000085, 0.000170, 0.000340,
        0.000680, 0.001210, 0.002300, 0.004200, 0.007600, 0.012900, 0.017400, 0.021400,
        0.023200, 0.024000, 0.024000, 0.023500, 0.022700, 0.021400, 0.018500, 0.014900,
        0.010700, 0.007000, 0.003900, 0.002100, 0.001050, 0.000520, 0.001600, 0.006000,
        0.014600, 0.027000, 0.043200, 0.064300, 0.090700, 0.123200, 0.160000, 0.207400,
        0.265000, 0.331400, 0.408200, 0.490300, 0.577000, 0.658200, 0.730200, 0.793200,
        0.843200, 0.880900, 0.904900, 0.914800, 0.912900, 0.899100, 0.874600, 0.845100,
        0.811600, 0.772500, 0.728400, 0.680100, 0.628500, 0.574300, 0.518600, 0.461200,
        0.405600, 0.353600, 0.302800, 0.255600, 0.212500, 0.174300, 0.141400, 0.113800,
        0.090400, 0.071100, 0.055600, 0.043100, 0.033200, 0.025500, 0.019500, 0.014900,
        0.011400, 0.008680, 0.006610, 0.005040, 0.003830, 0.002920, 0.002210, 0.001680,
        0.001280, 0.000946, 0.000710, 0.000530, 0.000380, 0.000270, 0.000190, 0.000130,
        0.000090
    ]

    private static let CIE_Z: [Float] = [
        0.0006061, 0.001086, 0.001946, 0.003486, 0.006450, 0.01055, 0.02006, 0.03621,
        0.06785, 0.1102, 0.2074, 0.3713, 0.6456, 1.03905, 1.3856, 1.6230, 1.7471,
        1.7826, 1.7721, 1.7441, 1.6692, 1.5281, 1.2876, 1.0419, 0.8130, 0.6162,
        0.4652, 0.3533, 0.2720, 0.2123, 0.1582, 0.1117, 0.07825, 0.05725, 0.04216,
        0.02984, 0.0203, 0.01340, 0.00875, 0.005750, 0.003900, 0.002750, 0.002100,
        0.001800, 0.001700, 0.001400, 0.001100, 0.001000, 0.000800, 0.000600, 0.000340,
        0.000240, 0.000190, 0.000100, 0.000050, 0.000030, 0.000020, 0.000010, 0.000000,
        0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000,
        0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000,
        0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000,
        0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000,
        0.000000, 0.000000, 0.000000, 0.000000, 0.000000
    ]
}
