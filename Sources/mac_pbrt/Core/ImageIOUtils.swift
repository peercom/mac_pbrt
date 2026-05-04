import Foundation
import CoreGraphics
import ImageIO

public struct DecodedImageRGBA {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let data: [UInt8]
}

public func decodeImageRGBA(url: URL) -> DecodedImageRGBA? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options) else {
        return nil
    }

    let width = cgImage.width
    let height = cgImage.height
    guard width > 0, height > 0 else {
        return nil
    }

    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    let drew = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
        guard let baseAddress = rawBuffer.baseAddress,
              let context = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
              ) else {
            return false
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }

    guard drew else {
        return nil
    }

    return DecodedImageRGBA(width: width, height: height, bytesPerRow: bytesPerRow, data: pixels)
}
