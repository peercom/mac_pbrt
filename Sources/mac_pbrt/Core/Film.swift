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

    // PBRT color space matrices:
    // convert output-space RGB -> XYZ, then XYZ -> linear sRGB.
    let xyzFromRGB: simd_float3x3
    switch n {
    case "dci-p3":
        xyzFromRGB = simd_float3x3(rows: [
            simd_float3(0.486571, 0.265668, 0.198217),
            simd_float3(0.228975, 0.691739, 0.079287),
            simd_float3(0.000000, 0.045113, 1.043944)
        ])
    case "rec2020":
        xyzFromRGB = simd_float3x3(rows: [
            simd_float3(0.636958, 0.144617, 0.168881),
            simd_float3(0.262700, 0.677998, 0.059302),
            simd_float3(0.000000, 0.028073, 1.060985)
        ])
    case "aces2065-1":
        xyzFromRGB = simd_float3x3(rows: [
            simd_float3(0.952552, 0.000000, 0.000094),
            simd_float3(0.343966, 0.728166, -0.072133),
            simd_float3(0.000000, 0.000000, 1.008825)
        ])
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
    private let outputScale: Float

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
        self.outputScale = ProcessInfo.processInfo.environment["PBRT_FILM_SCALE"].flatMap(Float.init) ??
                           (1.0 / 106.856895)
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

    public func makeImage(exposure: Float = 1.0) -> CGImage? {
        let width = fullResolution.x
        let height = fullResolution.y
        var data = [UInt8]()
        data.reserveCapacity(width * height * 4)
        
        for (index, pixel) in pixels.enumerated() {
            let weight = weights[index]
            let normalizedPixel = (weight > 0 ? (pixel * (1.0 / weight)) : pixel) * outputScale
            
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
            
            // Sanitize values
            var valR = normalizedPixel.values[0].isNaN || normalizedPixel.values[0].isInfinite ? 0.0 : normalizedPixel.values[0]
            var valG = normalizedPixel.values[1].isNaN || normalizedPixel.values[1].isInfinite ? 0.0 : normalizedPixel.values[1]
            var valB = normalizedPixel.values[2].isNaN || normalizedPixel.values[2].isInfinite ? 0.0 : normalizedPixel.values[2]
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
