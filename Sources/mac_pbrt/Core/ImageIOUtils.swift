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

/// Bit depth and colour type from a PNG's IHDR chunk. Colour types: 0 grey, 2 RGB,
/// 3 palette, 4 grey with alpha, 6 RGBA. Nil when the file is not a PNG.
public func pngHeaderInfo(url: URL) -> (bitDepth: Int, colorType: Int)? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: 26), data.count >= 26 else { return nil }
    let bytes = [UInt8](data)
    let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    guard Array(bytes[0..<8]) == signature, Array(bytes[12..<16]) == Array("IHDR".utf8) else { return nil }
    return (Int(bytes[24]), Int(bytes[25]))
}

/// The samples of an image as the file stores them: `channels` values per pixel in
/// 0...1 (1 grey, 2 grey + alpha, 3 RGB, 4 RGBA), top row first, with no colour
/// management, no encoding applied and alpha not premultiplied.
public struct DecodedImageSamples {
    public let width: Int
    public let height: Int
    public let channels: Int
    public let samples: [Float]
}

/// Reads an 8- or 16-bit grey or RGB image, with or without alpha, at its full bit
/// depth. Nil for layouts it does not know (palettes, alpha first, floats).
public func decodeImageRawSamples(url: URL) -> DecodedImageSamples? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
          let image = CGImageSourceCreateImageAtIndex(source, 0, options),
          let model = image.colorSpace?.model,
          let provided = image.dataProvider?.data else {
        return nil
    }
    let bits = image.bitsPerComponent
    guard bits == 8 || bits == 16, image.bitsPerPixel % bits == 0,
          !image.bitmapInfo.contains(.floatComponents) else { return nil }
    let stored = image.bitsPerPixel / bits
    let colourChannels: Int
    switch model {
    case .monochrome: colourChannels = 1
    case .rgb: colourChannels = 3
    default: return nil
    }
    let hasAlpha: Bool
    let premultiplied: Bool
    switch image.alphaInfo {
    case .none: hasAlpha = false; premultiplied = false
    case .noneSkipLast: hasAlpha = false; premultiplied = false
    case .last: hasAlpha = true; premultiplied = false
    case .premultipliedLast: hasAlpha = true; premultiplied = true
    default: return nil
    }
    let expectedStored = colourChannels + ((hasAlpha || image.alphaInfo == .noneSkipLast) ? 1 : 0)
    guard stored == expectedStored else { return nil }

    let width = image.width, height = image.height, bytesPerRow = image.bytesPerRow
    let data = provided as Data
    let bytesPerSample = bits / 8
    guard width > 0, height > 0, data.count >= (height - 1) * bytesPerRow + width * stored * bytesPerSample else {
        return nil
    }
    let littleEndian = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little
    let channels = colourChannels + (hasAlpha ? 1 : 0)
    var samples = [Float](repeating: 0, count: width * height * channels)
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        let bytes = raw.bindMemory(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let src = y * bytesPerRow + x * stored * bytesPerSample
                let dst = (y * width + x) * channels
                for c in 0..<channels {
                    let o = src + c * bytesPerSample
                    if bits == 8 {
                        samples[dst + c] = Float(bytes[o]) / 255.0
                    } else {
                        let hi = littleEndian ? bytes[o + 1] : bytes[o]
                        let lo = littleEndian ? bytes[o] : bytes[o + 1]
                        samples[dst + c] = Float((UInt16(hi) << 8) | UInt16(lo)) / 65535.0
                    }
                }
                if premultiplied {
                    let alpha = samples[dst + channels - 1]
                    if alpha > 0 {
                        for c in 0..<colourChannels { samples[dst + c] = min(samples[dst + c] / alpha, 1) }
                    }
                }
            }
        }
    }
    return DecodedImageSamples(width: width, height: height, channels: channels, samples: samples)
}
