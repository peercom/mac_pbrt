import Metal
import Foundation
import Dispatch
import simd

extension simd_float4x4 {
    func toSIMD4x3() -> simd_float4x3 {
        simd_float4x3(columns: (
            simd_float3(self.columns.0[0], self.columns.0[1], self.columns.0[2]),
            simd_float3(self.columns.1[0], self.columns.1[1], self.columns.1[2]),
            simd_float3(self.columns.2[0], self.columns.2[1], self.columns.2[2]),
            simd_float3(self.columns.3[0], self.columns.3[1], self.columns.3[2])
        ))
    }
}

final class GlobalMetalTextureCache: @unchecked Sendable {
    private struct Entry {
        var texture: MTLTexture
        var estimatedBytes: Int
        var lastAccess: UInt64
    }

    static let shared = GlobalMetalTextureCache()

    private let queue = DispatchQueue(label: "GlobalMetalTextureCache")
    private var entries: [String: Entry] = [:]
    private var currentBytes: Int = 0
    private var accessCounter: UInt64 = 0
    private let budgetBytes: Int
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var renderLockCount: Int = 0

    private init() {
        let defaultBudget = 768 * 1024 * 1024
        if let envBudgetMB = ProcessInfo.processInfo.environment["PBRT_GPU_TEXTURE_CACHE_MB"],
           let mb = Int(envBudgetMB),
           mb > 0 {
            self.budgetBytes = mb * 1024 * 1024
        } else {
            self.budgetBytes = defaultBudget
        }
        setupMemoryPressureObserver()
    }

    func texture(forKey key: String) -> MTLTexture? {
        queue.sync {
            accessCounter &+= 1
            guard var entry = entries[key] else { return nil }
            entry.lastAccess = accessCounter
            entries[key] = entry
            return entry.texture
        }
    }

    func insert(_ texture: MTLTexture, forKey key: String) {
        queue.sync {
            accessCounter &+= 1
            let estimatedBytes = Self.estimatedTextureBytes(texture)
            if let old = entries[key] {
                currentBytes -= old.estimatedBytes
            }
            entries[key] = Entry(texture: texture, estimatedBytes: estimatedBytes, lastAccess: accessCounter)
            currentBytes += estimatedBytes
            trimToBudgetLocked()
        }
    }

    func purgeAll() {
        queue.sync {
            entries.removeAll(keepingCapacity: false)
            currentBytes = 0
        }
    }

    func lockForRender() {
        queue.sync { renderLockCount += 1 }
    }

    func unlockForRender() {
        queue.sync { renderLockCount = max(0, renderLockCount - 1) }
    }

    private func setupMemoryPressureObserver() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if self.renderLockCount > 0 {
                DiagnosticsLogger().log("[GPU Texture Cache] Memory pressure received but render is active; skipping eviction.")
                return
            }
            let event = source.data
            if event.contains(.critical) {
                self.entries.removeAll(keepingCapacity: false)
                self.currentBytes = 0
                DiagnosticsLogger().log("[GPU Texture Cache] Purged all textures due to critical memory pressure.")
            } else if event.contains(.warning) {
                self.trimToBytesLocked(self.budgetBytes / 2)
                DiagnosticsLogger().log("[GPU Texture Cache] Trimmed to ~\(self.budgetBytes / (2 * 1024 * 1024)) MB due to memory pressure warning.")
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    private func trimToBudgetLocked() {
        trimToBytesLocked(budgetBytes)
    }

    private func trimToBytesLocked(_ maxBytes: Int) {
        guard currentBytes > maxBytes else { return }
        let keysByAge = entries.sorted { $0.value.lastAccess < $1.value.lastAccess }.map(\.key)
        for key in keysByAge {
            guard currentBytes > maxBytes else { break }
            if let removed = entries.removeValue(forKey: key) {
                currentBytes -= removed.estimatedBytes
            }
        }
    }

    private static func estimatedTextureBytes(_ texture: MTLTexture) -> Int {
        let pixelBytes: Int
        switch texture.pixelFormat {
        case .r8Unorm, .r8Unorm_srgb, .a8Unorm:
            pixelBytes = 1
        case .r16Float:
            pixelBytes = 2
        case .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm, .bgra8Unorm_srgb, .r32Float:
            pixelBytes = 4
        case .rg16Float:
            pixelBytes = 4
        case .rgba16Float:
            pixelBytes = 8
        case .rgba32Float:
            pixelBytes = 16
        default:
            pixelBytes = 4
        }

        let base = max(texture.width, 1) * max(texture.height, 1) * max(texture.depth, 1) * max(texture.arrayLength, 1) * pixelBytes
        let mipFactor = texture.mipmapLevelCount > 1 ? (4.0 / 3.0) : 1.0
        return Int(Double(base) * mipFactor)
    }
}

public class DeallocationTracker {
    public let name: String
    private let logger = DiagnosticsLogger()

    public init(_ name: String) {
        self.name = name
        logger.log(.debug, "[Memory Tracker] + ALLOCATED: \(name)")
    }

    deinit {
        logger.log(.debug, "[Memory Tracker] - DEALLOCATED: \(name)")
    }
}

func floatToFloat16(_ value: Float) -> UInt16 {
    let bits = value.bitPattern
    let sign = UInt16((bits >> 16) & 0x8000)
    let exp = Int((bits >> 23) & 0xff) - 127 + 15
    var mant = bits & 0x7fffff

    if exp <= 0 {
        if exp < -10 { return sign }
        mant |= 0x800000
        let shift = UInt32(14 - exp)
        let halfMant = UInt16(mant >> shift)
        return sign | halfMant
    } else if exp >= 31 {
        return sign | 0x7c00
    } else {
        return sign | UInt16(exp << 10) | UInt16(mant >> 13)
    }
}
