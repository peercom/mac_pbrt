import Foundation
import CoreGraphics
import ImageIO

let url = URL(fileURLWithPath: "/Users/holgervonameln/.gemini/antigravity/brain/2b93064a-80e5-43fa-88dd-42ed7ee890cf/hdr_fast_test_4.exr")
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
    print("Failed to create CGImageSource")
    exit(1)
}
guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("Failed to decode image at index 0")
    exit(1)
}
print("Successfully loaded EXR! Size: \(cgImage.width)x\(cgImage.height)")
