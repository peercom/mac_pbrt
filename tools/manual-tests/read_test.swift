import Foundation
import CoreGraphics
import ImageIO

guard let path = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_EXR"] else {
    print("Set RAYLOOM_MANUAL_EXR to the EXR file to decode.")
    exit(2)
}
let url = URL(fileURLWithPath: path)
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
    print("Failed to create CGImageSource")
    exit(1)
}
guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("Failed to decode image at index 0")
    exit(1)
}
print("Successfully loaded EXR! Size: \(cgImage.width)x\(cgImage.height)")
