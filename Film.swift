import Foundation
import CoreGraphics

public class Film {
    public let fullResolution: (x: Int, y: Int)
    public let diagonal: Float
    public let filename: String
    private var pixels: [Spectrumf]

    public init(resolution: (x: Int, y: Int), diagonal: Float, filename: String) {
        self.fullResolution = resolution
        self.diagonal = diagonal
        self.filename = filename
        self.pixels = Array(repeating: Spectrumf(constant: 0), count: resolution.x * resolution.y)
    }

    public func addSample(pFilm: Point3f, L: Spectrumf, weight: Float = 1.0) {
        let ix = Int(pFilm.x)
        let iy = Int(pFilm.y)
        if ix >= 0 && ix < fullResolution.x && iy >= 0 && iy < fullResolution.y {
            let index = iy * fullResolution.x + ix
            pixels[index] = pixels[index] + (L * weight)
        }
    }

    public func getPixel(x: Int, y: Int) -> Spectrumf {
        pixels[y * fullResolution.x + x]
    }

    public func makeImage() -> CGImage? {
        let width = fullResolution.x
        let height = fullResolution.y
        var data = [UInt8]()
        data.reserveCapacity(width * height * 4)

        for pixel in pixels {
            let (r, g, b) = pixel.toRGB()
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
