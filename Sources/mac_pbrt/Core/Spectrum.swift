import Foundation
import simd

public enum RGBColorSpaceConversion {
    private static func xyzFromxyY(_ xy: simd_float2, _ Y: Float = 1.0) -> simd_float3 {
        let y = max(Float(1e-6), xy.y)
        return simd_float3((xy.x * Y) / y, Y, ((1.0 - xy.x - xy.y) * Y) / y)
    }

    private static func rgbFromXYZMatrix(r: simd_float2,
                                         g: simd_float2,
                                         b: simd_float2,
                                         w: simd_float2) -> simd_float3x3 {
        let R = xyzFromxyY(r)
        let G = xyzFromxyY(g)
        let B = xyzFromxyY(b)
        let whiteXYZ = xyzFromxyY(w)
        let rgb = simd_float3x3(columns: (R, G, B))
        let c = rgb.inverse * whiteXYZ
        let xyzFromRGB = simd_float3x3(columns: (R * c.x, G * c.y, B * c.z))
        return xyzFromRGB.inverse
    }

    private static func primaries(named nameIn: String) -> (r: simd_float2, g: simd_float2, b: simd_float2, w: simd_float2, canonicalName: String) {
        switch nameIn.lowercased() {
        case "dci-p3":
            return (simd_float2(0.68, 0.32),
                    simd_float2(0.265, 0.690),
                    simd_float2(0.15, 0.06),
                    simd_float2(0.3127, 0.3290),
                    "dci-p3")
        case "rec2020":
            return (simd_float2(0.708, 0.292),
                    simd_float2(0.170, 0.797),
                    simd_float2(0.131, 0.046),
                    simd_float2(0.3127, 0.3290),
                    "rec2020")
        case "aces2065-1":
            return (simd_float2(0.7347, 0.2653),
                    simd_float2(0.0, 1.0),
                    simd_float2(0.0001, -0.077),
                    simd_float2(0.32168, 0.33767),
                    "aces2065-1")
        default:
            return (simd_float2(0.64, 0.33),
                    simd_float2(0.30, 0.60),
                    simd_float2(0.15, 0.06),
                    simd_float2(0.3127, 0.3290),
                    "srgb")
        }
    }

    public static func rgbFromXYZMatrix(named name: String) -> (matrix: simd_float3x3, white: simd_float2, canonicalName: String) {
        let p = primaries(named: name)
        return (rgbFromXYZMatrix(r: p.r, g: p.g, b: p.b, w: p.w), p.w, p.canonicalName)
    }

    public static func convertRGB(_ rgb: simd_float3, from sourceName: String, to targetName: String = "srgb") -> simd_float3 {
        let source = rgbFromXYZMatrix(named: sourceName).matrix
        let target = rgbFromXYZMatrix(named: targetName).matrix
        let xyzFromSourceRGB = source.inverse
        return target * (xyzFromSourceRGB * rgb)
    }

    /// Converts a reflectance (or other white-relative coefficient) between colour
    /// spaces. pbrt-v4 builds RGBAlbedoSpectrum and RGBUnboundedSpectrum with the colour
    /// space's own table, so (1, 1, 1) is a flat spectrum whatever the space's white
    /// point. Converting through XYZ alone would turn ACES white (D60) into a tinted
    /// sRGB colour; a Bradford adaptation between the two white points keeps it white.
    public static func convertReflectanceRGB(_ rgb: simd_float3, from sourceName: String, to targetName: String = "srgb") -> simd_float3 {
        let source = rgbFromXYZMatrix(named: sourceName)
        let target = rgbFromXYZMatrix(named: targetName)
        func xyz(_ xy: simd_float2) -> simd_float3 {
            let y = max(1e-6 as Float, xy.y)
            return simd_float3(xy.x / y, 1, (1 - xy.x - xy.y) / y)
        }
        let bradford = simd_float3x3(rows: [
            simd_float3(0.8951, 0.2664, -0.1614),
            simd_float3(-0.7502, 1.7135, 0.0367),
            simd_float3(0.0389, -0.0685, 1.0296)
        ])
        let sourceCone = bradford * xyz(source.white)
        let targetCone = bradford * xyz(target.white)
        let gain = simd_float3(targetCone.x / max(1e-6 as Float, sourceCone.x),
                               targetCone.y / max(1e-6 as Float, sourceCone.y),
                               targetCone.z / max(1e-6 as Float, sourceCone.z))
        let adapt = bradford.inverse * simd_float3x3(diagonal: gain) * bradford
        return target.matrix * (adapt * (source.matrix.inverse * rgb))
    }
}

