import Foundation
import CoreGraphics
import ImageIO
import simd

@inline(__always)
private func equalAreaSquareToSphere(_ uv: simd_float2) -> simd_float3 {
    let u = 2.0 * uv.x - 1.0
    let v = 2.0 * uv.y - 1.0
    let up = abs(u)
    let vp = abs(v)
    let signedDistance = 1.0 - (up + vp)
    let d = abs(signedDistance)
    let r = 1.0 - d
    let phi = ((r == 0 ? 1.0 : ((vp - up) / r + 1.0)) * 0.25 * Float.pi)
    let z = copysign(1.0 - r * r, signedDistance)
    let xyScale = r * sqrt(max(0.0, 2.0 - r * r))
    let x = copysign(cos(phi) * xyScale, u)
    let y = copysign(sin(phi) * xyScale, v)
    return simd_float3(x, y, z)
}

@inline(__always)
private func equalAreaSphereToSquare(_ dIn: simd_float3) -> simd_float2 {
    let d = simd_normalize(dIn)
    let x = abs(d.x)
    let y = abs(d.y)
    let z = abs(d.z)
    let r = sqrt(max(0.0, 1.0 - z))
    let a = max(x, y)
    var b = min(x, y)
    b = (a == 0.0) ? 0.0 : (b / a)

    let t1: Float = 0.406758566246788489601959989e-5
    let t2: Float = 0.636226545274016134946890922156
    let t3: Float = 0.61572017898280213493197203466e-2
    let t4: Float = -0.247333733281268944196501420480
    let t5: Float = 0.881770664775316294736387951347e-1
    let t6: Float = 0.419038818029165735901852432784e-1
    let t7: Float = -0.251390972343483509333252996350e-1

    // pbrt-v4 EvaluatePolynomial(b, t1, ..., t7): t1 is the constant term.
    var phi = t1 + b * (t2 + b * (t3 + b * (t4 + b * (t5 + b * (t6 + b * t7)))))
    if x < y { phi = 1.0 - phi }

    var v = phi * r
    var u = r - v

    if d.z < 0 {
        swap(&u, &v)
        u = 1.0 - u
        v = 1.0 - v
    }

    u = copysign(u, d.x)
    v = copysign(v, d.y)
    return simd_float2(0.5 * (u + 1.0), 0.5 * (v + 1.0))
}

public class ImageInfiniteLight: EnvironmentLight {
    private static let spectrumToPhotometricD65: Float = 10567.084
    private static let spectrumToPhotometricACESD60: Float = 10533.57

    private static func imageRGBColorSpaceName(from src: CGImageSource) -> String {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exr = props[kCGImagePropertyOpenEXRDictionary] as? [CFString: Any],
              let chromaticities = exr["Chromaticities" as CFString] as? [Any],
              chromaticities.count >= 8 else {
            return "srgb"
        }

        func floatValue(_ value: Any) -> Float? {
            if let f = value as? Float { return f }
            if let d = value as? Double { return Float(d) }
            if let n = value as? NSNumber { return n.floatValue }
            if let s = value as? String { return Float(s) }
            return nil
        }

        let values = chromaticities.compactMap(floatValue)
        guard values.count >= 8 else { return "srgb" }

        func close(_ a: Float, _ b: Float, eps: Float = 2e-4) -> Bool {
            abs(a - b) <= eps
        }

        // PBRT reads this metadata through ImageMetadata::GetColorSpace().  Apple's
        // EXR loader exposes the same chromaticities but not a named CGColorSpace.
        if close(values[0], 0.7347), close(values[1], 0.2653),
           close(values[2], 0.0), close(values[3], 1.0),
           close(values[4], 0.0001), close(values[5], -0.077),
           close(values[6], 0.32168), close(values[7], 0.33767) {
            return "aces2065-1"
        }

        return "srgb"
    }

