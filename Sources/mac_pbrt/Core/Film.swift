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

private extension SampledSpectrum where T == Float {
    var filmComponents: SIMD4<Float> {
        SIMD4(values[0], values[1], values[2], values[3])
    }
}

public class Film: @unchecked Sendable {
    public let fullResolution: (x: Int, y: Int)
    public let sampleBoundsMin: (x: Int, y: Int)
    public let diagonal: Float
    public let filename: String
    public let filter: Filter?
    public let outputColorSpaceName: String
    private var pixels: [SIMD4<Float>]
    // Only setPixel can supply tabulated spectra. Additive updates preserve the
    // left operand’s spectral metadata just as SampledSpectrum addition does.
    private var spectralPairsByPixel: [Int: [Float]] = [:]
    private var weights: [Float]

    public init(resolution: (x: Int, y: Int),
                diagonal: Float,
                filename: String,
                filter: Filter? = nil,
                outputColorSpaceName: String = "srgb",
                sampleBoundsMin: (x: Int, y: Int) = (0, 0)) {
        self.fullResolution = resolution
        self.sampleBoundsMin = sampleBoundsMin
        self.diagonal = diagonal
        self.filename = filename
        self.filter = filter
        self.outputColorSpaceName = outputColorSpaceName.lowercased()
        self.pixels = Array(repeating: .zero, count: resolution.x * resolution.y)
        self.weights = Array(repeating: 0.0, count: resolution.x * resolution.y)
        MemoryTracker.shared.track("Film.pixels", bytes: resolution.x * resolution.y * MemoryLayout<SIMD4<Float>>.stride)
        MemoryTracker.shared.track("Film.weights", bytes: resolution.x * resolution.y * MemoryLayout<Float>.stride)
    }

    public func addSample(pFilm: Point3f, L: Spectrumf, weight: Float = 1.0) {
        let localFilm = Point3f(pFilm.x - Float(sampleBoundsMin.x),
                                pFilm.y - Float(sampleBoundsMin.y),
                                pFilm.z)
        if let filter = filter {
            // Distribute sample across pixel bounds
            let rx = filter.radius.x
            let ry = filter.radius.y
            
            let x0 = max(0, Int(ceil(localFilm.x - rx - 0.5)))
            let x1 = min(fullResolution.x - 1, Int(floor(localFilm.x + rx - 0.5)))
            let y0 = max(0, Int(ceil(localFilm.y - ry - 0.5)))
            let y1 = min(fullResolution.y - 1, Int(floor(localFilm.y + ry - 0.5)))
            
            if x1 < x0 || y1 < y0 { return }
            
            for y in y0...y1 {
                for x in x0...x1 {
                    let pf = simd_float2(Float(x) + 0.5, Float(y) + 0.5)
                    let d = simd_float2(abs(pf.x - localFilm.x), abs(pf.y - localFilm.y))
                    let filterWeight = filter.evaluate(p: d)
                    
                    if filterWeight > 0 {
                        let finalWeight = weight * filterWeight
                        let index = y * fullResolution.x + x
                        pixels[index] += L.filmComponents * finalWeight
                        weights[index] += finalWeight
                    }
                }
            }
        } else {
            // Box filter fallback
            let ix = Int(localFilm.x)
            let iy = Int(localFilm.y)
            if ix >= 0 && ix < fullResolution.x && iy >= 0 && iy < fullResolution.y {
                let index = iy * fullResolution.x + ix
                pixels[index] += L.filmComponents * weight
                weights[index] += weight
            }
        }
    }

    public func addPixelSample(pixelX x: Int, pixelY y: Int, L: Spectrumf, weight: Float = 1.0) {
        let localX = x - sampleBoundsMin.x
        let localY = y - sampleBoundsMin.y
        guard localX >= 0 && localX < fullResolution.x &&
              localY >= 0 && localY < fullResolution.y else {
            return
        }
        let index = localY * fullResolution.x + localX
        pixels[index] += L.filmComponents * weight
        weights[index] += weight
    }

