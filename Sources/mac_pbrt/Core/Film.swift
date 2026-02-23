import Foundation
import CoreGraphics

public class Film {
    public let fullResolution: (x: Int, y: Int)
    public let diagonal: Float
    public let filename: String
    private var pixels: [Spectrumf]
    private var weights: [Float]

    public init(resolution: (x: Int, y: Int), diagonal: Float, filename: String) {
        self.fullResolution = resolution
        self.diagonal = diagonal
        self.filename = filename
        self.pixels = Array(repeating: Spectrumf(constant: 0), count: resolution.x * resolution.y)
        self.weights = Array(repeating: 0.0, count: resolution.x * resolution.y)
    }

    public func addSample(pFilm: Point3f, L: Spectrumf, weight: Float = 1.0) {
        let ix = Int(pFilm.x)
        let iy = Int(pFilm.y)
        if ix >= 0 && ix < fullResolution.x && iy >= 0 && iy < fullResolution.y {
            let index = iy * fullResolution.x + ix
            pixels[index] = pixels[index] + (L * weight)
            weights[index] += weight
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
            let normalizedPixel = weight > 0 ? (pixel * (1.0 / weight)) : pixel
            
            // Simple Exposure Tone Mapping
            var r = 1.0 - exp(-normalizedPixel.values[0] * exposure)
            var g = 1.0 - exp(-normalizedPixel.values[1] * exposure)
            var b = 1.0 - exp(-normalizedPixel.values[2] * exposure)
            
            // Gamma Correction (2.2)
            r = pow(max(0, r), 1.0 / 2.2)
            g = pow(max(0, g), 1.0 / 2.2)
            b = pow(max(0, b), 1.0 / 2.2)
            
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
}