    /// Convert IEEE 754 half-precision bits to Float (avoids unavailable Float16 on macOS)
    @inline(__always)
    static func float16BitsToFloat(_ bits: UInt16) -> Float {
        let sign: UInt32 = UInt32(bits >> 15) << 31
        let exp = Int((bits >> 10) & 0x1F)
        let frac = UInt32(bits & 0x3FF)
        if exp == 0 {
            if frac == 0 { return Float(bitPattern: sign) }  // ±0
            // Subnormal
            var f = Float(frac) / Float(1 << 10) * Float(bitPattern: 0x38800000) // 2^-14
            if sign != 0 { f = -f }
            return f
        } else if exp == 31 {
            // Inf/NaN
            return Float(bitPattern: sign | 0x7F800000 | (frac << 13))
        }
        return Float(bitPattern: sign | UInt32(exp - 15 + 127) << 23 | (frac << 13))
    }

    public let flags: LightFlags = [.infinite, .area]
    public let nSamples: Int = 1
    
    public private(set) var L: Spectrumf
    public let filename: String

    /// Stands in for a file name when the light's image is one colour ("L" with a portal).
    public static let uniformImagePrefix = "uniform-rgb:"

    public static func uniformImageName(rgb: simd_float3) -> String {
        "\(uniformImagePrefix)\(rgb.x),\(rgb.y),\(rgb.z)"
    }

    static func uniformImageRGB(from filename: String) -> simd_float3? {
        guard filename.hasPrefix(uniformImagePrefix) else { return nil }
        let parts = filename.dropFirst(uniformImagePrefix.count).split(separator: ",").compactMap { Float($0) }
        guard parts.count == 3, parts.allSatisfy({ $0.isFinite }) else { return nil }
        return simd_float3(parts[0], parts[1], parts[2])
    }

    public var worldCenter: Point3f = Point3f(0, 0, 0)
    public var worldRadius: Float = 1.0

    // Portal sampling: 4 world-space corners of a portal quad (window/opening)
    public var portalVertices: [Point3f]?
    public var portalNormal: Vector3f?
    public var portalArea: Float?
    
    public let lightToWorld: Transform
    public let worldToLight: Transform
    
    public let distribution: PiecewiseConstant2D
    public let compensatedDistribution: PiecewiseConstant2D
    public let gpuDistribution: PiecewiseConstant2D
    public let gpuCompensatedDistribution: PiecewiseConstant2D
    public let resolution: simd_int2
    public let imageColorSpaceName: String
    public let gpuRGBColorSpaceIndex: Int32
    public var imagePixels: [simd_float4] = []

    private static func gpuRGBForCurrentSpectrumTable(_ rgb: simd_float3, imageColorSpaceName: String, useNativeTable: Bool) -> simd_float3 {
        guard imageColorSpaceName != "srgb", !useNativeTable else { return rgb }
        return simd_max(
            simd_float3(repeating: 0.0),
            RGBColorSpaceConversion.convertRGB(rgb, from: imageColorSpaceName, to: "srgb")
        )
    }
    
