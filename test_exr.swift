import Foundation
import ImageIO
import CoreGraphics

let url = URL(fileURLWithPath: "/Users/holgervonameln/Downloads/bmw-m6/textures/sunflowers_equiarea.exr")
if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
    let count = CGImageSourceGetCount(source)
    if count > 0 {
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            print("Properties: \(props)")
            if let img = CGImageSourceCreateImageAtIndex(source, 0, nil) {
               print("Successfully loaded CGImage: \(img.width)x\(img.height)")
            } else {
               print("Could not create CGImage.")
            }
        }
    }
} else {
    print("Failed to load EXR.")
}
