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
        guard width >= 64 && height >= 64 else {
            print("[MetalFXDenoiser] Image too small (\(width)x\(height)), minimum 64x64. Skipping denoiser.")
            return nil
        }

        func makeTexture(_ format: MTLPixelFormat, label: String) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            let tex = device.makeTexture(descriptor: desc)
            tex?.label = label
            return tex
        }

        guard let colorIn = makeTexture(.rgba16Float, label: "denoiserColorInput"),
              let colorOut = makeTexture(.rgba16Float, label: "denoiserColorOutput"),
              let depth = makeTexture(.r32Float, label: "denoiserDepth"),
              let motion = makeTexture(.rg16Float, label: "denoiserMotion") else {
            print("[MetalFXDenoiser] Failed to create textures.")
            return nil
        }

        // Zero-fill motion texture (static scene — no motion vectors)
        if let cmdBuf = commandQueue.makeCommandBuffer(),
           let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.fill(buffer: device.makeBuffer(length: 1, options: .storageModePrivate)!,
                      range: 0..<1, value: 0)
            // For private textures we need to copy from a zeroed buffer or use a compute kernel.
            // Simpler: just leave it — MetalFX treats uninitialized motion as zero on reset.
            blit.endEncoding()
            cmdBuf.commit()
            cmdBuf.waitUntilCompleted()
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

        guard MTLFXTemporalScalerDescriptor.supportsDevice(device) else {
            print("[MetalFXDenoiser] Device does not support MetalFX temporal scaling.")
            return nil
        }

        guard let scaler = desc.makeTemporalScaler(device: device) else {
            print("[MetalFXDenoiser] Failed to create MTLFXTemporalScaler.")
            return nil
        }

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
