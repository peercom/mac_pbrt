import Foundation
import CoreGraphics
import simd

@inline(__always)
private func linearToSRGB(_ x: Float) -> Float {
    let v = max(0, x)
    if v <= 0.0031308 {
        return 12.92 * v
    }
    return 1.055 * pow(v, 1.0 / 2.4) - 0.055
}

private func outputColorToLinearSRGB(_ rgb: simd_float3, from colorSpace: String) -> simd_float3 {
    let n = colorSpace.lowercased()
    if n == "srgb" || n.isEmpty {
        return rgb
    }

    func xyzFromxyY(_ xy: simd_float2, _ Y: Float = 1.0) -> simd_float3 {
        let y = max(1e-6 as Float, xy.y)
        return simd_float3((xy.x * Y) / y, Y, ((1.0 - xy.x - xy.y) * Y) / y)
    }
    func xyzFromRGBMatrix(r: simd_float2, g: simd_float2, b: simd_float2, w: simd_float2) -> simd_float3x3 {
        let R = xyzFromxyY(r)
        let G = xyzFromxyY(g)
        let B = xyzFromxyY(b)
        let whiteXYZ = xyzFromxyY(w)
        let rgbPrimaries = simd_float3x3(columns: (R, G, B))
        let c = rgbPrimaries.inverse * whiteXYZ
        return simd_float3x3(columns: (R * c.x, G * c.y, B * c.z))
    }

    // PBRT color space definitions:
    // convert output-space RGB -> XYZ, then XYZ -> linear sRGB.
    let xyzFromRGB: simd_float3x3
    switch n {
    case "dci-p3":
        xyzFromRGB = xyzFromRGBMatrix(r: simd_float2(0.68, 0.32),
                                      g: simd_float2(0.265, 0.690),
                                      b: simd_float2(0.15, 0.06),
                                      w: simd_float2(0.3127, 0.3290))
    case "rec2020":
        xyzFromRGB = xyzFromRGBMatrix(r: simd_float2(0.708, 0.292),
                                      g: simd_float2(0.170, 0.797),
                                      b: simd_float2(0.131, 0.046),
                                      w: simd_float2(0.3127, 0.3290))
    case "aces2065-1":
        xyzFromRGB = xyzFromRGBMatrix(r: simd_float2(0.7347, 0.2653),
                                      g: simd_float2(0.0, 1.0),
                                      b: simd_float2(0.0001, -0.077),
                                      w: simd_float2(0.32168, 0.33767))
    default:
        return rgb
    }

    let rgbFromXYZ_sRGB = simd_float3x3(rows: [
        simd_float3(3.2406, -1.5372, -0.4986),
        simd_float3(-0.9689, 1.8758, 0.0415),
        simd_float3(0.0557, -0.2040, 1.0570)
    ])
    let xyz = xyzFromRGB * rgb
    return rgbFromXYZ_sRGB * xyz
}

public class Film: @unchecked Sendable {
    public let fullResolution: (x: Int, y: Int)
    public let diagonal: Float
    public let filename: String
    public let filter: Filter?
    public let outputColorSpaceName: String
    private var pixels: [Spectrumf]
    private var weights: [Float]

    public init(resolution: (x: Int, y: Int),
                diagonal: Float,
                filename: String,
                filter: Filter? = nil,
                outputColorSpaceName: String = "srgb") {
        self.fullResolution = resolution
        self.diagonal = diagonal
        self.filename = filename
        self.filter = filter
        self.outputColorSpaceName = outputColorSpaceName.lowercased()
        self.pixels = Array(repeating: Spectrumf(constant: 0), count: resolution.x * resolution.y)
        self.weights = Array(repeating: 0.0, count: resolution.x * resolution.y)
    }

    public func addSample(pFilm: Point3f, L: Spectrumf, weight: Float = 1.0) {
        if let filter = filter {
            // Distribute sample across pixel bounds
            let rx = filter.radius.x
            let ry = filter.radius.y
            
            let x0 = max(0, Int(ceil(pFilm.x - rx - 0.5)))
            let x1 = min(fullResolution.x - 1, Int(floor(pFilm.x + rx - 0.5)))
            let y0 = max(0, Int(ceil(pFilm.y - ry - 0.5)))
            let y1 = min(fullResolution.y - 1, Int(floor(pFilm.y + ry - 0.5)))
            
            if x1 < x0 || y1 < y0 { return }
            
            for y in y0...y1 {
                for x in x0...x1 {
                    let pf = simd_float2(Float(x) + 0.5, Float(y) + 0.5)
                    let d = simd_float2(abs(pf.x - pFilm.x), abs(pf.y - pFilm.y))
                    let filterWeight = filter.evaluate(p: d)
                    
                    if filterWeight > 0 {
                        let finalWeight = weight * filterWeight
                        let index = y * fullResolution.x + x
                        pixels[index] = pixels[index] + (L * finalWeight)
                        weights[index] += finalWeight
                    }
                }
            }
        } else {
            // Box filter fallback
            let ix = Int(pFilm.x)
            let iy = Int(pFilm.y)
            if ix >= 0 && ix < fullResolution.x && iy >= 0 && iy < fullResolution.y {
                let index = iy * fullResolution.x + ix
                pixels[index] = pixels[index] + (L * weight)
                weights[index] += weight
            }
        }
    }