    public init(lightToWorld: Transform, L: Spectrumf, filename: String, illuminance: Float? = nil) {
        self.lightToWorld = lightToWorld
        self.worldToLight = lightToWorld.inverse()
        self.L = L
        self.filename = filename
        let diagnostics = DiagnosticsLogger()
        
        var res = simd_int2(1, 1)
        var filter: [Float] = [1.0]
        var loadedImagePixels = [simd_float4(1.0, 1.0, 1.0, 1.0)]
        var loadedValidImage = false
        
        let fileURL: URL?
        if filename.hasPrefix("file://") || filename.hasPrefix("http") {
            fileURL = URL(string: filename)
        } else {
            fileURL = URL(fileURLWithPath: filename)
        }
        
        var detectedImageColorSpaceName = "srgb"
        let useNativeRGBTable = ProcessInfo.processInfo.environment["PBRT_NATIVE_IMAGE_LIGHT_RGB_TABLE"] == "1"
        func useFallbackImage(reason: String) {
            diagnostics.log("Warning: \(filename): \(reason); using a 1x1 white image infinite light fallback.")
            res = simd_int2(1, 1)
            filter = [1.0]
            loadedImagePixels = [simd_float4(1.0, 1.0, 1.0, 1.0)]
            detectedImageColorSpaceName = "srgb"
            loadedValidImage = false
        }

        if let rgb = Self.uniformImageRGB(from: filename) {
            // pbrt-v4: "L" with a "portal" becomes a 1x1 image of that colour.
            loadedValidImage = true
            let clamped = simd_max(rgb, simd_float3.zero)
            filter = [(clamped.x + clamped.y + clamped.z) / 3.0]
            loadedImagePixels = [simd_float4(clamped.x, clamped.y, clamped.z, 1.0)]
        } else if let fileURL,
           let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let data = cgImage.dataProvider?.data {
            detectedImageColorSpaceName = Self.imageRGBColorSpaceName(from: src)
            
            let width = cgImage.width
            let height = cgImage.height
            if width != height {
                useFallbackImage(reason: "image resolution (\(width), \(height)) is non-square. PBRT v4 image infinite lights require square equal-area maps")
            } else if width <= 0 || height <= 0 {
                useFallbackImage(reason: "image infinite light has no valid pixels")
            } else {
                loadedValidImage = true
                filter.removeAll(keepingCapacity: true)
                res = simd_int2(Int32(width), Int32(height))
                let len = CFDataGetLength(data)
                if let ptr = CFDataGetBytePtr(data), len >= cgImage.bytesPerRow * height {
                    filter.reserveCapacity(width * height)
                    loadedImagePixels = [simd_float4](repeating: simd_float4(), count: width * height)

                    var warnedNonFinite = false
                    func sanitizedRGB(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
                        guard r.isFinite, g.isFinite, b.isFinite else {
                            if !warnedNonFinite {
                                diagnostics.log("Warning: \(filename): image has infinite or not-a-number pixel values; replacing invalid pixels with black.")
                                warnedNonFinite = true
                            }
                            return (r.isFinite ? max(0.0, r) : 0.0,
                                    g.isFinite ? max(0.0, g) : 0.0,
                                    b.isFinite ? max(0.0, b) : 0.0)
                        }
                        return (max(0.0, r), max(0.0, g), max(0.0, b))
                    }

                    if cgImage.bitsPerComponent == 32 {
                        let floatPtr = ptr.withMemoryRebound(to: Float.self, capacity: len / 4) { $0 }
                        let floatsPerPixel = cgImage.bitsPerPixel / 32
                        for y in 0..<height {
                            for x in 0..<width {
                                let idx = (y * cgImage.bytesPerRow / 4) + (x * floatsPerPixel)
                                let rawR = floatPtr[idx]
                                let rawG = floatsPerPixel > 1 ? floatPtr[idx+1] : rawR
                                let rawB = floatsPerPixel > 2 ? floatPtr[idx+2] : rawR
                                let (r, g, b) = sanitizedRGB(rawR, rawG, rawB)
                                filter.append((r + g + b) / 3.0)
                                let gpuRGB = Self.gpuRGBForCurrentSpectrumTable(
                                    simd_float3(r, g, b),
                                    imageColorSpaceName: detectedImageColorSpaceName,
                                    useNativeTable: useNativeRGBTable)
                                loadedImagePixels[y * width + x] = simd_float4(gpuRGB.x, gpuRGB.y, gpuRGB.z, 1.0)
                            }
                        }
                    } else if cgImage.bitsPerComponent == 16 {
                        let halfPtr = ptr.withMemoryRebound(to: UInt16.self, capacity: len / 2) { $0 }
                        let floatsPerPixel = cgImage.bitsPerPixel / 16
                        for y in 0..<height {
                            for x in 0..<width {
                                let idx = (y * cgImage.bytesPerRow / 2) + (x * floatsPerPixel)
                                let rawR = Self.float16BitsToFloat(halfPtr[idx])
                                let rawG = floatsPerPixel > 1 ? Self.float16BitsToFloat(halfPtr[idx+1]) : rawR
                                let rawB = floatsPerPixel > 2 ? Self.float16BitsToFloat(halfPtr[idx+2]) : rawR
                                let (r, g, b) = sanitizedRGB(rawR, rawG, rawB)
                                filter.append((r + g + b) / 3.0)
                                let gpuRGB = Self.gpuRGBForCurrentSpectrumTable(
                                    simd_float3(r, g, b),
                                    imageColorSpaceName: detectedImageColorSpaceName,
                                    useNativeTable: useNativeRGBTable)
                                loadedImagePixels[y * width + x] = simd_float4(gpuRGB.x, gpuRGB.y, gpuRGB.z, 1.0)
                            }
                        }
                    } else {
                        let bytePtr = ptr
                        let bytesPerPixel = cgImage.bitsPerPixel / 8
                        let srgb8ToLinear: [Float] = (0..<256).map { i in
                            let v = Float(i) / 255.0
                            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                        }
                        for y in 0..<height {
                            for x in 0..<width {
                                let idx = (y * cgImage.bytesPerRow) + (x * bytesPerPixel)
                                // pbrt-v4 Image::Read decodes 8-bit images with the sRGB curve.
                                let r = srgb8ToLinear[Int(bytePtr[idx])]
                                let g = bytesPerPixel > 1 ? srgb8ToLinear[Int(bytePtr[idx+1])] : r
                                let b = bytesPerPixel > 2 ? srgb8ToLinear[Int(bytePtr[idx+2])] : r
                                filter.append((r + g + b) / 3.0)
                                let gpuRGB = Self.gpuRGBForCurrentSpectrumTable(
                                    simd_float3(r, g, b),
                                    imageColorSpaceName: detectedImageColorSpaceName,
                                    useNativeTable: useNativeRGBTable)
                                loadedImagePixels[y * width + x] = simd_float4(gpuRGB.x, gpuRGB.y, gpuRGB.z, 1.0)
                            }
                        }
                    }
                } else {
                    useFallbackImage(reason: "image pixel data is missing or truncated")
                }
            }
        } else {
            useFallbackImage(reason: "unable to read image for PBRT v4 image infinite light")
        }
        if filter.isEmpty {
            useFallbackImage(reason: "image infinite light has no valid pixels")
        }
        self.imageColorSpaceName = detectedImageColorSpaceName
        self.gpuRGBColorSpaceIndex = (detectedImageColorSpaceName == "aces2065-1" && useNativeRGBTable) ? 1 : 0
        self.imagePixels = loadedImagePixels
        if self.gpuRGBColorSpaceIndex == 1 {
            self.L = self.L * (Self.spectrumToPhotometricD65 / Self.spectrumToPhotometricACESD60)
        }
        if loadedValidImage && detectedImageColorSpaceName != "srgb" {
            let mode = useNativeRGBTable ? "native GPU RGB spectrum table" : "converted for current GPU RGB spectrum table"
            diagnostics.log("ImageInfiniteLight: \(URL(fileURLWithPath: filename).lastPathComponent) uses \(detectedImageColorSpaceName) chromaticities; \(mode).")
        }

        var compensated = filter
        let average = compensated.reduce(0, +) / Float(compensated.count)
        for i in compensated.indices {
            compensated[i] = max(0.0, compensated[i] - average)
        }
        if compensated.allSatisfy({ $0 == 0.0 }) {
            for i in compensated.indices {
                compensated[i] = 1.0
            }
        }

        if let illuminance, illuminance > 0 {
            var measuredIlluminance: Float = 0
            let width = max(Int(res.x), 1)
            let height = max(Int(res.y), 1)
            for y in 0..<height {
                let v = (Float(y) + 0.5) / Float(height)
                for x in 0..<width {
                    let u = (Float(x) + 0.5) / Float(width)
                    let w = equalAreaSquareToSphere(simd_float2(u, v))
                    if w.z <= 0 { continue }
                    let pixel = self.imagePixels[y * width + x]
                    let luminance = pixel.x * 0.2126 + pixel.y * 0.7152 + pixel.z * 0.0722
                    measuredIlluminance += luminance * w.z
                }
            }
            measuredIlluminance *= (2.0 * Float.pi) / Float(width * height)
            if measuredIlluminance > 0 {
                self.L = self.L * (illuminance / measuredIlluminance)
            } else {
                DiagnosticsLogger().log("ImageInfiniteLight: WARNING: illuminance ignored because map has zero upper-hemisphere luminance.")
            }
        }

        self.resolution = res
        self.distribution = PiecewiseConstant2D(data: filter, nx: Int(res.x), ny: Int(res.y))
        self.compensatedDistribution = PiecewiseConstant2D(data: compensated, nx: Int(res.x), ny: Int(res.y))
        // PBRT image infinite lights use the same square equal-area image domain for
        // direction mapping, radiance lookup, and PDF lookup. Keep the GPU CDFs in
        // that same domain; flipping them rotates the environment vertically.
        self.gpuDistribution = self.distribution
        self.gpuCompensatedDistribution = self.compensatedDistribution
    }
    