public struct SampledValues<T: PBRTFloat>: MutableCollection, RandomAccessCollection {
    public typealias Index = Int

    private var c0: T
    private var c1: T
    private var c2: T
    private var c3: T

    public init(repeating value: T) {
        self.c0 = value
        self.c1 = value
        self.c2 = value
        self.c3 = value
    }

    public init(_ values: [T]) {
        let v0 = values.count > 0 ? values[0] : T(0)
        let v1 = values.count > 1 ? values[1] : v0
        let v2 = values.count > 2 ? values[2] : v1
        let v3 = values.count > 3 ? values[3] : T(1)
        self.c0 = v0
        self.c1 = v1
        self.c2 = v2
        self.c3 = v3
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { 4 }

    public func index(after i: Int) -> Int { i + 1 }
    public func index(before i: Int) -> Int { i - 1 }

    public subscript(position: Int) -> T {
        get {
            switch clampedIndex(position) {
            case 0: return c0
            case 1: return c1
            case 2: return c2
            case 3: return c3
            default: return c3
            }
        }
        set {
            switch clampedIndex(position) {
            case 0: c0 = newValue
            case 1: c1 = newValue
            case 2: c2 = newValue
            case 3: c3 = newValue
            default: c3 = newValue
            }
        }
    }

    private func clampedIndex(_ position: Int) -> Int {
        guard position >= startIndex && position < endIndex else {
            DiagnosticsLogger().log(.debug, "Warning: SampledValues subscript index \(position) is out of range; clamping to valid component.")
            return position < startIndex ? startIndex : endIndex - 1
        }
        return position
    }
}

public protocol Spectrum {
    associatedtype T: PBRTFloat
    func toRGB() -> (r: T, g: T, b: T)
}

public struct SampledSpectrum<T: PBRTFloat>: Spectrum {
    public static var nSpectralSamples: Int { 4 } // Simplified for now
    public var values: SampledValues<T>
    /// Original interleaved [wavelength, value, wavelength, value, ...] spectral data.
    /// Non-nil when created from spectral files (e.g. metal-Au-eta). Used by the GPU
    /// conductor pipeline to get accurate per-wavelength eta/k values.
    public var spectralPairs: [Float]?

    public init(constant: T) {
        self.values = SampledValues(repeating: constant)
    }

    public init(values: [T]) {
        self.values = SampledValues(values)
    }

    public func toRGB() -> (r: T, g: T, b: T) {
        // Simple conversion for now
        return (values[0], values[1], values[2])
    }

    public static func + (lhs: SampledSpectrum, rhs: SampledSpectrum) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] += rhs.values[i] }
        return res
    }

    public static func - (lhs: SampledSpectrum, rhs: SampledSpectrum) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] -= rhs.values[i] }
        return res
    }

    public static func * (lhs: SampledSpectrum, rhs: SampledSpectrum) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] *= rhs.values[i] }
        return res
    }

    public static func * (lhs: SampledSpectrum, rhs: T) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] *= rhs }
        return res
    }

    public static func / (lhs: SampledSpectrum, rhs: T) -> SampledSpectrum {
        var res = lhs
        for i in 0..<Self.nSpectralSamples { res.values[i] /= rhs }
        return res
    }

    public func isBlack() -> Bool {
        for v in values { if v > 0 { return false } }
        return true
    }
}

public typealias Spectrumf = SampledSpectrum<Float>

public extension SampledSpectrum where T == Float {
    func clamped(low: Float = 0.0, high: Float = 1.0) -> SampledSpectrum<Float> {
        var res = self
        for i in 0..<Self.nSpectralSamples {
            res.values[i] = min(max(res.values[i], low), high)
        }
        return res
    }
}

public struct RGBSpectrum<T: PBRTFloat>: Spectrum {
    public var r, g, b: T

    public init(_ r: T, _ g: T, _ b: T) {
        self.r = r
        self.g = g
        self.b = b
    }

    public func toRGB() -> (r: T, g: T, b: T) {
        (r, g, b)
    }
}

import simd

extension Spectrum where T == Float {
    public func toSIMD3() -> simd_float3 {
        let rgb = toRGB()
        return simd_float3(rgb.r, rgb.g, rgb.b)
    }
}

