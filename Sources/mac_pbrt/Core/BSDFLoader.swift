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

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: BSDFData] = [:]

        func value(for path: String) -> BSDFData? {
            lock.lock()
            defer { lock.unlock() }
            return values[path]
        }

        func insert(_ data: BSDFData, for path: String) {
            lock.lock()
            values[path] = data
            lock.unlock()
        }

        func clear() -> Int {
            lock.lock()
            defer { lock.unlock() }
            let count = values.count
            values.removeAll()
            return count
        }
    }

    private static let cache = Cache()

    public static func clearCache() {
        let count = cache.clear()
        if count > 0 {
            DiagnosticsLogger().log("[Memory] Cleared \(count) cached BSDF datasets")
        }
    }

    public static func load(path: String) -> BSDFData? {
        if let cached = cache.value(for: path) { return cached }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            DiagnosticsLogger().log("  [Measured] ERROR: Cannot read file: \(path)")
            return nil
        }
        guard let result = parse(data: data, path: path) else { return nil }
        cache.insert(result, for: path)
        return result
    }

    // MARK: - Tensor file parsing

    private struct TensorField {
        let name: String
        let ndim: Int
        let shape: [Int]
        /// pbrt-v4 Tensor::Type: 1 UInt8, 2 Int8, 3 UInt16, 4 Int16, 5 UInt32, 6 Int32,
        /// 7 UInt64, 8 Int64, 9 Float16, 10 Float32, 11 Float64.
        let dtype: UInt8
        let offset: UInt64
    }

    private static func parse(data: Data, path: String) -> BSDFData? {
        do {
            return try parseChecked(data: data, path: path)
        } catch {
            DiagnosticsLogger().log("  [Measured] ERROR: \(error.localizedDescription)")
            return nil
        }
    }

    private static func parseChecked(data: Data, path: String) throws -> BSDFData {
        var reader = TensorBinaryReader(data: data)

        let magic = try reader.readASCII(count: 11)
        guard magic == "tensor_file" else {
            throw TensorParseError.invalidMagic(magic)
        }
        try reader.skip(count: 1)

        let vMajor = try reader.readUInt8()
        let vMinor = try reader.readUInt8()
        guard vMajor == 1 && vMinor == 0 else {
            throw TensorParseError.unsupportedVersion(vMajor, vMinor)
        }

        let nFields = try reader.readUInt32()
        guard nFields > 0, nFields <= 256 else {
            throw TensorParseError.invalidFieldCount(nFields)
        }

        var fields: [String: TensorField] = [:]
        for _ in 0..<nFields {
            let nameLen = Int(try reader.readUInt16())
            guard nameLen > 0, nameLen <= 256 else {
                throw TensorParseError.invalidFieldNameLength(nameLen)
            }
            let name = try reader.readASCII(count: nameLen)
            guard !name.isEmpty else {
                throw TensorParseError.invalidFieldNameLength(nameLen)
            }

            let ndim = Int(try reader.readUInt16())
            guard ndim > 0, ndim <= 8 else {
                throw TensorParseError.invalidRank(field: name, rank: ndim)
            }

            let dtype = try reader.readUInt8()
            // Measured files also carry non-float fields ("version", "description",
            // "jacobian"); only the fields that are read as floats have to be Float32.
            guard (1...11).contains(dtype) else {
                throw TensorParseError.unsupportedDType(field: name, dtype: dtype)
            }

            let offset = try reader.readUInt64()
            guard offset <= UInt64(Int.max) else {
                throw TensorParseError.invalidOffset(field: name, offset: offset)
            }

            var shape: [Int] = []
            shape.reserveCapacity(ndim)
            for _ in 0..<ndim {
                let dim = try reader.readUInt64()
                guard dim > 0, dim <= UInt64(Int.max) else {
                    throw TensorParseError.invalidShape(field: name, shape: shape + [Int(clamping: dim)])
                }
                shape.append(Int(dim))
            }

            guard fields[name] == nil else {
                throw TensorParseError.duplicateField(name)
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
            throw TensorParseError.missingRequiredFields(path)
        }

        try validateRank(phiField, rank: 1)
        try validateRank(thetaField, rank: 1)
        try validateRank(ndfField, rank: 2)
        try validateRank(sigmaField, rank: 2)
        try validateRank(vndfField, rank: 4)
        try validateRank(lumField, rank: 4)

        let phiCount = try product(phiField.shape, field: phiField.name)
        let thetaCount = try product(thetaField.shape, field: thetaField.name)
        let phiI = try readFloats(data, field: phiField, count: phiCount)
        let thetaI = try readFloats(data, field: thetaField, count: thetaCount)

        try validateAngularDimensions(field: vndfField, phiCount: phiCount, thetaCount: thetaCount)
        try validateAngularDimensions(field: lumField, phiCount: phiCount, thetaCount: thetaCount)

        let ndfData = try readFloats(data, field: ndfField, count: product(ndfField.shape, field: ndfField.name))
        let sigmaData = try readFloats(data, field: sigmaField, count: product(sigmaField.shape, field: sigmaField.name))
        let vndfData = try readFloats(data, field: vndfField, count: product(vndfField.shape, field: vndfField.name))
        let lumData = try readFloats(data, field: lumField, count: product(lumField.shape, field: lumField.name))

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
            guard rgbField.shape.count == 4 || rgbField.shape.count == 5 else {
                throw TensorParseError.invalidRank(field: rgbField.name, rank: rgbField.shape.count)
            }
            try validateAngularDimensions(field: rgbField, phiCount: phiCount, thetaCount: thetaCount)
            rgbData = try readFloats(data, field: rgbField, count: product(rgbField.shape, field: rgbField.name))
            if rgbField.shape.count == 5 {
                guard rgbField.shape[2] == 3 else {
                    throw TensorParseError.invalidShape(field: rgbField.name, shape: rgbField.shape)
                }
                rgbXSize = rgbField.shape[4]
                rgbYSize = rgbField.shape[3]
            } else {
                rgbXSize = rgbField.shape[3]
                rgbYSize = rgbField.shape[2]
            }
            spectraData = []
            spectraXSize = 0
            spectraYSize = 0
        } else if let specField = fields["spectra"], let wlField = fields["wavelengths"] {
            // Spectral variant: keep raw spectra for rendering, plus RGB fallback for previews.
            try validateRank(wlField, rank: 1)
            try validateRank(specField, rank: 5)
            try validateAngularDimensions(field: specField, phiCount: phiCount, thetaCount: thetaCount)
            let wavelengthCount = try product(wlField.shape, field: wlField.name)
            guard wavelengthCount >= 2 else {
                throw TensorParseError.invalidShape(field: wlField.name, shape: wlField.shape)
            }
            guard specField.shape[2] == wavelengthCount else {
                throw TensorParseError.dimensionMismatch(field: specField.name)
            }
            wavelengths = try readFloats(data, field: wlField, count: wavelengthCount)
            spectraData = try readFloats(data, field: specField, count: product(specField.shape, field: specField.name))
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
            throw TensorParseError.missingColorField(path)
        }

        let result = BSDFData(
            phiI: phiI, thetaI: thetaI, wavelengths: wavelengths,
            ndf: ndfData, sigma: sigmaData, ndfXSize: ndfXSize, ndfYSize: ndfYSize,
            vndf: vndfData, vndfXSize: vndfXSize, vndfYSize: vndfYSize,
            luminance: lumData, lumXSize: lumXSize, lumYSize: lumYSize,
            rgb: rgbData, rgbXSize: rgbXSize, rgbYSize: rgbYSize,
            spectra: spectraData, spectraXSize: spectraXSize, spectraYSize: spectraYSize)

        let totalFloats = ndfData.count + sigmaData.count + vndfData.count + lumData.count + rgbData.count
        DiagnosticsLogger().log(.debug, "  [Measured] Loaded '\((path as NSString).lastPathComponent)': " +
                                "ndf=\(ndfYSize)x\(ndfXSize), vndf=\(vndfYSize)x\(vndfXSize), " +
                                "lum=\(lumYSize)x\(lumXSize), phi=\(phiI.count), theta=\(thetaI.count), " +
                                "isotropic=\(result.isotropic), totalFloats=\(totalFloats)")

        return result
    }

    // MARK: - Binary helpers

    private enum TensorParseError: LocalizedError {
        case truncated(offset: Int, requested: Int, available: Int)
        case invalidMagic(String)
        case unsupportedVersion(UInt8, UInt8)
        case invalidFieldCount(UInt32)
        case invalidFieldNameLength(Int)
        case invalidRank(field: String, rank: Int)
        case unsupportedDType(field: String, dtype: UInt8)
        case invalidOffset(field: String, offset: UInt64)
        case invalidShape(field: String, shape: [Int])
        case duplicateField(String)
        case missingRequiredFields(String)
        case missingColorField(String)
        case fieldOutOfBounds(field: String, offset: UInt64, byteCount: UInt64, fileSize: Int)
        case shapeProductOverflow(field: String)
        case dimensionMismatch(field: String)

        var errorDescription: String? {
            switch self {
            case .truncated(let offset, let requested, let available):
                return "Truncated tensor file at byte \(offset): requested \(requested), available \(available)"
            case .invalidMagic(let magic):
                return "Bad magic: \(magic)"
            case .unsupportedVersion(let major, let minor):
                return "Unsupported version \(major).\(minor)"
            case .invalidFieldCount(let count):
                return "Invalid field count \(count)"
            case .invalidFieldNameLength(let length):
                return "Invalid field name length \(length)"
            case .invalidRank(let field, let rank):
                return "Invalid rank \(rank) for field '\(field)'"
            case .unsupportedDType(let field, let dtype):
                return "Unsupported dtype \(dtype) for field '\(field)'"
            case .invalidOffset(let field, let offset):
                return "Invalid offset \(offset) for field '\(field)'"
            case .invalidShape(let field, let shape):
                return "Invalid shape \(shape) for field '\(field)'"
            case .duplicateField(let field):
                return "Duplicate field '\(field)'"
            case .missingRequiredFields(let path):
                return "Missing required fields in \(path)"
            case .missingColorField(let path):
                return "No 'rgb' or 'spectra' field in \(path)"
            case .fieldOutOfBounds(let field, let offset, let byteCount, let fileSize):
                return "Field '\(field)' exceeds file bounds: offset=\(offset), bytes=\(byteCount), fileSize=\(fileSize)"
            case .shapeProductOverflow(let field):
                return "Shape product overflow for field '\(field)'"
            case .dimensionMismatch(let field):
                return "Dimension mismatch for field '\(field)'"
            }
        }
    }

    private struct TensorBinaryReader {
        let data: Data
        var pos = 0

        mutating func skip(count: Int) throws {
            try require(count)
            pos += count
        }

        mutating func readASCII(count: Int) throws -> String {
            try require(count)
            let start = pos
            pos += count
            guard let value = String(data: data[start..<pos], encoding: .ascii) else {
                throw TensorParseError.truncated(offset: start, requested: count, available: data.count - start)
            }
            return value
        }

        mutating func readUInt8() throws -> UInt8 {
            try require(1)
            defer { pos += 1 }
            return data[pos]
        }

        mutating func readUInt16() throws -> UInt16 {
            try require(2)
            defer { pos += 2 }
            return data.withUnsafeBytes {
                UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: pos, as: UInt16.self))
            }
        }

        mutating func readUInt32() throws -> UInt32 {
            try require(4)
            defer { pos += 4 }
            return data.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: pos, as: UInt32.self))
            }
        }

        mutating func readUInt64() throws -> UInt64 {
            try require(8)
            defer { pos += 8 }
            return data.withUnsafeBytes {
                UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: pos, as: UInt64.self))
            }
        }

        private func require(_ byteCount: Int) throws {
            guard byteCount >= 0, pos <= data.count, byteCount <= data.count - pos else {
                throw TensorParseError.truncated(offset: pos, requested: byteCount, available: max(0, data.count - pos))
            }
        }
    }

    private static func validateRank(_ field: TensorField, rank: Int) throws {
        guard field.shape.count == rank else {
            throw TensorParseError.invalidRank(field: field.name, rank: field.shape.count)
        }
    }

    private static func validateAngularDimensions(field: TensorField, phiCount: Int, thetaCount: Int) throws {
        guard field.shape.count >= 2,
              field.shape[0] == phiCount,
              field.shape[1] == thetaCount else {
            throw TensorParseError.dimensionMismatch(field: field.name)
        }
    }

    private static let float32DType: UInt8 = 10

    private static func readFloats(_ data: Data, field: TensorField, count: Int) throws -> [Float] {
        guard field.dtype == float32DType else {
            throw TensorParseError.unsupportedDType(field: field.name, dtype: field.dtype)
        }
        let offset = field.offset
        let byteCountResult = UInt64(count).multipliedReportingOverflow(by: 4)
        guard !byteCountResult.overflow else {
            throw TensorParseError.shapeProductOverflow(field: field.name)
        }
        let byteCount = byteCountResult.partialValue
        guard offset <= UInt64(data.count), byteCount <= UInt64(data.count) - offset else {
            throw TensorParseError.fieldOutOfBounds(field: field.name, offset: offset, byteCount: byteCount, fileSize: data.count)
        }

        let intOffset = Int(offset)
        var result = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let bits = raw.loadUnaligned(fromByteOffset: intOffset + i * 4, as: UInt32.self)
                result[i] = Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
        return result
    }

    private static func product(_ arr: [Int], field: String) throws -> Int {
        var result = 1
        for value in arr {
            guard value > 0, result <= Int.max / value else {
                throw TensorParseError.shapeProductOverflow(field: field)
            }
            result *= value
        }
        return result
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
