import Metal
import MetalFX

final class MetalFXDenoiser {
    private let scaler: MTLFXTemporalScaler
    let colorInputTexture: MTLTexture
    let colorOutputTexture: MTLTexture
    let depthTexture: MTLTexture
    private let motionTexture: MTLTexture
    private var needsReset: Bool = true

    static func isSupported(device: MTLDevice) -> Bool {
        return MTLFXTemporalScalerDescriptor.supportsDevice(device)
    }

    init?(device: MTLDevice, commandQueue: MTLCommandQueue, width: Int, height: Int) {
        let diagnostics = DiagnosticsLogger()
        guard width >= 64 && height >= 64 else {
            diagnostics.log(.debug, "[MetalFXDenoiser] Image too small (\(width)x\(height)), minimum 64x64. Skipping denoiser.")
            return nil
        }

        // Color input: read by MetalFX, written by our prepare kernel
        let colorInDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        colorInDesc.usage = [.shaderRead, .shaderWrite]
        colorInDesc.storageMode = .private

        // Color output: MetalFX writes here as a render target, our kernel reads it
        let colorOutDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        colorOutDesc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        colorOutDesc.storageMode = .private

        // Depth: written by our AOV kernel, read by MetalFX
        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        depthDesc.usage = [.shaderRead, .shaderWrite]
        depthDesc.storageMode = .private

        // Motion: zero (static scene) — use shared so we can CPU-zero it
        let motionDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: width, height: height, mipmapped: false)
        motionDesc.usage = [.shaderRead]
        motionDesc.storageMode = .shared

        guard let colorIn = device.makeTexture(descriptor: colorInDesc),
              let colorOut = device.makeTexture(descriptor: colorOutDesc),
              let depth = device.makeTexture(descriptor: depthDesc),
              let motion = device.makeTexture(descriptor: motionDesc) else {
            diagnostics.log("[MetalFXDenoiser] Failed to create textures.")
            return nil
        }

        colorIn.label = "denoiserColorInput"
        colorOut.label = "denoiserColorOutput"
        depth.label = "denoiserDepth"
        motion.label = "denoiserMotion"

        // Zero-fill motion texture (static scene — no motion vectors)
        let zeroBytes = [UInt8](repeating: 0, count: width * height * 4) // rg16Float = 4 bytes/pixel
        let region = MTLRegion(origin: MTLOrigin(), size: MTLSize(width: width, height: height, depth: 1))
        zeroBytes.withUnsafeBufferPointer { ptr in
            guard let baseAddress = ptr.baseAddress else { return }
            motion.replace(region: region, mipmapLevel: 0,
                           withBytes: baseAddress, bytesPerRow: width * 4)
        }

        let desc = MTLFXTemporalScalerDescriptor()
        desc.inputWidth = width
        desc.inputHeight = height
        desc.outputWidth = width
        desc.outputHeight = height
        desc.colorTextureFormat = .rgba16Float
        desc.depthTextureFormat = .r32Float
        desc.motionTextureFormat = .rg16Float
        desc.outputTextureFormat = .rgba16Float
        // Note: isAutoExposureEnabled crushes HDR path-traced values to black — leave disabled

        guard MTLFXTemporalScalerDescriptor.supportsDevice(device) else {
            diagnostics.log(.debug, "[MetalFXDenoiser] Device does not support MetalFX temporal scaling.")
            return nil
        }

        guard let scaler = desc.makeTemporalScaler(device: device) else {
            diagnostics.log("[MetalFXDenoiser] Failed to create MTLFXTemporalScaler.")
            return nil
        }

        // Our depth is linear ray distance: small = near, large = far (not reversed-Z)
        scaler.isDepthReversed = false

        self.scaler = scaler
        self.colorInputTexture = colorIn
        self.colorOutputTexture = colorOut
        self.depthTexture = depth
        self.motionTexture = motion
    }

    func encode(commandBuffer: MTLCommandBuffer) {
        scaler.colorTexture = colorInputTexture
        scaler.depthTexture = depthTexture
        scaler.motionTexture = motionTexture
        scaler.outputTexture = colorOutputTexture
        scaler.jitterOffsetX = 0
        scaler.jitterOffsetY = 0
        scaler.reset = needsReset
        scaler.encode(commandBuffer: commandBuffer)
        needsReset = false
    }

    func resetHistory() {
        needsReset = true
    }
}