extension SampledSpectrum where T == Float {
    private static let rgbFromXYZ_sRGB = simd_float3x3(rows: [
        simd_float3(3.2406, -1.5372, -0.4986),
        simd_float3(-0.9689, 1.8758, 0.0415),
        simd_float3(0.0557, -0.2040, 1.0570)
    ])

    static let cieTables: (x: [Float], y: [Float], z: [Float], yIntegral: Float)? = loadCIETablesFromPBRT()

    private final class SPDFileCache: @unchecked Sendable {
        private let lock = NSLock()
        private var spectra: [String: Spectrumf] = [:]

        func spectrum(for path: String) -> Spectrumf? {
            lock.lock()
            defer { lock.unlock() }
            return spectra[path]
        }

        func insert(_ spectrum: Spectrumf, for path: String) {
            lock.lock()
            spectra[path] = spectrum
            lock.unlock()
        }

        func clear() -> Int {
            lock.lock()
            defer { lock.unlock() }
            let count = spectra.count
            spectra.removeAll()
            return count
        }
    }

    private static let spdFileCache = SPDFileCache()

    /// pbrt-v4's CIE 1931 tables (util/spectrum.cpp), compiled into the app.
    private static func loadCIETablesFromPBRT() -> (x: [Float], y: [Float], z: [Float], yIntegral: Float)? {
        let x = Spectra.cieX, y = Spectra.cieY, z = Spectra.cieZ
        guard x.count == y.count, y.count == z.count, !x.isEmpty else { return nil }
        return (x, y, z, max(1e-6, y.reduce(0, +)))
    }

    static func interpolatePairs(_ pairs: [(w: Float, v: Float)], wavelength: Float) -> Float {
        if pairs.isEmpty { return 0 }
        if wavelength <= pairs[0].w { return pairs[0].v }
        if wavelength >= pairs[pairs.count - 1].w { return pairs[pairs.count - 1].v }
        for i in 0..<(pairs.count - 1) {
            let p0 = pairs[i]
            let p1 = pairs[i + 1]
            if wavelength >= p0.w && wavelength <= p1.w {
                let t = (wavelength - p0.w) / max(1e-6, p1.w - p0.w)
                return p0.v + t * (p1.v - p0.v)
            }
        }
        return pairs[pairs.count - 1].v
    }

    /// D65 sampled at 1 nm over 360...830 nm, from the embedded pbrt-v4 table.
    private static let d65Samples: [Float] = {
        let data = Spectra.namedSpectra["stdillum-D65"] ?? []
        var pairs: [(w: Float, v: Float)] = []
        pairs.reserveCapacity(data.count / 2)
        var i = 0
        while i + 1 < data.count {
            pairs.append((w: data[i], v: data[i + 1]))
            i += 2
        }
        guard !pairs.isEmpty else { return [Float](repeating: 1, count: 471) }
        return (360...830).map { interpolatePairs(pairs, wavelength: Float($0)) }
    }()

    private static func sortedPairs(_ values: [Float]) -> [(w: Float, v: Float)] {
        var pairs: [(w: Float, v: Float)] = []
        pairs.reserveCapacity(values.count / 2)
        var i = 0
        while i + 1 < values.count {
            pairs.append((w: values[i], v: values[i + 1]))
            i += 2
        }
        pairs.sort { $0.w < $1.w }
        return pairs
    }

