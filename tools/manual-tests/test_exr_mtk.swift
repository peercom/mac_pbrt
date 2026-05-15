import Foundation
import MetalKit

guard let path = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_EXR"] else {
    print("Set RAYLOOM_MANUAL_EXR to the EXR file to load with MTKTextureLoader.")
    exit(2)
}
let url = URL(fileURLWithPath: path)

guard let device = MTLCreateSystemDefaultDevice() else {
    print("No Metal device.")
    exit(1)
}

let loader = MTKTextureLoader(device: device)
do {
    let texture = try loader.newTexture(URL: url, options: nil)
    print("Successfully loaded EXR texture via MTKTextureLoader: \(texture.width)x\(texture.height), format: \(texture.pixelFormat.rawValue)")
} catch {
    print("MTKTextureLoader failed to load EXR: \(error)")
}