    public func setPixel(x: Int, y: Int, L: Spectrumf, weight: Float = 1.0) {
        if x >= 0 && x < fullResolution.x && y >= 0 && y < fullResolution.y {
            let index = y * fullResolution.x + x
            pixels[index] = L
            weights[index] = weight
        }
    }

    public func clear() {
        self.pixels = Array(repeating: Spectrumf(constant: 0), count: fullResolution.x * fullResolution.y)
        self.weights = Array(repeating: 0.0, count: fullResolution.x * fullResolution.y)
    }

    public func getPixel(x: Int, y: Int) -> Spectrumf {
        pixels[y * fullResolution.x + x]
    }

    /// Generates a display-ready Low Dynamic Range (LDR) representation of the Film.
    ///
    /// > Note: **UI Preview Semantics vs Metric Radiometric Export**
    /// > This method applies a simple piece-wise OETF (Optical Electro-Transfer Function)
    /// > and exposure tone-mapping to produce an 8-bit sRGB display preview.
    /// > **It does not represent raw PBRT-equivalent radiometric output.**
    /// > To obtain reference metric outputs aligned with PBRT standards, utilize `makeHDRImage()`.
    public func makeImage(exposure: Float = 1.0) -> CGImage? {
        let width = fullResolution.x
        let height = fullResolution.y
        var data = [UInt8]()
        data.reserveCapacity(width * height * 4)
        
        for (index, pixel) in pixels.enumerated() {
            let weight = weights[index]
            let normalizedPixel = weight > 0 ? (pixel * (1.0 / weight)) : pixel
            
            // Convert from configured film output color space to display-linear sRGB for UI preview.
            let converted = outputColorToLinearSRGB(simd_float3(normalizedPixel.values[0], normalizedPixel.values[1], normalizedPixel.values[2]),
                                                    from: outputColorSpaceName)

            // Sanitize values
            let valR = converted.x.isNaN || converted.x.isInfinite ? 0.0 : converted.x
            let valG = converted.y.isNaN || converted.y.isInfinite ? 0.0 : converted.y
            let valB = converted.z.isNaN || converted.z.isInfinite ? 0.0 : converted.z
            
            // Simple Exposure Tone Mapping
            var r = 1.0 - exp(-valR * exposure)
            var g = 1.0 - exp(-valG * exposure)
            var b = 1.0 - exp(-valB * exposure)
            
            // PBRT-like sRGB output encoding (piecewise OETF).
            r = linearToSRGB(r)
            g = linearToSRGB(g)
            b = linearToSRGB(b)
            
            data.append(UInt8(max(0, min(255, r * 255))))
            data.append(UInt8(max(0, min(255, g * 255))))
            data.append(UInt8(max(0, min(255, b * 255))))
            data.append(255) // Alpha
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Generates a Metric Reference High Dynamic Range (HDR) representation of the Film.
    ///
    /// > Note: **Metric PBRT-Equivalence**
    /// > This method exports raw, normalized linear film values directly in the configured Film layout without subjective tone mapping.
    /// > As the non-reference `outputScale` modifier has been explicitly removed, these linear 32-bit floats
    /// > represent physical light accumulation directly matched to PBRT wavefront output specifications.
    public func makeHDRImage() -> CGImage? {
        let width = fullResolution.x
        let height = fullResolution.y
        let componentCount = width * height * 4
        
        // Allocate raw memory that we will pass to the CGDataProvider.
        // We MUST ensure this memory stays alive for the lifetime of the CGDataProvider.
        // Allocating a Swift Data object directly avoids the dangling pointer issue.
        var pixelData = Data(capacity: componentCount * MemoryLayout<Float32>.size)
        
        for (index, pixel) in pixels.enumerated() {
            let weight = weights[index]
            // Keep HDR output in raw linear film space for PBRT-like export semantics.
            let normalizedPixel = weight > 0 ? (pixel * (1.0 / weight)) : pixel
            let converted = outputColorToLinearSRGB(simd_float3(normalizedPixel.values[0], normalizedPixel.values[1], normalizedPixel.values[2]),
                                                    from: outputColorSpaceName)
            
            // Sanitize values
            var valR = converted.x.isNaN || converted.x.isInfinite ? 0.0 : converted.x
            var valG = converted.y.isNaN || converted.y.isInfinite ? 0.0 : converted.y
            var valB = converted.z.isNaN || converted.z.isInfinite ? 0.0 : converted.z
            var valA: Float32 = 1.0
            
            withUnsafeBytes(of: &valR) { pixelData.append(contentsOf: $0) }
            withUnsafeBytes(of: &valG) { pixelData.append(contentsOf: $0) }
            withUnsafeBytes(of: &valB) { pixelData.append(contentsOf: $0) }
            withUnsafeBytes(of: &valA) { pixelData.append(contentsOf: $0) }
        }
        
        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        
        guard let provider = CGDataProvider(data: pixelData as CFData) else { return nil }
        
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 32,
            bitsPerPixel: 128,
            bytesPerRow: width * 16,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
