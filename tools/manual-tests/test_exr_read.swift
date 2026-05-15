import Foundation
import CoreGraphics
import ImageIO

guard let path = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_EXR"] else {
    print("Set RAYLOOM_MANUAL_EXR to the EXR file to inspect.")
    exit(2)
}
let url = URL(fileURLWithPath: path)
guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
    fatalError("Failed to open source")
}
guard let cgimg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fatalError("Failed to create cgimg")
}
let bytesPerRow = cgimg.bytesPerRow
print("Bits/Comp: \(cgimg.bitsPerComponent) Bits/Pixel: \(cgimg.bitsPerPixel)")

if let data = cgimg.dataProvider?.data {
    let len = CFDataGetLength(data)
    let ptr = CFDataGetBytePtr(data)!
    
    if cgimg.bitsPerComponent == 16 {
        print("16-bit Float!") // we would need to manually read Float16
    } else if cgimg.bitsPerComponent == 32 {
        print("32-bit Float!")
        let floatPtr = ptr.withMemoryRebound(to: Float.self, capacity: len / 4) { $0 }
        print("Pixel 0:", floatPtr[0], floatPtr[1], floatPtr[2])
    }
}
