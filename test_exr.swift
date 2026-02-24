import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let colorSpace = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

let width = 2
let height = 2
var data: [Float32] = [
    1.0, 0.0, 0.0, 1.0,
    0.0, 1.0, 0.0, 1.0,
    0.0, 0.0, 1.0, 1.0,
    1.0, 1.0, 1.0, 1.0
]

let dataProv = CGDataProvider(data: Data(bytes: &data, count: data.count * 4) as CFData)!
let cgImage = CGImage(
    width: width,
    height: height,
    bitsPerComponent: 32,
    bitsPerPixel: 128,
    bytesPerRow: width * 16,
    space: colorSpace,
    bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
    provider: dataProv,
    decode: nil,
    shouldInterpolate: false,
    intent: .defaultIntent
)!

let url = URL(fileURLWithPath: "test.exr")
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.openEXR.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, cgImage, nil)
CGImageDestinationFinalize(dest)
print("Saved EXR")