    /// Set portal quad vertices (4 world-space corners). Computes normal and area.
    public func setPortal(vertices: [Point3f]) {
        guard vertices.count == 4 else { return }
        self.portalVertices = vertices
        let e1 = vertices[1].toSIMD3() - vertices[0].toSIMD3()
        let e2 = vertices[3].toSIMD3() - vertices[0].toSIMD3()
        let crossProduct = simd_cross(e1, e2)
        let area = simd_length(crossProduct)
        let n = simd_normalize(crossProduct)
        self.portalNormal = Vector3f(n.x, n.y, n.z)
        self.portalArea = area
        DiagnosticsLogger().log(.debug, "[ImageInfiniteLight] Portal: area=\(area), normal=\(n)")
    }

    public func unoccluded(scene: PBRTScene, p0: Interaction, p1: Interaction) -> Bool {
        return VisibilityTester(p0: p0, p1: p1).unoccluded(scene: scene)
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        return sampleLi(si: si, u: u, allowIncompletePDF: false)
    }

    public func sampleLi(si: Interaction, u: (x: Float, y: Float), allowIncompletePDF: Bool) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let dist = allowIncompletePDF ? compensatedDistribution : distribution
        let (uv, mapPdf, _) = dist.sample(u: simd_float2(u.x, u.y))
        if mapPdf == 0 {
            return (Spectrumf(constant: 0), Vector3f(0, 1, 0), 0, VisibilityTester(p0: si, p1: si))
        }
        