    /// Converts a tabulated reflectance or unbounded spectrum ([wavelength, value] pairs) to
    /// linear sRGB. The spectrum is weighted by D65, the white point of the sRGB matrix and
    /// of the RGB-to-spectrum tables, so a flat spectrum of value c becomes (c, c, c) and the
    /// GPU's RGB upsampling reproduces the colour the spectrum has under D65.
    public static func fromInterleavedSpectrum(_ values: [Float]) -> Spectrumf {
        if values.isEmpty { return Spectrumf(constant: 0) }
        if values.count == 1 { return Spectrumf(constant: values[0]) }
        if values.count == 3 { return Spectrumf(values: [values[0], values[1], values[2], 1.0]) }
        guard values.count % 2 == 0 else { return Spectrumf(constant: values[0]) }

        let pairs = sortedPairs(values)

        // Store sorted spectral pairs for later GPU use (conductor eta/k)
        let sortedInterleaved: [Float] = pairs.flatMap { [$0.w, $0.v] }

        if let cie = cieTables, cie.x.count >= 471 {
            let d65 = d65Samples
            var X: Float = 0
            var Y: Float = 0
            var Z: Float = 0
            var whiteY: Float = 0
            for lambda in 360...830 {
                let idx = lambda - 360
                let s = max(0, interpolatePairs(pairs, wavelength: Float(lambda))) * d65[idx]
                X += s * cie.x[idx]
                Y += s * cie.y[idx]
                Z += s * cie.z[idx]
                whiteY += d65[idx] * cie.y[idx]
            }
            let xyz = simd_float3(X, Y, Z) * (1.0 / max(whiteY, 1e-12))
            let rgb = rgbFromXYZ_sRGB * xyz
            var result = Spectrumf(values: [max(0, rgb.x), max(0, rgb.y), max(0, rgb.z), 1.0])
            result.spectralPairs = sortedInterleaved
            return result
        }

        // Fallback if CIE tables are unavailable.
        let r = interpolatePairs(pairs, wavelength: 650)
        let g = interpolatePairs(pairs, wavelength: 550)
        let b = interpolatePairs(pairs, wavelength: 450)
        var result = Spectrumf(values: [max(0, r), max(0, g), max(0, b), 1.0])
        result.spectralPairs = sortedInterleaved
        return result
    }

    /// Converts a tabulated emission spectrum to the RGB of an RGB illuminant spectrum with
    /// unit luminance. pbrt-v4 divides a light's scale by SpectrumToPhotometric(spectrum), so
    /// only the chromaticity of the tabulated spectrum matters; its luminance is then set by
    /// the light's own scale, exactly as for "rgb L [1 1 1]".
    public static func illuminantFromInterleavedSpectrum(_ values: [Float]) -> Spectrumf {
        guard values.count >= 4, values.count % 2 == 0 else {
            return fromInterleavedSpectrum(values)
        }
        let pairs = sortedPairs(values)
        let sortedInterleaved: [Float] = pairs.flatMap { [$0.w, $0.v] }
        var rgb: simd_float3
        if let cie = cieTables, cie.x.count >= 471 {
            var X: Float = 0
            var Y: Float = 0
            var Z: Float = 0
            for lambda in 360...830 {
                // pbrt's PiecewiseLinearSpectrum is zero outside its tabulated range.
                let w = Float(lambda)
                guard w >= pairs[0].w, w <= pairs[pairs.count - 1].w else { continue }
                let s = max(0, interpolatePairs(pairs, wavelength: w))
                let idx = lambda - 360
                X += s * cie.x[idx]
                Y += s * cie.y[idx]
                Z += s * cie.z[idx]
            }
            guard Y > 1e-20 else { return Spectrumf(constant: 0) }
            rgb = rgbFromXYZ_sRGB * (simd_float3(X, Y, Z) * (1.0 / Y))
        } else {
            rgb = simd_float3(interpolatePairs(pairs, wavelength: 650),
                              interpolatePairs(pairs, wavelength: 550),
                              interpolatePairs(pairs, wavelength: 450))
            let y = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
            guard y > 1e-20 else { return Spectrumf(constant: 0) }
            rgb *= 1.0 / y
        }
        // Out-of-gamut illuminants: clip, then restore unit luminance.
        rgb = simd_max(rgb, simd_float3(repeating: 0))
        let y = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
        if y > 1e-20 { rgb *= 1.0 / y }
        var result = Spectrumf(values: [rgb.x, rgb.y, rgb.z, 1.0])
        result.spectralPairs = sortedInterleaved
        return result
    }

