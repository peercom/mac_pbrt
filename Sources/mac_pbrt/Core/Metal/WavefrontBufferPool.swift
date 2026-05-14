import Metal
import Foundation

extension WavefrontIntegrator {
    func pooledBuffer(length: Int, options: MTLResourceOptions) -> MTLBuffer? {
        if let idx = bufferPool.firstIndex(where: { $0.storageMode == options && $0.size >= length && $0.size <= length * 2 }) {
            let buf = bufferPool[idx].buffer
            bufferPool.remove(at: idx)
            return buf
        }
        let buf = context.device.makeBuffer(length: length, options: options)
        if let buf {
            MemoryTracker.shared.track("MTLBuffer.pooled", bytes: buf.length)
        }
        return buf
    }

    func returnToPool(_ buffer: MTLBuffer, options: MTLResourceOptions) {
        bufferPool.append((buffer: buffer, size: buffer.length, storageMode: options))
    }

    func releaseBufferPool() {
        let totalMB = Double(bufferPool.reduce(0) { $0 + $1.size }) / (1024 * 1024)
        if !bufferPool.isEmpty {
            diagnostics.log(.debug, "[BufferPool] Releasing \(bufferPool.count) pooled buffers (\(String(format: "%.1f", totalMB)) MB)")
        }
        bufferPool.removeAll()
    }

    public func releaseAllCaches() {
        releaseBufferPool()
        GlobalMetalTextureCache.shared.purgeAll()
        Spectrumf.clearSPDCache()
        BSDFLoader.clearCache()
        memoryTrackers.removeAll()
        diagnostics.log("[Memory] All caches released")
    }
}
