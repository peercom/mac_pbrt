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

    var phi = b * (t1 + b * (t2 + b * (t3 + b * (t4 + b * (t5 + b * (t6 + b * t7))))))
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

/// Bilinearly sample an equirectangular image at fractional UV coordinates.
/// Wraps in u (horizontal), clamps in v (vertical).
@inline(__always)
private func bilinearSampleEquirect(_ pixels: [simd_float4], _ width: Int, _ height: Int, _ u: Float, _ v: Float) -> simd_float4 {
    let fx = u * Float(width) - 0.5
    let fy = v * Float(height) - 0.5
    var x0 = Int(floor(fx))
    var y0 = Int(floor(fy))
    let tx = fx - Float(x0)
    let ty = fy - Float(y0)
    // Wrap x, clamp y
    x0 = ((x0 % width) + width) % width
    let x1 = (x0 + 1) % width
    y0 = max(0, min(y0, height - 1))
    let y1 = max(0, min(y0 + 1, height - 1))
    let p00 = pixels[y0 * width + x0]
    let p10 = pixels[y0 * width + x1]
    let p01 = pixels[y1 * width + x0]
    let p11 = pixels[y1 * width + x1]
    return (1 - tx) * (1 - ty) * p00 + tx * (1 - ty) * p10 +
           (1 - tx) * ty * p01 + tx * ty * p11
}

public class ImageInfiniteLight: EnvironmentLight {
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
    public let resolution: simd_int2
    public var imagePixels: [simd_float4] = []
    
    public init(lightToWorld: Transform, L: Spectrumf, filename: String, illuminance: Float? = nil) {
        self.lightToWorld = lightToWorld
        self.worldToLight = lightToWorld.inverse()
        self.L = L
        self.filename = filename
        
        var res = simd_int2(1, 1)
        var filter = [Float]()
        
        let fileURL: URL
        if filename.hasPrefix("file://") || filename.hasPrefix("http") {
            fileURL = URL(string: filename)!
        } else {
            fileURL = URL(fileURLWithPath: filename)
        }
        
        if let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let data = cgImage.dataProvider?.data {
            
            let width = cgImage.width
            let height = cgImage.height
            res = simd_int2(Int32(width), Int32(height))
            let len = CFDataGetLength(data)
            let ptr = CFDataGetBytePtr(data)!
            
            filter.reserveCapacity(width * height)
            self.imagePixels = [simd_float4](repeating: simd_float4(), count: width * height)
            
            if cgImage.bitsPerComponent == 32 {
                let floatPtr = ptr.withMemoryRebound(to: Float.self, capacity: len / 4) { $0 }
                let floatsPerPixel = cgImage.bitsPerPixel / 32
                for y in 0..<height {
                    for x in 0..<width {
                        let idx = (y * cgImage.bytesPerRow / 4) + (x * floatsPerPixel)
                        let r = max(0.0, floatPtr[idx])
                        let g = floatsPerPixel > 1 ? max(0.0, floatPtr[idx+1]) : r
                        let b = floatsPerPixel > 2 ? max(0.0, floatPtr[idx+2]) : r
                        let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                        filter.append(lum)
                        self.imagePixels[y * width + x] = simd_float4(r, g, b, 1.0)
                    }
                }
            } else if cgImage.bitsPerComponent == 16 {
                let halfPtr = ptr.withMemoryRebound(to: UInt16.self, capacity: len / 2) { $0 }
                let floatsPerPixel = cgImage.bitsPerPixel / 16
                for y in 0..<height {
                    for x in 0..<width {
                        let idx = (y * cgImage.bytesPerRow / 2) + (x * floatsPerPixel)
                        let r = max(0.0, Self.float16BitsToFloat(halfPtr[idx]))
                        let g = floatsPerPixel > 1 ? max(0.0, Self.float16BitsToFloat(halfPtr[idx+1])) : r
                        let b = floatsPerPixel > 2 ? max(0.0, Self.float16BitsToFloat(halfPtr[idx+2])) : r
                        let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                        filter.append(lum)
                        self.imagePixels[y * width + x] = simd_float4(r, g, b, 1.0)
                    }
                }
            } else {
                let bytePtr = ptr
                let bytesPerPixel = cgImage.bitsPerPixel / 8
                for y in 0..<height {
                    for x in 0..<width {
                        let idx = (y * cgImage.bytesPerRow) + (x * bytesPerPixel)
                        let r = Float(bytePtr[idx]) / 255.0
                        let g = bytesPerPixel > 1 ? Float(bytePtr[idx+1]) / 255.0 : r
                        let b = bytesPerPixel > 2 ? Float(bytePtr[idx+2]) / 255.0 : r
                        let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                        filter.append(lum)
                        self.imagePixels[y * width + x] = simd_float4(r, g, b, 1.0)
                    }
                }
            }
            // Detect equirectangular (2:1 aspect) vs equal-area octahedral (1:1 aspect).
            // PBRT v4 scene distributions typically ship pre-converted equal-area images.
            let isEquirectangular = (width >= 2 * height - 2) && (width <= 2 * height + 2)
            if isEquirectangular {
                print("[ImageInfiniteLight] Resampling \(width)x\(height) equirectangular → equal-area")
                let rawPixels = self.imagePixels
                var equalAreaPixels = [simd_float4](repeating: .zero, count: width * height)
                filter.removeAll(keepingCapacity: true)
                for ey in 0..<height {
                    for ex in 0..<width {
                        let u = (Float(ex) + 0.5) / Float(width)
                        let v = (Float(ey) + 0.5) / Float(height)
                        let d = equalAreaSquareToSphere(simd_float2(u, v))
                        let theta = acos(simd_clamp(d.z, -1, 1))
                        let phi = atan2(d.y, d.x)
                        let eq_u = (phi + .pi) / (2 * .pi)
                        let eq_v = theta / .pi
                        let pixel = bilinearSampleEquirect(rawPixels, width, height, eq_u, eq_v)
                        equalAreaPixels[ey * width + ex] = pixel
                        let lum = pixel.x * 0.2126 + pixel.y * 0.7152 + pixel.z * 0.0722
                        filter.append(lum)
                    }
                }
                self.imagePixels = equalAreaPixels
            } else {
                print("[ImageInfiniteLight] Image \(width)x\(height) detected as equal-area octahedral (no resampling)")
            }
        } else {
            print("ImageInfiniteLight: Failed to load \(filename)")
            filter = [1.0]
            self.imagePixels = [simd_float4(1, 1, 1, 1)]
        }
        if filter.isEmpty {
            filter = [1.0]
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
                print("ImageInfiniteLight: WARNING: illuminance ignored because map has zero upper-hemisphere luminance.")
            }
        }

        self.resolution = res
        self.distribution = PiecewiseConstant2D(data: filter, nx: Int(res.x), ny: Int(res.y))
        self.compensatedDistribution = PiecewiseConstant2D(data: compensated, nx: Int(res.x), ny: Int(res.y))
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
        print("  [ImageInfiniteLight] Portal: area=\(area), normal=\(n)")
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
