import Foundation
import MetalKit

let url = URL(fileURLWithPath: "/Users/holgervonameln/Downloads/bmw-m6/textures/sunflowers_equiarea.exr")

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
