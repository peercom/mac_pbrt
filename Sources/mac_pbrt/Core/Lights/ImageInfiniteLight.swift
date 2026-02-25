import Foundation
import CoreGraphics
import ImageIO
import simd

public class ImageInfiniteLight: EnvironmentLight {
    public let flags: LightFlags = [.infinite, .area]
    public let nSamples: Int = 1
    
    public let L: Spectrumf
    public let filename: String

    public var worldCenter: Point3f = Point3f(0, 0, 0)
    public var worldRadius: Float = 1.0
    
    public let lightToWorld: Transform
    public let worldToLight: Transform
    
    public let distribution: PiecewiseConstant2D
    public let resolution: simd_int2
    public var imagePixels: [simd_float3] = []
    
    public init(lightToWorld: Transform, L: Spectrumf, filename: String) {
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
            self.imagePixels = [simd_float3](repeating: simd_float3(), count: width * height)
            
            if cgImage.bitsPerComponent == 32 {
                let floatPtr = ptr.withMemoryRebound(to: Float.self, capacity: len / 4) { $0 }
                let floatsPerPixel = cgImage.bitsPerPixel / 32
                for y in 0..<height {
                    let sinTheta = sin(Float.pi * Float(Float(y) + 0.5) / Float(height))
                    for x in 0..<width {
                        let idx = (y * cgImage.bytesPerRow / 4) + (x * floatsPerPixel)
                        let r = max(0.0, floatPtr[idx])
                        let g = floatsPerPixel > 1 ? max(0.0, floatPtr[idx+1]) : r
                        let b = floatsPerPixel > 2 ? max(0.0, floatPtr[idx+2]) : r
                        let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                        filter.append(lum * sinTheta)
                        self.imagePixels[y * width + x] = simd_float3(r, g, b)
                    }
                }
            } else if cgImage.bitsPerComponent == 16 {
                let halfPtr = ptr.withMemoryRebound(to: Float16.self, capacity: len / 2) { $0 }
                let floatsPerPixel = cgImage.bitsPerPixel / 16
                for y in 0..<height {
                    let sinTheta = sin(Float.pi * Float(Float(y) + 0.5) / Float(height))
                    for x in 0..<width {
                        let idx = (y * cgImage.bytesPerRow / 2) + (x * floatsPerPixel)
                        let r = max(0.0, Float(halfPtr[idx]))
                        let g = floatsPerPixel > 1 ? max(0.0, Float(halfPtr[idx+1])) : r
                        let b = floatsPerPixel > 2 ? max(0.0, Float(halfPtr[idx+2])) : r
                        let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                        filter.append(lum * sinTheta)
                        self.imagePixels[y * width + x] = simd_float3(r, g, b)
                    }
                }
            } else {
                let bytePtr = ptr
                let bytesPerPixel = cgImage.bitsPerPixel / 8
                for y in 0..<height {
                    let sinTheta = sin(Float.pi * Float(Float(y) + 0.5) / Float(height))
                    for x in 0..<width {
                        let idx = (y * cgImage.bytesPerRow) + (x * bytesPerPixel)
                        let r = Float(bytePtr[idx]) / 255.0
                        let g = bytesPerPixel > 1 ? Float(bytePtr[idx+1]) / 255.0 : r
                        let b = bytesPerPixel > 2 ? Float(bytePtr[idx+2]) / 255.0 : r
                        let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                        filter.append(lum * sinTheta)
                        self.imagePixels[y * width + x] = simd_float3(r, g, b)
                    }
                }
            }
        } else {
            print("ImageInfiniteLight: Failed to load \(filename)")
            filter = [1.0]
            self.imagePixels = [simd_float3(1, 1, 1)]
        }
        self.resolution = res
        self.distribution = PiecewiseConstant2D(data: filter, nx: Int(res.x), ny: Int(res.y))
    }
    
    public func unoccluded(scene: PBRTScene, p0: Interaction, p1: Interaction) -> Bool {
        return VisibilityTester(p0: p0, p1: p1).unoccluded(scene: scene)
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let (uv, mapPdf, _) = distribution.sample(u: simd_float2(u.x, u.y))
        if mapPdf == 0 {
            return (Spectrumf(constant: 0), Vector3f(0, 1, 0), 0, VisibilityTester(p0: si, p1: si))
        }
        
        let theta = uv.y * Float.pi
        let phi = uv.x * 2.0 * Float.pi
        let cos_theta = cos(theta)
        let sin_theta = sin(theta)
        let sin_phi = sin(phi)
        let cos_phi = cos(phi)
        
        // Spherical coordinate to direction, mapped to PBRT standard matching CGImage layout
        let wLight = Vector3f(sin_theta * cos_phi, cos_theta, sin_theta * sin_phi)
        let wi = lightToWorld.apply(wLight).normalized()
        
        var pdf = mapPdf / (2.0 * Float.pi * Float.pi * sin_theta)
        if sin_theta == 0 || pdf.isNaN || pdf.isInfinite {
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
    
    public func le(ray: Ray) -> Spectrumf {
        let wLight = worldToLight.apply(ray.d).normalized()
        
        let theta = acos(min(max(wLight.y, -1.0), 1.0))
        var phi = atan2(wLight.z, wLight.x)
        if phi < 0 { phi += 2.0 * Float.pi }
        
        let u = phi / (2.0 * Float.pi)
        let v = theta / Float.pi
        
        let x = min(max(Int(u * Float(resolution.x)), 0), Int(resolution.x) - 1)
        let y = min(max(Int(v * Float(resolution.y)), 0), Int(resolution.y) - 1)
        let pixel = imagePixels[y * Int(resolution.x) + x]
        
        return L * Spectrumf(values: [pixel.x, pixel.y, pixel.z, 1.0])
    }
}