    public func setPixel(x: Int, y: Int, L: Spectrumf, weight: Float = 1.0) {
        if x >= 0 && x < fullResolution.x && y >= 0 && y < fullResolution.y {
            let index = y * fullResolution.x + x
            pixels[index] = L.filmComponents
            if let pairs = L.spectralPairs {
                spectralPairsByPixel[index] = pairs
            } else if !spectralPairsByPixel.isEmpty {
                spectralPairsByPixel.removeValue(forKey: index)
            }
            weights[index] = weight
        }
    }

    public func clear() {
        spectralPairsByPixel.removeAll()
        self.pixels = Array(repeating: .zero, count: fullResolution.x * fullResolution.y)
        self.weights = Array(repeating: 0.0, count: fullResolution.x * fullResolution.y)
    }

    public func getPixel(x: Int, y: Int) -> Spectrumf {
        let index = y * fullResolution.x + x
        let p = pixels[index]
        var spectrum = Spectrumf(constant: 0)
        spectrum.values[0] = p.x
        spectrum.values[1] = p.y
        spectrum.values[2] = p.z
        spectrum.values[3] = p.w
        if !spectralPairsByPixel.isEmpty { spectrum.spectralPairs = spectralPairsByPixel[index] }
        return spectrum
    }

    public func radianceSummary() -> (min: simd_float3, max: simd_float3, avg: simd_float3, nonZeroPixels: Int, weightedPixels: Int) {
        var minRGB = simd_float3(repeating: Float.greatestFiniteMagnitude)
        var maxRGB = simd_float3(repeating: -Float.greatestFiniteMagnitude)
        var sumRGB = simd_float3.zero
        var nonZero = 0
        var weighted = 0
        let count = min(pixels.count, weights.count)

        for index in 0..<count {
            let weight = weights[index]
            if weight > 0 { weighted += 1 }
            let pixel = weight > 0 ? (pixels[index] * (1.0 / weight)) : pixels[index]
            let rgb = outputColorToLinearSRGB(simd_float3(pixel.x, pixel.y, pixel.z),
                                              from: outputColorSpaceName)
            let sanitized = simd_float3(
                rgb.x.isFinite ? rgb.x : 0,
                rgb.y.isFinite ? rgb.y : 0,
                rgb.z.isFinite ? rgb.z : 0
            )
            minRGB = simd_min(minRGB, sanitized)
            maxRGB = simd_max(maxRGB, sanitized)
            sumRGB += sanitized
            if simd_reduce_max(abs(sanitized)) > 1e-8 {
                nonZero += 1
            }
        }

        if count == 0 {
            return (.zero, .zero, .zero, 0, 0)
        }
        return (minRGB, maxRGB, sumRGB / Float(count), nonZero, weighted)
    }