        let wLSimd = equalAreaSquareToSphere(simd_float2(uv.x, uv.y))
        let wLight = Vector3f(wLSimd.x, wLSimd.y, wLSimd.z)
        let wi = lightToWorld.apply(wLight).normalized()
        
        var pdf = mapPdf / (4.0 * Float.pi)
        if pdf <= 0 || pdf.isNaN || pdf.isInfinite {
            pdf = 0
            return (Spectrumf(constant: 0), Vector3f(0, 1, 0), 0, VisibilityTester(p0: si, p1: si))
        }
        
        let pOutside = si.p + wi * (2.0 * worldRadius)
        let vis = VisibilityTester(p0: si, p1: Interaction(p: pOutside, time: si.time))
        
        let x = min(max(Int(uv.x * Float(resolution.x)), 0), Int(resolution.x) - 1)
        let y = min(max(Int(uv.y * Float(resolution.y)), 0), Int(resolution.y) - 1)
        let pixel = imagePixels[y * Int(resolution.x) + x]
        
        let rad = L * Spectrumf(values: [pixel.x, pixel.y, pixel.z, 1.0])
        return (rad, wi, pdf, vis)
    }

    public func pdfLi(wi: Vector3f, allowIncompletePDF: Bool) -> Float {
        let wLight = worldToLight.apply(wi).normalized()
        let uv = equalAreaSphereToSquare(simd_float3(wLight.x, wLight.y, wLight.z))
        let mapPdf = (allowIncompletePDF ? compensatedDistribution : distribution).pdf(p: uv)
        return mapPdf / (4.0 * Float.pi)
    }
    
    public func le(ray: Ray) -> Spectrumf {
        let wLight = worldToLight.apply(ray.d).normalized()
        
        let wLSimd = simd_float3(wLight.x, wLight.y, wLight.z)
        let uv = equalAreaSphereToSquare(wLSimd)
        let u = uv.x
        let v = uv.y
        
        let x = min(max(Int(u * Float(resolution.x)), 0), Int(resolution.x) - 1)
        let y = min(max(Int(v * Float(resolution.y)), 0), Int(resolution.y) - 1)
        let pixel = imagePixels[y * Int(resolution.x) + x]
        
        return L * Spectrumf(values: [pixel.x, pixel.y, pixel.z, 1.0])
    }
}