    /// Registers a tabulated emission spectrum for per-wavelength evaluation on the GPU.
    ///
    /// Returns the code a light keeps in its blackbody temperature field (negative, so it
    /// cannot be mistaken for a temperature) and pbrt-v4's SpectrumToPhotometric of the
    /// spectrum, i.e. the sum of Y(lambda) * s(lambda) over 360...830 nm.
    public static func registerEmissionSpectrum(pairs values: [Float]) -> (code: Float, photometric: Float)? {
        guard values.count >= 4, values.count % 2 == 0, let cie = cieTables, cie.y.count >= emissionTableSampleCount else {
            return nil
        }
        let pairs = sortedPairs(values)
        var table = [Float](repeating: 0, count: emissionTableSampleCount)
        var photometric: Float = 0
        for i in 0..<emissionTableSampleCount {
            let w = Float(360 + i)
            // pbrt's PiecewiseLinearSpectrum is zero outside its tabulated range.
            guard w >= pairs[0].w, w <= pairs[pairs.count - 1].w else { continue }
            table[i] = max(0, interpolatePairs(pairs, wavelength: w))
            photometric += table[i] * cie.y[i]
        }
        guard photometric > 1e-20, photometric.isFinite else { return nil }
        emissionTableLock.lock()
        defer { emissionTableLock.unlock() }
        if let index = emissionTableIndex[table] {
            return (-Float(index + 1), photometric)
        }
        guard emissionTables.count < 1 << 20 else { return nil }
        emissionTables.append(table)
        emissionTableIndex[table] = emissionTables.count - 1
        return (-Float(emissionTables.count), photometric)
    }

    /// The 1 nm table (360...830 nm) behind a code from `registerEmissionSpectrum`.
    public static func emissionSpectrumTable(forCode code: Float) -> [Float]? {
        guard code <= -1, code.isFinite else { return nil }
        let index = Int(-code) - 1
        emissionTableLock.lock()
        defer { emissionTableLock.unlock() }
        return index < emissionTables.count ? emissionTables[index] : nil
    }

    public static let emissionTableSampleCount = 471
    private static let emissionTableLock = NSLock()
    nonisolated(unsafe) private static var emissionTables: [[Float]] = []
    nonisolated(unsafe) private static var emissionTableIndex: [[Float]: Int] = [:]

    /// Named emission spectrum (for example "stdillum-A") as a unit-luminance RGB illuminant.
    public static func getNamedIlluminant(_ name: String) -> Spectrumf? {
        let key = canonicalNamedSpectrumKey(name)
        guard let data = Spectra.namedSpectra[key] else { return nil }
        return illuminantFromInterleavedSpectrum(data)
    }

    public static func getNamedSpectrum(_ name: String) -> Spectrumf? {
        let key = canonicalNamedSpectrumKey(name)
        guard let data = Spectra.namedSpectra[key] else { return nil }
        return fromInterleavedSpectrum(data)
    }

    private static func canonicalNamedSpectrumKey(_ name: String) -> String {
        if Spectra.namedSpectra[name] != nil {
            return name
        }
        let normalized = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let aliases: [String: String] = [
            "glass-bk7": "metal-GlassBK7-eta",
            "glass-baf10": "metal-GlassBAF10-eta",
            "glass-fk51a": "metal-GlassFK51A-eta",
            "glass-lasf9": "metal-GlassLASF9-eta",
            "glass-sf5": "metal-GlassSF5-eta",
            "glass-f5": "metal-GlassSF5-eta",
            "glass-f10": "metal-GlassSF10-eta",
            "glass-sf10": "metal-GlassSF10-eta",
            "glass-sf11": "metal-GlassSF11-eta",
            "glass-f11": "metal-GlassSF11-eta"
        ]
        return aliases[normalized] ?? name
    }

    public static func loadSPDSpectrum(from path: String) -> Spectrumf? {
        if let cached = spdFileCache.spectrum(for: path) {
            return cached
        }
        guard let fileText = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        // pbrt-v4 ReadFloatFile: everything from '#' to the end of a line is a comment.
        let content = fileText.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { line in line.firstIndex(of: "#").map { String(line[..<$0]) } ?? String(line) }
            .joined(separator: "\n")
        let numberPattern = #"[+-]?(?:\d+\.\d*|\d*\.\d+|\d+)(?:[eE][+-]?\d+)?"#
        guard let numberRegex = try? NSRegularExpression(pattern: numberPattern) else {
            return nil
        }
        let ns = content as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = numberRegex.matches(in: content, options: [], range: range)
        var numbers: [Float] = []
        numbers.reserveCapacity(matches.count)
        for m in matches {
            let token = ns.substring(with: m.range)
            if let v = Float(token) {
                numbers.append(v)
            }
        }
        guard !numbers.isEmpty else {
            return nil
        }
        let spectrum = fromInterleavedSpectrum(numbers)
        spdFileCache.insert(spectrum, for: path)
        return spectrum
    }

    public static func clearSPDCache() {
        let count = spdFileCache.clear()
        if count > 0 {
            DiagnosticsLogger().log(.debug, "[Memory] Cleared \(count) cached SPD spectra")
        }
    }
}