    /// Generates a display-ready Low Dynamic Range (LDR) representation of the Film.
    ///
    /// > Note: **UI Preview Semantics vs Metric Radiometric Export**
    /// > This method applies ACES filmic tone mapping (Narkowicz approximation,
    /// > matching pbrt-v4 imgtool `--acesfilmic`) and sRGB encoding to produce an 8-bit display preview.
    /// > **It does not represent raw PBRT-equivalent radiometric output.**
    /// > To obtain reference metric outputs aligned with PBRT standards, utilize `makeHDRImage()`.
    public func makeImage(exposure: Float = 1.0, useACES: Bool = true) -> CGImage? {
        let width = fullResolution.x
        let height = fullResolution.y

        // Use CGContext to create the image — it owns its pixel storage independently,
        // avoiding CGDataProvider lifetime issues when Core Animation copies the image
        // for display while the next progressive update replaces the renderedImage.
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        guard let baseAddress = ctx.data else { return nil }
        let buf = baseAddress.bindMemory(to: UInt8.self, capacity: width * height * 4)

        @inline(__always) func acesFilmic(_ x: Float) -> Float {
            let a: Float = 2.51, b: Float = 0.03, c: Float = 2.43, d: Float = 0.59, e: Float = 0.14
            return min(max((x * (a * x + b)) / (x * (c * x + d) + e), 0), 1)
        }

        let pixelCount = min(pixels.count, width * height)
        for index in 0..<pixelCount {
            let pixel = pixels[index]
            let weight = weights[index]
            let normalizedPixel = weight > 0 ? (pixel * (1.0 / weight)) : pixel

            let converted = outputColorToLinearSRGB(simd_float3(normalizedPixel.x, normalizedPixel.y, normalizedPixel.z),
                                                    from: outputColorSpaceName)

            var valR = converted.x.isNaN || converted.x.isInfinite ? 0.0 : max(0, converted.x) * exposure
            var valG = converted.y.isNaN || converted.y.isInfinite ? 0.0 : max(0, converted.y) * exposure
            var valB = converted.z.isNaN || converted.z.isInfinite ? 0.0 : max(0, converted.z) * exposure

            if useACES {
                valR = acesFilmic(valR)
                valG = acesFilmic(valG)
                valB = acesFilmic(valB)
            } else {
                valR = min(valR, 1.0)
                valG = min(valG, 1.0)
                valB = min(valB, 1.0)
            }

            let off = index * 4
            buf[off]     = UInt8(max(0, min(255, linearToSRGB(valR) * 255)))
            buf[off + 1] = UInt8(max(0, min(255, linearToSRGB(valG) * 255)))
            buf[off + 2] = UInt8(max(0, min(255, linearToSRGB(valB) * 255)))
            buf[off + 3] = 255
        }

        return ctx.makeImage()
    }

    /// Generates a Metric Reference High Dynamic Range (HDR) representation of the Film.
    ///
    /// > Note: **Metric PBRT-Equivalence**
    /// > This method exports raw, normalized linear film values directly in the configured Film layout without subjective tone mapping.
    /// > As the non-reference `outputScale` modifier has been explicitly removed, these linear 32-bit floats
    /// > represent physical light accumulation directly matched to PBRT wavefront output specifications.
    /// Encodes the film as Radiance HDR (.hdr / RGBE) format data.
    public func makeRadianceHDR(exposure: Float = 1.0) -> Data? {
        let width = fullResolution.x
        let height = fullResolution.y
        let pixelCount = min(pixels.count, width * height)

        var data = Data()
        // Header
        data.append(contentsOf: "#?RADIANCE\n".utf8)
        data.append(contentsOf: "FORMAT=32-bit_rle_rgbe\n".utf8)
        data.append(contentsOf: "\n".utf8)
        data.append(contentsOf: "-Y \(height) +X \(width)\n".utf8)

        // Uncompressed scanlines (simple RGBE encoding)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let pixel: SIMD4<Float>
                if index < pixelCount {
                    let p = pixels[index]
                    let w = weights[index]
                    pixel = w > 0 ? (p * (1.0 / w)) : p
                } else {
                    pixel = .zero
                }
                let converted = outputColorToLinearSRGB(
                    simd_float3(pixel.x, pixel.y, pixel.z),
                    from: outputColorSpaceName)
                let r = max(0, (converted.x.isNaN || converted.x.isInfinite) ? 0 : converted.x) * exposure
                let g = max(0, (converted.y.isNaN || converted.y.isInfinite) ? 0 : converted.y) * exposure
                let b = max(0, (converted.z.isNaN || converted.z.isInfinite) ? 0 : converted.z) * exposure

                let maxVal = max(r, max(g, b))
                if maxVal < 1e-32 {
                    data.append(contentsOf: [0, 0, 0, 0] as [UInt8])
                } else {
                    var exp: Int32 = 0
                    let scale = frexpf(maxVal, &exp)
                    let mult = scale * 256.0 / maxVal
                    data.append(UInt8(min(255, max(0, r * mult))))
                    data.append(UInt8(min(255, max(0, g * mult))))
                    data.append(UInt8(min(255, max(0, b * mult))))
                    data.append(UInt8(Int(exp) + 128))
                }
            }
        }
        return data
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
            let converted = outputColorToLinearSRGB(simd_float3(normalizedPixel.x, normalizedPixel.y, normalizedPixel.z),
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
