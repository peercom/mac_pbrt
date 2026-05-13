import Metal
import MetalKit
import MetalPerformanceShaders
import Foundation
import Dispatch
import simd

extension simd_float4x4 {
    func toSIMD4x3() -> simd_float4x3 {
        return simd_float4x3(columns: (
            simd_float3(self.columns.0[0], self.columns.0[1], self.columns.0[2]),
            simd_float3(self.columns.1[0], self.columns.1[1], self.columns.1[2]),
            simd_float3(self.columns.2[0], self.columns.2[1], self.columns.2[2]),
            simd_float3(self.columns.3[0], self.columns.3[1], self.columns.3[2])
        ))
    }
}

private final class GlobalMetalTextureCache: @unchecked Sendable {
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
    /// When > 0, memory pressure eviction is suppressed to prevent
    /// freeing textures that may be in use by an active GPU render pass.
    private var renderLockCount: Int = 0

    private init() {
        let defaultBudget = 768 * 1024 * 1024 // 768 MB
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

    /// Suppress memory-pressure eviction while a render is active.
    /// Textures in the cache may also be bound to GPU encoders via the
    /// integrator's `self.textures` array; evicting them can cause the
    /// Metal driver to dereference freed GPU resource descriptors.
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
        // Mip chain overhead ~= 1/3 additional memory for full chain.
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

public class WavefrontIntegrator: Integrator {
    private static let rgb2specScaleCount = 64
    private static let rgb2specCoeffCount = 3 * 64 * 64 * 64 * 3
    private static let rgb2specTableStride = rgb2specScaleCount + rgb2specCoeffCount
    private static let rgb2specTableCount = 2
    private static let sensorParamBase = rgb2specTableStride * rgb2specTableCount
    private static let sensorMaxComponentOffset = 14
    private static let maxMaterialTextureSlots = 127

    private struct FilmClampParameters {
        var maxComponentValue: Float
        var outputFromSensor: simd_float3x3
        var sensorFromOutput: simd_float3x3
    }

    public enum SetupError: LocalizedError {
        case metalContext(MetalContext.Error)
        case missingRGB2SpecBuffers

        public var errorDescription: String? {
            switch self {
            case .metalContext(let error):
                return error.localizedDescription
            case .missingRGB2SpecBuffers:
                return "Required GPU spectral data is missing."
            }
        }
    }

    let camera: Camera
    let film: Film
    let sampler: Sampler
    let maxDepth: Int
    private let diagnostics: DiagnosticsLogger

    // Metal resources
    let context: MetalContext
    let asBuilder: MetalAccelerationStructureBuilder
    private let generateRaysPipeline: MTLComputePipelineState
    private let intersectRaysPipeline: MTLComputePipelineState
    private let shadeSurfaceMattePipeline: MTLComputePipelineState
    private let shadeSurfaceMirrorPipeline: MTLComputePipelineState
    private let shadeSurfaceGlassPipeline: MTLComputePipelineState
    private let shadeSurfaceMetalPipeline: MTLComputePipelineState
    private let shadeSurfacePlasticCoatedPipeline: MTLComputePipelineState
    private let shadeSurfaceHairPipeline: MTLComputePipelineState
    private var shadeSurfaceMeasuredPipeline: MTLComputePipelineState?
    private let compactActiveRaysPipeline: MTLComputePipelineState
    private let handleEscapedRaysPipeline: MTLComputePipelineState
    private let handleEmissiveHitsPipeline: MTLComputePipelineState
    private let compactSurfaceHitsPipeline: MTLComputePipelineState
    private let continueNullBoundaryHitsPipeline: MTLComputePipelineState
    private let compactMediumRaysPipeline: MTLComputePipelineState
    private let processMediumRaysPipeline: MTLComputePipelineState
    private let traceShadowRaysPipeline: MTLComputePipelineState
    private let accumulateShadowContributionsPipeline: MTLComputePipelineState

    // Denoiser pipelines
    private var capturePrimaryAOVPipeline: MTLComputePipelineState?
    private var prepareDenoiserInputPipeline: MTLComputePipelineState?
    private var writeDenoiserOutputPipeline: MTLComputePipelineState?

    public var denoiserEnabled: Bool = false

    // Cached AS and Geometry (internal for SPPMIntegrator access)
    var ias: MTLAccelerationStructure?
    var iasDescriptorBuffer: MTLBuffer?
    var primitiveAccelerationStructures: [MTLAccelerationStructure] = []
    var gpuAnalyticShapes: [GPU_AnalyticShape] = []

    var primitiveGeometryBuffers: [(vBuf: MTLBuffer, iBuf: MTLBuffer)] = []
    var vertexBuffer: MTLBuffer?
    var normalBuffer: MTLBuffer?
    var indexBuffer: MTLBuffer?
    var uvBuffer: MTLBuffer?
    var lightBuffer: MTLBuffer?
    var lightPMFBuffer: MTLBuffer?
    var lightBVHNodeBuffer: MTLBuffer?
    var lightToBVHIndexBuffer: MTLBuffer?
    var lightCDFBuffer: MTLBuffer?
    var gpuLightCount: UInt32 = 0
    var emissiveTriangleBuffer: MTLBuffer?
    var emissiveTriangleCount: UInt32 = 0
    var emissiveTriangleCDFBuffer: MTLBuffer?
    var emissiveTriangleToAreaLightIndexBuffer: MTLBuffer?
    var emissivePrimitiveToLightIndexBuffer: MTLBuffer?
    var emissivePrimitiveCount: UInt32 = 0
    var emissiveNEESamples: UInt32 = 2
    var materialBuffer: MTLBuffer?
    var instanceDataBuffer: MTLBuffer?
    var textures: [MTLTexture] = []
    var environmentMap: MTLTexture?
    var envMapMarginalCDF: MTLBuffer?
    var envMapConditionalCDF: MTLBuffer?
    var envMapCompensatedMarginalCDF: MTLBuffer?
    var envMapCompensatedConditionalCDF: MTLBuffer?
    var rgb2specDataBuffer: MTLBuffer?
    var measuredBRDFBuffer: MTLBuffer?
    var measuredBRDFHeaderBuffer: MTLBuffer?
    var hasMeasuredMaterials: Bool = false
    var spectralConductorBuffer: MTLBuffer?
    var spectralConductorData: [Float] = []
    public var analyticShapeBuffer: MTLBuffer?
    public var gpuAnalyticShapeCount: UInt32 = 0
    private let tessellateSpheres: Bool
    private let tessellateCylinders: Bool
    private let tessellateDisks: Bool
    var mediumBuffer: MTLBuffer?
    var mediumSlotCount: UInt32 = 0
    var initialCameraMediumIndex: Int32 = -1
    var densityTextures3D: [MTLTexture] = []
    var dummyDensityTexture3D: MTLTexture?
    var majorantGridBuffer: MTLBuffer?
    private var prioritizeBaseTextures = false
    
    struct MaterialCacheKey: Hashable {
        let matId: ObjectIdentifier
        let emission: simd_float3
    }
    
    private var memoryTrackers: [DeallocationTracker] = []

    // MARK: - Transient Buffer Pool
    // Reuses GPU buffers across render() calls to avoid allocation churn.
    // Keyed by (size, storageMode) — returns a cached buffer if available, or allocates a new one.
    private var bufferPool: [(buffer: MTLBuffer, size: Int, storageMode: MTLResourceOptions)] = []

    private func pooledBuffer(length: Int, options: MTLResourceOptions) -> MTLBuffer? {
        // Find a pooled buffer that matches storage mode and is large enough
        if let idx = bufferPool.firstIndex(where: { $0.storageMode == options && $0.size >= length && $0.size <= length * 2 }) {
            let buf = bufferPool[idx].buffer
            bufferPool.remove(at: idx)
            return buf
        }
        let buf = context.device.makeBuffer(length: length, options: options)
        if let buf = buf {
            MemoryTracker.shared.track("MTLBuffer.pooled", bytes: buf.length)
        }
        return buf
    }

    private func returnToPool(_ buffer: MTLBuffer, options: MTLResourceOptions) {
        bufferPool.append((buffer: buffer, size: buffer.length, storageMode: options))
    }

    private func releaseBufferPool() {
        let totalMB = Double(bufferPool.reduce(0) { $0 + $1.size }) / (1024 * 1024)
        if !bufferPool.isEmpty {
            print("[BufferPool] Releasing \(bufferPool.count) pooled buffers (\(String(format: "%.1f", totalMB)) MB)")
        }
        bufferPool.removeAll()
    }

    /// Release all cached memory: buffer pool, texture cache, SPD/BSDF caches.
    /// Call when switching scenes or under memory pressure.
    public func releaseAllCaches() {
        releaseBufferPool()
        GlobalMetalTextureCache.shared.purgeAll()
        Spectrumf.clearSPDCache()
        BSDFLoader.clearCache()
        memoryTrackers.removeAll()
        print("[Memory] All caches released")
    }
    
    public static func preflightCompatibilityCheck() throws {
        let context: MetalContext
        do {
            context = try MetalContext.shared()
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }
        _ = try context.makeComputePipelineState(functionName: "generate_rays")
        guard loadRGB2SpecBuffer(device: context.device,
                                 cameraExposureTime: nil,
                                 sensorSettings: FilmSensorSettings(),
                                 writeDiagnostics: false) != nil else {
            throw SetupError.missingRGB2SpecBuffers
        }
    }

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                maxDepth: Int,
                sensorSettings: FilmSensorSettings = FilmSensorSettings(),
                diagnosticsOptions: RendererDiagnosticsOptions = .fromEnvironment()) throws {
        self.diagnostics = DiagnosticsLogger(options: diagnosticsOptions)
        self.diagnostics.log(.debug, "[WFI init] sensorSettings: name=\(sensorSettings.sensorName), iso=\(sensorSettings.iso), wb=\(sensorSettings.whiteBalance)")
        memoryTrackers.append(DeallocationTracker("WavefrontIntegrator"))
        self.camera = camera
        self.sampler = sampler
        self.film = film
        self.maxDepth = maxDepth
        self.tessellateSpheres = UserDefaults.standard.object(forKey: "tessellateSpheres") as? Bool ?? false
        self.tessellateCylinders = UserDefaults.standard.bool(forKey: "tessellateCylinders")
        self.tessellateDisks = UserDefaults.standard.bool(forKey: "tessellateDisks")
        do {
            self.context = try MetalContext.shared()
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }
        self.asBuilder = MetalAccelerationStructureBuilder(device: context.device, commandQueue: context.commandQueue)
        
        // Setup pipelines
        let genPipeline: MTLComputePipelineState
        let intersectPipeline: MTLComputePipelineState
        let compactPipeline: MTLComputePipelineState
        let escapedPipeline: MTLComputePipelineState
        let emissivePipeline: MTLComputePipelineState
        let compactHitsPipeline: MTLComputePipelineState
        let nullBoundaryPipeline: MTLComputePipelineState
        let compactMediumPipeline: MTLComputePipelineState
        let processMediumPipeline: MTLComputePipelineState
        let traceShadowPipeline: MTLComputePipelineState
        let accumulateShadowPipeline: MTLComputePipelineState
        let shadeMattePipeline: MTLComputePipelineState
        let shadeMirrorPipeline: MTLComputePipelineState
        let shadeGlassPipeline: MTLComputePipelineState
        let shadeMetalPipeline: MTLComputePipelineState
        let shadePlasticCoatedPipeline: MTLComputePipelineState
        let shadeHairPipeline: MTLComputePipelineState
        do {
            genPipeline = try context.makeComputePipelineState(functionName: "generate_rays")
            intersectPipeline = try context.makeComputePipelineState(functionName: "intersect_rays_queued")
            shadeMattePipeline = try context.makeComputePipelineState(functionName: "shade_surface_matte")
            shadeMirrorPipeline = try context.makeComputePipelineState(functionName: "shade_surface_mirror")
            shadeGlassPipeline = try context.makeComputePipelineState(functionName: "shade_surface_glass")
            shadeMetalPipeline = try context.makeComputePipelineState(functionName: "shade_surface_metal")
            shadePlasticCoatedPipeline = try context.makeComputePipelineState(functionName: "shade_surface_plastic_coated")
            shadeHairPipeline = try context.makeComputePipelineState(functionName: "shade_surface_hair")
            compactPipeline = try context.makeComputePipelineState(functionName: "compact_active_rays")
            escapedPipeline = try context.makeComputePipelineState(functionName: "handle_escaped_rays_queued")
            emissivePipeline = try context.makeComputePipelineState(functionName: "handle_emissive_hits_queued")
            compactHitsPipeline = try context.makeComputePipelineState(functionName: "compact_surface_hits")
            nullBoundaryPipeline = try context.makeComputePipelineState(functionName: "continue_null_boundary_hits")
            compactMediumPipeline = try context.makeComputePipelineState(functionName: "compact_medium_rays")
            processMediumPipeline = try context.makeComputePipelineState(functionName: "process_medium_rays_queued")
            traceShadowPipeline = try context.makeComputePipelineState(functionName: "trace_shadow_rays_queued")
            accumulateShadowPipeline = try context.makeComputePipelineState(functionName: "accumulate_shadow_contributions_queued")
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }
        self.generateRaysPipeline = genPipeline
        self.intersectRaysPipeline = intersectPipeline
        self.shadeSurfaceMattePipeline = shadeMattePipeline
        self.shadeSurfaceMirrorPipeline = shadeMirrorPipeline
        self.shadeSurfaceGlassPipeline = shadeGlassPipeline
        self.shadeSurfaceMetalPipeline = shadeMetalPipeline
        self.shadeSurfacePlasticCoatedPipeline = shadePlasticCoatedPipeline
        self.shadeSurfaceHairPipeline = shadeHairPipeline
        self.compactActiveRaysPipeline = compactPipeline
        self.handleEscapedRaysPipeline = escapedPipeline
        self.handleEmissiveHitsPipeline = emissivePipeline
        self.compactSurfaceHitsPipeline = compactHitsPipeline
        self.continueNullBoundaryHitsPipeline = nullBoundaryPipeline
        self.compactMediumRaysPipeline = compactMediumPipeline
        self.processMediumRaysPipeline = processMediumPipeline
        self.traceShadowRaysPipeline = traceShadowPipeline
        self.accumulateShadowContributionsPipeline = accumulateShadowPipeline

        // Denoiser kernels (optional — don't fail init if missing)
        self.capturePrimaryAOVPipeline = try? context.makeComputePipelineState(functionName: "capture_primary_aov")
        self.prepareDenoiserInputPipeline = try? context.makeComputePipelineState(functionName: "prepare_denoiser_input")
        self.writeDenoiserOutputPipeline = try? context.makeComputePipelineState(functionName: "write_denoiser_output")

        let shutterDelta = max(0.0, camera.shutterClose - camera.shutterOpen)
        let cameraExposureTime: Float? = shutterDelta > 0 ? shutterDelta : nil
        guard let dataBuffer = Self.loadRGB2SpecBuffer(device: context.device,
                                                       cameraExposureTime: cameraExposureTime,
                                                       sensorSettings: sensorSettings) else {
            throw SetupError.missingRGB2SpecBuffers
        }
        self.rgb2specDataBuffer = dataBuffer
    }

    private func threadgroupSize(for pipeline: MTLComputePipelineState) -> MTLSize {
        let width = max(1, pipeline.threadExecutionWidth)
        let maxThreads = max(width, pipeline.maxTotalThreadsPerThreadgroup)
        let height = max(1, min(8, maxThreads / width))
        return MTLSize(width: width, height: height, depth: 1)
    }

    private func threadgroupWidth1D(for pipeline: MTLComputePipelineState) -> Int {
        let width = max(1, pipeline.threadExecutionWidth)
        return max(1, min(pipeline.maxTotalThreadsPerThreadgroup, width * 4))
    }

    static func daylightWhitePointXY(temperature: Float) -> simd_float2 {
        let t = max(4000.0, min(25000.0, temperature * (1.4388 / 1.4380)))
        let x: Float
        if t <= 7000.0 {
            x = Float((-4.6070e9 / pow(Double(t), 3.0)) +
                      (2.9678e6 / pow(Double(t), 2.0)) +
                      (0.09911e3 / Double(t)) +
                      0.244063)
        } else {
            x = Float((-2.0064e9 / pow(Double(t), 3.0)) +
                      (1.9018e6 / pow(Double(t), 2.0)) +
                      (0.24748e3 / Double(t)) +
                      0.237040)
        }
        let y = (-3.0 * x * x) + (2.87 * x) - 0.275
        return simd_float2(x, y)
    }

    static func daylightSpectrumSamples(temperature: Float) -> [Float] {
        let cieS0: [Float] = [
            0.040000,3.020000,6.000000,17.800000,29.600000,42.450000,55.300000,
            56.300000,57.300000,59.550000,61.800000,61.650000,61.500000,65.150000,
            68.800000,66.100000,63.400000,64.600000,65.800000,80.300000,94.800000,
            99.800000,104.800000,105.350000,105.900000,101.350000,96.800000,105.350000,
            113.900000,119.750000,125.600000,125.550000,125.500000,123.400000,121.300000,
            121.300000,121.300000,117.400000,113.500000,113.300000,113.100000,111.950000,
            110.800000,108.650000,106.500000,107.650000,108.800000,107.050000,105.300000,
            104.850000,104.400000,102.200000,100.000000,98.000000,96.000000,95.550000,
            95.100000,92.100000,89.100000,89.800000,90.500000,90.400000,90.300000,
            89.350000,88.400000,86.200000,84.000000,84.550000,85.100000,83.500000,
            81.900000,82.250000,82.600000,83.750000,84.900000,83.100000,81.300000,
            76.600000,71.900000,73.100000,74.300000,75.350000,76.400000,69.850000,
            63.300000,67.500000,71.700000,74.350000,77.000000,71.100000,65.200000,
            56.450000,47.700000,58.150000,68.600000,66.800000,65.000000,65.500000,
            66.000000,63.500000,61.000000,57.150000,53.300000,56.100000,58.900000,
            60.400000,61.900000
        ]
        let cieS1: [Float] = [
            0.020000,2.260000,4.500000,13.450000,22.400000,32.200000,42.000000,
            41.300000,40.600000,41.100000,41.600000,39.800000,38.000000,40.200000,
            42.400000,40.450000,38.500000,36.750000,35.000000,39.200000,43.400000,
            44.850000,46.300000,45.100000,43.900000,40.500000,37.100000,36.900000,
            36.700000,36.300000,35.900000,34.250000,32.600000,30.250000,27.900000,
            26.100000,24.300000,22.200000,20.100000,18.150000,16.200000,14.700000,
            13.200000,10.900000,8.600000,7.350000,6.100000,5.150000,4.200000,
            3.050000,1.900000,0.950000,-0.000000,-0.800000,-1.600000,-2.550000,
            -3.500000,-3.500000,-3.500000,-4.650000,-5.800000,-6.500000,-7.200000,
            -7.900000,-8.600000,-9.050000,-9.500000,-10.200000,-10.900000,-10.800000,
            -10.700000,-11.350000,-12.000000,-13.000000,-14.000000,-13.800000,-13.600000,
            -12.800000,-12.000000,-12.650000,-13.300000,-13.100000,-12.900000,-11.750000,
            -10.600000,-11.100000,-11.600000,-11.900000,-12.200000,-11.200000,-10.200000,
            -9.000000,-7.800000,-9.500000,-11.200000,-10.800000,-10.400000,-10.500000,
            -10.600000,-10.150000,-9.700000,-9.000000,-8.300000,-8.800000,-9.300000,
            -9.550000,-9.800000
        ]
        let cieS2: [Float] = [
            0.000000,1.000000,2.000000,3.000000,4.000000,6.250000,8.500000,
            8.150000,7.800000,7.250000,6.700000,6.000000,5.300000,5.700000,
            6.100000,4.550000,3.000000,2.100000,1.200000,0.050000,-1.100000,
            -0.800000,-0.500000,-0.600000,-0.700000,-0.950000,-1.200000,-1.900000,
            -2.600000,-2.750000,-2.900000,-2.850000,-2.800000,-2.700000,-2.600000,
            -2.600000,-2.600000,-2.200000,-1.800000,-1.650000,-1.500000,-1.400000,
            -1.300000,-1.250000,-1.200000,-1.100000,-1.000000,-0.750000,-0.500000,
            -0.400000,-0.300000,-0.150000,0.000000,0.100000,0.200000,0.350000,
            0.500000,1.300000,2.100000,2.650000,3.200000,3.650000,4.100000,
            4.400000,4.700000,4.900000,5.100000,5.900000,6.700000,7.000000,
            7.300000,7.950000,8.600000,9.200000,9.800000,10.000000,10.200000,
            9.250000,8.300000,8.950000,9.600000,9.050000,8.500000,7.750000,
            7.000000,7.300000,7.600000,7.800000,8.000000,7.350000,6.700000,
            5.950000,5.200000,6.300000,7.400000,7.100000,6.800000,6.900000,
            7.000000,6.700000,6.400000,5.950000,5.500000,5.800000,6.100000,
            6.300000,6.500000
        ]

        let cct = max(4000.0, min(25000.0, temperature * (1.4388 / 1.4380)))
        let x: Float
        if cct <= 7000.0 {
            x = Float((-4.6070e9 / pow(Double(cct), 3.0)) +
                      (2.9678e6 / pow(Double(cct), 2.0)) +
                      (0.09911e3 / Double(cct)) +
                      0.244063)
        } else {
            x = Float((-2.0064e9 / pow(Double(cct), 3.0)) +
                      (1.9018e6 / pow(Double(cct), 2.0)) +
                      (0.24748e3 / Double(cct)) +
                      0.237040)
        }
        let y = (-3.0 * x * x) + (2.87 * x) - 0.275
        let m = 0.0241 + 0.2562 * x - 0.7341 * y
        let m1 = (-1.3515 - 1.7703 * x + 5.9114 * y) / m
        let m2 = (0.0300 - 31.4424 * x + 30.0717 * y) / m

        var samples = [Float](repeating: 0, count: 471)
        for i in 0..<471 {
            let lambda = Float(360 + i)
            let f = (lambda - 300.0) / 5.0
            let i0 = max(0, min(Int(floor(f)), 105))
            let i1 = min(i0 + 1, 106)
            let t = f - Float(i0)
            let v0 = (cieS0[i0] + cieS1[i0] * m1 + cieS2[i0] * m2) * 0.01
            let v1 = (cieS0[i1] + cieS1[i1] * m1 + cieS2[i1] * m2) * 0.01
            samples[i] = v0 + t * (v1 - v0)
        }
        return samples
    }

    private static func xyToXYZ(_ xy: simd_float2) -> simd_float3 {
        let y = max(1e-6 as Float, xy.y)
        return simd_float3(xy.x / y, 1.0, (1.0 - xy.x - xy.y) / y)
    }

    static func whiteBalanceMatrix(sourceWhiteXY: simd_float2,
                                           targetWhiteXY: simd_float2) -> simd_float3x3 {
        let bradford = simd_float3x3(rows: [
            simd_float3(0.8951, 0.2664, -0.1614),
            simd_float3(-0.7502, 1.7135, 0.0367),
            simd_float3(0.0389, -0.0685, 1.0296)
        ])
        let invBradford = bradford.inverse
        let sourceXYZ = xyToXYZ(sourceWhiteXY)
        let targetXYZ = xyToXYZ(targetWhiteXY)
        let sourceCone = bradford * sourceXYZ
        let targetCone = bradford * targetXYZ
        let scale = simd_float3(targetCone.x / max(1e-6 as Float, sourceCone.x),
                                targetCone.y / max(1e-6 as Float, sourceCone.y),
                                targetCone.z / max(1e-6 as Float, sourceCone.z))
        let diag = simd_float3x3(diagonal: scale)
        return invBradford * diag * bradford
    }

    static func outputColorSpaceRGBFromXYZ(named nameIn: String) -> (matrix: simd_float3x3, white: simd_float2, canonicalName: String) {
        RGBColorSpaceConversion.rgbFromXYZMatrix(named: nameIn)
    }

    static func loadRGB2SpecBuffer(device: MTLDevice,
                                    cameraExposureTime: Float?,
                                    sensorSettings: FilmSensorSettings,
                                    writeDiagnostics: Bool = true) -> MTLBuffer? {
        let expectedScaleBytes = 64 * MemoryLayout<Float>.stride
        let expectedCoeffCount = 3 * 64 * 64 * 64 * 3
        let expectedCoeffBytes = expectedCoeffCount * MemoryLayout<Float>.stride
        let sensorCurveCount = 471 // 360...830 inclusive
        let sensorParamCount = 16 + (3 * sensorCurveCount) // params + optional R/G/B curves
        let sensorParamBytes = sensorParamCount * MemoryLayout<Float>.stride

        func candidateURLs(fileName: String) -> [URL] {
            var urls: [URL] = []
            if let bundleURL = Bundle.main.url(forResource: fileName, withExtension: nil) {
                urls.append(bundleURL)
            }
            // Fallback for development runs where resources are kept in source tree.
            let sourceRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // Metal
                .deletingLastPathComponent() // Core
                .deletingLastPathComponent() // mac_pbrt
            urls.append(sourceRoot.appendingPathComponent("Resources/rgb2spec/\(fileName)"))
            return urls
        }

        func loadData(fileName: String, expectedBytes: Int) -> Data? {
            for url in candidateURLs(fileName: fileName) {
                if let data = try? Data(contentsOf: url), data.count == expectedBytes {
                    return data
                }
            }
            return nil
        }

        guard let scaleData = loadData(fileName: "srgb_scale_f32.bin", expectedBytes: expectedScaleBytes),
              let coeffData = loadData(fileName: "srgb_coeff_f32.bin", expectedBytes: expectedCoeffBytes),
              let acesScaleData = loadData(fileName: "aces2065_1_scale_f32.bin", expectedBytes: expectedScaleBytes),
              let acesCoeffData = loadData(fileName: "aces2065_1_coeff_f32.bin", expectedBytes: expectedCoeffBytes) else {
            return nil
        }

        let sensorName = sensorSettings.sensorName.lowercased()
        var whiteBalance = sensorSettings.whiteBalance
        // PBRT-v4 PixelSensor::Create leaves the default cie1931 sensor un-white-balanced
        // unless "whitebalance" is explicitly provided. Named camera sensors default to D65.
        if sensorName != "cie1931" && whiteBalance == 0 {
            whiteBalance = 6500.0
        }
        let isoFromScene = sensorSettings.iso > 0 ? sensorSettings.iso : 100.0
        let (baseRGBFromXYZ, outputWhite, outputColorSpaceName) =
            outputColorSpaceRGBFromXYZ(named: sensorSettings.outputColorSpaceName)
        if outputColorSpaceName != sensorSettings.outputColorSpaceName.lowercased() &&
           sensorSettings.outputColorSpaceName.lowercased() != "srgb" {
            print("Warning: Unknown Film colorspace '\(sensorSettings.outputColorSpaceName)'; using sRGB.")
        }

        var imagingRatio: Float = 1.0
        if let v = ProcessInfo.processInfo.environment["PBRT_SENSOR_IMAGING_RATIO"].flatMap(Float.init), v > 0 {
            imagingRatio = v
        } else {
            let exposure = ProcessInfo.processInfo.environment["PBRT_SENSOR_EXPOSURE_TIME"].flatMap(Float.init) ??
                           cameraExposureTime ??
                           1.0
            let iso = ProcessInfo.processInfo.environment["PBRT_SENSOR_ISO"].flatMap(Float.init) ?? isoFromScene
            imagingRatio = max(1e-6, exposure * iso / 100.0)
        }

        // Default PBRT-like output matrix for RGBFilm with cie1931 sensor:
        // outputRGBFromSensorRGB = RGBFromXYZ * XYZFromSensorRGB.
        // For cie1931, XYZFromSensorRGB = whiteBalance matrix (identity when D65→D65).
        // For named sensors (canon, nikon, etc.), compute projection matrix via ColorChecker training.
        var xyzFromSensorRGB: simd_float3x3
        if sensorName != "cie1931",
           let sensorCurves = loadPBRTNamedSensorCurves(sensorName: sensorName),
           let projMatrix = computeXYZFromSensorRGB(
               sensorR: sensorCurves.r, sensorG: sensorCurves.g, sensorB: sensorCurves.b,
               illuminantWhiteBalance: whiteBalance) {
            // PBRT-v4's named-camera PixelSensor folds the requested sensor illuminant
            // into this ColorChecker solve; it does not apply an additional
            // WhiteBalance matrix as the cie1931 path does.
            xyzFromSensorRGB = projMatrix
            print("[SENSOR] Using ColorChecker projection matrix for sensor '\(sensorName)'")
            print("[SENSOR] projMatrix=\(projMatrix)")
            print("[SENSOR] xyzFromSensorRGB=\(xyzFromSensorRGB)")
        } else if sensorName != "cie1931" {
            // Write failure diagnostics to file since console may not be visible
            let curvesResult = loadPBRTNamedSensorCurves(sensorName: sensorName)
            var failDiag = "SENSOR LOAD FAILURE for '\(sensorName)'\n"
            failDiag += "curvesLoaded=\(curvesResult != nil)\n"
            if let sc = curvesResult {
                failDiag += "curveR.count=\(sc.r.count), curveG.count=\(sc.g.count), curveB.count=\(sc.b.count)\n"
                let pm = computeXYZFromSensorRGB(sensorR: sc.r, sensorG: sc.g, sensorB: sc.b, illuminantWhiteBalance: whiteBalance)
                failDiag += "projMatrixComputed=\(pm != nil)\n"
                if let m = pm { failDiag += "projMatrix=\(m)\n" }
            }
            try? failDiag.write(toFile: "/tmp/mac_pbrt_sensor_fail.txt", atomically: true, encoding: .utf8)
            print("[SENSOR] WARNING: \(failDiag)")
            if whiteBalance > 0 {
                let sourceWhite = daylightWhitePointXY(temperature: whiteBalance)
                xyzFromSensorRGB = whiteBalanceMatrix(sourceWhiteXY: sourceWhite, targetWhiteXY: outputWhite)
            } else {
                xyzFromSensorRGB = matrix_identity_float3x3
            }
        } else if whiteBalance > 0 {
            let sourceWhite = daylightWhitePointXY(temperature: whiteBalance)
            xyzFromSensorRGB = whiteBalanceMatrix(sourceWhiteXY: sourceWhite, targetWhiteXY: outputWhite)
        } else {
            xyzFromSensorRGB = matrix_identity_float3x3
        }
        try? "xyzFromSensorRGB=\(xyzFromSensorRGB)\n".write(toFile: "/tmp/mac_pbrt_xyz_sensor.txt", atomically: true, encoding: .utf8)
        let outputMatrixRGBFromXYZ = baseRGBFromXYZ * xyzFromSensorRGB

        // simd matrices are column-major; shader expects row-major m00..m22.
        let c0 = outputMatrixRGBFromXYZ.columns.0
        let c1 = outputMatrixRGBFromXYZ.columns.1
        let c2 = outputMatrixRGBFromXYZ.columns.2
        var outputMatrix: [Float] = [
            c0.x, c1.x, c2.x,
            c0.y, c1.y, c2.y,
            c0.z, c1.z, c2.z
        ]
        if let mStr = ProcessInfo.processInfo.environment["PBRT_SENSOR_OUTPUT_MATRIX"] {
            let vals = mStr
                .split { $0 == "," || $0 == " " || $0 == ";" || $0 == "\t" || $0 == "\n" }
                .compactMap { Float($0) }
            if vals.count >= 9 {
                outputMatrix = Array(vals.prefix(9))
            }
        }

        let sourceWhiteDescription = whiteBalance != 0
            ? "\(daylightWhitePointXY(temperature: whiteBalance))"
            : "none"
        print("[SENSOR DEBUG] imagingRatio=\(imagingRatio), whiteBalance=\(whiteBalance)")
        print("[SENSOR DEBUG] sourceWhite=\(sourceWhiteDescription), outputWhite=\(outputWhite)")
        print("[SENSOR DEBUG] baseRGBFromXYZ=\(baseRGBFromXYZ)")
        print("[SENSOR DEBUG] outputMatrixRGBFromXYZ=\(outputMatrixRGBFromXYZ)")
        print("[SENSOR DEBUG] outputMatrix (row-major)=\(outputMatrix)")
        // Write diagnostic to file for debugging
        if writeDiagnostics {
            do {
                let diagPath = "/tmp/mac_pbrt_sensor_diag.txt"
                let diag = """
                sensor_name=\(sensorName)
                imagingRatio=\(imagingRatio)
                whiteBalance=\(whiteBalance)
                sourceWhite=\(sourceWhiteDescription)
                xyzFromSensorRGB=\(xyzFromSensorRGB)
                outputMatrix=\(outputMatrix)
                baseRGBFromXYZ=\(baseRGBFromXYZ)
                outputMatrixRGBFromXYZ=\(outputMatrixRGBFromXYZ)
                """
                try diag.write(toFile: diagPath, atomically: true, encoding: .utf8)
            } catch {}
        }

        var sensorTail = [Float](repeating: 0, count: sensorParamCount)
        sensorTail[0] = imagingRatio
        for i in 0..<9 { sensorTail[1 + i] = outputMatrix[i] }
        sensorTail[10] = 0.0 // sensor mode: 0 = cie1931 XYZ, 1 = custom curves
        sensorTail[11] = 360.0
        sensorTail[12] = 830.0
        sensorTail[13] = Float(sensorCurveCount)
        let maxComponentOverride = ProcessInfo.processInfo.environment["PBRT_SENSOR_MAX_COMPONENT"].flatMap(Float.init)
        let maxComponent = maxComponentOverride ?? sensorSettings.maxComponentValue
        // Treat greatestFiniteMagnitude (the default) and infinity as "no clamping" → send 0 to GPU
        sensorTail[14] = (maxComponent < 1e30 && maxComponent > 0) ? maxComponent : 0.0

        if sensorName != "cie1931" {
            if let sensorCurves = loadPBRTNamedSensorCurves(sensorName: sensorName) {
                sensorTail[10] = 1.0
                let base = 16
                for i in 0..<sensorCurveCount {
                    sensorTail[base + i] = sensorCurves.r[i]
                    sensorTail[base + sensorCurveCount + i] = sensorCurves.g[i]
                    sensorTail[base + 2 * sensorCurveCount + i] = sensorCurves.b[i]
                }
            } else {
                // Named sensor curves not bundled; CIE 1931 fallback is visually equivalent.
            }
        }

        if let curvesPath = ProcessInfo.processInfo.environment["PBRT_SENSOR_CURVES_CSV"],
           let curveData = try? String(contentsOfFile: curvesPath, encoding: .utf8) {
            var r = [Float](repeating: 0, count: sensorCurveCount)
            var g = [Float](repeating: 0, count: sensorCurveCount)
            var b = [Float](repeating: 0, count: sensorCurveCount)
            var count = 0

            let lines = curveData.split(whereSeparator: \.isNewline)
            for raw in lines {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || line.hasPrefix("#") { continue }
                let parts = line.split { $0 == "," || $0 == ";" || $0 == " " || $0 == "\t" }
                if parts.count < 4 { continue }
                guard let wl = Int(parts[0]),
                      let rv = Float(parts[1]),
                      let gv = Float(parts[2]),
                      let bv = Float(parts[3]) else { continue }
                if wl < 360 || wl > 830 { continue }
                let idx = wl - 360
                r[idx] = rv
                g[idx] = gv
                b[idx] = bv
                count += 1
            }

            if count > 0 {
                sensorTail[10] = 1.0
                let base = 16
                for i in 0..<sensorCurveCount {
                    sensorTail[base + i] = r[i]
                    sensorTail[base + sensorCurveCount + i] = g[i]
                    sensorTail[base + 2 * sensorCurveCount + i] = b[i]
                }
            }
        }

        var combined = Data()
        combined.reserveCapacity((expectedScaleBytes + expectedCoeffBytes) * Self.rgb2specTableCount + sensorParamBytes)
        combined.append(scaleData)
        combined.append(coeffData)
        combined.append(acesScaleData)
        combined.append(acesCoeffData)
        sensorTail.withUnsafeBytes { combined.append(contentsOf: $0) }
        return combined.withUnsafeBytes { ptr in
            device.makeBuffer(bytes: ptr.baseAddress!, length: ptr.count, options: .storageModeShared)
        }
    }

    struct NamedSensorCurves {
        var r: [Float]
        var g: [Float]
        var b: [Float]
    }

    static func loadPBRTNamedSensorCurves(sensorName: String) -> NamedSensorCurves? {
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // WavefrontIntegrator.swift → Metal/
            .deletingLastPathComponent() // Metal → Core/
            .deletingLastPathComponent() // Core → mac_pbrt/
            .deletingLastPathComponent() // mac_pbrt → Sources/
            .deletingLastPathComponent() // Sources → project root
        let pbrtSpectrumPath = sourceRoot
            .appendingPathComponent("pbrt-v4/src/pbrt/util/spectrum.cpp")
            .path
        guard let content = try? String(contentsOfFile: pbrtSpectrumPath, encoding: .utf8) else {
            return nil
        }

        let prefix = sensorName.lowercased()
        guard let rPairs = extractInterleavedSpectrum(named: "\(prefix)_r", in: content),
              let gPairs = extractInterleavedSpectrum(named: "\(prefix)_g", in: content),
              let bPairs = extractInterleavedSpectrum(named: "\(prefix)_b", in: content) else {
            return nil
        }

        return NamedSensorCurves(
            r: resamplePairsTo360830(pairs: rPairs),
            g: resamplePairsTo360830(pairs: gPairs),
            b: resamplePairsTo360830(pairs: bPairs)
        )
    }

    private static func extractInterleavedSpectrum(named arrayName: String,
                                                   in source: String) -> [(wavelength: Float, value: Float)]? {
        let pattern = #"const\s+Float\s+"# + NSRegularExpression.escapedPattern(for: arrayName) + #"\[\]\s*=\s*\{([^}]*)\}\s*;"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let nsSource = source as NSString
        let allRange = NSRange(location: 0, length: nsSource.length)
        guard let match = regex.firstMatch(in: source, options: [], range: allRange),
              match.numberOfRanges >= 2 else {
            return nil
        }

        let valuesText = nsSource.substring(with: match.range(at: 1))
        let numberPattern = #"[+-]?(?:\d+\.\d*|\d*\.\d+|\d+)(?:[eE][+-]?\d+)?"#
        guard let numberRegex = try? NSRegularExpression(pattern: numberPattern) else {
            return nil
        }
        let valuesNSString = valuesText as NSString
        let valueRange = NSRange(location: 0, length: valuesNSString.length)
        let matches = numberRegex.matches(in: valuesText, options: [], range: valueRange)
        if matches.count < 2 {
            return nil
        }

        var numbers: [Float] = []
        numbers.reserveCapacity(matches.count)
        for m in matches {
            let token = valuesNSString.substring(with: m.range)
            if let v = Float(token) {
                numbers.append(v)
            }
        }
        if numbers.count < 2 || numbers.count % 2 != 0 {
            return nil
        }

        var pairs: [(Float, Float)] = []
        pairs.reserveCapacity(numbers.count / 2)
        var i = 0
        while i + 1 < numbers.count {
            pairs.append((numbers[i], numbers[i + 1]))
            i += 2
        }
        pairs.sort { $0.0 < $1.0 }
        return pairs
    }

    private static func resamplePairsTo360830(pairs: [(wavelength: Float, value: Float)]) -> [Float] {
        let minWavelength = 360
        let maxWavelength = 830
        let count = maxWavelength - minWavelength + 1
        guard pairs.count >= 2 else {
            return [Float](repeating: 0, count: count)
        }

        var out = [Float](repeating: 0, count: count)
        var seg = 0
        for lambda in minWavelength...maxWavelength {
            let wl = Float(lambda)
            while seg + 1 < pairs.count - 1 && wl > pairs[seg + 1].wavelength {
                seg += 1
            }
            let p0 = pairs[seg]
            let p1 = pairs[min(seg + 1, pairs.count - 1)]
            let v: Float
            if wl < pairs[0].wavelength || wl > pairs[pairs.count - 1].wavelength {
                v = 0
            } else if abs(p1.wavelength - p0.wavelength) < 1e-6 {
                v = p0.value
            } else {
                let t = (wl - p0.wavelength) / (p1.wavelength - p0.wavelength)
                v = p0.value + (p1.value - p0.value) * t
            }
            out[lambda - minWavelength] = max(0, v)
        }
        return out
    }
    // MARK: - Sensor projection matrix (XYZFromSensorRGB)

    /// Compute XYZFromSensorRGB projection matrix using ColorChecker training data.
    /// This is pbrt-v4's PixelSensor constructor with LinearLeastSquares.
    /// Sensor curves and CIE X/Y/Z are 471-element arrays (360-830nm, 1nm spacing).
    static func computeXYZFromSensorRGB(
        sensorR: [Float], sensorG: [Float], sensorB: [Float],
        illuminantWhiteBalance: Float
    ) -> simd_float3x3? {
        guard sensorR.count == 471, sensorG.count == 471, sensorB.count == 471 else { return nil }
        guard let cie = SampledSpectrum<Float>.cieTables, cie.x.count == 471 else { return nil }

        let sensorIllum = daylightSpectrumSamples(
            temperature: illuminantWhiteBalance == 0 ? 6500.0 : illuminantWhiteBalance
        )
        let outputIllum = daylightSpectrumSamples(temperature: 6500.0)

        // ColorChecker swatch reflectances (BabelColor, 24 patches, 380-730nm @ 10nm, 36 values each)
        let swatches: [[Float]] = [
            [0.055,0.058,0.061,0.062,0.062,0.062,0.062,0.062,0.062,0.062,0.062,0.063,0.065,0.070,0.076,0.079,0.081,0.084,0.091,0.103,0.119,0.134,0.143,0.147,0.151,0.158,0.168,0.179,0.188,0.190,0.186,0.181,0.182,0.187,0.196,0.209],
            [0.117,0.143,0.175,0.191,0.196,0.199,0.204,0.213,0.228,0.251,0.280,0.309,0.329,0.333,0.315,0.286,0.273,0.276,0.277,0.289,0.339,0.420,0.488,0.525,0.546,0.562,0.578,0.595,0.612,0.625,0.638,0.656,0.678,0.700,0.717,0.734],
            [0.130,0.177,0.251,0.306,0.324,0.330,0.333,0.331,0.323,0.311,0.298,0.285,0.269,0.250,0.231,0.214,0.199,0.185,0.169,0.157,0.149,0.145,0.142,0.141,0.141,0.141,0.143,0.147,0.152,0.154,0.150,0.144,0.136,0.132,0.135,0.147],
            [0.051,0.054,0.056,0.057,0.058,0.059,0.060,0.061,0.062,0.063,0.065,0.067,0.075,0.101,0.145,0.178,0.184,0.170,0.149,0.133,0.122,0.115,0.109,0.105,0.104,0.106,0.109,0.112,0.114,0.114,0.112,0.112,0.115,0.120,0.125,0.130],
            [0.144,0.198,0.294,0.375,0.408,0.421,0.426,0.426,0.419,0.403,0.379,0.346,0.311,0.281,0.254,0.229,0.214,0.208,0.202,0.194,0.193,0.200,0.214,0.230,0.241,0.254,0.279,0.313,0.348,0.366,0.366,0.359,0.358,0.365,0.377,0.398],
            [0.136,0.179,0.247,0.297,0.320,0.337,0.355,0.381,0.419,0.466,0.510,0.546,0.567,0.574,0.569,0.551,0.524,0.488,0.445,0.400,0.350,0.299,0.252,0.221,0.204,0.196,0.191,0.188,0.191,0.199,0.212,0.223,0.232,0.233,0.229,0.229],
            [0.054,0.054,0.053,0.054,0.054,0.055,0.055,0.055,0.056,0.057,0.058,0.061,0.068,0.089,0.125,0.154,0.174,0.199,0.248,0.335,0.444,0.538,0.587,0.595,0.591,0.587,0.584,0.584,0.590,0.603,0.620,0.639,0.655,0.663,0.663,0.667],
            [0.122,0.164,0.229,0.286,0.327,0.361,0.388,0.400,0.392,0.362,0.316,0.260,0.209,0.168,0.138,0.117,0.104,0.096,0.090,0.086,0.084,0.084,0.084,0.084,0.084,0.085,0.090,0.098,0.109,0.123,0.143,0.169,0.205,0.244,0.287,0.332],
            [0.096,0.115,0.131,0.135,0.133,0.132,0.130,0.128,0.125,0.120,0.115,0.110,0.105,0.100,0.095,0.093,0.092,0.093,0.096,0.108,0.156,0.265,0.399,0.500,0.556,0.579,0.588,0.591,0.593,0.594,0.598,0.602,0.607,0.609,0.609,0.610],
            [0.092,0.116,0.146,0.169,0.178,0.173,0.158,0.139,0.119,0.101,0.087,0.075,0.066,0.060,0.056,0.053,0.051,0.051,0.052,0.052,0.051,0.052,0.058,0.073,0.096,0.119,0.141,0.166,0.194,0.227,0.265,0.309,0.355,0.396,0.436,0.478],
            [0.061,0.061,0.062,0.063,0.064,0.066,0.069,0.075,0.085,0.105,0.139,0.192,0.271,0.376,0.476,0.531,0.549,0.546,0.528,0.504,0.471,0.428,0.381,0.347,0.327,0.318,0.312,0.310,0.314,0.327,0.345,0.363,0.376,0.381,0.378,0.379],
            [0.063,0.063,0.063,0.064,0.064,0.064,0.065,0.066,0.067,0.068,0.071,0.076,0.087,0.125,0.206,0.305,0.383,0.431,0.469,0.518,0.568,0.607,0.628,0.637,0.640,0.642,0.645,0.648,0.651,0.653,0.657,0.664,0.673,0.680,0.684,0.688],
            [0.066,0.079,0.102,0.146,0.200,0.244,0.282,0.309,0.308,0.278,0.231,0.178,0.130,0.094,0.070,0.054,0.046,0.042,0.039,0.038,0.038,0.038,0.038,0.039,0.039,0.040,0.041,0.042,0.044,0.045,0.046,0.046,0.048,0.052,0.057,0.065],
            [0.052,0.053,0.054,0.055,0.057,0.059,0.061,0.066,0.075,0.093,0.125,0.178,0.246,0.307,0.337,0.334,0.317,0.293,0.262,0.230,0.198,0.165,0.135,0.115,0.104,0.098,0.094,0.092,0.093,0.097,0.102,0.108,0.113,0.115,0.114,0.114],
            [0.050,0.049,0.048,0.047,0.047,0.047,0.047,0.047,0.046,0.045,0.044,0.044,0.045,0.046,0.047,0.048,0.049,0.050,0.054,0.060,0.072,0.104,0.178,0.312,0.467,0.581,0.644,0.675,0.690,0.698,0.706,0.715,0.724,0.730,0.734,0.738],
            [0.058,0.054,0.052,0.052,0.053,0.054,0.056,0.059,0.067,0.081,0.107,0.152,0.225,0.336,0.462,0.559,0.616,0.650,0.672,0.694,0.710,0.723,0.731,0.739,0.746,0.752,0.758,0.764,0.769,0.771,0.776,0.782,0.790,0.796,0.799,0.804],
            [0.145,0.195,0.283,0.346,0.362,0.354,0.334,0.306,0.276,0.248,0.218,0.190,0.168,0.149,0.127,0.107,0.100,0.102,0.104,0.109,0.137,0.200,0.290,0.400,0.516,0.615,0.687,0.732,0.760,0.774,0.783,0.793,0.803,0.812,0.817,0.825],
            [0.108,0.141,0.192,0.236,0.261,0.286,0.317,0.353,0.390,0.426,0.446,0.444,0.423,0.385,0.337,0.283,0.231,0.185,0.146,0.118,0.101,0.090,0.082,0.076,0.074,0.073,0.073,0.074,0.076,0.077,0.076,0.075,0.073,0.072,0.074,0.079],
            [0.189,0.255,0.423,0.660,0.811,0.862,0.877,0.884,0.891,0.896,0.899,0.904,0.907,0.909,0.911,0.910,0.911,0.914,0.913,0.916,0.915,0.916,0.914,0.915,0.918,0.919,0.921,0.923,0.924,0.922,0.922,0.925,0.927,0.930,0.930,0.933],
            [0.171,0.232,0.365,0.507,0.567,0.583,0.588,0.590,0.591,0.590,0.588,0.588,0.589,0.589,0.591,0.590,0.590,0.590,0.589,0.591,0.590,0.590,0.587,0.585,0.583,0.580,0.578,0.576,0.574,0.572,0.571,0.569,0.568,0.568,0.566,0.566],
            [0.144,0.192,0.272,0.331,0.350,0.357,0.361,0.363,0.363,0.361,0.359,0.358,0.358,0.359,0.360,0.360,0.361,0.361,0.360,0.362,0.362,0.361,0.359,0.358,0.355,0.352,0.350,0.348,0.345,0.343,0.340,0.338,0.335,0.334,0.332,0.331],
            [0.105,0.131,0.163,0.180,0.186,0.190,0.193,0.194,0.194,0.192,0.191,0.191,0.191,0.192,0.192,0.192,0.192,0.192,0.192,0.193,0.192,0.192,0.191,0.189,0.188,0.186,0.184,0.182,0.181,0.179,0.178,0.176,0.174,0.173,0.172,0.171],
            [0.068,0.077,0.084,0.087,0.089,0.090,0.092,0.092,0.091,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.089,0.089,0.088,0.087,0.086,0.086,0.085,0.084,0.084,0.083,0.083,0.082,0.081,0.081,0.081],
            [0.031,0.032,0.032,0.033,0.033,0.033,0.033,0.033,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.033],
        ]

        // Compute sensor-white integrals for scaling (pbrt-v4: sensorWhiteG and sensorWhiteY)
        var sensorWhiteG: Float = 0
        var sensorWhiteY: Float = 0
        var outputWhiteY: Float = 0
        for i in 0..<471 {
            sensorWhiteG += sensorIllum[i] * sensorG[i]
            sensorWhiteY += sensorIllum[i] * cie.y[i]
            outputWhiteY += outputIllum[i] * cie.y[i]
        }
        let whiteScale = sensorWhiteY / max(1e-6, sensorWhiteG)

        // For each swatch, compute sensor RGB (under sensorIllum=D65) and target XYZ (under outputIllum=D65)
        var rgbCamera = [[Float]](repeating: [Float](repeating: 0, count: 3), count: 24)
        var xyzTarget = [[Float]](repeating: [Float](repeating: 0, count: 3), count: 24)

        for s in 0..<24 {
            var sr: Float = 0, sg: Float = 0, sb: Float = 0
            var tx: Float = 0, ty: Float = 0, tz: Float = 0
            // Swatch spans 380-730nm at 10nm (36 values). Interpolate to 1nm for integration.
            for i in 0..<471 {
                let lambda = Float(360 + i)
                // Interpolate swatch reflectance at this wavelength
                let refl: Float
                if lambda < 380 || lambda > 730 {
                    refl = 0
                } else {
                    let swIdx = (lambda - 380) / 10.0
                    let i0 = max(0, min(Int(floor(swIdx)), 34))
                    let i1 = i0 + 1
                    let t = swIdx - Float(i0)
                    refl = swatches[s][i0] + t * (swatches[s][i1] - swatches[s][i0])
                }

                let sensorValue = sensorIllum[i]
                let outputValue = outputIllum[i]
                sr += refl * sensorValue * sensorR[i]
                sg += refl * sensorValue * sensorG[i]
                sb += refl * sensorValue * sensorB[i]
                tx += refl * outputValue * cie.x[i]
                ty += refl * outputValue * cie.y[i]
                tz += refl * outputValue * cie.z[i]
            }

            // PBRT PixelSensor::ProjectReflectance() divides each projection
            // by the illuminant integral through the middle basis curve, then
            // scales output XYZ by sensorWhiteY/sensorWhiteG.
            let invSensorWhiteG = 1.0 / max(1e-6, sensorWhiteG)
            let targetScale = whiteScale / max(1e-6, outputWhiteY)
            rgbCamera[s] = [sr * invSensorWhiteG, sg * invSensorWhiteG, sb * invSensorWhiteG]
            xyzTarget[s] = [tx * targetScale, ty * targetScale, tz * targetScale]
        }

        // Solve 3 independent least-squares: for each XYZ channel,
        //   x_i = M[row][0] * r_i + M[row][1] * g_i + M[row][2] * b_i
        // Normal equations: A^T A x = A^T b, where A is 24×3 sensor RGB matrix
        var ATA = simd_float3x3(0)
        var ATb = [simd_float3](repeating: .zero, count: 3) // one per XYZ channel

        for s in 0..<24 {
            let a = simd_float3(rgbCamera[s][0], rgbCamera[s][1], rgbCamera[s][2])
            // A^T A accumulation (symmetric 3×3)
            ATA.columns.0 += a * a.x
            ATA.columns.1 += a * a.y
            ATA.columns.2 += a * a.z
            // A^T b for each target channel
            for c in 0..<3 {
                ATb[c] += a * xyzTarget[s][c]
            }
        }

        let ATAinv = ATA.inverse
        // Check if invertible
        if ATAinv.columns.0.x.isNaN { return nil }

        // Each row of M = (A^T A)^-1 A^T b
        let row0 = ATAinv * ATb[0]  // X = row0 . sensorRGB
        let row1 = ATAinv * ATb[1]  // Y = row1 . sensorRGB
        let row2 = ATAinv * ATb[2]  // Z = row2 . sensorRGB

        let xyzFromSensorRGB = simd_float3x3(rows: [row0, row1, row2])
        print("[SENSOR] Computed XYZFromSensorRGB projection matrix: \(xyzFromSensorRGB)")
        return xyzFromSensorRGB
    }

    /// Result of loading a GPU texture: index + UV scale from mapping + RGB scale from ScaleTexture wrapper
    private struct GPUTextureResult {
        var index: Int32
        var uScale: Float = 1.0
        var vScale: Float = 1.0
        var uOffset: Float = 0.0
        var vOffset: Float = 0.0
        var rgbScale: simd_float3 = simd_float3(1, 1, 1)
        var wrapMode: Int32 = 0
        var mappingType: Int32 = 0
        var textureFromRender = matrix_identity_float4x4
        var planarS = simd_float4(1, 0, 0, 0)
        var planarT = simd_float4(0, 1, 0, 0)
    }

    private func gpuTextureTransform(_ info: GPUTextureResult) -> simd_float4 {
        simd_float4(info.uScale, info.vScale, info.uOffset, info.vOffset)
    }

    private func applyGPUMapping(_ mapping: TextureMapping2D, to result: inout GPUTextureResult, textureDescription: String) {
        if let uvMap = mapping as? UVMapping2D {
            result.mappingType = 0
            result.uScale = uvMap.su
            result.vScale = uvMap.sv
            result.uOffset = uvMap.du
            result.vOffset = uvMap.dv
        } else if let spherical = mapping as? SphericalMapping2D {
            result.mappingType = 1
            result.textureFromRender = spherical.textureFromRender.m.toSIMD4x4()
        } else if let cylindrical = mapping as? CylindricalMapping2D {
            result.mappingType = 2
            result.textureFromRender = cylindrical.textureFromRender.m.toSIMD4x4()
        } else if let planar = mapping as? PlanarMapping2D {
            result.mappingType = 3
            result.textureFromRender = planar.textureFromRender.m.toSIMD4x4()
            result.planarS = simd_float4(planar.vs.x, planar.vs.y, planar.vs.z, planar.ds)
            result.planarT = simd_float4(planar.vt.x, planar.vt.y, planar.vt.z, planar.dt)
        } else {
            print("  [GPU TEX] Unsupported 2D mapping \(type(of: mapping)) for \(textureDescription); using raw UVs")
        }
    }

    private func gpuWrapMode<T>(for tex: Texture<T>) -> Int32 {
        let imageTex: ImageTexture<T>?
        if let img = tex as? ImageTexture<T> {
            imageTex = img
        } else if let scaleTex = tex as? ScaleTexture<T>, let img = scaleTex.tex as? ImageTexture<T> {
            imageTex = img
        } else {
            imageTex = nil
        }

        switch imageTex?.mipmap.wrapMode {
        case .black:
            return (imageTex?.mipmap.disableFiltering == true ? 4 : 0) | 1
        case .clamp:
            return (imageTex?.mipmap.disableFiltering == true ? 4 : 0) | 2
        default:
            return imageTex?.mipmap.disableFiltering == true ? 4 : 0
        }
    }

    private func loadGPUTextureWithInfo(tex: Texture<Spectrumf>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> GPUTextureResult {
        let plain = loadGPUTexture(tex: tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        var result = GPUTextureResult(index: plain)

        // Extract UV scale from the ImageTexture's UVMapping2D
        var imgTex: ImageTexture<Spectrumf>? = nil
        if let img = tex as? ImageTexture<Spectrumf> {
            imgTex = img
        } else if let scaleTex = tex as? ScaleTexture<Spectrumf>, let img = scaleTex.tex as? ImageTexture<Spectrumf> {
            imgTex = img
        }
        if let img = imgTex {
            applyGPUMapping(img.mapping, to: &result, textureDescription: img.filename)
        }
        result.wrapMode = gpuWrapMode(for: tex)

        // Extract RGB scale from ScaleTexture wrapper
        if let scaleTex = tex as? ScaleTexture<Spectrumf> {
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,1,0), wo: Vector3f(0,1,0), uv: (0.5, 0.5), dpdu: Vector3f(0,0,1), dpdv: Vector3f(1,0,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            let scaleVal = evaluateOrDefault(scaleTex.scale, si: dummySI)
            result.rgbScale = scaleVal
        }

        // Debug: log non-default scales
        if result.mappingType != 0 || result.uScale != 1.0 || result.vScale != 1.0 || result.uOffset != 0.0 || result.vOffset != 0.0 {
            print("  [GPU TEX] mapping=\(result.mappingType) UV transform: scale=(\(result.uScale), \(result.vScale)) offset=(\(result.uOffset), \(result.vOffset)) for tex type \(type(of: tex))")
        }
        if result.rgbScale != simd_float3(1, 1, 1) {
            print("  [GPU TEX] RGB scale: \(result.rgbScale) for tex type \(type(of: tex))")
        }

        return result
    }

    private func loadGPUFloatTextureWithInfo(tex: Texture<Float>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> GPUTextureResult {
        let plain = loadGPUFloatTexture(tex: tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        var result = GPUTextureResult(index: plain)

        var imgTex: ImageTexture<Float>? = nil
        if let img = tex as? ImageTexture<Float> {
            imgTex = img
        } else if let scaleTex = tex as? ScaleTexture<Float>, let img = scaleTex.tex as? ImageTexture<Float> {
            imgTex = img
        }
        if let img = imgTex {
            applyGPUMapping(img.mapping, to: &result, textureDescription: img.filename)
        }
        result.wrapMode = gpuWrapMode(for: tex)

        if let scaleTex = tex as? ScaleTexture<Float> {
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,1,0), wo: Vector3f(0,1,0), uv: (0.5, 0.5), dpdu: Vector3f(0,0,1), dpdv: Vector3f(1,0,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            result.rgbScale = simd_float3(evaluateFloatOrDefault(scaleTex.scale, si: dummySI, defaultValue: 1.0), 1, 1)
        }

        return result
    }

    // MARK: - Texture Compression & Downscaling

    /// Max texture dimension (0 = unlimited).
    /// Priority: env var PBRT_MAX_TEXTURE_SIZE > UserDefaults "maxTextureSize" > 0 (unlimited).
    private static var maxTextureSize: Int {
        if let env = ProcessInfo.processInfo.environment["PBRT_MAX_TEXTURE_SIZE"],
           let val = Int(env), val > 0 {
            return val
        }
        let ud = UserDefaults.standard.integer(forKey: "maxTextureSize")
        return ud > 0 ? ud : 0
    }

    /// Downscale a texture if it exceeds maxTextureSize via MPS bilinear scale.
    /// Returns the optimized texture (may be the original if no changes needed).
    private func optimizeTexture(_ texture: MTLTexture, srgb: Bool) -> MTLTexture {
        let maxDim = Self.maxTextureSize
        guard maxDim > 0 && (texture.width > maxDim || texture.height > maxDim) else {
            return texture
        }

        let scale = Float(maxDim) / Float(max(texture.width, texture.height))
        let targetW = max(1, Int(Float(texture.width) * scale))
        let targetH = max(1, Int(Float(texture.height) * scale))

        guard let cmdBuf = context.commandQueue.makeCommandBuffer() else { return texture }
        let scaledDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat, width: targetW, height: targetH, mipmapped: true)
        scaledDesc.usage = [.shaderRead, .shaderWrite]
        scaledDesc.storageMode = .private
        guard let scaledTex = context.device.makeTexture(descriptor: scaledDesc) else { return texture }
        let scaler = MPSImageBilinearScale(device: context.device)
        scaler.encode(commandBuffer: cmdBuf, sourceTexture: texture, destinationTexture: scaledTex)
        guard let blit = cmdBuf.makeBlitCommandEncoder() else { return texture }
        blit.generateMipmaps(for: scaledTex)
        blit.endEncoding()
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let bpp = srgb ? 4 : 1
        let origMB = Double(texture.width * texture.height * bpp) / (1024 * 1024)
        let newMB = Double(targetW * targetH * bpp) / (1024 * 1024)
        print("[Texture] Downscaled \(texture.width)x\(texture.height) -> \(targetW)x\(targetH) (\(String(format: "%.1f", origMB)) -> \(String(format: "%.1f", newMB)) MB)")
        return scaledTex
    }

    private func makeRGBA8TextureFromDecodedImage(_ image: DecodedImageRGBA, srgb: Bool, label: String) -> MTLTexture? {
        let pixelFormat: MTLPixelFormat = srgb ? .rgba8Unorm_srgb : .rgba8Unorm
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: image.width,
            height: image.height,
            mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .managed
        guard let tex = context.device.makeTexture(descriptor: desc) else { return nil }

        var flipped = [UInt8](repeating: 0, count: image.width * image.height * 4)
        flipped.withUnsafeMutableBytes { dstBytes in
            image.data.withUnsafeBytes { srcBytes in
                guard let dstBase = dstBytes.baseAddress,
                      let srcBase = srcBytes.baseAddress else { return }
                for y in 0..<image.height {
                    let dstY = image.height - 1 - y
                    memcpy(dstBase.advanced(by: dstY * image.width * 4),
                           srcBase.advanced(by: y * image.bytesPerRow),
                           image.width * 4)
                }
            }
        }

        flipped.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, image.width, image.height),
                mipmapLevel: 0,
                withBytes: baseAddress,
                bytesPerRow: image.width * 4)
        }

        if let cmdBuf = context.commandQueue.makeCommandBuffer(),
           let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cmdBuf.commit()
            cmdBuf.waitUntilCompleted()
        }
        tex.label = label
        return optimizeTexture(tex, srgb: srgb)
    }

    private func loadGPUTexture(tex: Texture<Spectrumf>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> Int32 {
        var targetImgTex: ImageTexture<Spectrumf>? = nil
        if let imgTex = tex as? ImageTexture<Spectrumf> {
            targetImgTex = imgTex
        } else if let scaleTex = tex as? ScaleTexture<Spectrumf>, let imgTex = scaleTex.tex as? ImageTexture<Spectrumf> {
            targetImgTex = imgTex
        }
        
        guard let imgTex = targetImgTex else {
            // Not a file-backed image map. Bake procedural evaluate() directly to metal
            return bakeProceduralTextureGPU(tex: tex, textures: &textures)
        }

        if imgTex.mipmap.disableImageTextures {
            return bakeProceduralTextureGPU(tex: tex, textures: &textures)
        }
        
        let filename = imgTex.filename
        let textureCacheKey = "\(filename):\(imgTex.mipmap.encoding)"
        if let existingTexIdx = textureMap[textureCacheKey] {
            return existingTexIdx
        }
        guard textures.count < Self.maxMaterialTextureSlots else {
            print("[Texture] Material texture slot table full; skipping color texture \(filename)")
            return -1
        }
        
        let cachedTex = GlobalMetalTextureCache.shared.texture(forKey: textureCacheKey)
        
        if let texMetal = cachedTex {
            let albedoTexIndex = Int32(textures.count)
            textures.append(texMetal)
            textureMap[textureCacheKey] = albedoTexIndex
            print("GPU Texture Cache Hit: \(filename)")
            return albedoTexIndex
        } else {
            let url = URL(fileURLWithPath: filename)
            let useSRGB = imgTex.mipmap.encoding.usesSRGBTextureSampling
            do {
                let options: [MTKTextureLoader.Option: Any] = [
                    .generateMipmaps: true,
                    .SRGB: useSRGB,
                    .origin: MTKTextureLoader.Origin.bottomLeft
                ]
                let rawTex = try textureLoader.newTexture(URL: url, options: options)
                let texMetal = optimizeTexture(rawTex, srgb: useSRGB)
                GlobalMetalTextureCache.shared.insert(texMetal, forKey: textureCacheKey)
                let albedoTexIndex = Int32(textures.count)
                textures.append(texMetal)
                textureMap[textureCacheKey] = albedoTexIndex
                let texBytesEstimate = texMetal.width * texMetal.height * 4
                MemoryTracker.shared.track("MTLTexture.image", bytes: texBytesEstimate)
                print("GPU Texture Cache Block loaded Image: \(filename)")
                return albedoTexIndex
            } catch {
                if let decoded = decodeImageRGBA(url: url),
                   let texMetal = makeRGBA8TextureFromDecodedImage(decoded, srgb: useSRGB, label: filename) {
                    GlobalMetalTextureCache.shared.insert(texMetal, forKey: textureCacheKey)
                    let albedoTexIndex = Int32(textures.count)
                    textures.append(texMetal)
                    textureMap[textureCacheKey] = albedoTexIndex
                    let texBytesEstimate = texMetal.width * texMetal.height * 4
                    MemoryTracker.shared.track("MTLTexture.image", bytes: texBytesEstimate)
                    print("GPU Texture ImageIO fallback loaded Image: \(filename)")
                    return albedoTexIndex
                }
                print("Error loading GPU texture \(filename): \(error)")
                return -1
            }
        }
    }
    
    // Rasterize procedural Textures like Checkerboard to Metal Maps instantly
    private func bakeProceduralTextureGPU(tex: Texture<Spectrumf>, textures: inout [MTLTexture]) -> Int32 {
        guard textures.count < Self.maxMaterialTextureSlots else { return -1 }
        let texRes = 256
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: texRes * texRes * 4)
        defer { ptr.deallocate() }

        let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0,0), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)

        for y in 0..<texRes {
            for x in 0..<texRes {
                let u = Float(x) / Float(texRes)
                let v = Float(y) / Float(texRes)
                let si = dummySI
                si.uv = (u,v)
                let c = tex.evaluate(si: si).toSIMD3()
                let offset = (y * texRes + x) * 4
                ptr[offset + 0] = max(c.x, 0)
                ptr[offset + 1] = max(c.y, 0)
                ptr[offset + 2] = max(c.z, 0)
                ptr[offset + 3] = 1
            }
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: texRes, height: texRes, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared

        guard let mtlTex = self.context.device.makeTexture(descriptor: desc) else { return -1 }

        let region = MTLRegionMake2D(0, 0, texRes, texRes)
        mtlTex.replace(region: region, mipmapLevel: 0, withBytes: ptr, bytesPerRow: texRes * 4 * MemoryLayout<Float>.stride)

        let texBytes = texRes * texRes * 4 * MemoryLayout<Float>.stride
        print("[TextureCache] Baked procedural color texture \(texRes)x\(texRes) as rgba32Float linear (\(texBytes / 1024) KB)")
        MemoryTracker.shared.track("MTLTexture.procedural", bytes: texBytes)
        let targetIndex = Int32(textures.count)
        textures.append(mtlTex)
        return targetIndex
    }

    private func loadGPUFloatTexture(tex: Texture<Float>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> Int32 {
        var targetImgTex: ImageTexture<Float>? = nil
        if let imgTex = tex as? ImageTexture<Float> {
            targetImgTex = imgTex
        } else if let scaleTex = tex as? ScaleTexture<Float>, let imgTex = scaleTex.tex as? ImageTexture<Float> {
            targetImgTex = imgTex
        }

        guard let imgTex = targetImgTex else {
            // Bake procedural float texture to GPU as single-channel r8Unorm
            guard textures.count < Self.maxMaterialTextureSlots else { return -1 }
            let texRes = 256
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: texRes * texRes)
            defer { ptr.deallocate() }
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0,0), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            for y in 0..<texRes {
                for x in 0..<texRes {
                    let u = Float(x) / Float(texRes)
                    let v = Float(y) / Float(texRes)
                    let si = dummySI
                    si.uv = (u, v)
                    let val = tex.evaluate(si: si)
                    ptr[y * texRes + x] = UInt8(min(max(val, 0), 1) * 255 + 0.5)
                }
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: texRes, height: texRes, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let mtlTex = self.context.device.makeTexture(descriptor: desc) else { return -1 }
            let region = MTLRegionMake2D(0, 0, texRes, texRes)
            mtlTex.replace(region: region, mipmapLevel: 0, withBytes: ptr, bytesPerRow: texRes)
            print("[TextureCache] Baked procedural float texture \(texRes)x\(texRes) as r8Unorm (\(texRes * texRes / 1024) KB)")
            let targetIndex = Int32(textures.count)
            textures.append(mtlTex)
            return targetIndex
        }

        if imgTex.mipmap.disableImageTextures {
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0.5,0.5), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            let val = UInt8(min(max(tex.evaluate(si: dummySI), 0), 1) * 255 + 0.5)
            var byte = val
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let mtlTex = self.context.device.makeTexture(descriptor: desc) else { return -1 }
            let region = MTLRegionMake2D(0, 0, 1, 1)
            mtlTex.replace(region: region, mipmapLevel: 0, withBytes: &byte, bytesPerRow: 1)
            let targetIndex = Int32(textures.count)
            textures.append(mtlTex)
            MemoryTracker.shared.track("MTLTexture.disabledImageFloat", bytes: 1)
            return targetIndex
        }

        let cacheKey = imgTex.filename + ":\(imgTex.mipmap.encoding):\(imgTex.channelHint.rawValue)"
        if let existingTexIdx = textureMap[cacheKey] {
            return existingTexIdx
        }
        guard textures.count < Self.maxMaterialTextureSlots else {
            print("[Texture] Material texture slot table full; skipping float texture \(imgTex.filename)")
            return -1
        }

        let cachedTex = GlobalMetalTextureCache.shared.texture(forKey: cacheKey)
        if let texMetal = cachedTex {
            let idx = Int32(textures.count)
            textures.append(texMetal)
            textureMap[cacheKey] = idx
            return idx
        } else {
            let url = URL(fileURLWithPath: imgTex.filename)
            let useSRGB = imgTex.mipmap.encoding.usesSRGBTextureSampling
            do {
                if imgTex.channelHint == .alpha {
                    guard let image = decodeImageRGBA(url: url) else {
                        print("Error loading GPU alpha texture \(imgTex.filename): could not decode image")
                        return -1
                    }
                    let width = image.width
                    let height = image.height
                    let alphaBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
                    defer { alphaBytes.deallocate() }
                    for y in 0..<height {
                        for x in 0..<width {
                            let src = y * image.bytesPerRow + x * 4
                            let dstY = height - 1 - y
                            alphaBytes[dstY * width + x] = image.data[src + 3]
                        }
                    }
                    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
                    desc.usage = .shaderRead
                    desc.storageMode = .shared
                    guard let alphaTex = self.context.device.makeTexture(descriptor: desc) else { return -1 }
                    let region = MTLRegionMake2D(0, 0, width, height)
                    alphaTex.replace(region: region, mipmapLevel: 0, withBytes: alphaBytes, bytesPerRow: width)
                    GlobalMetalTextureCache.shared.insert(alphaTex, forKey: cacheKey)
                    let idx = Int32(textures.count)
                    textures.append(alphaTex)
                    textureMap[cacheKey] = idx
                    MemoryTracker.shared.track("MTLTexture.alpha", bytes: width * height)
                    print("GPU Alpha Texture loaded: \(imgTex.filename)")
                    return idx
                }
                let options: [MTKTextureLoader.Option: Any] = [
                    .generateMipmaps: true,
                    .SRGB: useSRGB,
                    .origin: MTKTextureLoader.Origin.bottomLeft
                ]
                let rawTex = try textureLoader.newTexture(URL: url, options: options)
                let texMetal = optimizeTexture(rawTex, srgb: useSRGB)
                GlobalMetalTextureCache.shared.insert(texMetal, forKey: cacheKey)
                let idx = Int32(textures.count)
                textures.append(texMetal)
                textureMap[cacheKey] = idx
                MemoryTracker.shared.track("MTLTexture.bump", bytes: texMetal.width * texMetal.height)
                print("GPU Bump Texture loaded: \(imgTex.filename)")
                return idx
            } catch {
                if let decoded = decodeImageRGBA(url: url),
                   let texMetal = makeRGBA8TextureFromDecodedImage(decoded, srgb: useSRGB, label: imgTex.filename) {
                    GlobalMetalTextureCache.shared.insert(texMetal, forKey: cacheKey)
                    let idx = Int32(textures.count)
                    textures.append(texMetal)
                    textureMap[cacheKey] = idx
                    MemoryTracker.shared.track("MTLTexture.bump", bytes: texMetal.width * texMetal.height)
                    print("GPU Bump Texture ImageIO fallback loaded: \(imgTex.filename)")
                    return idx
                }
                print("Error loading GPU bump texture \(imgTex.filename): \(error)")
                return -1
            }
        }
    }

    /// Returns a default color for file-backed textures without triggering MIPMap load.
    /// For GPU rendering, the GPU texture will override the fallback albedo, so evaluating
    /// the CPU MIPMap is wasteful (and expensive for large textures).
    /// Evaluate a Spectrumf texture without triggering MIPMap file loads.
    /// File-backed textures return a default; only ConstantTexture and simple
    /// ScaleTexture chains are evaluated.
    private func evaluateOrDefault(_ tex: Texture<Spectrumf>, si: SurfaceInteraction) -> simd_float3 {
        if tex is ImageTexture<Spectrumf> { return simd_float3(0.5, 0.5, 0.5) }
        if let st = tex as? ScaleTexture<Spectrumf>, st.tex is ImageTexture<Spectrumf> {
            return simd_float3(0.5, 0.5, 0.5)
        }
        return tex.evaluate(si: si).toSIMD3()
    }

    private func clampAlbedo(_ value: simd_float3) -> simd_float3 {
        simd_float3(
            min(max(value.x, 0.0), 1.0),
            min(max(value.y, 0.0), 1.0),
            min(max(value.z, 0.0), 1.0)
        )
    }

    /// Evaluate a Float texture without triggering MIPMap file loads.
    /// Returns `defaultValue` for any file-backed texture tree.
    private func evaluateFloatOrDefault(_ tex: Texture<Float>, si: SurfaceInteraction, defaultValue: Float = 0.5) -> Float {
        if tex is ImageTexture<Float> { return defaultValue }
        if let st = tex as? ScaleTexture<Float> {
            if st.tex is ImageTexture<Float> || st.scale is ImageTexture<Float> { return defaultValue }
        }
        return tex.evaluate(si: si)
    }

    private func collectSpectrumImageTextureKeys(_ tex: Texture<Spectrumf>, into keys: inout Set<String>) {
        if let img = tex as? ImageTexture<Spectrumf> {
            keys.insert("\(img.filename):\(img.mipmap.encoding)")
        } else if let scale = tex as? ScaleTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(scale.tex, into: &keys)
            collectSpectrumImageTextureKeys(scale.scale, into: &keys)
        } else if let invert = tex as? InvertSpectrumTexture {
            collectSpectrumImageTextureKeys(invert.tex, into: &keys)
        } else if let mix = tex as? MixTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(mix.tex1, into: &keys)
            collectSpectrumImageTextureKeys(mix.tex2, into: &keys)
            collectFloatImageTextureKeys(mix.amount, into: &keys)
        } else if let transform = tex as? TransformTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(transform.tex, into: &keys)
        } else if let directionMix = tex as? DirectionMixTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(directionMix.tex1, into: &keys)
            collectSpectrumImageTextureKeys(directionMix.tex2, into: &keys)
        } else if let checker = tex as? CheckerboardTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(checker.tex1, into: &keys)
            collectSpectrumImageTextureKeys(checker.tex2, into: &keys)
        } else if let checker = tex as? Checkerboard3DTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(checker.tex1, into: &keys)
            collectSpectrumImageTextureKeys(checker.tex2, into: &keys)
        } else if let dots = tex as? DotsTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(dots.inside, into: &keys)
            collectSpectrumImageTextureKeys(dots.outside, into: &keys)
        }
    }

    private func collectFloatImageTextureKeys(_ tex: Texture<Float>, into keys: inout Set<String>) {
        if let img = tex as? ImageTexture<Float> {
            keys.insert("\(img.filename):\(img.mipmap.encoding):\(img.channelHint.rawValue)")
        } else if let scale = tex as? ScaleTexture<Float> {
            collectFloatImageTextureKeys(scale.tex, into: &keys)
            collectFloatImageTextureKeys(scale.scale, into: &keys)
        } else if let invert = tex as? InvertFloatTexture {
            collectFloatImageTextureKeys(invert.tex, into: &keys)
        } else if let mix = tex as? MixTexture<Float> {
            collectFloatImageTextureKeys(mix.tex1, into: &keys)
            collectFloatImageTextureKeys(mix.tex2, into: &keys)
            collectFloatImageTextureKeys(mix.amount, into: &keys)
        } else if let transform = tex as? TransformTexture<Float> {
            collectFloatImageTextureKeys(transform.tex, into: &keys)
        } else if let directionMix = tex as? DirectionMixTexture<Float> {
            collectFloatImageTextureKeys(directionMix.tex1, into: &keys)
            collectFloatImageTextureKeys(directionMix.tex2, into: &keys)
        } else if let checker = tex as? CheckerboardTexture<Float> {
            collectFloatImageTextureKeys(checker.tex1, into: &keys)
            collectFloatImageTextureKeys(checker.tex2, into: &keys)
        } else if let checker = tex as? Checkerboard3DTexture<Float> {
            collectFloatImageTextureKeys(checker.tex1, into: &keys)
            collectFloatImageTextureKeys(checker.tex2, into: &keys)
        } else if let dots = tex as? DotsTexture<Float> {
            collectFloatImageTextureKeys(dots.inside, into: &keys)
            collectFloatImageTextureKeys(dots.outside, into: &keys)
        }
    }

    private func collectMaterialImageTextureKeys(_ mat: Material, visited: inout Set<ObjectIdentifier>, into keys: inout Set<String>) {
        let id = ObjectIdentifier(mat)
        if visited.contains(id) { return }
        visited.insert(id)

        if let displacement = mat.displacement { collectFloatImageTextureKeys(displacement, into: &keys) }
        if let alpha = mat.alphaTexture { collectFloatImageTextureKeys(alpha, into: &keys) }
        if let normal = MaterialNormalMapStore.texture(for: mat) { collectSpectrumImageTextureKeys(normal, into: &keys) }

        if let matte = mat as? MatteMaterial {
            collectSpectrumImageTextureKeys(matte.kd, into: &keys)
            collectFloatImageTextureKeys(matte.sigma, into: &keys)
        } else if let plastic = mat as? PlasticMaterial {
            collectSpectrumImageTextureKeys(plastic.kd, into: &keys)
            collectSpectrumImageTextureKeys(plastic.ks, into: &keys)
            collectFloatImageTextureKeys(plastic.roughness, into: &keys)
        } else if let mirror = mat as? MirrorMaterial {
            collectSpectrumImageTextureKeys(mirror.kr, into: &keys)
        } else if let glass = mat as? GlassMaterial {
            collectSpectrumImageTextureKeys(glass.kr, into: &keys)
            collectSpectrumImageTextureKeys(glass.kt, into: &keys)
            collectFloatImageTextureKeys(glass.uRoughness, into: &keys)
            collectFloatImageTextureKeys(glass.vRoughness, into: &keys)
            collectFloatImageTextureKeys(glass.index, into: &keys)
            if let etaSpectrum = glass.etaSpectrum { collectSpectrumImageTextureKeys(etaSpectrum, into: &keys) }
        } else if let thin = mat as? ThinDielectricMaterial {
            collectFloatImageTextureKeys(thin.index, into: &keys)
        } else if let metal = mat as? MetalMaterial {
            collectSpectrumImageTextureKeys(metal.eta, into: &keys)
            collectSpectrumImageTextureKeys(metal.k, into: &keys)
            collectFloatImageTextureKeys(metal.uRoughness, into: &keys)
            collectFloatImageTextureKeys(metal.vRoughness, into: &keys)
        } else if let coatedDiffuse = mat as? CoatedDiffuseMaterial {
            collectSpectrumImageTextureKeys(coatedDiffuse.reflectance, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.uRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.vRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.thickness, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.eta, into: &keys)
            collectSpectrumImageTextureKeys(coatedDiffuse.albedo, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.g, into: &keys)
        } else if let coatedConductor = mat as? CoatedConductorMaterial {
            collectSpectrumImageTextureKeys(coatedConductor.conductorEta, into: &keys)
            collectSpectrumImageTextureKeys(coatedConductor.conductorK, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.conductorURoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.conductorVRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.interfaceURoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.interfaceVRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.thickness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.interfaceEta, into: &keys)
            collectSpectrumImageTextureKeys(coatedConductor.albedo, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.g, into: &keys)
        } else if let subsurface = mat as? SubsurfaceMaterial {
            collectSpectrumImageTextureKeys(subsurface.reflectance, into: &keys)
            collectSpectrumImageTextureKeys(subsurface.mfp, into: &keys)
            collectFloatImageTextureKeys(subsurface.eta, into: &keys)
            collectFloatImageTextureKeys(subsurface.uRoughness, into: &keys)
            collectFloatImageTextureKeys(subsurface.vRoughness, into: &keys)
        } else if let diffuseTransmission = mat as? DiffuseTransmissionMaterial {
            collectSpectrumImageTextureKeys(diffuseTransmission.reflectance, into: &keys)
            collectSpectrumImageTextureKeys(diffuseTransmission.transmittance, into: &keys)
            collectFloatImageTextureKeys(diffuseTransmission.scale, into: &keys)
        } else if let hair = mat as? HairMaterial {
            if let sigmaA = hair.sigmaA { collectSpectrumImageTextureKeys(sigmaA, into: &keys) }
            if let color = hair.color { collectSpectrumImageTextureKeys(color, into: &keys) }
            if let eumelanin = hair.eumelanin { collectFloatImageTextureKeys(eumelanin, into: &keys) }
            if let pheomelanin = hair.pheomelanin { collectFloatImageTextureKeys(pheomelanin, into: &keys) }
            collectFloatImageTextureKeys(hair.eta, into: &keys)
            collectFloatImageTextureKeys(hair.betaM, into: &keys)
            collectFloatImageTextureKeys(hair.betaN, into: &keys)
            collectFloatImageTextureKeys(hair.alpha, into: &keys)
        } else if let mix = mat as? MixMaterial {
            collectMaterialImageTextureKeys(mix.m1, visited: &visited, into: &keys)
            collectMaterialImageTextureKeys(mix.m2, visited: &visited, into: &keys)
            collectFloatImageTextureKeys(mix.amount, into: &keys)
        }
    }

    private func collectSceneImageTextureKeys(_ primitive: Primitive, visitedMaterials: inout Set<ObjectIdentifier>, into keys: inout Set<String>) {
        if let aggregate = primitive as? SimpleAggregate {
            for p in aggregate.primitives {
                collectSceneImageTextureKeys(p, visitedMaterials: &visitedMaterials, into: &keys)
            }
        } else if let bvh = primitive as? BVHAccel {
            for p in bvh.primitives {
                collectSceneImageTextureKeys(p, visitedMaterials: &visitedMaterials, into: &keys)
            }
        } else if let instance = primitive as? InstancePrimitive {
            collectSceneImageTextureKeys(instance.prototype, visitedMaterials: &visitedMaterials, into: &keys)
        } else if let mesh = primitive as? MeshPrimitive {
            if let mat = mesh.material {
                collectMaterialImageTextureKeys(mat, visited: &visitedMaterials, into: &keys)
            }
        } else if let geo = primitive as? GeometricPrimitive {
            if let mat = geo.material {
                collectMaterialImageTextureKeys(mat, visited: &visitedMaterials, into: &keys)
            }
        }
    }

    /// Encode a Material into the GPU material array, returning its index.
    /// Handles MixMaterial recursively by encoding sub-materials first.
    func encodeGPUMaterialIndex(
        _ mat: Material,
        emission: simd_float3,
        gpuMaterials: inout [GPU_Material],
        materialMap: inout [MaterialCacheKey: Int32],
        textures: inout [MTLTexture],
        textureMap: inout [String: Int32],
        textureLoader: MTKTextureLoader
    ) -> Int32 {
        let id = ObjectIdentifier(mat)
        let cacheKey = MaterialCacheKey(matId: id, emission: emission)
        if let existing = materialMap[cacheKey] {
            return existing
        }

        let matIdx = Int32(gpuMaterials.count)
        // Reserve slot to prevent infinite recursion with self-referencing mix
        materialMap[cacheKey] = matIdx

        let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,1,0), wo: Vector3f(0,1,0), uv: (0,0), dpdu: Vector3f(0,0,1), dpdv: Vector3f(1,0,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)

        var albedoTexIndex: Int32 = -1
        var bumpTexIndex: Int32 = -1
        var normalTexIndex: Int32 = -1
        var alphaTexIdx: Int32 = -1
        var albedoColor = simd_float3(0.5, 0.5, 0.5)
        var type: Int32 = 0
        var roughness = simd_float2(0, 0)
        var eta = simd_float3(1.5, 1.5, 1.5)
        var k = simd_float3(0, 0, 0)
        // sigmaA.x/y: bit-cast offset/count for spectral conductor data (default: offset=-1 = no data)
        var sigmaA = simd_float3(Float(bitPattern: UInt32(bitPattern: Int32(-1))), 0, 0)
        var bumpScale: Float = 1.0
        var texUScale: Float = 1.0
        var texVScale: Float = 1.0
        var texUOffset: Float = 0.0
        var texVOffset: Float = 0.0
        var texScaleRGB = simd_float3(1, 1, 1)
        var bumpTexTransform = simd_float4(1, 1, 0, 0)
        var alphaTexTransform = simd_float4(1, 1, 0, 0)
        var normalTexTransform = simd_float4(1, 1, 0, 0)
        var transmittanceTexTransform = simd_float4(1, 1, 0, 0)
        var texMappingType: Int32 = 0
        var textureFromRender = matrix_identity_float4x4
        var planarS = simd_float4(1, 0, 0, 0)
        var planarT = simd_float4(0, 1, 0, 0)
        var albedoWrapMode: Int32 = 0
        var bumpWrapMode: Int32 = 0
        var alphaWrapMode: Int32 = 0
        var normalWrapMode: Int32 = 0
        var transmittanceWrapMode: Int32 = 0

        let loadDetailTextures = !prioritizeBaseTextures

        if loadDetailTextures, let dispTex = mat.displacement {
            let bumpTexInfo = loadGPUFloatTextureWithInfo(tex: dispTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            bumpTexIndex = bumpTexInfo.index
            bumpTexTransform = gpuTextureTransform(bumpTexInfo)
            bumpWrapMode = bumpTexInfo.wrapMode
            // Extract scale from ScaleTexture<Float> wrapper (e.g. floor-bump scale=-0.05)
            if let scaleTex = dispTex as? ScaleTexture<Float> {
                let scaleVal = evaluateFloatOrDefault(scaleTex.scale, si: dummySI, defaultValue: 1.0)
                bumpScale = scaleVal
                print("  [GPU] Bump scale from ScaleTexture: \(bumpScale)")
            }
        }
        if let alphaTex = mat.alphaTexture {
            let alphaTexInfo = loadGPUFloatTextureWithInfo(tex: alphaTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            alphaTexIdx = alphaTexInfo.index
            alphaTexTransform = gpuTextureTransform(alphaTexInfo)
            alphaWrapMode = alphaTexInfo.wrapMode
        }
        if loadDetailTextures, let normalTex = MaterialNormalMapStore.texture(for: mat) {
            let normalTexInfo = loadGPUTextureWithInfo(tex: normalTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            normalTexIndex = normalTexInfo.index
            normalTexTransform = gpuTextureTransform(normalTexInfo)
            normalWrapMode = normalTexInfo.wrapMode
            print("  [GPU] Normal map texture index: \(normalTexIndex)")
        }

        if let mix = mat as? MixMaterial {
            // Reserve slot at matIdx with placeholder, then encode sub-materials
            gpuMaterials.append(GPU_Material(albedo: .zero, type: 9))
            let subIdx1 = encodeGPUMaterialIndex(mix.m1, emission: .zero, gpuMaterials: &gpuMaterials, materialMap: &materialMap, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            let subIdx2 = encodeGPUMaterialIndex(mix.m2, emission: .zero, gpuMaterials: &gpuMaterials, materialMap: &materialMap, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            let amount = min(max(evaluateFloatOrDefault(mix.amount, si: dummySI, defaultValue: 0.5), 0.0), 1.0)
            let amountTexInfo = loadGPUFloatTextureWithInfo(tex: mix.amount, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            let amountTexIndex = amountTexInfo.index
            let encodedAmountTexIndex = Float(bitPattern: UInt32(bitPattern: amountTexIndex))
            // Fill in the reserved slot with actual sub-material indices
            gpuMaterials[Int(matIdx)] = GPU_Material(albedo: .zero, type: 9,
                albedoTexIndex: subIdx1,
                roughness: simd_float2(amount, 0),
                sigmaA: simd_float3(encodedAmountTexIndex, 0, 0),
                bumpTexIndex: subIdx2,
                alphaTexIndex: alphaTexIdx,
                normalTexIndex: normalTexIndex,
                texUScale: amountTexInfo.uScale,
                texVScale: amountTexInfo.vScale,
                texUOffset: amountTexInfo.uOffset,
                texVOffset: amountTexInfo.vOffset,
                bumpTexTransform: bumpTexTransform,
                alphaTexTransform: alphaTexTransform,
                normalTexTransform: normalTexTransform,
                transmittanceTexTransform: transmittanceTexTransform,
                texMappingType: 0,
                textureFromRender: matrix_identity_float4x4,
                planarS: simd_float4(1, 0, 0, 0),
                planarT: simd_float4(0, 1, 0, 0),
                texScaleR: amountTexInfo.rgbScale.x,
                albedoWrapMode: amountTexInfo.wrapMode,
                bumpWrapMode: bumpWrapMode,
                alphaWrapMode: alphaWrapMode,
                normalWrapMode: normalWrapMode)
            return matIdx
        }

        var appendedMaterial = false
        if let matte = mat as? MatteMaterial {
            type = 0
            albedoColor = clampAlbedo(evaluateOrDefault(matte.kd, si: dummySI))
            let texInfo = loadGPUTextureWithInfo(tex: matte.kd, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = texInfo.index; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
        } else if let plastic = mat as? PlasticMaterial {
            type = 4
            albedoColor = evaluateOrDefault(plastic.kd, si: dummySI)
            let texInfo = loadGPUTextureWithInfo(tex: plastic.kd, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = texInfo.index; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
            var r = evaluateFloatOrDefault(plastic.roughness, si: dummySI, defaultValue: 0.1)
            if plastic.remapRoughness {
                r = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: r)
            }
            roughness = simd_float2(r, r)
            k = evaluateOrDefault(plastic.ks, si: dummySI)
        } else if let coatedDiffuse = mat as? CoatedDiffuseMaterial {
            type = 7
            albedoColor = clampAlbedo(evaluateOrDefault(coatedDiffuse.reflectance, si: dummySI))
            let texInfo = loadGPUTextureWithInfo(tex: coatedDiffuse.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = texInfo.index; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
            var ur = evaluateFloatOrDefault(coatedDiffuse.uRoughness, si: dummySI, defaultValue: 0.1)
            var vr = evaluateFloatOrDefault(coatedDiffuse.vRoughness, si: dummySI, defaultValue: 0.1)
            if coatedDiffuse.remapRoughness {
                ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
                vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
            }
            roughness = simd_float2(ur, vr)
            k = simd_float3(1.0, 1.0, 1.0)
            let cdEta = evaluateFloatOrDefault(coatedDiffuse.eta, si: dummySI, defaultValue: 1.5)
            eta = simd_float3(cdEta, cdEta, cdEta)
            let coatAlb = clampAlbedo(evaluateOrDefault(coatedDiffuse.albedo, si: dummySI))
            let coatG = max(Float(-1.0), min(Float(1.0), evaluateFloatOrDefault(coatedDiffuse.g, si: dummySI, defaultValue: 0.0)))
            let coatThickness = max(Float(0.0), evaluateFloatOrDefault(coatedDiffuse.thickness, si: dummySI, defaultValue: 0.01))
            let coatMaxDepth = Float(max(1, coatedDiffuse.maxDepth))
            let coatSamples = Float(max(1, coatedDiffuse.nSamples))
            gpuMaterials.append(
                GPU_Material(
                    albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex,
                    roughness: roughness, eta: eta, k: k, emission: emission,
                    sigmaA: coatAlb, betaM: coatThickness, betaN: coatG,
                    hairEta: coatMaxDepth, alpha: coatSamples,
                    bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex,
                    texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset,
                    bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform,
                    normalTexTransform: normalTexTransform,  transmittanceTexTransform: transmittanceTexTransform,
                    texMappingType: texMappingType, textureFromRender: textureFromRender,
                    planarS: planarS, planarT: planarT,
                    texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z,
                    albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode,
                    alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode))
            appendedMaterial = true
            print("  [GPU] CoatedDiffuse mat[\(gpuMaterials.count-1)]: albedo=\(albedoColor), roughness=\(roughness), eta=\(eta), coatAlbedo=\(coatAlb), thickness=\(coatThickness), g=\(coatG), maxDepth=\(coatMaxDepth), nSamples=\(coatSamples), texIdx=\(albedoTexIndex)")
        } else if let cc = mat as? CoatedConductorMaterial {
            type = 8
            albedoColor = evaluateOrDefault(cc.conductorEta, si: dummySI)
            albedoTexIndex = -1
            k = evaluateOrDefault(cc.conductorK, si: dummySI)
            var iur = evaluateFloatOrDefault(cc.interfaceURoughness, si: dummySI, defaultValue: 0.1)
            var ivr = evaluateFloatOrDefault(cc.interfaceVRoughness, si: dummySI, defaultValue: 0.1)
            if cc.remapRoughness {
                iur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: iur)
                ivr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ivr)
            }
            roughness = simd_float2(iur, ivr)
            let iEta = evaluateFloatOrDefault(cc.interfaceEta, si: dummySI, defaultValue: 1.5)
            eta = simd_float3(iEta, iEta, iEta)
            var cur = evaluateFloatOrDefault(cc.conductorURoughness, si: dummySI, defaultValue: 0.1)
            var cvr = evaluateFloatOrDefault(cc.conductorVRoughness, si: dummySI, defaultValue: 0.1)
            if cc.remapRoughness {
                cur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: cur)
                cvr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: cvr)
            }
            let ccAlb = clampAlbedo(evaluateOrDefault(cc.albedo, si: dummySI))
            let ccG = max(Float(-1.0), min(Float(1.0), evaluateFloatOrDefault(cc.g, si: dummySI, defaultValue: 0.0)))
            let ccThick = max(Float(0.0), evaluateFloatOrDefault(cc.thickness, si: dummySI, defaultValue: 0.01))
            let ccMD = Float(max(1, cc.maxDepth))
            let ccNS = Float(max(1, cc.nSamples))
            gpuMaterials.append(
                GPU_Material(
                    albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex,
                    roughness: roughness, eta: eta, k: k,
                    emission: simd_float3(cur, cvr, 0.0),
                    sigmaA: ccAlb, betaM: ccThick, betaN: ccG,
                    hairEta: ccMD, alpha: ccNS,
                    bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex,
                    texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset,
                    bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform,
                    normalTexTransform: normalTexTransform,  transmittanceTexTransform: transmittanceTexTransform,
                    texMappingType: texMappingType, textureFromRender: textureFromRender,
                    planarS: planarS, planarT: planarT,
                    texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z,
                    albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode,
                    alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode))
            appendedMaterial = true
        } else if let mirror = mat as? MirrorMaterial {
            type = 1
            albedoColor = evaluateOrDefault(mirror.kr, si: dummySI)
        } else if let glass = mat as? GlassMaterial {
            type = 2
            albedoColor = evaluateOrDefault(glass.kt, si: dummySI)
            let glassTexInfo = loadGPUTextureWithInfo(tex: glass.kt, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = glassTexInfo.index; texUScale = glassTexInfo.uScale; texVScale = glassTexInfo.vScale; texUOffset = glassTexInfo.uOffset; texVOffset = glassTexInfo.vOffset; texScaleRGB = glassTexInfo.rgbScale; albedoWrapMode = glassTexInfo.wrapMode; texMappingType = glassTexInfo.mappingType; textureFromRender = glassTexInfo.textureFromRender; planarS = glassTexInfo.planarS; planarT = glassTexInfo.planarT
            k = evaluateOrDefault(glass.kr, si: dummySI)
            var ur = evaluateFloatOrDefault(glass.uRoughness, si: dummySI, defaultValue: 0.0)
            var vr = evaluateFloatOrDefault(glass.vRoughness, si: dummySI, defaultValue: 0.0)
            if glass.remapRoughness && (ur > 0 || vr > 0) {
                ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
                vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
            }
            roughness = simd_float2(ur, vr)
            if let etaTex = glass.etaSpectrum {
                eta = evaluateOrDefault(etaTex, si: dummySI)
            } else {
                let etaVal = evaluateFloatOrDefault(glass.index, si: dummySI, defaultValue: 1.5)
                eta = simd_float3(etaVal, etaVal, etaVal)
            }
        } else if let thin = mat as? ThinDielectricMaterial {
            type = 5
            let etaVal = evaluateFloatOrDefault(thin.index, si: dummySI, defaultValue: 1.5)
            eta = simd_float3(etaVal, etaVal, etaVal)
            albedoColor = simd_float3(1.0, 1.0, 1.0)
        } else if let metal = mat as? MetalMaterial {
            type = 3
            eta = evaluateOrDefault(metal.eta, si: dummySI)
            k = evaluateOrDefault(metal.k, si: dummySI)
            // Compute normal-incidence Fresnel reflectance R0 = ((eta-1)^2 + k^2) / ((eta+1)^2 + k^2)
            let etaM1 = eta - simd_float3(1, 1, 1)
            let etaP1 = eta + simd_float3(1, 1, 1)
            albedoColor = (etaM1 * etaM1 + k * k) / (etaP1 * etaP1 + k * k)
            var ur = evaluateFloatOrDefault(metal.uRoughness, si: dummySI, defaultValue: 0.1)
            var vr = evaluateFloatOrDefault(metal.vRoughness, si: dummySI, defaultValue: 0.1)
            if metal.remapRoughness && (ur > 0 || vr > 0) {
                ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
                vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
            }
            roughness = simd_float2(ur, vr)
            // Pack spectral eta/k data for accurate per-wavelength Fresnel on GPU
            var spectralOffset: Int32 = -1
            var spectralCount: Int32 = 0
            if let etaTex = metal.eta as? ConstantTexture<Spectrumf>,
               let kTex = metal.k as? ConstantTexture<Spectrumf>,
               let etaPairs = etaTex.value.spectralPairs,
               let kPairs = kTex.value.spectralPairs {
                // Pack interleaved [lambda, eta, k] triples into shared buffer
                // Both eta and k share the same wavelength sampling from pbrt spectral data files
                let nEta = etaPairs.count / 2
                let nK = kPairs.count / 2
                let nSamples = min(nEta, nK)
                if nSamples > 0 {
                    spectralOffset = Int32(spectralConductorData.count)
                    spectralCount = Int32(nSamples)
                    for i in 0..<nSamples {
                        let lambda = etaPairs[i * 2]
                        let etaVal = etaPairs[i * 2 + 1]
                        let kVal: Float
                        // Interpolate k at eta's wavelength (may differ slightly)
                        if i < nK {
                            // Find matching wavelength in k data
                            let kLambda = kPairs[i * 2]
                            if abs(kLambda - lambda) < 1.0 {
                                kVal = kPairs[i * 2 + 1]
                            } else {
                                // Interpolate k at this wavelength
                                var kPairsSorted: [(w: Float, v: Float)] = []
                                for j in 0..<nK {
                                    kPairsSorted.append((w: kPairs[j*2], v: kPairs[j*2+1]))
                                }
                                kVal = Spectrumf.interpolatePairs(kPairsSorted, wavelength: lambda)
                            }
                        } else {
                            kVal = kPairs[(nK - 1) * 2 + 1]
                        }
                        spectralConductorData.append(lambda)
                        spectralConductorData.append(etaVal)
                        spectralConductorData.append(kVal)
                    }
                }
            }
            // Store spectral data reference in sigmaA (unused for conductors)
            sigmaA = simd_float3(Float(bitPattern: UInt32(bitPattern: spectralOffset)),
                                 Float(bitPattern: UInt32(bitPattern: spectralCount)),
                                 0.0)
            print("  [GPU] Conductor mat[\(gpuMaterials.count)]: eta=\(eta), k=\(k), R0=\(albedoColor), roughness=\(roughness), spectral=\(spectralCount) samples")
        } else if let hair = mat as? HairMaterial {
            type = 6
            let sigA = hair.getSigmaA(si: dummySI)
            let bm = max(Float(0.01), min(Float(1.0), evaluateFloatOrDefault(hair.betaM, si: dummySI, defaultValue: 0.3)))
            let bn = max(Float(0.01), min(Float(1.0), evaluateFloatOrDefault(hair.betaN, si: dummySI, defaultValue: 0.3)))
            let a = evaluateFloatOrDefault(hair.alpha, si: dummySI, defaultValue: 2.0)
            let e = evaluateFloatOrDefault(hair.eta, si: dummySI, defaultValue: 1.55)
            gpuMaterials.append(GPU_Material(albedo: simd_float3(0,0,0), type: type, albedoTexIndex: -1, roughness: .zero, eta: .zero, k: .zero, emission: emission, sigmaA: sigA, betaM: bm, betaN: bn, hairEta: e, alpha: a, bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex, bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform, normalTexTransform: normalTexTransform, transmittanceTexTransform: transmittanceTexTransform, bumpWrapMode: bumpWrapMode, alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode))
            appendedMaterial = true
        } else if let sss = mat as? SubsurfaceMaterial {
            type = 10
            let reflColor = clampAlbedo(evaluateOrDefault(sss.reflectance, si: dummySI))
            let sssTexInfo = loadGPUTextureWithInfo(tex: sss.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = sssTexInfo.index; texUScale = sssTexInfo.uScale; texVScale = sssTexInfo.vScale; texUOffset = sssTexInfo.uOffset; texVOffset = sssTexInfo.vOffset; texScaleRGB = sssTexInfo.rgbScale; albedoWrapMode = sssTexInfo.wrapMode; texMappingType = sssTexInfo.mappingType; textureFromRender = sssTexInfo.textureFromRender; planarS = sssTexInfo.planarS; planarT = sssTexInfo.planarT
            let mfpColor = evaluateOrDefault(sss.mfp, si: dummySI) * sss.scale
            let etaVal = evaluateFloatOrDefault(sss.eta, si: dummySI, defaultValue: 1.33)
            let transportAlbedo = computeTransportAlbedo(reflectance: reflColor, mfp: mfpColor, eta: etaVal)
            albedoColor = reflColor
            var ur = evaluateFloatOrDefault(sss.uRoughness, si: dummySI, defaultValue: 0.1)
            var vr = evaluateFloatOrDefault(sss.vRoughness, si: dummySI, defaultValue: 0.1)
            if sss.remapRoughness {
                ur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ur)
                vr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: vr)
            }
            roughness = simd_float2(ur, vr)
            eta = simd_float3(etaVal, etaVal, etaVal)
            k = simd_float3(1.0, 1.0, 1.0)
            let meanMfp = max(0.02, min(4.0, (mfpColor.x + mfpColor.y + mfpColor.z) / 3.0))
            let meanTransportAlbedo = max(0.0, min(0.999, (transportAlbedo.x + transportAlbedo.y + transportAlbedo.z) / 3.0))
            let scatteringDepth = Int32(max(4, min(16, Int(ceil(4.0 + meanMfp * 3.0 + meanTransportAlbedo * 4.0)))))
            let scatteringSamples = Int32(max(2, min(8, Int(ceil(2.0 + meanMfp + meanTransportAlbedo * 3.0)))))
            gpuMaterials.append(
                GPU_Material(
                    albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex,
                    roughness: roughness, eta: eta, k: k, emission: emission,
                    sigmaA: transportAlbedo, betaM: meanMfp, betaN: 0,
                    hairEta: Float(scatteringDepth), alpha: Float(scatteringSamples),
                    bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex,
                    texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset,
                    bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform,
                    normalTexTransform: normalTexTransform,  transmittanceTexTransform: transmittanceTexTransform,
                    texMappingType: texMappingType, textureFromRender: textureFromRender,
                    planarS: planarS, planarT: planarT,
                    texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z,
                    albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode,
                    alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode))
            appendedMaterial = true
        } else if let dt = mat as? DiffuseTransmissionMaterial {
            type = 11
            let scaleVal = evaluateFloatOrDefault(dt.scale, si: dummySI, defaultValue: 1.0)
            albedoColor = clampAlbedo(evaluateOrDefault(dt.reflectance, si: dummySI) * scaleVal)
            let dtTexInfo = loadGPUTextureWithInfo(tex: dt.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = dtTexInfo.index; texUScale = dtTexInfo.uScale; texVScale = dtTexInfo.vScale; texUOffset = dtTexInfo.uOffset; texVOffset = dtTexInfo.vOffset; texScaleRGB = dtTexInfo.rgbScale * scaleVal; albedoWrapMode = dtTexInfo.wrapMode; texMappingType = dtTexInfo.mappingType; textureFromRender = dtTexInfo.textureFromRender; planarS = dtTexInfo.planarS; planarT = dtTexInfo.planarT
            k = clampAlbedo(evaluateOrDefault(dt.transmittance, si: dummySI) * scaleVal)
            let transTexInfo = loadGPUTextureWithInfo(tex: dt.transmittance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            roughness = simd_float2(Float(bitPattern: UInt32(bitPattern: transTexInfo.index)), scaleVal)
            transmittanceTexTransform = gpuTextureTransform(transTexInfo)
            transmittanceWrapMode = transTexInfo.wrapMode
        } else if let measured = mat as? MeasuredMaterial {
            type = 12
            // albedoTexIndex repurposed as index into GPU_MeasuredBRDF array
            let brdfIdx = registerMeasuredBRDF(measured.brdfData)
            albedoTexIndex = Int32(brdfIdx)
            albedoColor = simd_float3(0.5, 0.5, 0.5) // placeholder
        } else {
            gpuMaterials.append(GPU_Material(albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex, roughness: roughness, eta: eta, k: k, emission: emission, sigmaA: sigmaA, bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex, texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset, bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform, normalTexTransform: normalTexTransform, transmittanceTexTransform: transmittanceTexTransform, texMappingType: texMappingType, textureFromRender: textureFromRender, planarS: planarS, planarT: planarT, texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z, albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode, alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode, transmittanceWrapMode: transmittanceWrapMode))
            appendedMaterial = true
        }

        if !appendedMaterial {
            gpuMaterials.append(GPU_Material(albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex, roughness: roughness, eta: eta, k: k, emission: emission, sigmaA: sigmaA, bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex, texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset, bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform, normalTexTransform: normalTexTransform, transmittanceTexTransform: transmittanceTexTransform, texMappingType: texMappingType, textureFromRender: textureFromRender, planarS: planarS, planarT: planarT, texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z, albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode, alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode, transmittanceWrapMode: transmittanceWrapMode))
        }
        // Debug: log non-default material texture params
        if bumpScale != 1.0 || texUScale != 1.0 || texVScale != 1.0 || texUOffset != 0.0 || texVOffset != 0.0 || texScaleRGB != simd_float3(1, 1, 1) {
            print("  [GPU MAT] mat[\(matIdx)] type=\(type) bumpScale=\(bumpScale) uvTransform=(\(texUScale),\(texVScale),\(texUOffset),\(texVOffset)) texScale=\(texScaleRGB)")
        }
        return matIdx
    }

    // MARK: - Measured BRDF registration

    /// Map from BSDFData identity (filename) to BRDF index for GPU.
    private var measuredBRDFMap: [String: Int] = [:]
    private var measuredBRDFGPUList: [MeasuredBRDFGPUData] = []

    /// Register a measured BRDF for GPU upload. Returns the index into the GPU BRDF array.
    private func registerMeasuredBRDF(_ bsdf: BSDFData) -> Int {
        // Use phi_i/theta_i count + data size as dedup key (BSDFLoader already caches by path)
        let key = "\(bsdf.nPhi)_\(bsdf.nTheta)_\(bsdf.ndf.count)_\(bsdf.vndf.count)_\(bsdf.rgb.count)"
        if let existing = measuredBRDFMap[key] { return existing }
        let idx = measuredBRDFGPUList.count
        let gpuData = MeasuredBRDFBuilder.build(from: bsdf)
        measuredBRDFGPUList.append(gpuData)
        measuredBRDFMap[key] = idx
        hasMeasuredMaterials = true
        return idx
    }

    /// Pack all registered measured BRDFs into a single Metal buffer.
    /// The buffer layout: [GPU_MeasuredBRDF headers...] [float data for BRDF 0...] [float data for BRDF 1...] ...
    /// Each header's offsets are adjusted to be global (from buffer start).
    private func packMeasuredBRDFBuffer() {
        guard !measuredBRDFGPUList.isEmpty else { return }

        let headerSize = MemoryLayout<GPU_MeasuredBRDF>.stride
        let headerBytes = measuredBRDFGPUList.count * headerSize
        // Align float data start to 16 bytes
        let dataStartFloats = (headerBytes + 3) / 4  // in float count, rounded up

        // Concatenate all float data and adjust offsets
        var allFloats = [Float](repeating: 0, count: dataStartFloats)
        var headers: [GPU_MeasuredBRDF] = []

        for gpuData in measuredBRDFGPUList {
            let baseOffset = UInt32(allFloats.count)
            var h = gpuData.header
            h.ndfDataOffset += baseOffset
            h.sigmaDataOffset += baseOffset
            h.vndfDataOffset += baseOffset
            h.vndfCondCDFOffset += baseOffset
            h.vndfMargCDFOffset += baseOffset
            h.lumDataOffset += baseOffset
            h.lumCondCDFOffset += baseOffset
            h.lumMargCDFOffset += baseOffset
            h.rgbDataOffset += baseOffset
            if h.hasSpectra != 0 {
                h.spectraDataOffset += baseOffset
                h.wavelengthsOffset += baseOffset
            }
            h.thetaParamsOffset += baseOffset
            h.phiParamsOffset += baseOffset
            headers.append(h)
            allFloats.append(contentsOf: gpuData.floatData)
        }

        // Copy headers into the beginning of the float array (reinterpret)
        _ = allFloats.withUnsafeMutableBufferPointer { floatPtr in
            headers.withUnsafeBytes { headerBytes in
                memcpy(floatPtr.baseAddress!, headerBytes.baseAddress!, headers.count * headerSize)
            }
        }

        let totalBytes = allFloats.count * MemoryLayout<Float>.stride
        let totalMB = Double(totalBytes) / (1024 * 1024)
        print("[Measured] Packed \(measuredBRDFGPUList.count) BRDFs into \(String(format: "%.1f", totalMB)) MB GPU buffer (\(allFloats.count) floats)")

        self.measuredBRDFBuffer = context.device.makeBuffer(bytes: allFloats, length: totalBytes, options: .storageModeShared)
        MemoryTracker.shared.track("MTLBuffer.measuredBRDF", bytes: totalBytes)

        // Create the measured pipeline now that we know we need it
        if shadeSurfaceMeasuredPipeline == nil {
            shadeSurfaceMeasuredPipeline = try? context.makeComputePipelineState(functionName: "shade_surface_measured")
            if shadeSurfaceMeasuredPipeline == nil {
                print("[Measured] WARNING: Failed to create shade_surface_measured pipeline")
            }
        }
    }

    /// Compute transport albedo from reflectance and mean free path using
    /// the Christensen-Burley diffusion approximation (Grosjean's method).
    private func computeTransportAlbedo(reflectance: simd_float3, mfp: simd_float3, eta: Float) -> simd_float3 {
        // Diffuse Fresnel reflectance (Grosjean approximation)
        let fdr = -1.440 / (eta * eta) + 0.710 / eta + 0.668 + 0.0636 * eta
        let A = (1.0 + 3.0 * fdr) / (1.0 - 2.0 * fdr)

        var result = simd_float3(0, 0, 0)
        for ch in 0..<3 {
            let R = min(max(reflectance[ch], 0.0), 0.999)
            let m = mfp[ch]

            // Very small mfp → pure diffuse (no subsurface effect)
            if m < 1e-6 {
                result[ch] = R
                continue
            }

            // Bisection to invert diffusion reflectance Rd(a) ≈ R
            var lo: Float = 0.0
            var hi: Float = 1.0
            for _ in 0..<32 {
                let mid = 0.5 * (lo + hi)
                let sigmaTPrime = 1.0 / max(m, 1e-10)
                let sigmaSPrime = mid * sigmaTPrime
                let sigmaA = sigmaTPrime - sigmaSPrime
                let effectiveAlbedo = sigmaSPrime / max(sigmaTPrime, 1e-10)
                let sqrtTerm = sqrt(3.0 * (1.0 - effectiveAlbedo))
                let rd: Float
                if sqrtTerm < 1e-8 {
                    rd = 1.0
                } else {
                    rd = (effectiveAlbedo * 0.5) * (1.0 + exp(-4.0 / 3.0 * A * sqrtTerm)) / (A * sqrtTerm)
                }
                if rd < R {
                    lo = mid
                } else {
                    hi = mid
                }
                _ = sigmaA  // suppress unused warning
            }
            result[ch] = min(0.5 * (lo + hi), 1.0)
        }
        return result
    }

    private struct AreaLightImagePayload {
        let image: DiffuseAreaLightImage
        let imageScale: Spectrumf
    }

    /// Cached instance data for a processed prototype (accel + metadata, without transform).
    private typealias PrimitiveInstanceEntry = (accel: MTLAccelerationStructure, transform: Transform, vertexOffset: UInt32, indexOffset: UInt32, indexCount: UInt32, materialIndex: Int32, insideMediumIndex: Int32, outsideMediumIndex: Int32, areaLightTwoSided: Bool, areaLightShapeType: Float, areaLightImage: AreaLightImagePayload?, areaLightBlackbodyTemperature: Float, areaLightBlackbodyScale: Float)
    private typealias PrototypeInstanceEntry = PrimitiveInstanceEntry

    private struct CurveBatchKey {
        let materialId: ObjectIdentifier?
        let insideMedium: String
        let outsideMedium: String

        func matches(_ geo: GeometricPrimitive) -> Bool {
            let otherId = geo.material.map { ObjectIdentifier($0) }
            return materialId == otherId &&
                insideMedium == geo.insideMedium &&
                outsideMedium == geo.outsideMedium
        }
    }

    private func transformScaleForCurveWidth(_ transform: Transform) -> Float {
        let sx = transform.apply(Vector3f(1, 0, 0)).length
        let sy = transform.apply(Vector3f(0, 1, 0)).length
        let sz = transform.apply(Vector3f(0, 0, 1)).length
        return max(sx, max(sy, sz))
    }

    private func makeCurveAnalyticShape(_ curve: Curve, instanceTransform: Transform) -> (shape: GPU_AnalyticShape, bounds: Bounds3f) {
        let curveToWorld = instanceTransform * curve.objectToWorld
        let p0 = curveToWorld.apply(curve.p[0])
        let p1 = curveToWorld.apply(curve.p[1])
        let p2 = curveToWorld.apply(curve.p[2])
        let p3 = curveToWorld.apply(curve.p[3])
        let widthScale = transformScaleForCurveWidth(curveToWorld)
        let width0 = (curve.width.first ?? 0.05) * widthScale
        let width1 = (curve.width.count > 1 ? curve.width.last! : (curve.width.first ?? 0.05)) * widthScale
        let maxWidth = max(width0, width1)

        var bounds = Bounds3f(p0)
        bounds = bounds.union(p1).union(p2).union(p3)
        let pad = Vector3f(maxWidth, maxWidth, maxWidth)
        bounds.pMin = bounds.pMin - pad
        bounds.pMax = bounds.pMax + pad

        let controlPoints = simd_float4x3(columns: (
            p0.toSIMD3(),
            p1.toSIMD3(),
            p2.toSIMD3(),
            p3.toSIMD3()
        ))

        return (GPU_AnalyticShape(radius: width0,
                                  zMin: width1,
                                  zMax: 0,
                                  phiMax: 0,
                                  objectToWorld: controlPoints,
                                  worldToObject: matrix_identity_float4x4.toSIMD4x3(),
                                  type: 3,
                                  reverseOrientation: curve.reverseOrientation != curve.transformSwapsHandedness),
                bounds)
    }

    private func flushCurveBatch(_ batch: inout [GeometricPrimitive],
                                 key: inout CurveBatchKey?,
                                 allVertices: inout [Point3f],
                                 allNormals: inout [Normal3f],
                                 allIndices: inout [UInt32],
                                 allUVs: inout [simd_float2],
                                 gpuMaterials: inout [GPU_Material],
                                 materialMap: inout [MaterialCacheKey: Int32],
                                 mediumNameToSlot: [String: Int32],
                                 textures: inout [MTLTexture],
                                 textureMap: inout [String: Int32],
                                 textureLoader: MTKTextureLoader,
                                 instances: inout [PrimitiveInstanceEntry],
                                 instanceTransform: Transform) {
        guard !batch.isEmpty else { return }

        let analyticBase = UInt32(gpuAnalyticShapes.count)
        var bounds: [Bounds3f] = []
        bounds.reserveCapacity(batch.count)
        for geo in batch {
            guard let curve = geo.shape as? Curve else { continue }
            let curveData = makeCurveAnalyticShape(curve, instanceTransform: instanceTransform)
            gpuAnalyticShapes.append(curveData.shape)
            bounds.append(curveData.bounds)
        }

        guard let buildResult = asBuilder.buildBoundingBoxAccelerationStructure(bounds: bounds) else {
            batch.removeAll(keepingCapacity: true)
            key = nil
            return
        }

        primitiveGeometryBuffers.append((vBuf: buildResult.boundsBuf, iBuf: buildResult.boundsBuf))

        var matIdx: Int32 = -1
        if let mat = batch.first?.material {
            matIdx = encodeGPUMaterialIndex(mat, emission: .zero, gpuMaterials: &gpuMaterials, materialMap: &materialMap, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        }

        let insideMediumIndex = mediumNameToSlot[batch.first?.insideMedium ?? ""] ?? -1
        let outsideMediumIndex = mediumNameToSlot[batch.first?.outsideMedium ?? ""] ?? -1
        instances.append((accel: buildResult.accel,
                          transform: Transform(),
                          vertexOffset: 0x8000_0000 | analyticBase,
                          indexOffset: 0,
                          indexCount: 0,
                          materialIndex: matIdx,
                          insideMediumIndex: insideMediumIndex,
                          outsideMediumIndex: outsideMediumIndex,
                          areaLightTwoSided: false,
                          areaLightShapeType: 0,
                          areaLightImage: nil,
                          areaLightBlackbodyTemperature: 0,
                          areaLightBlackbodyScale: 0))

        if batch.count >= 1000 {
            let curveBytes = batch.count * MemoryLayout<GPU_AnalyticShape>.stride
            print("[CurveBatch] Batched \(batch.count) native curves (~\(String(format: "%.2f", Double(curveBytes) / 1_048_576.0)) MB metadata).")
        }
        batch.removeAll(keepingCapacity: true)
        key = nil
    }

    private func collectPrimitives(primitive: Primitive,
                                   allVertices: inout [Point3f],
                                   allNormals: inout [Normal3f],
                                   allIndices: inout [UInt32],
                                   allUVs: inout [simd_float2],
                                   gpuMaterials: inout [GPU_Material],
                                   materialMap: inout [MaterialCacheKey: Int32],
                                   mediumNameToSlot: [String: Int32],
                                   textures: inout [MTLTexture],
                                   textureMap: inout [String: Int32],
                                   textureLoader: MTKTextureLoader,
                                   instances: inout [PrimitiveInstanceEntry],
                                   instanceTransform: Transform = Transform(),
                                   prototypeCache: inout [ObjectIdentifier: [PrototypeInstanceEntry]]) {

        if let aggregate = primitive as? SimpleAggregate {
            var curveBatch: [GeometricPrimitive] = []
            var curveBatchKey: CurveBatchKey?
            let maxCurvesPerBatch = 20_000
            for p in aggregate.primitives {
                if let geo = p as? GeometricPrimitive,
                   geo.shape is Curve,
                   geo.areaLight == nil {
                    let nextKey = CurveBatchKey(materialId: geo.material.map { ObjectIdentifier($0) },
                                                insideMedium: geo.insideMedium,
                                                outsideMedium: geo.outsideMedium)
                    if curveBatchKey == nil {
                        curveBatchKey = nextKey
                    }
                    if curveBatchKey?.matches(geo) != true || curveBatch.count >= maxCurvesPerBatch {
                        flushCurveBatch(&curveBatch, key: &curveBatchKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
                        curveBatchKey = nextKey
                    }
                    curveBatch.append(geo)
                    continue
                }
                flushCurveBatch(&curveBatch, key: &curveBatchKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
                collectPrimitives(primitive: p, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform, prototypeCache: &prototypeCache)
            }
            flushCurveBatch(&curveBatch, key: &curveBatchKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
        } else if let bvh = primitive as? BVHAccel {
            var curveBatch: [GeometricPrimitive] = []
            var curveBatchKey: CurveBatchKey?
            let maxCurvesPerBatch = 20_000
            for p in bvh.primitives {
                if let geo = p as? GeometricPrimitive,
                   geo.shape is Curve,
                   geo.areaLight == nil {
                    let nextKey = CurveBatchKey(materialId: geo.material.map { ObjectIdentifier($0) },
                                                insideMedium: geo.insideMedium,
                                                outsideMedium: geo.outsideMedium)
                    if curveBatchKey == nil {
                        curveBatchKey = nextKey
                    }
                    if curveBatchKey?.matches(geo) != true || curveBatch.count >= maxCurvesPerBatch {
                        flushCurveBatch(&curveBatch, key: &curveBatchKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
                        curveBatchKey = nextKey
                    }
                    curveBatch.append(geo)
                    continue
                }
                flushCurveBatch(&curveBatch, key: &curveBatchKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
                collectPrimitives(primitive: p, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform, prototypeCache: &prototypeCache)
            }
            flushCurveBatch(&curveBatch, key: &curveBatchKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
        } else if let instance = primitive as? InstancePrimitive {
            let composedTransform = instanceTransform * instance.instanceToWorld
            let protoId = ObjectIdentifier(instance.prototype as AnyObject)

            // Geometry budget: ~40M vertices ≈ ~2GB for verts+normals+UVs+indices
            // Configurable via PBRT_MAX_VERTICES env var
            let maxVertices: Int = {
                if let envVal = ProcessInfo.processInfo.environment["PBRT_MAX_VERTICES"],
                   let val = Int(envVal), val > 0 { return val }
                return 40_000_000
            }()

            if let cachedEntries = prototypeCache[protoId] {
                // Reuse previously processed prototype — just add new instances with this transform
                for entry in cachedEntries {
                    instances.append((accel: entry.accel, transform: composedTransform * entry.transform, vertexOffset: entry.vertexOffset, indexOffset: entry.indexOffset, indexCount: entry.indexCount, materialIndex: entry.materialIndex, insideMediumIndex: entry.insideMediumIndex, outsideMediumIndex: entry.outsideMediumIndex, areaLightTwoSided: entry.areaLightTwoSided, areaLightShapeType: entry.areaLightShapeType, areaLightImage: entry.areaLightImage, areaLightBlackbodyTemperature: entry.areaLightBlackbodyTemperature, areaLightBlackbodyScale: entry.areaLightBlackbodyScale))
                }
            } else if allVertices.count > maxVertices {
                // Budget exceeded — skip this prototype to prevent OOM
                print("[Instance] SKIPPING prototype \(protoId) — vertex budget exceeded (\(allVertices.count)/\(maxVertices))")
                prototypeCache[protoId] = []  // Cache empty so future refs are also skipped
            } else {
                // First time seeing this prototype — process it in local prototype space and cache the resulting entries
                let vertsBefore = allVertices.count
                let texsBefore = textures.count
                var localInstances: [PrimitiveInstanceEntry] = []
                collectPrimitives(primitive: instance.prototype, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &localInstances, instanceTransform: Transform(), prototypeCache: &prototypeCache)

                var cached: [PrototypeInstanceEntry] = []
                cached.reserveCapacity(localInstances.count)
                for inst in localInstances {
                    cached.append((accel: inst.accel, transform: inst.transform, vertexOffset: inst.vertexOffset, indexOffset: inst.indexOffset, indexCount: inst.indexCount, materialIndex: inst.materialIndex, insideMediumIndex: inst.insideMediumIndex, outsideMediumIndex: inst.outsideMediumIndex, areaLightTwoSided: inst.areaLightTwoSided, areaLightShapeType: inst.areaLightShapeType, areaLightImage: inst.areaLightImage, areaLightBlackbodyTemperature: inst.areaLightBlackbodyTemperature, areaLightBlackbodyScale: inst.areaLightBlackbodyScale))
                    instances.append((accel: inst.accel, transform: composedTransform * inst.transform, vertexOffset: inst.vertexOffset, indexOffset: inst.indexOffset, indexCount: inst.indexCount, materialIndex: inst.materialIndex, insideMediumIndex: inst.insideMediumIndex, outsideMediumIndex: inst.outsideMediumIndex, areaLightTwoSided: inst.areaLightTwoSided, areaLightShapeType: inst.areaLightShapeType, areaLightImage: inst.areaLightImage, areaLightBlackbodyTemperature: inst.areaLightBlackbodyTemperature, areaLightBlackbodyScale: inst.areaLightBlackbodyScale))
                }
                prototypeCache[protoId] = cached
                let addedVerts = allVertices.count - vertsBefore
                let addedTex = textures.count - texsBefore
                let vertsMB = Double(addedVerts * MemoryLayout<Point3f>.stride * 4) / 1_048_576.0
                print("[Instance] Processed new prototype: \(cached.count) sub-instances, +\(addedVerts) verts (~\(String(format: "%.1f", vertsMB)) MB geometry), +\(addedTex) textures. Total verts now: \(allVertices.count)")
            }
        } else if let meshPrim = primitive as? MeshPrimitive {
            let mesh = meshPrim.mesh
            
            // Build PAS for this mesh directly
            guard let buildResult = asBuilder.buildPrimitiveAccelerationStructure(mesh: mesh) else { return }
            
            primitiveGeometryBuffers.append((vBuf: buildResult.vBuf, iBuf: buildResult.iBuf))
            
            let vOffset = UInt32(allVertices.count)
            let iOffset = UInt32(allIndices.count)
            
            allVertices.append(contentsOf: mesh.p)
            if let meshNormals = mesh.n {
                allNormals.append(contentsOf: meshNormals)
            } else {
                // Compute per-vertex normals from face geometry (area-weighted average)
                var nx = [Float](repeating: 0, count: mesh.p.count)
                var ny = [Float](repeating: 0, count: mesh.p.count)
                var nz = [Float](repeating: 0, count: mesh.p.count)
                let indices = mesh.vertexIndices
                for f in stride(from: 0, to: indices.count, by: 3) {
                    let i0 = indices[f], i1 = indices[f+1], i2 = indices[f+2]
                    let p0 = mesh.p[i0], p1 = mesh.p[i1], p2 = mesh.p[i2]
                    let ex = p1.x-p0.x, ey = p1.y-p0.y, ez = p1.z-p0.z
                    let fx = p2.x-p0.x, fy = p2.y-p0.y, fz = p2.z-p0.z
                    let cx = ey*fz - ez*fy, cy = ez*fx - ex*fz, cz = ex*fy - ey*fx
                    for idx in [i0, i1, i2] {
                        nx[idx] += cx; ny[idx] += cy; nz[idx] += cz
                    }
                }
                var computedNormals = [Normal3f]()
                computedNormals.reserveCapacity(mesh.p.count)
                for i in 0..<mesh.p.count {
                    let len = sqrt(nx[i]*nx[i] + ny[i]*ny[i] + nz[i]*nz[i])
                    if len > 0 {
                        computedNormals.append(Normal3f(nx[i]/len, ny[i]/len, nz[i]/len))
                    } else {
                        computedNormals.append(Normal3f(0, 1, 0))
                    }
                }
                allNormals.append(contentsOf: computedNormals)
            }
            allIndices.append(contentsOf: mesh.vertexIndices.map { UInt32($0) })
            
            if let meshUVs = mesh.uv {
                allUVs.append(contentsOf: meshUVs.map { simd_float2($0.u, $0.v) })
            } else {
                allUVs.append(contentsOf: [simd_float2](repeating: .zero, count: mesh.p.count))
            }
            
            var matIdx: Int32 = -1
            if let mat = meshPrim.material {
                var emissionOpt = simd_float3(0,0,0)
                if let e = meshPrim.areaLightEmission {
                    emissionOpt = e.toSIMD3()
                }
                matIdx = encodeGPUMaterialIndex(mat, emission: emissionOpt, gpuMaterials: &gpuMaterials, materialMap: &materialMap, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            }

            let insideMediumIndex = mediumNameToSlot[meshPrim.insideMedium] ?? -1
            let outsideMediumIndex = mediumNameToSlot[meshPrim.outsideMedium] ?? -1
            let finalTransform = instanceTransform * meshPrim.objectToWorld
            let areaLightImage = meshPrim.areaLightEmissionImage.flatMap { image in
                meshPrim.areaLightImageScale.map { AreaLightImagePayload(image: image, imageScale: $0) }
            }
            instances.append((accel: buildResult.accel, transform: finalTransform, vertexOffset: vOffset, indexOffset: iOffset, indexCount: UInt32(mesh.vertexIndices.count), materialIndex: matIdx, insideMediumIndex: insideMediumIndex, outsideMediumIndex: outsideMediumIndex, areaLightTwoSided: meshPrim.areaLightTwoSided, areaLightShapeType: 0, areaLightImage: areaLightImage, areaLightBlackbodyTemperature: meshPrim.areaLightBlackbodyTemperature, areaLightBlackbodyScale: meshPrim.areaLightBlackbodyScale))
        } else if let geo = primitive as? GeometricPrimitive {
            var matIdx: Int32 = -1
            if let mat = geo.material {
                var emissionOpt = simd_float3(0,0,0)
                if let diffArea = geo.areaLight as? DiffuseAreaLight {
                    emissionOpt = diffArea.Lemit.toSIMD3()
                }
                matIdx = encodeGPUMaterialIndex(mat, emission: emissionOpt, gpuMaterials: &gpuMaterials, materialMap: &materialMap, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            }
            
            let insideMediumIndex = mediumNameToSlot[geo.insideMedium] ?? -1
            let outsideMediumIndex = mediumNameToSlot[geo.outsideMedium] ?? -1
            
            let useAnalytic: Bool = {
                if geo.shape is Sphere { return !tessellateSpheres }
                if geo.shape is Cylinder { return !tessellateCylinders }
                if geo.shape is Disk { return !tessellateDisks }
                return false
            }()

            if useAnalytic {
                // Intercept Analytic Shapes - use Hardware Bounding Box Intersections
                guard let buildResult = asBuilder.buildAnalyticAccelerationStructure(bounds: geo.shape.bounds()) else { return }
                primitiveGeometryBuffers.append((vBuf: buildResult.boundsBuf, iBuf: buildResult.boundsBuf))
                
                var analyticType: Int32 = 0
                var shapeRadius: Float = 0
                var shapeZMin: Float = 0
                var shapeZMax: Float = 0
                var shapePhiMax: Float = 0
                var shapeReverseOrientation = false
                var shapeWorldToObj = matrix_identity_float4x4
                var shapeObjToWorld = matrix_identity_float4x4
                
                if let sphere = geo.shape as? Sphere {
                    analyticType = 0
                    shapeRadius = sphere.radius
                    shapeZMin = sphere.zMin
                    shapeZMax = sphere.zMax
                    shapePhiMax = sphere.phiMax
                    shapeReverseOrientation = sphere.reverseOrientation != sphere.transformSwapsHandedness
                    shapeWorldToObj = sphere.worldToObject.m.toSIMD4x4()
                    shapeObjToWorld = sphere.objectToWorld.m.toSIMD4x4()
                } else if let cylinder = geo.shape as? Cylinder {
                    analyticType = 1
                    shapeRadius = cylinder.radius
                    shapeZMin = cylinder.zMin
                    shapeZMax = cylinder.zMax
                    shapePhiMax = cylinder.phiMax
                    shapeReverseOrientation = cylinder.reverseOrientation != cylinder.transformSwapsHandedness
                    shapeWorldToObj = cylinder.worldToObject.m.toSIMD4x4()
                    shapeObjToWorld = cylinder.objectToWorld.m.toSIMD4x4()
                } else if let disk = geo.shape as? Disk {
                    analyticType = 2
                    shapeRadius = disk.radius
                    shapeZMin = disk.innerRadius
                    shapeZMax = disk.height
                    shapePhiMax = disk.phiMax
                    shapeReverseOrientation = disk.reverseOrientation != disk.transformSwapsHandedness
                    shapeWorldToObj = disk.worldToObject.m.toSIMD4x4()
                    shapeObjToWorld = disk.objectToWorld.m.toSIMD4x4()
                }
                
                // Add the shape metadata for the shader intersection
                let analyticIdx = UInt32(gpuAnalyticShapes.count)
                
                gpuAnalyticShapes.append(GPU_AnalyticShape(
                    radius: shapeRadius, zMin: shapeZMin, zMax: shapeZMax, phiMax: shapePhiMax,
                    objectToWorld: shapeObjToWorld.toSIMD4x3(),
                    worldToObject: shapeWorldToObj.toSIMD4x3(),
                    type: analyticType, reverseOrientation: shapeReverseOrientation
                ))
                
                // For analytic shapes, encode the analytic index into the Instance UserID mask.
                // We use vertexOffset to store this since it isn't a triangle mesh.
                let diffuseArea = geo.areaLight as? DiffuseAreaLight
                let twoSidedAreaLight = diffuseArea?.twoSided ?? false
                instances.append((accel: buildResult.accel, transform: instanceTransform, vertexOffset: 0x8000_0000 | analyticIdx, indexOffset: 0, indexCount: 0, materialIndex: matIdx, insideMediumIndex: insideMediumIndex, outsideMediumIndex: outsideMediumIndex, areaLightTwoSided: twoSidedAreaLight, areaLightShapeType: (geo.shape is Sphere && diffuseArea != nil) ? 1 : 0, areaLightImage: nil, areaLightBlackbodyTemperature: diffuseArea?.blackbodyTemperature ?? 0, areaLightBlackbodyScale: diffuseArea?.blackbodyScale ?? 0))
            } else {
                // Tessellate shape to TriangleMesh (analytic shapes when configured, plus Hyperboloid/Cone/etc.)
                let mesh = geo.shape.tesselate()
                
                guard let buildResult = asBuilder.buildPrimitiveAccelerationStructure(mesh: mesh) else { return }
                
                primitiveGeometryBuffers.append((vBuf: buildResult.vBuf, iBuf: buildResult.iBuf))
                
                let vOffset = UInt32(allVertices.count)
                let iOffset = UInt32(allIndices.count)
                
                allVertices.append(contentsOf: mesh.p)
                if let meshNormals = mesh.n {
                    allNormals.append(contentsOf: meshNormals)
                } else {
                    // Compute per-vertex normals from face geometry (area-weighted average)
                    var cnx = [Float](repeating: 0, count: mesh.p.count)
                    var cny = [Float](repeating: 0, count: mesh.p.count)
                    var cnz = [Float](repeating: 0, count: mesh.p.count)
                    let tIndices = mesh.vertexIndices
                    for f in stride(from: 0, to: tIndices.count, by: 3) {
                        let i0 = tIndices[f], i1 = tIndices[f+1], i2 = tIndices[f+2]
                        let p0 = mesh.p[i0], p1 = mesh.p[i1], p2 = mesh.p[i2]
                        let ex = p1.x-p0.x, ey = p1.y-p0.y, ez = p1.z-p0.z
                        let fx = p2.x-p0.x, fy = p2.y-p0.y, fz = p2.z-p0.z
                        let cx = ey*fz - ez*fy, cy = ez*fx - ex*fz, cz = ex*fy - ey*fx
                        for idx in [i0, i1, i2] {
                            cnx[idx] += cx; cny[idx] += cy; cnz[idx] += cz
                        }
                    }
                    var computedNormals = [Normal3f]()
                    computedNormals.reserveCapacity(mesh.p.count)
                    for i in 0..<mesh.p.count {
                        let len = sqrt(cnx[i]*cnx[i] + cny[i]*cny[i] + cnz[i]*cnz[i])
                        if len > 0 {
                            computedNormals.append(Normal3f(cnx[i]/len, cny[i]/len, cnz[i]/len))
                        } else {
                            computedNormals.append(Normal3f(0, 1, 0))
                        }
                    }
                    allNormals.append(contentsOf: computedNormals)
                }
                allIndices.append(contentsOf: mesh.vertexIndices.map { UInt32($0) })
                
                if let meshUVs = mesh.uv {
                    allUVs.append(contentsOf: meshUVs.map { simd_float2($0.u, $0.v) })
                } else {
                    allUVs.append(contentsOf: [simd_float2](repeating: .zero, count: mesh.p.count))
                }
                
                let diffuseArea = geo.areaLight as? DiffuseAreaLight
                let twoSidedAreaLight = diffuseArea?.twoSided ?? false
                let areaLightImage = diffuseArea.flatMap { areaLight in
                    areaLight.emissionImage.flatMap { image in
                        areaLight.imageScale.map { AreaLightImagePayload(image: image, imageScale: $0) }
                    }
                }
                instances.append((accel: buildResult.accel, transform: instanceTransform * geo.shape.objectToWorld, vertexOffset: vOffset, indexOffset: iOffset, indexCount: UInt32(mesh.vertexIndices.count), materialIndex: matIdx, insideMediumIndex: insideMediumIndex, outsideMediumIndex: outsideMediumIndex, areaLightTwoSided: twoSidedAreaLight, areaLightShapeType: (geo.shape is Sphere && diffuseArea != nil) ? 1 : 0, areaLightImage: areaLightImage, areaLightBlackbodyTemperature: diffuseArea?.blackbodyTemperature ?? 0, areaLightBlackbodyScale: diffuseArea?.blackbodyScale ?? 0))
            }
        }
    }

    private func buildFilterCDF(filter: Filter, N: Int)
        -> (marginal: [Float], conditional: [Float], config: GPU_FilterConfig) {
        let rx = filter.radius.x, ry = filter.radius.y
        var grid = [[Float]](repeating: [Float](repeating: 0, count: N), count: N)
        for j in 0..<N {
            for i in 0..<N {
                let px = rx * (2 * (Float(i) + 0.5) / Float(N) - 1)
                let py = ry * (2 * (Float(j) + 0.5) / Float(N) - 1)
                grid[j][i] = max(0, filter.evaluate(p: simd_float2(px, py)))
            }
        }
        var conditionalFlat = [Float]()
        var rowIntegrals = [Float]()
        for j in 0..<N {
            var cdf = [Float](repeating: 0, count: N + 1)
            for i in 0..<N { cdf[i + 1] = cdf[i] + grid[j][i] }
            rowIntegrals.append(cdf[N])
            let norm = cdf[N] > 0 ? 1.0 / cdf[N] : 1.0
            for k in 0...N { cdf[k] *= norm }
            conditionalFlat.append(contentsOf: cdf)
        }
        var marginal = [Float](repeating: 0, count: N + 1)
        for j in 0..<N { marginal[j + 1] = marginal[j] + rowIntegrals[j] }
        let normM = marginal[N] > 0 ? 1.0 / marginal[N] : 1.0
        for k in 0...N { marginal[k] *= normM }
        let config = GPU_FilterConfig(radiusX: rx, radiusY: ry, gridN: Int32(N))
        return (marginal, conditionalFlat, config)
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)? = nil) {
        render(scene: scene, progress: progress, shouldCancel: shouldCancel, buildOnly: false)
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)? = nil, buildOnly: Bool) {
        if shouldCancel?() == true { return }
        GlobalMetalTextureCache.shared.lockForRender()
        defer { GlobalMetalTextureCache.shared.unlockForRender() }
        // Clear trackers from previous render to prevent accumulation
        memoryTrackers.removeAll(keepingCapacity: true)
        memoryTrackers.append(DeallocationTracker("WavefrontIntegrator"))
        spectralConductorData.removeAll(keepingCapacity: true)
        spectralConductorBuffer = nil
        let res = film.fullResolution
        let nPixels = res.x * res.y
        let worldBounds = scene.worldBound()
        let worldDiag = worldBounds.pMax - worldBounds.pMin
        let sceneRadius = max(0.001, simd_length(worldDiag.toSIMD3()) * 0.5)
        let sortedMediaNames = scene.namedMedia.keys.sorted()
        var mediumNameToSlot: [String: Int32] = [:]
        var gpuMedia: [GPU_Medium] = []
        var densityTextures: [MTLTexture] = []
        var allMajorantData: [Float] = []  // Concatenated majorant grids for all grid media
        func packMediumSpectralData(sigmaA: Spectrumf, sigmaS: Spectrumf) -> simd_float2 {
            guard let aPairsRaw = sigmaA.spectralPairs, let sPairsRaw = sigmaS.spectralPairs else {
                return .zero
            }
            let aCount = aPairsRaw.count / 2
            let sCount = sPairsRaw.count / 2
            guard aCount > 0, sCount > 0 else { return .zero }

            var aPairs: [(w: Float, v: Float)] = []
            aPairs.reserveCapacity(aCount)
            for i in 0..<aCount {
                aPairs.append((w: aPairsRaw[i * 2], v: aPairsRaw[i * 2 + 1]))
            }
            aPairs.sort { $0.w < $1.w }

            var sPairs: [(w: Float, v: Float)] = []
            sPairs.reserveCapacity(sCount)
            for i in 0..<sCount {
                sPairs.append((w: sPairsRaw[i * 2], v: sPairsRaw[i * 2 + 1]))
            }
            sPairs.sort { $0.w < $1.w }

            func samplePiecewiseZero(_ pairs: [(w: Float, v: Float)], wavelength: Float) -> Float {
                guard let first = pairs.first, let last = pairs.last else { return 0 }
                if wavelength < first.w || wavelength > last.w { return 0 }
                if wavelength == first.w { return first.v }
                if wavelength == last.w { return last.v }
                return Spectrumf.interpolatePairs(pairs, wavelength: wavelength)
            }

            let offset = Int32(spectralConductorData.count)
            let lambdaMin = 360
            let lambdaMax = 830
            let denseCount = lambdaMax - lambdaMin + 1
            for lambdaNm in lambdaMin...lambdaMax {
                let lambda = Float(lambdaNm)
                let sigmaAValue = samplePiecewiseZero(aPairs, wavelength: lambda)
                let sigmaSValue = samplePiecewiseZero(sPairs, wavelength: lambda)
                spectralConductorData.append(lambda)
                spectralConductorData.append(sigmaAValue)
                spectralConductorData.append(sigmaSValue)
            }
            return simd_float2(
                Float(bitPattern: UInt32(bitPattern: offset)),
                Float(bitPattern: UInt32(bitPattern: Int32(denseCount)))
            )
        }
        gpuMedia.reserveCapacity(sortedMediaNames.count)
        for (slot, name) in sortedMediaNames.enumerated() {
            guard let medium = scene.namedMedia[name] else { continue }
            mediumNameToSlot[name] = Int32(slot)
            if let hm = medium as? HomogeneousMedium {
                var m = GPU_Medium()
                m.sigma_a = hm.sigma_a.toSIMD3()
                m.sigma_s = hm.sigma_s.toSIMD3()
                m.g = hm.g
                m.type = 0
                m.densityTexIndex = -1
                m.le = hm.le.toSIMD3()
                m.leScale = hm.leScale
                m.pad3 = packMediumSpectralData(sigmaA: hm.sigma_a, sigmaS: hm.sigma_s)
                m.maxDensity = 0
                m.scale = 1.0
                m.worldToMedium = matrix_identity_float4x4
                gpuMedia.append(m)
            } else if let gm = medium as? GridMedium {
                let texDesc = MTLTextureDescriptor()
                texDesc.textureType = .type3D
                texDesc.pixelFormat = .r32Float
                texDesc.width = gm.nx
                texDesc.height = gm.ny
                texDesc.depth = gm.nz
                texDesc.usage = [.shaderRead]
                texDesc.storageMode = .shared
                guard let tex = context.device.makeTexture(descriptor: texDesc) else {
                    print("Failed to create 3D density texture for medium '\(name)'")
                    gpuMedia.append(GPU_Medium())
                    continue
                }
                let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0),
                                       size: MTLSize(width: gm.nx, height: gm.ny, depth: gm.nz))
                gm.densityGrid.withUnsafeBufferPointer { ptr in
                    tex.replace(region: region, mipmapLevel: 0, slice: 0,
                                withBytes: ptr.baseAddress!,
                                bytesPerRow: gm.nx * MemoryLayout<Float>.stride,
                                bytesPerImage: gm.nx * gm.ny * MemoryLayout<Float>.stride)
                }
                let texIndex = Int32(densityTextures.count)
                densityTextures.append(tex)
                MemoryTracker.shared.track("MTLTexture.density3D", bytes: gm.nx * gm.ny * gm.nz * MemoryLayout<Float>.stride)
                var leTexIndex: Int32 = -1
                func makeGridFloatTexture(_ values: [Float], label: String) -> MTLTexture? {
                    guard let leTex = context.device.makeTexture(descriptor: texDesc) else {
                        print("Failed to create 3D \(label) texture for medium '\(name)'")
                        return nil
                    }
                    values.withUnsafeBufferPointer { ptr in
                        leTex.replace(region: region, mipmapLevel: 0, slice: 0,
                                      withBytes: ptr.baseAddress!,
                                      bytesPerRow: gm.nx * MemoryLayout<Float>.stride,
                                      bytesPerImage: gm.nx * gm.ny * MemoryLayout<Float>.stride)
                    }
                    MemoryTracker.shared.track("MTLTexture.grid.\(label)3D", bytes: values.count * MemoryLayout<Float>.stride)
                    return leTex
                }
                if !gm.leScaleGrid.isEmpty {
                    guard let leTex = makeGridFloatTexture(gm.leScaleGrid, label: "LeScale") else {
                        gpuMedia.append(GPU_Medium())
                        continue
                    }
                    leTexIndex = Int32(densityTextures.count)
                    densityTextures.append(leTex)
                }
                var temperatureTexIndex: Int32 = -1
                if !gm.temperatureGrid.isEmpty {
                    guard let tempTex = makeGridFloatTexture(gm.temperatureGrid, label: "temperature") else {
                        gpuMedia.append(GPU_Medium())
                        continue
                    }
                    temperatureTexIndex = Int32(densityTextures.count)
                    densityTextures.append(tempTex)
                }

                var m = GPU_Medium()
                m.sigma_a = gm.sigma_a.toSIMD3()
                m.sigma_s = gm.sigma_s.toSIMD3()
                m.pad3 = packMediumSpectralData(sigmaA: gm.sigma_a, sigmaS: gm.sigma_s)
                m.le = gm.le.toSIMD3()
                m.leScale = gm.leScale
                m.leTexIndex = leTexIndex
                m.temperatureTexIndex = temperatureTexIndex
                m.temperatureScale = gm.temperatureScale
                m.temperatureOffset = gm.temperatureOffset
                m.g = gm.g
                m.type = 1
                m.densityTexIndex = texIndex
                m.maxDensity = gm.maxDensity
                m.scale = gm.scale
                m.worldToMedium = gm.worldToMedium
                // Majorant grid
                let byteOffset = allMajorantData.count * MemoryLayout<Float>.stride
                m.majorantGridBufferOffset = Int32(byteOffset)
                m.majorantRes = simd_int3(Int32(gm.majorantRes.0), Int32(gm.majorantRes.1), Int32(gm.majorantRes.2))
                allMajorantData.append(contentsOf: gm.majorantGrid)
                gpuMedia.append(m)
                print("[GridMedium] '\(name)': \(gm.nx)x\(gm.ny)x\(gm.nz), majorant grid \(gm.majorantRes.0)x\(gm.majorantRes.1)x\(gm.majorantRes.2), homogeneousMajorant=\(gm.usesHomogeneousMajorant)")
                print("  sigma_a=\(m.sigma_a), sigma_s=\(m.sigma_s), g=\(m.g)")
                print("  maxDensity=\(gm.maxDensity), scale=\(gm.scale), texIndex=\(texIndex)")
                print("  worldToMedium col0=\(m.worldToMedium.columns.0)")
                print("  worldToMedium col1=\(m.worldToMedium.columns.1)")
                print("  worldToMedium col2=\(m.worldToMedium.columns.2)")
                print("  worldToMedium col3=\(m.worldToMedium.columns.3)")
                print("  GPU_Medium type=\(m.type), densityTexIdx=\(m.densityTexIndex)")
                print("  MemoryLayout<GPU_Medium>.size=\(MemoryLayout<GPU_Medium>.size), stride=\(MemoryLayout<GPU_Medium>.stride)")
            } else if let rgm = medium as? RGBGridMedium {
                func makeRGBGridTexture(_ values: [Spectrumf], label: String) -> MTLTexture? {
                    let texDesc = MTLTextureDescriptor()
                    texDesc.textureType = .type3D
                    texDesc.pixelFormat = .rgba32Float
                    texDesc.width = rgm.nx
                    texDesc.height = rgm.ny
                    texDesc.depth = rgm.nz
                    texDesc.usage = [.shaderRead]
                    texDesc.storageMode = .shared
                    guard let tex = context.device.makeTexture(descriptor: texDesc) else {
                        print("Failed to create 3D \(label) texture for rgbgrid medium '\(name)'")
                        return nil
                    }
                    let packed = values.map { s -> simd_float4 in
                        let v = s.toSIMD3()
                        return simd_float4(v.x, v.y, v.z, 0)
                    }
                    let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0),
                                           size: MTLSize(width: rgm.nx, height: rgm.ny, depth: rgm.nz))
                    packed.withUnsafeBufferPointer { ptr in
                        tex.replace(region: region, mipmapLevel: 0, slice: 0,
                                    withBytes: ptr.baseAddress!,
                                    bytesPerRow: rgm.nx * MemoryLayout<simd_float4>.stride,
                                    bytesPerImage: rgm.nx * rgm.ny * MemoryLayout<simd_float4>.stride)
                    }
                    MemoryTracker.shared.track("MTLTexture.rgbgrid.\(label)", bytes: packed.count * MemoryLayout<simd_float4>.stride)
                    return tex
                }

                guard let sigmaATex = makeRGBGridTexture(rgm.sigmaAGrid, label: "sigmaA"),
                      let sigmaSTex = makeRGBGridTexture(rgm.sigmaSGrid, label: "sigmaS") else {
                    gpuMedia.append(GPU_Medium())
                    continue
                }
                let sigmaATexIndex = Int32(densityTextures.count)
                densityTextures.append(sigmaATex)
                let sigmaSTexIndex = Int32(densityTextures.count)
                densityTextures.append(sigmaSTex)
                var leTexIndex: Int32 = -1
                if !rgm.leGrid.isEmpty, rgm.leScale > 0, let leTex = makeRGBGridTexture(rgm.leGrid, label: "Le") {
                    leTexIndex = Int32(densityTextures.count)
                    densityTextures.append(leTex)
                }

                var m = GPU_Medium()
                m.sigma_a = .zero
                m.sigma_s = .zero
                m.g = rgm.g
                m.type = 2
                m.densityTexIndex = sigmaATexIndex
                m.pad2 = sigmaSTexIndex
                m.leTexIndex = leTexIndex
                m.leScale = rgm.leScale
                m.maxDensity = rgm.maxSigmaT
                m.scale = rgm.scale
                m.worldToMedium = rgm.worldToMedium
                let byteOffset = allMajorantData.count * MemoryLayout<Float>.stride
                m.majorantGridBufferOffset = Int32(byteOffset)
                m.majorantRes = simd_int3(Int32(rgm.majorantRes.0), Int32(rgm.majorantRes.1), Int32(rgm.majorantRes.2))
                allMajorantData.append(contentsOf: rgm.majorantGrid)
                gpuMedia.append(m)
                print("[RGBGridMedium] '\(name)': \(rgm.nx)x\(rgm.ny)x\(rgm.nz), majorant grid \(rgm.majorantRes.0)x\(rgm.majorantRes.1)x\(rgm.majorantRes.2)")
                print("  maxSigmaT=\(rgm.maxSigmaT), scale=\(rgm.scale), sigmaAtex=\(sigmaATexIndex), sigmaStex=\(sigmaSTexIndex), LeTex=\(leTexIndex), LeScale=\(rgm.leScale)")
            }
        }
        // Create a dummy 1x1x1 3D texture for unused density texture slots
        let dummyTexDesc = MTLTextureDescriptor()
        dummyTexDesc.textureType = .type3D
        dummyTexDesc.pixelFormat = .r32Float
        dummyTexDesc.width = 1; dummyTexDesc.height = 1; dummyTexDesc.depth = 1
        dummyTexDesc.usage = [.shaderRead]
        dummyTexDesc.storageMode = .shared
        let dummyDensityTexture = context.device.makeTexture(descriptor: dummyTexDesc)!
        var zero: Float = 0
        dummyDensityTexture.replace(region: MTLRegion(origin: MTLOrigin(), size: MTLSize(width: 1, height: 1, depth: 1)),
                                     mipmapLevel: 0, slice: 0, withBytes: &zero,
                                     bytesPerRow: MemoryLayout<Float>.stride, bytesPerImage: MemoryLayout<Float>.stride)
        self.densityTextures3D = densityTextures
        self.dummyDensityTexture3D = dummyDensityTexture
        if densityTextures.count > 8 {
            print("[WARNING] Scene needs \(densityTextures.count) 3D medium textures, but GPU medium kernels currently bind 8 slots. Medium grids at index 8+ will sample as black until the renderer moves them to argument-buffer binding.")
        }

        var mediumSlotCount = UInt32(gpuMedia.count)
        self.initialCameraMediumIndex = -1
        var initialCameraMediumIndex: Int32 = -1
        if !camera.mediumName.isEmpty {
            initialCameraMediumIndex = mediumNameToSlot[camera.mediumName] ?? -1
            self.initialCameraMediumIndex = initialCameraMediumIndex
        }
        
        // 1. Build Acceleration Structure if needed
        if ias == nil {
            if shouldCancel?() == true { return }
            var allVertices: [Point3f] = []
            var allNormals: [Normal3f] = []
            var allIndices: [UInt32] = []
            var allUVs: [simd_float2] = []
            var gpuMaterials: [GPU_Material] = []
            var materialMap: [MaterialCacheKey: Int32] = [:]
            var gatheredInstances: [PrimitiveInstanceEntry] = []
            var gatheredTextures: [MTLTexture] = []
            var textureMap: [String: Int32] = [:]
            let textureLoader = MTKTextureLoader(device: context.device)
            let maxTexStr = Self.maxTextureSize > 0 ? "\(Self.maxTextureSize)px" : "unlimited"
            print("[Texture] Optimization: max size=\(maxTexStr)")

            var estimatedMaterialTextureKeys = Set<String>()
            var visitedTextureMaterials = Set<ObjectIdentifier>()
            collectSceneImageTextureKeys(scene.aggregate, visitedMaterials: &visitedTextureMaterials, into: &estimatedMaterialTextureKeys)
            prioritizeBaseTextures = estimatedMaterialTextureKeys.count > Self.maxMaterialTextureSlots
            if prioritizeBaseTextures {
                print("[Texture] Scene references \(estimatedMaterialTextureKeys.count) unique material image textures; prioritizing base/alpha textures over bump/normal maps for the \(Self.maxMaterialTextureSlots)-slot GPU table.")
            }

            var prototypeCache: [ObjectIdentifier: [PrototypeInstanceEntry]] = [:]
            gpuAnalyticShapes.removeAll(keepingCapacity: true)
            collectPrimitives(primitive: scene.aggregate, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &gatheredTextures, textureMap: &textureMap, textureLoader: textureLoader, instances: &gatheredInstances, prototypeCache: &prototypeCache)
            
            let vMB = Double(allVertices.count * MemoryLayout<Point3f>.stride) / 1_048_576.0
            let nMB = Double(allNormals.count * MemoryLayout<Normal3f>.stride) / 1_048_576.0
            let iMB = Double(allIndices.count * MemoryLayout<UInt32>.stride) / 1_048_576.0
            let uvMB = Double(allUVs.count * MemoryLayout<simd_float2>.stride) / 1_048_576.0
            // Debug: print materials with non-zero emission

            print("\n[Memory Tracker] Primitive Collection Complete.")
            print("[Memory Tracker] Vertices: \(allVertices.count) (\(String(format: "%.2f", vMB)) MB)")
            print("[Memory Tracker] Normals : \(allNormals.count) (\(String(format: "%.2f", nMB)) MB)")
            print("[Memory Tracker] Indices : \(allIndices.count) (\(String(format: "%.2f", iMB)) MB)")
            print("[Memory Tracker] UVs     : \(allUVs.count) (\(String(format: "%.2f", uvMB)) MB)")
            print("[Memory Tracker] Instances: \(gatheredInstances.count)")
            
            if gatheredInstances.isEmpty { return }
            if gatheredTextures.count > 127 {
                print("[WARNING] Scene has \(gatheredTextures.count) textures but Metal supports max 127 material texture slots. Textures at index 127+ will be unavailable — affected materials will sample fallback data.")
            }
            self.textures = gatheredTextures

            // Free CPU-side MIPMap texture cache — GPU textures have the data now
            clearMIPMapCache()

            // Create global geometry buffers (use minimum 1-element placeholder when empty
            // so makeBuffer doesn't return nil — needed for analytic-shape-only scenes)
            print("[Memory Tracker] Allocating Metal Geometry Buffers...")
            if allVertices.isEmpty {
                var dummyVtx = Point3f(0, 0, 0)
                self.vertexBuffer = context.device.makeBuffer(bytes: &dummyVtx, length: MemoryLayout<Point3f>.stride, options: .storageModeShared)
            } else {
                let vbSize = allVertices.count * MemoryLayout<Point3f>.stride
                self.vertexBuffer = context.device.makeBuffer(bytes: allVertices, length: vbSize, options: .storageModeShared)
                MemoryTracker.shared.track("MTLBuffer.vertices", bytes: vbSize)
            }
            if allNormals.isEmpty {
                var dummyN = Normal3f(0, 1, 0)
                self.normalBuffer = context.device.makeBuffer(bytes: &dummyN, length: MemoryLayout<Normal3f>.stride, options: .storageModeShared)
            } else {
                let nbSize = allNormals.count * MemoryLayout<Normal3f>.stride
                self.normalBuffer = context.device.makeBuffer(bytes: allNormals, length: nbSize, options: .storageModeShared)
                MemoryTracker.shared.track("MTLBuffer.normals", bytes: nbSize)
            }
            if allIndices.isEmpty {
                var dummyIdx: UInt32 = 0
                self.indexBuffer = context.device.makeBuffer(bytes: &dummyIdx, length: MemoryLayout<UInt32>.stride, options: .storageModeShared)
            } else {
                let ibSize = allIndices.count * MemoryLayout<UInt32>.stride
                self.indexBuffer = context.device.makeBuffer(bytes: allIndices, length: ibSize, options: .storageModeShared)
                MemoryTracker.shared.track("MTLBuffer.indices", bytes: ibSize)
            }
            if allUVs.isEmpty {
                var dummyUV = simd_float2(0, 0)
                self.uvBuffer = context.device.makeBuffer(bytes: &dummyUV, length: MemoryLayout<simd_float2>.stride, options: .storageModeShared)
            } else {
                let uvSize = allUVs.count * MemoryLayout<simd_float2>.stride
                self.uvBuffer = context.device.makeBuffer(bytes: allUVs, length: uvSize, options: .storageModeShared)
                MemoryTracker.shared.track("MTLBuffer.uvs", bytes: uvSize)
            }

            // Keep CPU-side normals and UVs until emissive triangle setup so
            // area-light normals and textured radiance can match pbrt's shape sampling.

            // Create material buffer
            if gpuMaterials.isEmpty {
                gpuMaterials.append(GPU_Material(albedo: simd_float3(0.5, 0.5, 0.5), type: 0))
            }
            let matSize = gpuMaterials.count * MemoryLayout<GPU_Material>.stride
            self.materialBuffer = context.device.makeBuffer(bytes: gpuMaterials, length: matSize, options: .storageModeShared)
            MemoryTracker.shared.track("MTLBuffer.materials", bytes: matSize)

            // Create spectral conductor data buffer for accurate per-wavelength Fresnel
            if !spectralConductorData.isEmpty {
                let spectralSize = spectralConductorData.count * MemoryLayout<Float>.stride
                self.spectralConductorBuffer = context.device.makeBuffer(bytes: spectralConductorData, length: spectralSize, options: .storageModeShared)
                print("[GPU] Spectral conductor buffer: \(spectralConductorData.count / 3) wavelength samples, \(spectralSize) bytes")
            }

            // Pack measured BRDF data for GPU
            packMeasuredBRDFBuffer()

            // Create instance data buffer
            let gpuInstanceData = gatheredInstances.map { inst -> GPU_InstanceData in
                let objectToWorld = inst.transform.m.toSIMD4x4().toSIMD4x3()
                let worldToObject = inst.transform.inverse().m.toSIMD4x4().toSIMD4x3()
                return GPU_InstanceData(vertexOffset: inst.vertexOffset, indexOffset: inst.indexOffset, materialIndex: inst.materialIndex, insideMediumIndex: inst.insideMediumIndex, outsideMediumIndex: inst.outsideMediumIndex, objectToWorld: objectToWorld, worldToObject: worldToObject)
            }
            let instSize = gpuInstanceData.count * MemoryLayout<GPU_InstanceData>.stride
            self.instanceDataBuffer = context.device.makeBuffer(bytes: gpuInstanceData, length: instSize, options: .storageModeShared)
            MemoryTracker.shared.track("MTLBuffer.instances", bytes: instSize)

            // Create analytic shape buffer
            if !gpuAnalyticShapes.isEmpty {
                self.analyticShapeBuffer = context.device.makeBuffer(bytes: gpuAnalyticShapes, length: gpuAnalyticShapes.count * MemoryLayout<GPU_AnalyticShape>.stride, options: .storageModeShared)
                self.gpuAnalyticShapeCount = UInt32(gpuAnalyticShapes.count)
            } else {
                // Empty placeholder so shader argument validation passes
                self.analyticShapeBuffer = context.device.makeBuffer(length: MemoryLayout<GPU_AnalyticShape>.stride, options: .storageModeShared)
                self.gpuAnalyticShapeCount = 0
            }
            
            // Build emissive triangle sampling buffer from actual transformed geometry.
            var emissiveTriangleEmitterSlot: [Int32] = []
            var emissiveEmitterTotalArea: [Float] = []
            var emissiveEmitterTotalPower: [simd_float3] = []
            var emissiveEmitterCentroidWeighted: [simd_float3] = []
            var emissiveEmitterAvgNormal: [simd_float3] = []
            var emissiveEmitterShapeType: [Float] = []
            var emissiveEmitterBlackbodyTemperature: [Float] = []
            var emissiveEmitterBlackbodyScale: [Float] = []
            var emissiveEmitterRangeStart: [Int32] = []
            var emissiveEmitterRangeEnd: [Int32] = []
            var emissiveEmitterBoundsMin: [simd_float3] = []
            var emissiveEmitterBoundsMax: [simd_float3] = []
            var gpuEmissiveTriangles: [GPU_EmissiveTriangle] = []
            gpuEmissiveTriangles.reserveCapacity(1024)
            var emissivePrimitiveToLightIndex = [Int32](repeating: -1, count: allIndices.count / 3)
            var emitterSlotForInstance = [Int32](repeating: -1, count: gatheredInstances.count)
            for (instIndex, inst) in gatheredInstances.enumerated() {
                let matIdx = Int(inst.materialIndex)
                if matIdx < 0 || matIdx >= gpuMaterials.count { continue }
                let baseEmission = gpuMaterials[matIdx].emission
                if length(baseEmission) <= 0 { continue }
                // type 8 (coatedConductor) reuses emission.xy for conductor roughness — skip
                if gpuMaterials[matIdx].type == 8 { continue }

                // Skip analytic shapes for emissive triangle sampling
                if (inst.vertexOffset & 0x8000_0000) != 0 { continue }
                // PBRT keeps analytic diffuse area lights as one Light. When a
                // sphere area light has been tessellated for intersection, don't
                // also register its triangles as a second light sampler entry.
                if inst.areaLightShapeType == 1 { continue }

                let start = Int(inst.indexOffset)
                let end = start + Int(inst.indexCount)
                if end <= start { continue }

                let vOffset = Int(inst.vertexOffset)
                var triBase = start
                while triBase + 2 < end {
                    let globalPrim = triBase / 3
                    let i0 = Int(allIndices[triBase + 0])
                    let i1 = Int(allIndices[triBase + 1])
                    let i2 = Int(allIndices[triBase + 2])

                    let p0 = inst.transform.apply(allVertices[vOffset + i0]).toSIMD3()
                    let p1 = inst.transform.apply(allVertices[vOffset + i1]).toSIMD3()
                    let p2 = inst.transform.apply(allVertices[vOffset + i2]).toSIMD3()

                    let e1 = p1 - p0
                    let e2 = p2 - p0
                    let faceCross = cross(e1, e2)
                    let area = 0.5 * length(faceCross)
                    if area > 1e-8 {
                        var lightNormal = normalize(faceCross)
                        if allNormals.indices.contains(vOffset + i0),
                           allNormals.indices.contains(vOffset + i1),
                           allNormals.indices.contains(vOffset + i2) {
                            let n0 = allNormals[vOffset + i0]
                            let n1 = allNormals[vOffset + i1]
                            let n2 = allNormals[vOffset + i2]
                            let nObj = Normal3f((n0.x + n1.x + n2.x) / 3.0,
                                                (n0.y + n1.y + n2.y) / 3.0,
                                                (n0.z + n1.z + n2.z) / 3.0)
                            let nWorld = inst.transform.apply(nObj).normalized()
                            let ns = nWorld.toVector().toSIMD3()
                            if length(ns) > 1e-8 && dot(lightNormal, ns) < 0 {
                                lightNormal = -lightNormal
                            }
                        } else if inst.transform.swapsHandedness {
                            // PBRT keeps transformed vertex order stable and applies
                            // handedness to the geometric normal used by Shape::Sample.
                            lightNormal = -lightNormal
                        }
                        var emission = baseEmission
                        if let payload = inst.areaLightImage {
                            let uv0 = allUVs.indices.contains(vOffset + i0) ? allUVs[vOffset + i0] : simd_float2.zero
                            let uv1 = allUVs.indices.contains(vOffset + i1) ? allUVs[vOffset + i1] : simd_float2.zero
                            let uv2 = allUVs.indices.contains(vOffset + i2) ? allUVs[vOffset + i2] : simd_float2.zero
                            let uvC = (uv0 + uv1 + uv2) * (1.0 / 3.0)
                            let s0 = payload.image.sample(uv: (uv0.x, uv0.y)).toSIMD3()
                            let s1 = payload.image.sample(uv: (uv1.x, uv1.y)).toSIMD3()
                            let s2 = payload.image.sample(uv: (uv2.x, uv2.y)).toSIMD3()
                            let sc = payload.image.sample(uv: (uvC.x, uvC.y)).toSIMD3()
                            emission = ((s0 + s1 + s2 + sc) * 0.25) * payload.imageScale.toSIMD3()
                        }
                        var slot = emitterSlotForInstance[instIndex]
                        if slot < 0 {
                            slot = Int32(emissiveEmitterTotalArea.count)
                            emitterSlotForInstance[instIndex] = slot
                            emissiveEmitterTotalArea.append(0)
                            emissiveEmitterTotalPower.append(simd_float3.zero)
                            emissiveEmitterCentroidWeighted.append(simd_float3.zero)
                            emissiveEmitterAvgNormal.append(simd_float3.zero)
                            emissiveEmitterShapeType.append(inst.areaLightShapeType)
                            emissiveEmitterBlackbodyTemperature.append(inst.areaLightBlackbodyTemperature)
                            emissiveEmitterBlackbodyScale.append(inst.areaLightBlackbodyScale)
                            emissiveEmitterRangeStart.append(-1)
                            emissiveEmitterRangeEnd.append(-1)
                            emissiveEmitterBoundsMin.append(simd_float3(Float.greatestFiniteMagnitude,
                                                                         Float.greatestFiniteMagnitude,
                                                                         Float.greatestFiniteMagnitude))
                            emissiveEmitterBoundsMax.append(simd_float3(-Float.greatestFiniteMagnitude,
                                                                         -Float.greatestFiniteMagnitude,
                                                                         -Float.greatestFiniteMagnitude))
                        }
                        let emissiveIndex = Int32(gpuEmissiveTriangles.count)
                        let twoSidedFlag: Float = inst.areaLightTwoSided ? 1.0 : 0.0
                        gpuEmissiveTriangles.append(GPU_EmissiveTriangle(p0: p0, p1: p1, p2: p2, normal: lightNormal, emission: emission, area: area, twoSidedFlag: twoSidedFlag, emitterSlot: Float(slot), outsideMediumIndex: inst.outsideMediumIndex, blackbodyTemperature: inst.areaLightBlackbodyTemperature, blackbodyScale: inst.areaLightBlackbodyScale))
                        emissiveTriangleEmitterSlot.append(slot)
                        let slotIndex = Int(slot)
                        if emissiveEmitterRangeStart[slotIndex] < 0 {
                            emissiveEmitterRangeStart[slotIndex] = emissiveIndex
                        }
                        emissiveEmitterRangeEnd[slotIndex] = emissiveIndex + 1
                        emissiveEmitterTotalArea[slotIndex] += area
                        emissiveEmitterTotalPower[slotIndex] += emission * area
                        emissiveEmitterCentroidWeighted[slotIndex] += ((p0 + p1 + p2) * (1.0 / 3.0)) * area
                        emissiveEmitterAvgNormal[slotIndex] += lightNormal * area
                        emissiveEmitterBoundsMin[slotIndex] = min(emissiveEmitterBoundsMin[slotIndex], min(p0, min(p1, p2)))
                        emissiveEmitterBoundsMax[slotIndex] = max(emissiveEmitterBoundsMax[slotIndex], max(p0, max(p1, p2)))
                        if globalPrim >= 0 && globalPrim < emissivePrimitiveToLightIndex.count {
                            emissivePrimitiveToLightIndex[globalPrim] = emissiveIndex
                        }
                    }
                    triBase += 3
                }
            }
            self.emissivePrimitiveCount = UInt32(emissivePrimitiveToLightIndex.count)

            // Free CPU-side vertices, normals, indices, and UVs — no longer needed after emissive triangle building
            let verticesMB = Double(allVertices.count * MemoryLayout<Point3f>.stride) / (1024 * 1024)
            let normalsMB = Double(allNormals.count * MemoryLayout<Normal3f>.stride) / (1024 * 1024)
            let indicesMB = Double(allIndices.count * MemoryLayout<UInt32>.stride) / (1024 * 1024)
            let retainedUVsMB = Double(allUVs.count * MemoryLayout<simd_float2>.stride) / (1024 * 1024)
            allVertices = []
            allNormals = []
            allIndices = []
            allUVs = []
            print("[Memory] Freed CPU vertices (\(String(format: "%.1f", verticesMB)) MB), normals (\(String(format: "%.1f", normalsMB)) MB), indices (\(String(format: "%.1f", indicesMB)) MB), and UVs (\(String(format: "%.1f", retainedUVsMB)) MB)")

            var emissiveEmitterCosThetaO = [Float](repeating: 1.0, count: emissiveEmitterTotalArea.count)
            for i in gpuEmissiveTriangles.indices {
                let slot = Int(gpuEmissiveTriangles[i].emitterSlot)
                if slot >= 0 {
                    let avgN = emissiveEmitterAvgNormal[slot]
                    let lenAvg = length(avgN)
                    let avgNormal = lenAvg > 1e-8 ? avgN / lenAvg : simd_float3(0, 1, 0)
                    
                    let e1 = gpuEmissiveTriangles[i].p1 - gpuEmissiveTriangles[i].p0
                    let e2 = gpuEmissiveTriangles[i].p2 - gpuEmissiveTriangles[i].p0
                    var n = cross(e1, e2)
                    let len = length(n)
                    if len > 1e-8 { n /= len } else { n = simd_float3(0, 1, 0) }
                    
                    let cosDiff = dot(n, avgNormal)
                    if cosDiff < emissiveEmitterCosThetaO[slot] {
                        emissiveEmitterCosThetaO[slot] = cosDiff
                    }
                }
            }
            
            if gpuEmissiveTriangles.isEmpty {
                let dummyTri = GPU_EmissiveTriangle(
                    p0: simd_float3.zero,
                    p1: simd_float3(1, 0, 0),
                    p2: simd_float3(0, 1, 0),
                    normal: simd_float3(0, 0, 1),
                    emission: simd_float3.zero,
                    area: 0
                )
                self.emissiveTriangleBuffer = context.device.makeBuffer(bytes: [dummyTri], length: MemoryLayout<GPU_EmissiveTriangle>.stride, options: .storageModeShared)
                self.emissiveTriangleCount = 0
                var dummyCDF: Float = 1.0
                self.emissiveTriangleCDFBuffer = context.device.makeBuffer(bytes: &dummyCDF, length: MemoryLayout<Float>.stride, options: .storageModeShared)
                var dummyMap: Int32 = -1
                self.emissivePrimitiveToLightIndexBuffer = context.device.makeBuffer(bytes: &dummyMap, length: MemoryLayout<Int32>.stride, options: .storageModeShared)
                self.emissiveTriangleToAreaLightIndexBuffer = context.device.makeBuffer(bytes: &dummyMap, length: MemoryLayout<Int32>.stride, options: .storageModeShared)
            } else {
                let emTriSize = gpuEmissiveTriangles.count * MemoryLayout<GPU_EmissiveTriangle>.stride
                self.emissiveTriangleBuffer = context.device.makeBuffer(bytes: gpuEmissiveTriangles, length: emTriSize, options: .storageModeShared)
                self.emissiveTriangleCount = UInt32(gpuEmissiveTriangles.count)
                MemoryTracker.shared.track("MTLBuffer.emissiveTris", bytes: emTriSize)
                
                // Power CDF for emissive triangle importance sampling.
                var cdf = [Float]()
                cdf.reserveCapacity(gpuEmissiveTriangles.count)
                var cumulative: Float = 0
                for tri in gpuEmissiveTriangles {
                    let avgEmission = max(0, (tri.emission.x + tri.emission.y + tri.emission.z) / 3.0)
                    let sideFactor: Float = tri.twoSidedFlag > 0.5 ? 2.0 : 1.0
                    let power = sideFactor * max(0, tri.area) * avgEmission
                    cumulative += max(1e-8, power)
                    cdf.append(cumulative)
                }
                if cumulative > 0 {
                    let inv = 1.0 / cumulative
                    for i in cdf.indices { cdf[i] *= inv }
                }
                self.emissiveTriangleCDFBuffer = context.device.makeBuffer(bytes: cdf, length: cdf.count * MemoryLayout<Float>.stride, options: .storageModeShared)
                self.emissivePrimitiveToLightIndexBuffer = context.device.makeBuffer(bytes: emissivePrimitiveToLightIndex, length: emissivePrimitiveToLightIndex.count * MemoryLayout<Int32>.stride, options: .storageModeShared)
            }
            
            self.primitiveAccelerationStructures = gatheredInstances.map { $0.accel }
            if let buildResult = asBuilder.buildInstanceAccelerationStructure(instances: gatheredInstances.map { inst in
                let matIdx = Int(inst.materialIndex)
                let isLight = matIdx >= 0 && matIdx < gpuMaterials.count && length(gpuMaterials[matIdx].emission) > 0.0 && gpuMaterials[matIdx].type != 8
                let isTransparent = matIdx >= 0 && matIdx < gpuMaterials.count && (gpuMaterials[matIdx].type == 2 || gpuMaterials[matIdx].type == 5) // glass or thinDielectric
                let mask: UInt32 = isLight ? 0x01 : (isTransparent ? 0x02 : 0xFF)
                return (inst.accel, inst.transform, mask)
            }) {
                print("[Memory Tracker] Captured top-level instance acceleration structure and buffer")
                ias = buildResult.ias
                self.iasDescriptorBuffer = buildResult.instanceBuffer
                self.memoryTrackers.append(DeallocationTracker("IASDescriptorBuffer"))
            }
            
            // Build Light Buffer
            var gpuLights = scene.lights.compactMap { light -> GPU_Light? in
                if let pt = light as? PointLight {
                    print("[GPU_Light] Point: color=\(pt.i.toSIMD3()), pos=\(pt.pLight.toSIMD3())")
                    return GPU_Light(color: pt.i.toSIMD3(), position: pt.pLight.toSIMD3(), direction: simd_float3(0,0,0), type: 0,
                                     portalV0: simd_float3(pt.blackbodyTemperature, pt.blackbodyScale, 0))
                } else if let dist = light as? DistantLight {
                    return GPU_Light(color: dist.l.toSIMD3(), position: simd_float3(0,0,0), direction: dist.wLight.toSIMD3(), type: 1, coneAngles: simd_float2(sceneRadius, 0), phi: sceneRadius,
                                     portalV0: simd_float3(dist.blackbodyTemperature, dist.blackbodyScale, 0))
                } else if let envLight = light as? EnvironmentLight {
                    if let imageLight = envLight as? ImageInfiniteLight {
                        if self.environmentMap != nil {
                            // Reuse GPU texture from previous render (CPU pixels already freed)
                            print("[WavefrontIntegrator] Reusing cached HDR Environment Map texture.")
                        } else {
                            let res = imageLight.resolution
                            let pixelCount = Int(res.x) * Int(res.y)
                            let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(res.x), height: Int(res.y), mipmapped: false)
                            texDesc.usage = [.shaderRead]
                            texDesc.storageMode = .managed

                            if imageLight.imagePixels.count < pixelCount {
                                do {
                                    let url = URL(fileURLWithPath: imageLight.filename)
                                    let options: [MTKTextureLoader.Option: Any] = [
                                        .generateMipmaps: false,
                                        .origin: MTKTextureLoader.Origin.topLeft
                                    ]
                                    self.environmentMap = try textureLoader.newTexture(URL: url, options: options)
                                    print("[WavefrontIntegrator] Reloaded HDR Environment Map from file: \(imageLight.filename)")
                                } catch {
                                    fatalError("\(imageLight.filename): unable to reload PBRT v4 image infinite light texture: \(error)")
                                }
                            } else if let tex = context.device.makeTexture(descriptor: texDesc) {
                                var maxLum: Float = 0.0
                                var float16Data = [UInt16](repeating: 0, count: pixelCount * 4)
                                for y in 0..<Int(res.y) {
                                    for x in 0..<Int(res.x) {
                                        let srcIndex = y * Int(res.x) + x
                                        let dstIndex = srcIndex
                                        let p = imageLight.imagePixels[srcIndex]
                                        let lum = max(p.x, max(p.y, p.z))
                                        if lum > maxLum { maxLum = lum }
                                        float16Data[dstIndex * 4 + 0] = floatToFloat16(p.x)
                                        float16Data[dstIndex * 4 + 1] = floatToFloat16(p.y)
                                        float16Data[dstIndex * 4 + 2] = floatToFloat16(p.z)
                                        float16Data[dstIndex * 4 + 3] = floatToFloat16(p.w)
                                    }
                                }
                                let bytesPerRow = Int(res.x) * 4 * MemoryLayout<UInt16>.stride
                                float16Data.withUnsafeBytes { rawBuffer in
                                    guard let baseAddress = rawBuffer.baseAddress else { return }
                                    tex.replace(region: MTLRegionMake2D(0, 0, Int(res.x), Int(res.y)), mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: bytesPerRow)
                                }

                                self.environmentMap = tex
                                let sizeMB = Double(pixelCount * 8) / (1024 * 1024)
                                print("[WavefrontIntegrator] Loaded HDR Environment Map from CPU cache as rgba16Float. Size: \(res.x)x\(res.y), Max Lum: \(maxLum), \(String(format: "%.1f", sizeMB)) MB")

                                // Free CPU-side env map pixels — GPU texture has the data now
                                let pixelsMB = Double(imageLight.imagePixels.count * MemoryLayout<simd_float4>.stride) / (1024 * 1024)
                                imageLight.imagePixels = []
                                print("[Memory] Freed CPU env map pixels (\(String(format: "%.1f", pixelsMB)) MB)")
                            }
                        }
                    } else if let infLight = envLight as? InfiniteAreaLight {
                        let file = infLight.filename ?? ""
                        if !file.isEmpty {
                            do {
                                let url = URL(fileURLWithPath: file)
                                let options: [MTKTextureLoader.Option: Any] = [
                                    .generateMipmaps: false,
                                    .origin: MTKTextureLoader.Origin.topLeft
                                ]
                                self.environmentMap = try textureLoader.newTexture(URL: url, options: options)
                                print("[WavefrontIntegrator] Loaded EXR Environment Map fallback: \(file)")
                            } catch {
                                print("[WavefrontIntegrator] Warning: Failed to load EXR Environment Map \(file): \(error)")
                            }
                        }
                    }
                    
                    var lightL = simd_float3(1, 1, 1)
                    var envMapData = simd_float3(0, 0, 0)
                    var pV0 = simd_float3.zero, pV1 = simd_float3.zero, pV2 = simd_float3.zero, pV3 = simd_float3.zero
                    var pNormal = simd_float3.zero
                    var pArea: Float = 0
                    var pHasPortal: Int32 = 0
                    
                    if let imageLight = envLight as? ImageInfiniteLight {
                        lightL = imageLight.L.toSIMD3()
                        
                        let dist = imageLight.gpuDistribution
                        let marginalBytes = dist.pMarginal.cdf.count * MemoryLayout<Float>.stride
                        self.envMapMarginalCDF = context.device.makeBuffer(bytes: dist.pMarginal.cdf, length: marginalBytes, options: .storageModeManaged)

                        let condBytes = dist.flatConditionalCDF.count * MemoryLayout<Float>.stride
                        self.envMapConditionalCDF = context.device.makeBuffer(bytes: dist.flatConditionalCDF, length: condBytes, options: .storageModeManaged)

                        let compDist = imageLight.gpuCompensatedDistribution
                        let compMarginalBytes = compDist.pMarginal.cdf.count * MemoryLayout<Float>.stride
                        self.envMapCompensatedMarginalCDF = context.device.makeBuffer(bytes: compDist.pMarginal.cdf, length: compMarginalBytes, options: .storageModeManaged)

                        let compCondBytes = compDist.flatConditionalCDF.count * MemoryLayout<Float>.stride
                        self.envMapCompensatedConditionalCDF = context.device.makeBuffer(bytes: compDist.flatConditionalCDF, length: compCondBytes, options: .storageModeManaged)
                        MemoryTracker.shared.track("MTLBuffer.envMapCDF", bytes: marginalBytes + condBytes + compMarginalBytes + compCondBytes)
                        
                        envMapData = simd_float3(Float(dist.pConditionalV[0].count), Float(dist.pMarginal.count), dist.integral)
                    } else if let infLight = envLight as? InfiniteAreaLight {
                        lightL = infLight.L.toSIMD3()
                        pV0 = simd_float3(infLight.blackbodyTemperature, infLight.blackbodyScale, 0)
                    }
                    
                    let w2l = envLight.worldToLight.m.toSIMD4x4()
                    print("[DEBUG] Infinite light GPU_Light.color = \(lightL), envMapData = \(envMapData), hasEnvMap = \(self.environmentMap != nil)")
                    // Encode portal data if available
                    if let imageLight = envLight as? ImageInfiniteLight,
                       let verts = imageLight.portalVertices, verts.count == 4,
                       let normal = imageLight.portalNormal,
                       let area = imageLight.portalArea {
                        pV0 = verts[0].toSIMD3()
                        pV1 = verts[1].toSIMD3()
                        pV2 = verts[2].toSIMD3()
                        pV3 = verts[3].toSIMD3()
                        pNormal = normal.toSIMD3()
                        pArea = area
                        pHasPortal = 1
                        print("[DEBUG] Portal encoded: v0=\(pV0), v1=\(pV1), v2=\(pV2), v3=\(pV3), normal=\(pNormal), area=\(pArea)")
                    }
                    let rgbColorSpaceIndex: Int32 = (envLight as? ImageInfiniteLight)?.gpuRGBColorSpaceIndex ?? 0
                    return GPU_Light(color: lightL, position: simd_float3(0,0,0), direction: simd_float3(0,1,0), type: 2, worldToLight: w2l, coneAngles: simd_float2(envLight.worldRadius, 0), texIndex: rgbColorSpaceIndex, envMapSizeIntegral: envMapData,
                                     phi: envLight.worldRadius,
                                     portalV0: pV0, portalV1: pV1, portalV2: pV2, portalV3: pV3,
                                     portalNormal: pNormal, portalArea: pArea, hasPortal: pHasPortal,
                                     rgbColorSpaceIndex: rgbColorSpaceIndex)
                } else if let spot = light as? SpotLight {
                    let totalWidth = spot.cosTotalWidth
                    let falloffStart = spot.cosFalloffStart
                    let angles = simd_float2(totalWidth, falloffStart)
                    let T = spot.pWorldToObj.m.toSIMD4x4()
                    return GPU_Light(color: spot.I.toSIMD3(), position: spot.pLight.toSIMD3(), direction: spot.wLight.toSIMD3(), type: 3, worldToLight: T, coneAngles: angles,
                                     portalV0: simd_float3(spot.blackbodyTemperature, spot.blackbodyScale, 0))
                } else if let gonio = light as? GoniometricLight {
                    var mapIndex: Int32 = -1
                    if !gonio.texMapName.isEmpty {
                        do {
                            let url = URL(fileURLWithPath: gonio.texMapName)
                            let options: [MTKTextureLoader.Option: Any] = [
                                .generateMipmaps: true,
                                .origin: MTKTextureLoader.Origin.bottomLeft
                            ]
                            let tex = try textureLoader.newTexture(URL: url, options: options)
                            mapIndex = Int32(gatheredTextures.count)
                            gatheredTextures.append(tex)
                            print("[WavefrontIntegrator] Loaded Goniometric Map: \(gonio.texMapName)")
                        } catch {
                            print("[WavefrontIntegrator] Warning: Failed to load Goniometric Map \(gonio.texMapName): \(error)")
                        }
                    }
                    let T = gonio.pWorldToObj.m.toSIMD4x4()
                    return GPU_Light(color: gonio.I.toSIMD3(), position: gonio.pLight.toSIMD3(), direction: simd_float3(0,0,0), type: 4, worldToLight: T, texIndex: mapIndex)
                } else if let proj = light as? ProjectionLight {
                    var mapIndex: Int32 = -1
                    if !proj.texMapName.isEmpty {
                        do {
                            let url = URL(fileURLWithPath: proj.texMapName)
                            let options: [MTKTextureLoader.Option: Any] = [
                                .generateMipmaps: true,
                                .origin: MTKTextureLoader.Origin.bottomLeft
                            ]
                            let tex = try textureLoader.newTexture(URL: url, options: options)
                            mapIndex = Int32(gatheredTextures.count)
                            gatheredTextures.append(tex)
                        } catch {
                            print("[WavefrontIntegrator] Warning: Failed to load Projection Map \(proj.texMapName): \(error)")
                        }
                    }
                    let fov = proj.fov
                    let T = proj.worldToLightMatrix()
                    // Reusing coneAngles x for fov bounds
                    let boundsScale = simd_float2(tan(fov * Float.pi / 180.0 * 0.5), 0)
                    return GPU_Light(color: proj.I.toSIMD3(), position: proj.pLight.toSIMD3(), direction: simd_float3(0,0,0), type: 5, worldToLight: T, coneAngles: boundsScale, texIndex: mapIndex)
                } else if let area = light as? DiffuseAreaLight {
                    // Mesh area lights are represented by emissive triangles
                    // below. Analytic area lights (notably pavilion-night's
                    // sphere lights) are not in that triangle list, so keep a
                    // separate GPU_Light for them just as pbrt keeps each
                    // DiffuseAreaLight in the PowerLightSampler.
                    if self.emissiveTriangleCount > 0 && !(area.shape is Sphere) {
                        return nil
                    }
                    let bounds = area.shape.bounds()
                    let cx = (bounds.pMin.x + bounds.pMax.x) * 0.5
                    let cy = (bounds.pMin.y + bounds.pMax.y) * 0.5
                    let cz = (bounds.pMin.z + bounds.pMax.z) * 0.5
                    let center = simd_float3(cx, cy, cz)
                    let (sampleIt, _) = area.shape.sample(u: (0.5, 0.5))
                    let normal = sampleIt.n.toVector().toSIMD3()
                    let areaValue = max(0.0, area.shape.area())
                    // coneAngles.y encodes fallback shape type for shader sampling:
                    // 0 = generic disk approximation, 1 = sphere approximation.
                    let fallbackShapeType: Float = (area.shape is Sphere) ? 1.0 : 0.0
                    return GPU_Light(
                        color: area.Lemit.toSIMD3(),
                        position: center,
                        direction: normal,
                        type: 6,
                        coneAngles: simd_float2(areaValue, fallbackShapeType),
                        texIndex: -1,
                        envMapSizeIntegral: .zero,
                        phi: 0,
                        cosTheta_o: 0,
                        cosTheta_e: 0,
                        twoSided: area.twoSided,
                        // Analytic diffuse area lights do not have an emissive-triangle
                        // payload, so stash blackbody metadata in otherwise-unused portal
                        // fields. Triangle-backed emitters keep this data per triangle.
                        portalV0: simd_float3(area.blackbodyTemperature, area.blackbodyScale, 0)
                    )
                }
                return nil
            }
            if self.emissiveTriangleCount > 0 && !emissiveEmitterTotalArea.isEmpty {
                let baseIndex = Int32(gpuLights.count)
                for slot in emissiveEmitterTotalArea.indices {
                    let totalArea = max(emissiveEmitterTotalArea[slot], 1e-6)
                    let avgEmission: simd_float3
                    let centroid: simd_float3
                    let avgNormal: simd_float3
                    if emissiveEmitterTotalArea[slot] > 1e-8 {
                        avgEmission = emissiveEmitterTotalPower[slot] / emissiveEmitterTotalArea[slot]
                        centroid = emissiveEmitterCentroidWeighted[slot] / emissiveEmitterTotalArea[slot]
                        let nStr = emissiveEmitterAvgNormal[slot]
                        let len = length(nStr)
                        avgNormal = len > 1e-8 ? nStr / len : simd_float3(0, 1, 0)
                    } else {
                        avgEmission = simd_float3(1, 1, 1)
                        centroid = simd_float3.zero
                        avgNormal = simd_float3(0, 1, 0)
                    }
                    let start = max(0, emissiveEmitterRangeStart[slot])
                    let end = max(start, emissiveEmitterRangeEnd[slot])
                    let boundsMin = emissiveEmitterBoundsMin[slot]
                    let boundsMax = emissiveEmitterBoundsMax[slot]
                    let validBounds = boundsMin.x.isFinite && boundsMin.y.isFinite && boundsMin.z.isFinite
                        && boundsMax.x.isFinite && boundsMax.y.isFinite && boundsMax.z.isFinite
                    let boundsDiagClamp = validBounds
                        ? max(0.0, length(boundsMax - boundsMin) * 0.5)
                        : 0.0
                    gpuLights.append(
                        GPU_Light(
                            color: avgEmission,
                            // For synthetic emissive-triangle area lights:
                            // position.x/y encode triangle index range [start, end);
                            // position.z stores PBRT LightBounds' diagonal-distance clamp.
                            position: simd_float3(Float(start), Float(end), boundsDiagClamp),
                            // direction stores emitter centroid proxy for contextual PMF.
                            direction: centroid,
                            type: 6,
                            coneAngles: simd_float2(totalArea, emissiveEmitterShapeType[slot]),
                            texIndex: Int32(slot),
                            envMapSizeIntegral: avgNormal,
                            phi: 0,
                            cosTheta_o: emissiveEmitterCosThetaO[slot],
                            cosTheta_e: 0.0, // Materials are diffuse, pi/2 bounds
                            twoSided: (gpuEmissiveTriangles.first(where: { Int($0.emitterSlot) == slot })?.twoSidedFlag ?? 0.0) > 0.0
                        )
                    )
                }
                if !emissiveTriangleEmitterSlot.isEmpty {
                    var triToAreaLight = [Int32](repeating: -1, count: emissiveTriangleEmitterSlot.count)
                    for i in emissiveTriangleEmitterSlot.indices {
                        let slot = emissiveTriangleEmitterSlot[i]
                        if slot >= 0 {
                            triToAreaLight[i] = baseIndex + slot
                        }
                    }
                    self.emissiveTriangleToAreaLightIndexBuffer = context.device.makeBuffer(bytes: triToAreaLight, length: triToAreaLight.count * MemoryLayout<Int32>.stride, options: .storageModeShared)
                }
            }
            if self.emissiveTriangleCount > 0 && self.emissiveTriangleToAreaLightIndexBuffer == nil {
                let fallback = [Int32](repeating: -1, count: gpuEmissiveTriangles.count)
                self.emissiveTriangleToAreaLightIndexBuffer = context.device.makeBuffer(bytes: fallback, length: fallback.count * MemoryLayout<Int32>.stride, options: .storageModeShared)
            }

            if gpuLights.isEmpty {
                // Create a dummy light buffer to satisfy Metal function signatures
                var dummyLight = GPU_Light(color: .zero, position: .zero, direction: .zero, type: 0)
                self.lightBuffer = context.device.makeBuffer(bytes: &dummyLight, length: MemoryLayout<GPU_Light>.stride, options: .storageModeShared)
                var unit: Float = 1.0
                self.lightPMFBuffer = context.device.makeBuffer(bytes: &unit, length: MemoryLayout<Float>.stride, options: .storageModeShared)
                self.lightCDFBuffer = context.device.makeBuffer(bytes: &unit, length: MemoryLayout<Float>.stride, options: .storageModeShared)
                self.gpuLightCount = 0
            } else {
                var weights = [Float](repeating: 1.0, count: gpuLights.count)
                let pi = Float.pi
                let radius2 = sceneRadius * sceneRadius
                @inline(__always) func averageComponent(_ c: simd_float3) -> Float {
                    max(1e-6, (c.x + c.y + c.z) / 3.0)
                }
                @inline(__always) func maxComponent(_ c: simd_float3) -> Float {
                    max(1e-6, max(c.x, max(c.y, c.z)))
                }
                for i in gpuLights.indices {
                    var l = gpuLights[i]
                    let avg = averageComponent(l.color)
                    var w = avg
                    
                    switch l.type {
                    case 0: // PointLight::Phi ~ 4*pi*I
                        w = (4.0 * pi) * avg
                        // PBRT PointLight::Bounds uses an arbitrary axis with a
                        // full-sphere direction cone and pi/2 emission cutoff.
                        l.cosTheta_o = -1.0
                        l.cosTheta_e = 0.0
                    case 1: // DistantLight::Phi ~ pi*R^2*L
                        w = pi * radius2 * avg
                        l.cosTheta_o = 1.0
                        l.cosTheta_e = -1.0
                    case 2: // InfiniteLight::Phi ~ 4*pi*pi*R^2*L with map integral scale when available
                        let envIntegral = max(1e-6, l.envMapSizeIntegral.z)
                        w = 4.0 * pi * pi * radius2 * avg * envIntegral
                        l.cosTheta_o = 1.0
                        l.cosTheta_e = -1.0
                    case 3: // SpotLight::Phi from cone falloff integral
                        let cosTotalWidth = l.coneAngles.x
                        let cosFalloffStart = l.coneAngles.y
                        // PBRT-v4 SpotLight::Bounds uses a conservative point-light
                        // power bound and a DirectionCone based on the falloff-start
                        // cone, not the full cone-integrated Phi used by Phi().
                        w = (4.0 * pi) * maxComponent(l.color)
                        l.cosTheta_o = cosFalloffStart
                        let totalAngle = acos(max(-1.0, min(1.0, cosTotalWidth)))
                        let falloffAngle = acos(max(-1.0, min(1.0, cosFalloffStart)))
                        var cosThetaE = cos(totalAngle - falloffAngle)
                        if cosThetaE == 1.0 && cosTotalWidth != cosFalloffStart {
                            cosThetaE = 0.999
                        }
                        l.cosTheta_e = cosThetaE
                    case 4: // Goniometric light (point-like base)
                        w = (4.0 * pi) * avg
                        l.cosTheta_o = -1.0
                        l.cosTheta_e = 0.0
                    case 5: // Projection light (cone-like approximation)
                        let t = max(0.0, l.coneAngles.x)
                        let cosTheta = 1.0 / sqrt(max(1e-6, 1.0 + 2.0 * t * t))
                        let solidAngleApprox = max(1e-4, 2.0 * pi * (1.0 - cosTheta))
                        w = solidAngleApprox * avg
                        l.cosTheta_o = cosTheta
                        l.cosTheta_e = cosTheta
                    case 6: // DiffuseAreaLight::Phi ~ pi * (twoSided ? 2 : 1) * area * Le
                        let area = max(1e-6, l.coneAngles.x)
                        let sideFactor: Float = l.twoSided ? 2.0 : 1.0
                        w = sideFactor * pi * area * avg
                        l.cosTheta_o = 0.0
                        l.cosTheta_e = 0.0
                    default:
                        w = avg
                        l.cosTheta_o = 1.0
                        l.cosTheta_e = -1.0
                    }
                    l.phi = w
                    weights[i] = max(1e-6, w)
                    gpuLights[i] = l
                }
                // Create the light buffer AFTER phi/cosTheta computation so GPU sees final values
                let lightBufSize = gpuLights.count * MemoryLayout<GPU_Light>.stride
                self.lightBuffer = context.device.makeBuffer(bytes: gpuLights, length: lightBufSize, options: .storageModeShared)
                MemoryTracker.shared.track("MTLBuffer.lights", bytes: lightBufSize)
                let sumW: Float = weights.reduce(0, +)
                let rawLightPower = weights
                if sumW <= 0 {
                    weights = [Float](repeating: 1.0 / Float(weights.count), count: weights.count)
                } else {
                    for i in weights.indices { weights[i] /= sumW }
                }
                var cdf = [Float](repeating: 0, count: weights.count)
                var accum: Float = 0
                for i in weights.indices {
                    accum += weights[i]
                    cdf[i] = accum
                }
                if !cdf.isEmpty { cdf[cdf.count - 1] = 1.0 }
                self.lightPMFBuffer = context.device.makeBuffer(bytes: weights, length: weights.count * MemoryLayout<Float>.stride, options: .storageModeShared)
                self.lightCDFBuffer = context.device.makeBuffer(bytes: cdf, length: cdf.count * MemoryLayout<Float>.stride, options: .storageModeShared)
                self.gpuLightCount = UInt32(gpuLights.count)
                
                // Build LightBVH
                var primitives = [LightPrimitive]()
                for (idx, light) in gpuLights.enumerated() {
                    let minB: simd_float3
                    let maxB: simd_float3
                    let p = light.position
                    
                    if light.type == 6 {
                        // For emissive triangles, position vector x,y holds the range start and end... wait.
                        // Actually, the shape area lights encode bounds differently.
                        // Let's use a very small bounding box around the centroid proxy for now.
                        // A more robust implementation would fetch the exact emissiveTriangle bounds.
                        let _: Float = 0.1 // placeholder, should compute geometric extent
                        let radius = max(0.01, sqrt(light.coneAngles.x / .pi))
                        minB = p - simd_float3(radius, radius, radius)
                        maxB = p + simd_float3(radius, radius, radius)
                    } else if light.type == 2 {
                        // Infinite lights wrap the scene
                        minB = simd_float3(-sceneRadius, -sceneRadius, -sceneRadius)
                        maxB = simd_float3(sceneRadius, sceneRadius, sceneRadius)
                    } else {
                        // Point, Spot
                        minB = p
                        maxB = p
                    }
                    
                    let bounds = LightBounds(min: minB, max: maxB)
                    let coneAxis = light.type == 1 ? -light.direction : (light.type == 6 ? light.envMapSizeIntegral : light.direction) // Approximate
                    
                    let cone = DirectionCone(axis: normalize(coneAxis),
                                             cosTheta: light.cosTheta_o, 
                                             cosThetaW: light.cosTheta_e)
                    
                    primitives.append(LightPrimitive(index: idx, bounds: bounds, cone: cone, flux: rawLightPower[idx], centroid: p))
                }
                
                for (idx, tri) in gpuEmissiveTriangles.enumerated() {
                    let globalIdx = gpuLights.count + idx // 0-indexed global ID
                    let p0 = tri.p0
                    let p1 = tri.p1
                    let p2 = tri.p2
                    let minB = min(min(p0, p1), p2)
                    let maxB = max(max(p0, p1), p2)
                    let centroid = (p0 + p1 + p2) / 3.0
                    let n = normalize(simd_cross(p1 - p0, p2 - p0))
                    let bounds = LightBounds(min: minB, max: maxB)
                    let cone = DirectionCone(axis: n, cosTheta: 0.0, cosThetaW: 0.0)
                    
                    let avgEmission = max(0, (tri.emission.x + tri.emission.y + tri.emission.z) / 3.0)
                    let flux = max(0, tri.area) * Float.pi * avgEmission
                    
                    primitives.append(LightPrimitive(index: globalIdx, bounds: bounds, cone: cone, flux: flux, centroid: centroid))
                }
                
                let bvh = LightBVH(primitives: primitives)
                let (flatNodes, lightToNodeMap) = bvh.flatten(lightCount: gpuLights.count + gpuEmissiveTriangles.count)
                if !flatNodes.isEmpty {
                    let bvhNodeSize = flatNodes.count * MemoryLayout<GPU_LightBVHNode>.stride
                    let bvhMapSize = lightToNodeMap.count * MemoryLayout<UInt32>.stride
                    self.lightBVHNodeBuffer = context.device.makeBuffer(bytes: flatNodes, length: bvhNodeSize, options: .storageModeShared)
                    self.lightToBVHIndexBuffer = context.device.makeBuffer(bytes: lightToNodeMap, length: bvhMapSize, options: .storageModeShared)
                    MemoryTracker.shared.track("MTLBuffer.lightBVH", bytes: bvhNodeSize + bvhMapSize)
                    print("[WavefrontIntegrator] Built Stochastic LightBVH with \(flatNodes.count) nodes tracking \(primitives.count) total emitters.")
                }
            }
        }
        
        guard let accel = ias,
              let vBuf = vertexBuffer,
              let nBuf = normalBuffer,
              let iBuf = indexBuffer,
              let uvBuf = uvBuffer,
              let matBuf = materialBuffer,
              let instBuf = instanceDataBuffer,
              let emissiveTriBuf = emissiveTriangleBuffer,
              let emissiveCDFBuf = emissiveTriangleCDFBuffer,
              let emissivePrimMapBuf = emissivePrimitiveToLightIndexBuffer,
              let emissiveTriToLightBuf = emissiveTriangleToAreaLightIndexBuffer else { return }
        if shouldCancel?() == true { return }

        let mediumUpload = gpuMedia.isEmpty ? [GPU_Medium()] : gpuMedia
        let medBufSize = mediumUpload.count * MemoryLayout<GPU_Medium>.stride
        guard let mediumBuffer = context.device.makeBuffer(bytes: mediumUpload, length: medBufSize, options: .storageModeShared) else {
            diagnostics.log("[RENDER GUARD] Medium buffer alloc failed.")
            return
        }
        self.mediumBuffer = mediumBuffer
        self.mediumSlotCount = UInt32(gpuMedia.count)
        MemoryTracker.shared.track("MTLBuffer.media", bytes: medBufSize)
        // Create majorant grid buffer for grid media DDA traversal
        let majorantUpload = allMajorantData.isEmpty ? [Float(0)] : allMajorantData
        let majBufSize = majorantUpload.count * MemoryLayout<Float>.stride
        guard let majorantGridBuffer = context.device.makeBuffer(bytes: majorantUpload, length: majBufSize, options: .storageModeShared) else {
            diagnostics.log("[RENDER GUARD] Majorant grid buffer alloc failed.")
            return
        }
        self.majorantGridBuffer = majorantGridBuffer
        MemoryTracker.shared.track("MTLBuffer.majorantGrid", bytes: majBufSize)
        if !allMajorantData.isEmpty {
            diagnostics.log(.debug, "[MajorantGrid] Buffer: \(allMajorantData.count) floats (\(allMajorantData.count * 4) bytes)")
        }
        let _ = (ProcessInfo.processInfo.environment["PBRT_DEBUG_MEDIUM"] == "1")

        if buildOnly {
            diagnostics.log("[WavefrontIntegrator] Scene resources built; skipped wavefront sample pass.")
            return
        }

        // 2. Allocate buffers (pooled to reduce allocation churn across render() calls)
        let rayBufferSize = nPixels * MemoryLayout<GPU_Ray>.stride
        let hitBufferSize = nPixels * MemoryLayout<GPU_Intersection>.stride
        let pixelBufferSize = nPixels * MemoryLayout<GPU_FilmPixel>.stride

        guard let rayBuffer = pooledBuffer(length: rayBufferSize, options: .storageModePrivate),
              let hitBuffer = pooledBuffer(length: hitBufferSize, options: .storageModePrivate),
              let pixelBuffer = pooledBuffer(length: pixelBufferSize, options: .storageModeShared) else {
            diagnostics.log("[RENDER GUARD] Ray/hit/pixel buffer alloc failed.")
            return
        }

        // MetalFX denoiser setup
        let useDenoiser = denoiserEnabled
            && capturePrimaryAOVPipeline != nil
            && prepareDenoiserInputPipeline != nil
            && writeDenoiserOutputPipeline != nil
            && MetalFXDenoiser.isSupported(device: context.device)
        let denoiser: MetalFXDenoiser? = useDenoiser
            ? MetalFXDenoiser(device: context.device, commandQueue: context.commandQueue,
                              width: res.x, height: res.y)
            : nil
        let denoisedPixelBuffer: MTLBuffer? = (denoiser != nil)
            ? context.device.makeBuffer(length: pixelBufferSize, options: .storageModeShared)
            : nil
        if denoiserEnabled && denoiser == nil {
            diagnostics.log("[MetalFXDenoiser] Denoiser requested but unavailable; rendering without denoising.")
            diagnostics.log(.debug, "[MetalFXDenoiser]   capturePrimaryAOV: \(capturePrimaryAOVPipeline != nil), prepareInput: \(prepareDenoiserInputPipeline != nil), writeOutput: \(writeDenoiserOutputPipeline != nil)")
            diagnostics.log(.debug, "[MetalFXDenoiser]   isSupported: \(MetalFXDenoiser.isSupported(device: context.device)), res: \(res.x)x\(res.y)")
        } else if denoiser != nil {
            diagnostics.log("[MetalFXDenoiser] Temporal denoiser active (\(res.x)x\(res.y))")
        }

        // 3. Launch Kernels
        let totalSamples = sampler.samplesPerPixel
        
        // Clear Pixel Buffer once at the start of all samples
        let initialCommandBuffer = context.commandQueue.makeCommandBuffer()!
        let initialBlitEncoder = initialCommandBuffer.makeBlitCommandEncoder()!
        initialBlitEncoder.fill(buffer: pixelBuffer, range: 0..<pixelBufferSize, value: 0)
        initialBlitEncoder.endEncoding()
        initialCommandBuffer.commit()
        initialCommandBuffer.waitUntilCompleted()
        
        let generateThreadsPerThreadgroup = threadgroupSize(for: generateRaysPipeline)
        let compactThreadsPerThreadgroup = threadgroupSize(for: compactActiveRaysPipeline)
        let compactMediumThreadsPerThreadgroupWidth = threadgroupWidth1D(for: compactMediumRaysPipeline)
        let processMediumThreadsPerThreadgroupWidth = threadgroupWidth1D(for: processMediumRaysPipeline)
        let nullBoundaryThreadsPerThreadgroupWidth = threadgroupWidth1D(for: continueNullBoundaryHitsPipeline)
        let compactHitsThreadsPerThreadgroupWidth = threadgroupWidth1D(for: compactSurfaceHitsPipeline)
        let escapedThreadsPerThreadgroupWidth = threadgroupWidth1D(for: handleEscapedRaysPipeline)
        let emissiveThreadsPerThreadgroupWidth = threadgroupWidth1D(for: handleEmissiveHitsPipeline)
        let intersectThreadsPerThreadgroupWidth = threadgroupWidth1D(for: intersectRaysPipeline)
        let shadeMatteThreadsPerThreadgroupWidth = threadgroupWidth1D(for: shadeSurfaceMattePipeline)
        let shadeMirrorThreadsPerThreadgroupWidth = threadgroupWidth1D(for: shadeSurfaceMirrorPipeline)
        let shadeGlassThreadsPerThreadgroupWidth = threadgroupWidth1D(for: shadeSurfaceGlassPipeline)
        let shadeMetalThreadsPerThreadgroupWidth = threadgroupWidth1D(for: shadeSurfaceMetalPipeline)
        let shadePlasticCoatedThreadsPerThreadgroupWidth = threadgroupWidth1D(for: shadeSurfacePlasticCoatedPipeline)
        let shadeHairThreadsPerThreadgroupWidth = threadgroupWidth1D(for: shadeSurfaceHairPipeline)
        let shadeMeasuredThreadsPerThreadgroupWidth = shadeSurfaceMeasuredPipeline.map { threadgroupWidth1D(for: $0) } ?? 64
        let traceShadowThreadsPerThreadgroupWidth = threadgroupWidth1D(for: traceShadowRaysPipeline)
        let accumulateShadowThreadsPerThreadgroupWidth = threadgroupWidth1D(for: accumulateShadowContributionsPipeline)
        let threadsPerGrid = MTLSize(width: res.x, height: res.y, depth: 1)
        let shadowQueueMultiplier = (nPixels <= 1_000_000) ? 4 : 2
        let shadowQueueCapacity = max(nPixels, 1) * shadowQueueMultiplier
        let shadowRayStride = MemoryLayout<GPU_ShadowRay>.stride
        let queueIndexSize = nPixels * MemoryLayout<UInt32>.stride
        let counterSize = MemoryLayout<UInt32>.stride
        guard let activeRayIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let activeRayCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let matteHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let matteHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let mirrorHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let mirrorHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let glassHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let glassHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let metalHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let metalHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let plasticCoatedHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let plasticCoatedHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let hairHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let hairHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let measuredHitIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let measuredHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let mediumRayIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let mediumRayCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let mediumDebugCountBuffer = pooledBuffer(length: 16 * counterSize, options: .storageModeShared),
              let shadowRayBuffer = pooledBuffer(length: shadowQueueCapacity * shadowRayStride, options: .storageModePrivate),
              let shadowVisibilityBuffer = pooledBuffer(length: shadowQueueCapacity * MemoryLayout<UInt32>.stride, options: .storageModePrivate),
              let shadowRayCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let shadowOverflowCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared) else {
            diagnostics.log("[RENDER GUARD] Buffer alloc failed in main guard; bailing.")
            return
        }

        // Log total transient GPU memory allocation
        let transientBytes = rayBufferSize + hitBufferSize + pixelBufferSize
            + 9 * queueIndexSize  // 7 material + active + medium index queues
            + 12 * counterSize    // counters
            + shadowQueueCapacity * (shadowRayStride + MemoryLayout<UInt32>.stride)
        let transientMB = Double(transientBytes) / (1024 * 1024)
        diagnostics.log("[Memory] Transient GPU buffers: \(String(format: "%.0f", transientMB)) MB (\(res.x)x\(res.y), shadow \(shadowQueueMultiplier)x)")
        let deviceMemoryGB = Double(context.device.recommendedMaxWorkingSetSize) / (1024 * 1024 * 1024)
        if transientMB > deviceMemoryGB * 1024 * 0.5 {
            diagnostics.log("[Memory] WARNING: Transient buffers exceed 50% of GPU working set (\(String(format: "%.1f", deviceMemoryGB)) GB)")
        }
        
        // Build filter CDF buffers for GPU importance-sampled sub-pixel jitter
        let gpuFilter: Filter = scene.pixelFilter ?? GaussianFilter(radius: simd_float2(1.5, 1.5), sigma: 0.5)
        let (filterMarginal, filterConditional, filterConfig) = buildFilterCDF(filter: gpuFilter, N: 32)
        var mutableFilterConfig = filterConfig
        guard let filterConfigBuffer = context.device.makeBuffer(
                bytes: &mutableFilterConfig,
                length: MemoryLayout<GPU_FilterConfig>.stride,
                options: .storageModeShared),
              let filterMarginalBuffer = context.device.makeBuffer(
                bytes: filterMarginal,
                length: filterMarginal.count * MemoryLayout<Float>.stride,
                options: .storageModeShared),
              let filterConditionalBuffer = context.device.makeBuffer(
                bytes: filterConditional,
                length: filterConditional.count * MemoryLayout<Float>.stride,
                options: .storageModeShared) else {
            diagnostics.log("[RENDER GUARD] Filter buffer alloc failed; bailing.")
            return
        }

        diagnostics.log("[RENDER] Starting \(totalSamples) samples, \(res.x)x\(res.y), maxBounces=\(maxDepth)")
        var rawPixelAccum = [simd_float3](repeating: .zero, count: nPixels)
        var filmPixelAccum = [simd_float3](repeating: .zero, count: nPixels)
        for s in 0..<totalSamples {
            if shouldCancel?() == true {
                diagnostics.log("[RENDER] Cancelled at sample \(s)")
                return
            }
            autoreleasepool {
                if shouldCancel?() == true { return }
                var resValue = simd_uint2(UInt32(res.x), UInt32(res.y))
                var sampleIdx = UInt32(s)

                // Kernel A: Generate Rays once per sample.
                if let generateCommandBuffer = context.commandQueue.makeCommandBuffer() {
                    let sampleClearEncoder = generateCommandBuffer.makeBlitCommandEncoder()!
                    sampleClearEncoder.fill(buffer: pixelBuffer, range: 0..<pixelBufferSize, value: 0)
                    sampleClearEncoder.endEncoding()

                    let genEncoder = generateCommandBuffer.makeComputeCommandEncoder()!
                    genEncoder.setComputePipelineState(generateRaysPipeline)
                    genEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    genEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: 1)
                    genEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: 2)
                    let rasterOffset = simd_uint2(UInt32(max(0, film.sampleBoundsMin.x)),
                                                  UInt32(max(0, film.sampleBoundsMin.y)))
                    let cameraSeed = UInt32(truncatingIfNeeded: Int64(scene.renderOptions.seed))
                    let renderOptionBits: UInt32 = (scene.renderOptions.disablePixelJitter ? 1 : 0)
                        | (scene.renderOptions.disableWavelengthJitter ? 2 : 0)
                        | (scene.renderOptions.regularizePathBSDFs ? 4 : 0)
                        | (Self.lightSamplerModeBits(scene.renderOptions.lightSamplerStrategy) << 3)
                        | ((sampler is IndependentSampler) ? 32 : 0)
                    let filmFilterMetadata = makeGPUFilmFilterMetadata(scene.pixelFilter)

                    var gpuCamera: GPU_Camera
                    if let pc = camera as? PerspectiveCamera {
                        gpuCamera = GPU_Camera(
                            cameraToWorld: pc.cameraToWorld.m.toSIMD4x4(),
                            rasterToCamera: pc.rasterToCamera.m.toSIMD4x4(),
                            lensRadius: pc.lensRadius,
                            focalDistance: pc.focalDistance,
                            type: 0,
                            fullResolution: simd_uint2(UInt32(max(1, pc.fullResolution.x)),
                                                       UInt32(max(1, pc.fullResolution.y))),
                            rasterOffset: rasterOffset,
                            rngSeed: cameraSeed,
                            renderOptions: renderOptionBits
                        )
                    } else if let oc = camera as? OrthographicCamera {
                        gpuCamera = GPU_Camera(
                            cameraToWorld: oc.cameraToWorld.m.toSIMD4x4(),
                            rasterToCamera: oc.rasterToCamera.m.toSIMD4x4(),
                            lensRadius: oc.lensRadius,
                            focalDistance: oc.focalDistance,
                            type: 1,
                            fullResolution: simd_uint2(UInt32(max(1, oc.fullResolution.x)),
                                                       UInt32(max(1, oc.fullResolution.y))),
                            rasterOffset: rasterOffset,
                            rngSeed: cameraSeed,
                            renderOptions: renderOptionBits
                        )
                    } else if let sc = camera as? SphericalCamera {
                        gpuCamera = GPU_Camera(
                            cameraToWorld: sc.cameraToWorld.m.toSIMD4x4(),
                            rasterToCamera: matrix_identity_float4x4,
                            lensRadius: 0,
                            focalDistance: 1,
                            type: sc.mapping == .equalarea ? 3 : 2,
                            fullResolution: simd_uint2(UInt32(max(1, sc.fullResolution.x)),
                                                       UInt32(max(1, sc.fullResolution.y))),
                            rasterOffset: rasterOffset,
                            rngSeed: cameraSeed,
                            renderOptions: renderOptionBits
                        )
                    } else if let rc = camera as? RealisticCamera {
                        let pc = rc.perspectiveApproximation(screenWindow: Self.defaultScreenWindow(for: rc.fullResolution))
                        gpuCamera = GPU_Camera(
                            cameraToWorld: pc.cameraToWorld.m.toSIMD4x4(),
                            rasterToCamera: pc.rasterToCamera.m.toSIMD4x4(),
                            lensRadius: pc.lensRadius,
                            focalDistance: pc.focalDistance,
                            type: 0,
                            fullResolution: simd_uint2(UInt32(max(1, pc.fullResolution.x)),
                                                       UInt32(max(1, pc.fullResolution.y))),
                            rasterOffset: rasterOffset,
                            rngSeed: cameraSeed,
                            renderOptions: renderOptionBits
                        )
                    } else {
                        gpuCamera = GPU_Camera(
                            cameraToWorld: camera.cameraToWorld.m.toSIMD4x4(),
                            rasterToCamera: matrix_identity_float4x4,
                            lensRadius: 0,
                            focalDistance: 1,
                            type: 3,
                            fullResolution: simd_uint2(UInt32(max(1, res.x)), UInt32(max(1, res.y))),
                            rasterOffset: rasterOffset,
                            rngSeed: cameraSeed,
                            renderOptions: renderOptionBits
                        )
                    }
                    gpuCamera.filterType = filmFilterMetadata.type
                    gpuCamera.filterIntegral = filmFilterMetadata.integral
                    gpuCamera.filterParams = filmFilterMetadata.params
                    
                    if s == 0 {
                        diagnostics.log(.debug, "[Debug] Sending GPU_Camera with type: \(gpuCamera.type) for sample \(s)")
                    }
                    
                    genEncoder.setBytes(&gpuCamera, length: MemoryLayout<GPU_Camera>.stride, index: 3)
                    genEncoder.setBytes(&initialCameraMediumIndex, length: MemoryLayout<Int32>.size, index: 4)
                    genEncoder.setBuffer(filterConfigBuffer,      offset: 0, index: 5)
                    genEncoder.setBuffer(filterMarginalBuffer,    offset: 0, index: 6)
                    genEncoder.setBuffer(filterConditionalBuffer, offset: 0, index: 7)

                    genEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: generateThreadsPerThreadgroup)
                    genEncoder.endEncoding()
                    generateCommandBuffer.commit()
                    generateCommandBuffer.waitUntilCompleted()
                }

                for bounce in 0..<maxDepth {
                    if shouldCancel?() == true { return }
                    let commandBuffer = context.commandQueue.makeCommandBuffer()!
                    let prepassBlit = commandBuffer.makeBlitCommandEncoder()!
                    prepassBlit.fill(buffer: shadowRayCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: shadowOverflowCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: activeRayCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: mediumRayCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: mediumDebugCountBuffer, range: 0..<(16 * MemoryLayout<UInt32>.stride), value: 0)
                    prepassBlit.endEncoding()

                    // Kernel B0: Compact active rays into a queue for queued wavefront stages.
                    let compactEncoder = commandBuffer.makeComputeCommandEncoder()!
                    compactEncoder.setComputePipelineState(compactActiveRaysPipeline)
                    compactEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    compactEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: 1)
                    compactEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 2)
                    compactEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 3)
                    compactEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: compactThreadsPerThreadgroup)
                    compactEncoder.endEncoding()

                    // Kernel B1: Ray-Surface Intersection (Hardware RT) over compacted active-ray queue.
                    let intersectEncoder = commandBuffer.makeComputeCommandEncoder()!
                    intersectEncoder.setComputePipelineState(intersectRaysPipeline)
                    intersectEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    intersectEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                    intersectEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 2)
                    intersectEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 3)
                    var activeRayQueueCapacity = UInt32(nPixels)
                    intersectEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 4)
                    intersectEncoder.setAccelerationStructure(accel, bufferIndex: 5)
                    
                    if #available(macOS 13.0, iOS 16.0, *) {
                        intersectEncoder.useResources(self.primitiveAccelerationStructures, usage: .read)
                    } else {
                        for pas in self.primitiveAccelerationStructures {
                            intersectEncoder.useResource(pas, usage: .read)
                        }
                    }
                    if let descBuf = self.iasDescriptorBuffer {
                        intersectEncoder.useResource(descBuf, usage: .read)
                    }
                    
                    if let analyticBuf = self.analyticShapeBuffer {
                        intersectEncoder.setBuffer(analyticBuf, offset: 0, index: 6)
                        var count = self.gpuAnalyticShapeCount
                        intersectEncoder.setBytes(&count, length: MemoryLayout<UInt32>.size, index: 7)
                    }
                    intersectEncoder.setBuffer(instBuf, offset: 0, index: 8)
                    intersectEncoder.setBuffer(matBuf, offset: 0, index: 9)
                    intersectEncoder.setBuffer(iBuf, offset: 0, index: 10)
                    intersectEncoder.setBuffer(uvBuf, offset: 0, index: 11)
                    if !self.textures.isEmpty {
                        intersectEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                    }

                    let intersectThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let intersectTgWidth = max(1, min(intersectThreadsPerThreadgroupWidth, nPixels))
                    let intersectThreadgroup = MTLSize(width: intersectTgWidth, height: 1, depth: 1)
                    intersectEncoder.dispatchThreads(intersectThreads, threadsPerThreadgroup: intersectThreadgroup)
                    intersectEncoder.endEncoding()

                    // Capture primary depth AOV for MetalFX denoiser (bounce 0 only)
                    if bounce == 0, let dnsr = denoiser, let aovPipeline = capturePrimaryAOVPipeline {
                        let aovEncoder = commandBuffer.makeComputeCommandEncoder()!
                        aovEncoder.setComputePipelineState(aovPipeline)
                        aovEncoder.setBuffer(hitBuffer, offset: 0, index: 0)
                        aovEncoder.setTexture(dnsr.depthTexture, index: 0)
                        aovEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: 1)
                        aovEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadgroupSize(for: aovPipeline))
                        aovEncoder.endEncoding()
                    }

                    // Kernel B1.5: Medium queue pass applies transmittance along the intersected segment.
                    let compactMediumEncoder = commandBuffer.makeComputeCommandEncoder()!
                    compactMediumEncoder.setComputePipelineState(compactMediumRaysPipeline)
                    compactMediumEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    compactMediumEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 1)
                    compactMediumEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 2)
                    compactMediumEncoder.setBuffer(mediumRayIndexBuffer, offset: 0, index: 3)
                    compactMediumEncoder.setBuffer(mediumRayCountBuffer, offset: 0, index: 4)
                    compactMediumEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 5)
                    let compactMediumThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let compactMediumTgWidth = max(1, min(compactMediumThreadsPerThreadgroupWidth, nPixels))
                    let compactMediumThreadgroup = MTLSize(width: compactMediumTgWidth, height: 1, depth: 1)
                    compactMediumEncoder.dispatchThreads(compactMediumThreads, threadsPerThreadgroup: compactMediumThreadgroup)
                    compactMediumEncoder.endEncoding()

                    let processMediumEncoder = commandBuffer.makeComputeCommandEncoder()!
                    processMediumEncoder.setComputePipelineState(processMediumRaysPipeline)
                    processMediumEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    processMediumEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                    processMediumEncoder.setBuffer(mediumRayIndexBuffer, offset: 0, index: 2)
                    processMediumEncoder.setBuffer(mediumRayCountBuffer, offset: 0, index: 3)
                    var mediumQueueCapacity = UInt32(nPixels)
                    processMediumEncoder.setBytes(&mediumQueueCapacity, length: MemoryLayout<UInt32>.size, index: 4)
                    processMediumEncoder.setBuffer(mediumBuffer, offset: 0, index: 5)
                    processMediumEncoder.setBytes(&mediumSlotCount, length: MemoryLayout<UInt32>.size, index: 6)
                    processMediumEncoder.setBuffer(mediumDebugCountBuffer, offset: 0, index: 7)
                    processMediumEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: 8)
                    processMediumEncoder.setBuffer(lightBuffer!, offset: 0, index: 9)
                    var lightCountMedium = self.gpuLightCount
                    processMediumEncoder.setBytes(&lightCountMedium, length: MemoryLayout<UInt32>.size, index: 10)
                    processMediumEncoder.setBuffer(self.lightPMFBuffer ?? lightBuffer!, offset: 0, index: 11)
                    processMediumEncoder.setBuffer(self.lightBVHNodeBuffer, offset: 0, index: 23)
                    processMediumEncoder.setBuffer(self.lightToBVHIndexBuffer, offset: 0, index: 26)
                    processMediumEncoder.setBuffer(shadowRayBuffer, offset: 0, index: 12)
                    processMediumEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: 13)
                    var shadowQueueCapacityMedium = UInt32(nPixels)
                    processMediumEncoder.setBytes(&shadowQueueCapacityMedium, length: MemoryLayout<UInt32>.size, index: 14)
                    var pathDepthMedium = UInt32(bounce)
                    processMediumEncoder.setBytes(&pathDepthMedium, length: MemoryLayout<UInt32>.size, index: 15)
                    processMediumEncoder.setBuffer(emissiveTriBuf, offset: 0, index: 16)
                    processMediumEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: 17)
                    processMediumEncoder.setBuffer(emissivePrimMapBuf, offset: 0, index: 18)
                    var emissiveTriCountMedium = self.emissiveTriangleCount
                    processMediumEncoder.setBytes(&emissiveTriCountMedium, length: MemoryLayout<UInt32>.size, index: 19)
                    var rngSeedMedium = UInt32(truncatingIfNeeded: UInt32(bounce * 3521))
                    processMediumEncoder.setBytes(&rngSeedMedium, length: MemoryLayout<UInt32>.size, index: 20)
                    processMediumEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 21) // Active ray capacity
                    processMediumEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 22) // Output for new active rays
                    // Bind 3D medium grids: density, rgbgrid sigma, Lescale, and temperature.
                    for i in 0..<8 {
                        if i < densityTextures.count {
                            processMediumEncoder.setTexture(densityTextures[i], index: i)
                        } else {
                            processMediumEncoder.setTexture(dummyDensityTexture, index: i)
                        }
                    }
                    // Bind environment map and CDF buffers for medium NEE
                    processMediumEncoder.setTexture(self.environmentMap, index: 8)
                    if !self.textures.isEmpty {
                        let textureCount = min(self.textures.count, 119)
                        processMediumEncoder.setTextures(self.textures, range: 9..<(9 + textureCount))
                    }
                    processMediumEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? lightBuffer!, offset: 0, index: 24)
                    processMediumEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? lightBuffer!, offset: 0, index: 25)
                    processMediumEncoder.setBuffer(majorantGridBuffer, offset: 0, index: 27)
                    processMediumEncoder.setBuffer(pixelBuffer, offset: 0, index: 28)
                    processMediumEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: 29)
                    processMediumEncoder.setBuffer(self.spectralConductorBuffer ?? mediumDebugCountBuffer, offset: 0, index: 30)

                    let mediumThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let mediumTgWidth = max(1, min(processMediumThreadsPerThreadgroupWidth, nPixels))
                    let mediumThreadgroup = MTLSize(width: mediumTgWidth, height: 1, depth: 1)
                    processMediumEncoder.dispatchThreads(mediumThreads, threadsPerThreadgroup: mediumThreadgroup)
                    processMediumEncoder.endEncoding()

                    let nullBoundaryEncoder = commandBuffer.makeComputeCommandEncoder()!
                    nullBoundaryEncoder.setComputePipelineState(continueNullBoundaryHitsPipeline)
                    nullBoundaryEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    nullBoundaryEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                    nullBoundaryEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 2)
                    nullBoundaryEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 3)
                    nullBoundaryEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 4)
                    nullBoundaryEncoder.setBuffer(instBuf, offset: 0, index: 5)
                    nullBoundaryEncoder.setBuffer(vBuf, offset: 0, index: 6)
                    nullBoundaryEncoder.setBuffer(iBuf, offset: 0, index: 7)
                    nullBoundaryEncoder.setBuffer(mediumRayCountBuffer, offset: 0, index: 8)
                    let nullBoundaryThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let nullBoundaryTgWidth = max(1, min(nullBoundaryThreadsPerThreadgroupWidth, nPixels))
                    let nullBoundaryThreadgroup = MTLSize(width: nullBoundaryTgWidth, height: 1, depth: 1)
                    nullBoundaryEncoder.dispatchThreads(nullBoundaryThreads, threadsPerThreadgroup: nullBoundaryThreadgroup)
                    nullBoundaryEncoder.endEncoding()

                    // Kernel B2: Escaped-ray handling in a dedicated stage.
                    let escapedEncoder = commandBuffer.makeComputeCommandEncoder()!
                    escapedEncoder.setComputePipelineState(handleEscapedRaysPipeline)
                    escapedEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    escapedEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                    escapedEncoder.setBuffer(pixelBuffer, offset: 0, index: 2)
                    escapedEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 3)
                    escapedEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 4)
                    escapedEncoder.setBuffer(lightBuffer!, offset: 0, index: 5)
                    var lightCountValue = self.gpuLightCount
                    escapedEncoder.setBytes(&lightCountValue, length: MemoryLayout<UInt32>.size, index: 6)
                    escapedEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 7)
                    // Always bind buffers for argument validation, even if no env-map CDFs exist.
                    escapedEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? lightBuffer!, offset: 0, index: 8)
                    escapedEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? lightBuffer!, offset: 0, index: 9)
                    escapedEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: 10)
                    var pathDepthEscaped = UInt32(bounce)
                    escapedEncoder.setBytes(&pathDepthEscaped, length: MemoryLayout<UInt32>.size, index: 11)
                    escapedEncoder.setBuffer(self.lightPMFBuffer ?? lightBuffer!, offset: 0, index: 12)
                    escapedEncoder.setBuffer(self.lightBVHNodeBuffer, offset: 0, index: 23)
                    escapedEncoder.setBuffer(self.lightToBVHIndexBuffer, offset: 0, index: 26)
                    escapedEncoder.setTexture(self.environmentMap, index: 0)
                    let escapedThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let escapedTgWidth = max(1, min(escapedThreadsPerThreadgroupWidth, nPixels))
                    let escapedThreadgroup = MTLSize(width: escapedTgWidth, height: 1, depth: 1)
                    escapedEncoder.dispatchThreads(escapedThreads, threadsPerThreadgroup: escapedThreadgroup)
                    escapedEncoder.endEncoding()

                    // Kernel B3: Handle emissive intersections.
                    let emissiveEncoder = commandBuffer.makeComputeCommandEncoder()!
                    emissiveEncoder.setComputePipelineState(handleEmissiveHitsPipeline)
                    emissiveEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    emissiveEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                    emissiveEncoder.setBuffer(pixelBuffer, offset: 0, index: 2)
                    emissiveEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 3)
                    emissiveEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 4)
                    emissiveEncoder.setBuffer(matBuf, offset: 0, index: 5)
                    emissiveEncoder.setBuffer(instBuf, offset: 0, index: 6)
                    var emissiveTriCount = self.emissiveTriangleCount
                    emissiveEncoder.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.size, index: 7)
                    emissiveEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 8)
                    emissiveEncoder.setBuffer(emissiveTriBuf, offset: 0, index: 9)
                    emissiveEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: 10)
                    emissiveEncoder.setBuffer(emissivePrimMapBuf, offset: 0, index: 11)
                    var emissivePrimCount = self.emissivePrimitiveCount
                    emissiveEncoder.setBytes(&emissivePrimCount, length: MemoryLayout<UInt32>.size, index: 12)
                    emissiveEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: 13)
                    var pathDepthEmissive = UInt32(bounce)
                    emissiveEncoder.setBytes(&pathDepthEmissive, length: MemoryLayout<UInt32>.size, index: 14)
                    emissiveEncoder.setBuffer(lightBuffer!, offset: 0, index: 15)
                    var lightCountEmissive = self.gpuLightCount
                    emissiveEncoder.setBytes(&lightCountEmissive, length: MemoryLayout<UInt32>.size, index: 16)
                    emissiveEncoder.setBuffer(self.lightPMFBuffer ?? lightBuffer!, offset: 0, index: 17)
                    emissiveEncoder.setBuffer(self.lightBVHNodeBuffer, offset: 0, index: 23)
                    emissiveEncoder.setBuffer(self.lightToBVHIndexBuffer, offset: 0, index: 26)
                    emissiveEncoder.setBuffer(emissiveTriToLightBuf, offset: 0, index: 18)
                    let emissiveThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let emissiveTgWidth = max(1, min(emissiveThreadsPerThreadgroupWidth, nPixels))
                    let emissiveThreadgroup = MTLSize(width: emissiveTgWidth, height: 1, depth: 1)
                    emissiveEncoder.dispatchThreads(emissiveThreads, threadsPerThreadgroup: emissiveThreadgroup)
                    emissiveEncoder.endEncoding()

                    // Kernel B4: Compact only true surface hits for queued shading.
                    // This acts as an adapter, transforming the Array of Structures (AOS) payload (GPU_Ray/GPU_Intersection)
                    // into Structure of Arrays (SOA) style execution queues based on material type.
                    let compactHitsBlit = commandBuffer.makeBlitCommandEncoder()!
                    compactHitsBlit.fill(buffer: matteHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: mirrorHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: glassHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: metalHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: plasticCoatedHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: hairHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: measuredHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.endEncoding()

                    let compactHitsEncoder = commandBuffer.makeComputeCommandEncoder()!
                    compactHitsEncoder.setComputePipelineState(compactSurfaceHitsPipeline)
                    compactHitsEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                    compactHitsEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                    compactHitsEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: 2)
                    compactHitsEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: 3)
                    compactHitsEncoder.setBuffer(matBuf, offset: 0, index: 4)
                    compactHitsEncoder.setBuffer(instBuf, offset: 0, index: 5)
                    compactHitsEncoder.setBuffer(matteHitIndexBuffer, offset: 0, index: 6)
                    compactHitsEncoder.setBuffer(matteHitCountBuffer, offset: 0, index: 7)
                    compactHitsEncoder.setBuffer(mirrorHitIndexBuffer, offset: 0, index: 8)
                    compactHitsEncoder.setBuffer(mirrorHitCountBuffer, offset: 0, index: 9)
                    compactHitsEncoder.setBuffer(glassHitIndexBuffer, offset: 0, index: 10)
                    compactHitsEncoder.setBuffer(glassHitCountBuffer, offset: 0, index: 11)
                    compactHitsEncoder.setBuffer(metalHitIndexBuffer, offset: 0, index: 12)
                    compactHitsEncoder.setBuffer(metalHitCountBuffer, offset: 0, index: 13)
                    compactHitsEncoder.setBuffer(plasticCoatedHitIndexBuffer, offset: 0, index: 14)
                    compactHitsEncoder.setBuffer(plasticCoatedHitCountBuffer, offset: 0, index: 15)
                    compactHitsEncoder.setBuffer(hairHitIndexBuffer, offset: 0, index: 16)
                    compactHitsEncoder.setBuffer(hairHitCountBuffer, offset: 0, index: 17)
                    compactHitsEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: 18)
                    compactHitsEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: 19)
                    compactHitsEncoder.setBuffer(measuredHitIndexBuffer, offset: 0, index: 20)
                    compactHitsEncoder.setBuffer(measuredHitCountBuffer, offset: 0, index: 21)
                    if !self.textures.isEmpty {
                        compactHitsEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                    }
                    let compactHitThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let compactHitTgWidth = max(1, min(compactHitsThreadsPerThreadgroupWidth, nPixels))
                    let compactHitThreadgroup = MTLSize(width: compactHitTgWidth, height: 1, depth: 1)
                    compactHitsEncoder.dispatchThreads(compactHitThreads, threadsPerThreadgroup: compactHitThreadgroup)
                    compactHitsEncoder.endEncoding()
                    
                    // Kernel C: Execute specialized per-BSDF sub-queues
                    // By splitting the monolithic shade_surface mega-kernel into these specialized passes, 
                    // we avoid massive warp divergence and high register pressure. Elements in these queues 
                    // all execute the same BSDF logic, emulating PBRT-v4's SOA wavefront architecture.
                    let shadePasses: [(MTLComputePipelineState, MTLBuffer, MTLBuffer, Int)] = [
                        (shadeSurfaceMattePipeline, matteHitIndexBuffer, matteHitCountBuffer, shadeMatteThreadsPerThreadgroupWidth),
                        (shadeSurfaceMirrorPipeline, mirrorHitIndexBuffer, mirrorHitCountBuffer, shadeMirrorThreadsPerThreadgroupWidth),
                        (shadeSurfaceGlassPipeline, glassHitIndexBuffer, glassHitCountBuffer, shadeGlassThreadsPerThreadgroupWidth),
                        (shadeSurfaceMetalPipeline, metalHitIndexBuffer, metalHitCountBuffer, shadeMetalThreadsPerThreadgroupWidth),
                        (shadeSurfacePlasticCoatedPipeline, plasticCoatedHitIndexBuffer, plasticCoatedHitCountBuffer, shadePlasticCoatedThreadsPerThreadgroupWidth),
                        (shadeSurfaceHairPipeline, hairHitIndexBuffer, hairHitCountBuffer, shadeHairThreadsPerThreadgroupWidth)
                    ]
                    
                    var shadowCapacityValue = UInt32(shadowQueueCapacity)

                    for (shadePipeline, hitIdxBuf, hitCountBuf, tgWidth) in shadePasses {
                        let shadeEncoder = commandBuffer.makeComputeCommandEncoder()!
                        shadeEncoder.setComputePipelineState(shadePipeline)
                        shadeEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                        shadeEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                        shadeEncoder.setBuffer(pixelBuffer, offset: 0, index: 2)
                        shadeEncoder.setBuffer(self.lightPMFBuffer ?? lightBuffer!, offset: 0, index: 3)
                        shadeEncoder.setBuffer(vBuf, offset: 0, index: 4)
                        shadeEncoder.setBuffer(iBuf, offset: 0, index: 5)
                        shadeEncoder.setBuffer(nBuf, offset: 0, index: 13)
                        shadeEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: 6)
                        shadeEncoder.setBuffer(lightBuffer!, offset: 0, index: 7)
                        var lCount = self.gpuLightCount
                        shadeEncoder.setBytes(&lCount, length: MemoryLayout<UInt32>.size, index: 8)
                        shadeEncoder.setBuffer(matBuf, offset: 0, index: 9)
                        shadeEncoder.setAccelerationStructure(accel, bufferIndex: 10)

                        if #available(macOS 13.0, iOS 16.0, *) {
                            shadeEncoder.useResources(self.primitiveAccelerationStructures, usage: .read)
                        } else {
                            for pas in self.primitiveAccelerationStructures {
                                shadeEncoder.useResource(pas, usage: .read)
                            }
                        }
                        if let descBuf = self.iasDescriptorBuffer {
                            shadeEncoder.useResource(descBuf, usage: .read)
                        }

                        shadeEncoder.setBuffer(instBuf, offset: 0, index: 11)
                        shadeEncoder.setBuffer(uvBuf, offset: 0, index: 12)

                        if !self.textures.isEmpty {
                            shadeEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                        }
                        shadeEncoder.setTexture(self.environmentMap, index: 127)
                        shadeEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? lightBuffer!, offset: 0, index: 14)
                        shadeEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? lightBuffer!, offset: 0, index: 15)
                        shadeEncoder.setBuffer(emissiveTriBuf, offset: 0, index: 16)
                        var emissiveCount = self.emissiveTriangleCount
                        shadeEncoder.setBytes(&emissiveCount, length: MemoryLayout<UInt32>.size, index: 17)
                        shadeEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: 18)
                        var emissiveSamples = self.emissiveNEESamples
                        shadeEncoder.setBytes(&emissiveSamples, length: MemoryLayout<UInt32>.size, index: 19)
                        var pathDepthValue = UInt32(bounce)
                        shadeEncoder.setBytes(&pathDepthValue, length: MemoryLayout<UInt32>.size, index: 20)
                        shadeEncoder.setBuffer(hitIdxBuf, offset: 0, index: 21)
                        shadeEncoder.setBuffer(hitCountBuf, offset: 0, index: 22)
                        var hitQueueCapacity = UInt32(nPixels)
                        shadeEncoder.setBytes(&hitQueueCapacity, length: MemoryLayout<UInt32>.size, index: 23)
                        shadeEncoder.setBuffer(shadowRayBuffer, offset: 0, index: 24)
                        shadeEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: 25)
                        // Use inline visibility for direct lighting. The separate queued shadow
                        // trace kernel currently reports all pavilion daylight rays visible.
                        var enableQueuedShadow: UInt32 = 0
                        shadeEncoder.setBytes(&enableQueuedShadow, length: MemoryLayout<UInt32>.size, index: 26)
                        shadeEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: 27)
                        shadeEncoder.setBuffer(shadowOverflowCountBuffer, offset: 0, index: 28)
                        // Buffer 29: spectral conductor data for metal shader, debug counters for others
                        if shadePipeline === shadeSurfaceMetalPipeline, let scBuf = self.spectralConductorBuffer {
                            shadeEncoder.setBuffer(scBuf, offset: 0, index: 29)
                        } else {
                            shadeEncoder.setBuffer(mediumDebugCountBuffer, offset: 0, index: 29)
                        }
                        shadeEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: 30)

                        let shadeThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let shadeTgWidth = max(1, min(tgWidth, nPixels))
                        let shadeThreadgroup = MTLSize(width: shadeTgWidth, height: 1, depth: 1)
                        shadeEncoder.dispatchThreads(shadeThreads, threadsPerThreadgroup: shadeThreadgroup)
                        shadeEncoder.endEncoding()
                    }

                    // Kernel C2: Measured material shade pass (separate to bind BRDF buffer at index 29)
                    if hasMeasuredMaterials, let measuredPipeline = shadeSurfaceMeasuredPipeline,
                       let brdfBuf = self.measuredBRDFBuffer {
                        let mEncoder = commandBuffer.makeComputeCommandEncoder()!
                        mEncoder.setComputePipelineState(measuredPipeline)
                        mEncoder.setBuffer(rayBuffer, offset: 0, index: 0)
                        mEncoder.setBuffer(hitBuffer, offset: 0, index: 1)
                        mEncoder.setBuffer(pixelBuffer, offset: 0, index: 2)
                        mEncoder.setBuffer(self.lightPMFBuffer ?? lightBuffer!, offset: 0, index: 3)
                        mEncoder.setBuffer(vBuf, offset: 0, index: 4)
                        mEncoder.setBuffer(iBuf, offset: 0, index: 5)
                        mEncoder.setBuffer(nBuf, offset: 0, index: 13)
                        mEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: 6)
                        mEncoder.setBuffer(lightBuffer!, offset: 0, index: 7)
                        var lCount = self.gpuLightCount
                        mEncoder.setBytes(&lCount, length: MemoryLayout<UInt32>.size, index: 8)
                        mEncoder.setBuffer(matBuf, offset: 0, index: 9)
                        mEncoder.setAccelerationStructure(accel, bufferIndex: 10)
                        if #available(macOS 13.0, iOS 16.0, *) {
                            mEncoder.useResources(self.primitiveAccelerationStructures, usage: .read)
                        } else {
                            for pas in self.primitiveAccelerationStructures {
                                mEncoder.useResource(pas, usage: .read)
                            }
                        }
                        if let descBuf = self.iasDescriptorBuffer {
                            mEncoder.useResource(descBuf, usage: .read)
                        }
                        mEncoder.setBuffer(instBuf, offset: 0, index: 11)
                        mEncoder.setBuffer(uvBuf, offset: 0, index: 12)
                        if !self.textures.isEmpty {
                            mEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                        }
                        mEncoder.setTexture(self.environmentMap, index: 127)
                        mEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? lightBuffer!, offset: 0, index: 14)
                        mEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? lightBuffer!, offset: 0, index: 15)
                        mEncoder.setBuffer(emissiveTriBuf, offset: 0, index: 16)
                        var emissiveCount = self.emissiveTriangleCount
                        mEncoder.setBytes(&emissiveCount, length: MemoryLayout<UInt32>.size, index: 17)
                        mEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: 18)
                        var emissiveSamples = self.emissiveNEESamples
                        mEncoder.setBytes(&emissiveSamples, length: MemoryLayout<UInt32>.size, index: 19)
                        var pathDepthValue = UInt32(bounce)
                        mEncoder.setBytes(&pathDepthValue, length: MemoryLayout<UInt32>.size, index: 20)
                        mEncoder.setBuffer(measuredHitIndexBuffer, offset: 0, index: 21)
                        mEncoder.setBuffer(measuredHitCountBuffer, offset: 0, index: 22)
                        var hitQueueCapacity = UInt32(nPixels)
                        mEncoder.setBytes(&hitQueueCapacity, length: MemoryLayout<UInt32>.size, index: 23)
                        mEncoder.setBuffer(shadowRayBuffer, offset: 0, index: 24)
                        mEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: 25)
                        // Use inline visibility for direct lighting. The separate queued shadow
                        // trace kernel currently reports all pavilion daylight rays visible.
                        var enableQueuedShadow: UInt32 = 0
                        mEncoder.setBytes(&enableQueuedShadow, length: MemoryLayout<UInt32>.size, index: 26)
                        mEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: 27)
                        mEncoder.setBuffer(shadowOverflowCountBuffer, offset: 0, index: 28)
                        // Index 29: measured BRDF data buffer (replaces mediumDebugCounters)
                        mEncoder.setBuffer(brdfBuf, offset: 0, index: 29)
                        mEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: 30)

                        let shadeThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let shadeTgWidth = max(1, min(shadeMeasuredThreadsPerThreadgroupWidth, nPixels))
                        let shadeThreadgroup = MTLSize(width: shadeTgWidth, height: 1, depth: 1)
                        mEncoder.dispatchThreads(shadeThreads, threadsPerThreadgroup: shadeThreadgroup)
                        mEncoder.endEncoding()
                    }

                    // Kernel D/E: Trace queued shadow rays and accumulate visible contributions.
                    let traceEncoder = commandBuffer.makeComputeCommandEncoder()!
                    traceEncoder.setComputePipelineState(traceShadowRaysPipeline)
                    traceEncoder.setBuffer(shadowRayBuffer, offset: 0, index: 0)
                    traceEncoder.setBuffer(shadowVisibilityBuffer, offset: 0, index: 1)
                    traceEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: 2)
                    traceEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: 3)
                    traceEncoder.setAccelerationStructure(accel, bufferIndex: 4)
                    if let analyticBuf = self.analyticShapeBuffer {
                        traceEncoder.setBuffer(analyticBuf, offset: 0, index: 5)
                        var count = self.gpuAnalyticShapeCount
                        traceEncoder.setBytes(&count, length: MemoryLayout<UInt32>.size, index: 6)
                    }
                    traceEncoder.setBuffer(instBuf, offset: 0, index: 7)
                    traceEncoder.setBuffer(matBuf, offset: 0, index: 8)
                    traceEncoder.setBuffer(iBuf, offset: 0, index: 9)
                    traceEncoder.setBuffer(uvBuf, offset: 0, index: 10)
                    if !self.textures.isEmpty {
                        traceEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                    }
                    let shadowThreads = MTLSize(width: shadowQueueCapacity, height: 1, depth: 1)
                    let shadowTgWidth = max(1, min(traceShadowThreadsPerThreadgroupWidth, shadowQueueCapacity))
                    let shadowThreadgroup = MTLSize(width: shadowTgWidth, height: 1, depth: 1)
                    traceEncoder.dispatchThreads(shadowThreads, threadsPerThreadgroup: shadowThreadgroup)
                    traceEncoder.endEncoding()

                    let accumulateEncoder = commandBuffer.makeComputeCommandEncoder()!
                    accumulateEncoder.setComputePipelineState(accumulateShadowContributionsPipeline)
                    accumulateEncoder.setBuffer(shadowRayBuffer, offset: 0, index: 0)
                    accumulateEncoder.setBuffer(shadowVisibilityBuffer, offset: 0, index: 1)
                    accumulateEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: 2)
                    accumulateEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: 3)
                    accumulateEncoder.setBuffer(pixelBuffer, offset: 0, index: 4)
                    accumulateEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: 5)
                    accumulateEncoder.setBuffer(mediumBuffer, offset: 0, index: 6)
                    accumulateEncoder.setBytes(&mediumSlotCount, length: MemoryLayout<UInt32>.size, index: 7)
                    let accumulateTgWidth = max(1, min(accumulateShadowThreadsPerThreadgroupWidth, shadowQueueCapacity))
                    let accumulateThreadgroup = MTLSize(width: accumulateTgWidth, height: 1, depth: 1)
                    accumulateEncoder.dispatchThreads(shadowThreads, threadsPerThreadgroup: accumulateThreadgroup)
                    accumulateEncoder.endEncoding()

                    if shouldCancel?() == true {
                        return
                    }
                    commandBuffer.commit()
                    commandBuffer.waitUntilCompleted()

                    let matteCount = matteHitCountBuffer.contents().load(as: UInt32.self)
                    let mirrorCount = mirrorHitCountBuffer.contents().load(as: UInt32.self)
                    let glassCount = glassHitCountBuffer.contents().load(as: UInt32.self)
                    let metalCount = metalHitCountBuffer.contents().load(as: UInt32.self)
                    let plasticCoatedCount = plasticCoatedHitCountBuffer.contents().load(as: UInt32.self)
                    let hairCount = hairHitCountBuffer.contents().load(as: UInt32.self)
                    let surfaceHitCount = matteCount + mirrorCount + glassCount + metalCount + plasticCoatedCount + hairCount

                    if diagnostics.gpuReadbacksEnabled && s == 0 && bounce == 0 {
                        let activeCount = activeRayCountBuffer.contents().load(as: UInt32.self)
                        let shadowCount = shadowRayCountBuffer.contents().load(as: UInt32.self)
                        diagnostics.log(.debug, "[PIPELINE DEBUG] s=\(s) bounce=\(bounce): Active rays: \(activeCount)")
                        diagnostics.log(.debug, "[PIPELINE DEBUG] gpuLightCount=\(self.gpuLightCount) shadowQueueCapacity=\(shadowQueueCapacity)")
                        diagnostics.log(.debug, "[PIPELINE DEBUG] Matte=\(matteCount) Mirror=\(mirrorCount) Glass=\(glassCount) Metal=\(metalCount) Plastic=\(plasticCoatedCount) Hair=\(hairCount) Total=\(surfaceHitCount)")
                        diagnostics.log(.debug, "[PIPELINE DEBUG] Shadow rays created: \(shadowCount)")

                        // Shadow visibility buffers are .storageModePrivate, skip CPU readback

                        // Check a few pixels
                        let pixelPtr = pixelBuffer.contents().assumingMemoryBound(to: GPU_FilmPixel.self)
                        for i in [nPixels/2, nPixels/2 + 1, nPixels/2 + 2] {
                            let px = pixelPtr[i]
                            diagnostics.log(.debug, "[PIPELINE DEBUG] Pixel[\(i)]: color=(\(px.color.x), \(px.color.y), \(px.color.z), \(px.color.w))")
                        }
                    }

                    if diagnostics.allows(.summary) {
                        let shadowOverflowCount = shadowOverflowCountBuffer.contents().load(as: UInt32.self)
                        if shadowOverflowCount > 0 {
                            diagnostics.log("[WavefrontIntegrator] Shadow queue overflow at bounce \(bounce): \(shadowOverflowCount) rays spilled to inline fallback.")
                        }
                    }
                    // Print shadow ray count for first sample, first few bounces
                    if diagnostics.gpuReadbacksEnabled && s == 0 && bounce <= 4 {
                        let shadowCount = shadowRayCountBuffer.contents().load(as: UInt32.self)
                        diagnostics.log(.debug, "[SHADOW DEBUG] s=\(s) bounce=\(bounce): shadowRays=\(shadowCount)")
                    }
                    // Medium debug counters are host readbacks, so keep them out of normal rendering.
                    if diagnostics.gpuReadbacksEnabled && s == 0 && bounce <= 4 {
                        let mediumDebug = mediumDebugCountBuffer.contents().assumingMemoryBound(to: UInt32.self)
                        let total = mediumDebug[0]
                        let homog = mediumDebug[1]
                        let grid = mediumDebug[2]
                        let gridScatter = mediumDebug[3]
                        let gridPass = mediumDebug[4]
                        let gridMajZero = mediumDebug[5]
                        let matteShadeReached = mediumDebug[6]
                        let lightCountNonzero = mediumDebug[7]
                        if total > 0 {
                            diagnostics.log(.debug, "[MediumDebug] s=\(s) bounce=\(bounce): total=\(total) homog=\(homog) grid=\(grid) scatter=\(gridScatter) pass=\(gridPass) majZero=\(gridMajZero)")
                        }
                        diagnostics.log(.debug, "[SHADE DEBUG] s=\(s) bounce=\(bounce): matteShadeReached=\(matteShadeReached) lightCountNonzero=\(lightCountNonzero)")
                        if s == 0 && bounce == 0 {
                            let falloffPositiveCount = mediumDebug[8]
                            let spotTotalCount = mediumDebug[9]
                            let falloffFullCount = mediumDebug[10]
                            let capturedFlag = mediumDebug[11]
                            let capturedLiX = Float(bitPattern: mediumDebug[12])
                            let capturedFalloff = Float(bitPattern: mediumDebug[13])
                            let capturedCosTheta = Float(bitPattern: mediumDebug[14])
                            let capturedDist = Float(bitPattern: mediumDebug[15])
                            diagnostics.log(.debug, "[GPU SPOT] spotThreads=\(spotTotalCount) falloffPositive=\(falloffPositiveCount) falloff>=1=\(falloffFullCount)")
                            if capturedFlag > 0 {
                                diagnostics.log(.debug, "[GPU SPOT CAPTURED] Li.x=\(capturedLiX) unoccluded.x=\(capturedFalloff) cosTheta(n.L)=\(capturedCosTheta) fCosW.x=\(capturedDist)")
                            }
                        }
                    }
                    // Must also check medium ray count: medium-scattered rays are still
                    // active (new direction, distance=-1) but don't contribute to
                    // surfaceHitCount. Without this check, the bounce loop terminates
                    // prematurely for volume-heavy scenes like disney-cloud.
                    let mediumRayCount = mediumRayCountBuffer.contents().load(as: UInt32.self)
                    if surfaceHitCount == 0 && mediumRayCount == 0 {
                        break
                    }
                }

                // Read back to Film for live preview (throttle readbacks for performance?)
                // We'll read back every sample for simplicity and real-time accuracy since UI updates are throttled inside ContentView anyway.
                if shouldCancel?() == true { return }

                // MetalFX temporal denoise pass
                if let dnsr = denoiser, let denoisedBuf = denoisedPixelBuffer,
                   let preparePipeline = prepareDenoiserInputPipeline,
                   let writePipeline = writeDenoiserOutputPipeline {
                    let denoiseCmd = context.commandQueue.makeCommandBuffer()!

                    // Prepare: copy averaged color from pixelBuffer → colorInputTexture
                    let prepEncoder = denoiseCmd.makeComputeCommandEncoder()!
                    prepEncoder.setComputePipelineState(preparePipeline)
                    prepEncoder.setBuffer(pixelBuffer, offset: 0, index: 0)
                    prepEncoder.setTexture(dnsr.colorInputTexture, index: 0)
                    prepEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: 1)
                    var invSamples = 1.0 / Float(s + 1)
                    prepEncoder.setBytes(&invSamples, length: MemoryLayout<Float>.size, index: 2)
                    prepEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadgroupSize(for: preparePipeline))
                    prepEncoder.endEncoding()

                    // MetalFX temporal scaler
                    dnsr.encode(commandBuffer: denoiseCmd)

                    // Write back: colorOutputTexture → denoisedPixelBuffer (re-accumulated)
                    let writeEncoder = denoiseCmd.makeComputeCommandEncoder()!
                    writeEncoder.setComputePipelineState(writePipeline)
                    writeEncoder.setTexture(dnsr.colorOutputTexture, index: 0)
                    writeEncoder.setBuffer(denoisedBuf, offset: 0, index: 0)
                    writeEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: 1)
                    var sampleCountF = Float(s + 1)
                    writeEncoder.setBytes(&sampleCountF, length: MemoryLayout<Float>.size, index: 2)
                    writeEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadgroupSize(for: writePipeline))
                    writeEncoder.endEncoding()

                    denoiseCmd.commit()
                    denoiseCmd.waitUntilCompleted()

                    readBackToFilm(pixelBuffer: denoisedBuf,
                                   res: res,
                                   currentSamples: s + 1,
                                   rawPixelAccum: &rawPixelAccum,
                                   filmPixelAccum: &filmPixelAccum)
                } else {
                    readBackToFilm(pixelBuffer: pixelBuffer,
                                   res: res,
                                   currentSamples: s + 1,
                                   rawPixelAccum: &rawPixelAccum,
                                   filmPixelAccum: &filmPixelAccum)
                }
                
                progress?(Double(s + 1) / Double(totalSamples))
            }
        }

        // Return transient buffers to pool for reuse in subsequent render() calls
        returnToPool(rayBuffer, options: .storageModePrivate)
        returnToPool(hitBuffer, options: .storageModePrivate)
        returnToPool(pixelBuffer, options: .storageModeShared)
        returnToPool(activeRayIndexBuffer, options: .storageModePrivate)
        returnToPool(activeRayCountBuffer, options: .storageModeShared)
        returnToPool(matteHitIndexBuffer, options: .storageModePrivate)
        returnToPool(matteHitCountBuffer, options: .storageModeShared)
        returnToPool(mirrorHitIndexBuffer, options: .storageModePrivate)
        returnToPool(mirrorHitCountBuffer, options: .storageModeShared)
        returnToPool(glassHitIndexBuffer, options: .storageModePrivate)
        returnToPool(glassHitCountBuffer, options: .storageModeShared)
        returnToPool(metalHitIndexBuffer, options: .storageModePrivate)
        returnToPool(metalHitCountBuffer, options: .storageModeShared)
        returnToPool(plasticCoatedHitIndexBuffer, options: .storageModePrivate)
        returnToPool(plasticCoatedHitCountBuffer, options: .storageModeShared)
        returnToPool(hairHitIndexBuffer, options: .storageModePrivate)
        returnToPool(hairHitCountBuffer, options: .storageModeShared)
        returnToPool(measuredHitIndexBuffer, options: .storageModePrivate)
        returnToPool(measuredHitCountBuffer, options: .storageModeShared)
        returnToPool(mediumRayIndexBuffer, options: .storageModePrivate)
        returnToPool(mediumRayCountBuffer, options: .storageModeShared)
        returnToPool(shadowRayBuffer, options: .storageModePrivate)
        returnToPool(shadowVisibilityBuffer, options: .storageModePrivate)
        returnToPool(shadowRayCountBuffer, options: .storageModeShared)
        returnToPool(shadowOverflowCountBuffer, options: .storageModeShared)
    }
    
    private func readBackToFilm(pixelBuffer: MTLBuffer,
                                res: (x: Int, y: Int),
                                currentSamples: Int,
                                rawPixelAccum: inout [simd_float3],
                                filmPixelAccum: inout [simd_float3]) {
        let pixelPtr = pixelBuffer.contents().assumingMemoryBound(to: GPU_FilmPixel.self)
        let totalSamplesFloat = Float(currentSamples)
        let invW = totalSamplesFloat > 0.0 ? (1.0 / totalSamplesFloat) : 1.0
        let clampParameters = filmClampParameters()
        
        var globalRadianceSum: Float = 0.0
        var maxBrightness: Float = 0.0
        var hotPixels = 0
        var midPixels = 0
        var darkPixels = 0
        
        for y in 0..<res.y {
            for x in 0..<res.x {
                let idx = y * res.x + x
                let gpuPixel = pixelPtr[idx]
                let rawAccum = simd_float3(gpuPixel.color.x, gpuPixel.color.y, gpuPixel.color.z)
                let sampleContribution = rawAccum
                rawPixelAccum[idx] = rawAccum
                filmPixelAccum[idx] += clampMaxComponent(sampleContribution, clampParameters: clampParameters)
                
                let sumColor = Spectrumf(values: [
                    filmPixelAccum[idx].x,
                    filmPixelAccum[idx].y,
                    filmPixelAccum[idx].z,
                    1.0
                ])
                let avgColor = Spectrumf(values: [
                    filmPixelAccum[idx].x * invW,
                    filmPixelAccum[idx].y * invW,
                    filmPixelAccum[idx].z * invW,
                    1.0
                ])
                
                let brightness = (avgColor.values[0] + avgColor.values[1] + avgColor.values[2]) / 3.0
                globalRadianceSum += brightness
                
                if brightness > maxBrightness {
                    maxBrightness = brightness
                }
                
                if brightness > 1.0 { hotPixels += 1 }
                else if brightness > 0.2 { midPixels += 1 }
                else { darkPixels += 1 }
                
                // Keep raw accumulated radiance in Film storage and use sample count as weight.
                // This mirrors PBRT-style film semantics more closely than writing pre-averaged RGB.
                film.setPixel(x: x, y: y, L: sumColor, weight: totalSamplesFloat)
            }
        }
        
        if diagnostics.allows(.trace) {
            let finalAvg = globalRadianceSum / Float(res.x * res.y)
            let cx = res.x / 2, cy = res.y / 2
            let centerIdx = cy * res.x + cx
            let cpx = pixelPtr[centerIdx]
            let centerFilm = filmPixelAccum[centerIdx]
            diagnostics.log(.trace, "[DIAG] Sample \(currentSamples): center[\(cx),\(cy)] raw=(\(cpx.color.x), \(cpx.color.y), \(cpx.color.z), w=\(cpx.color.w)) filmAccum=(\(centerFilm.x), \(centerFilm.y), \(centerFilm.z)) avg=(\(centerFilm.x/Float(currentSamples)), \(centerFilm.y/Float(currentSamples)), \(centerFilm.z/Float(currentSamples)))")
            diagnostics.log(.trace, "GLOBAL INSTRUMENTATION [Sample \(currentSamples)]: Average Screen Brightness = \(finalAvg) | PEAK BRIGHTNESS = \(maxBrightness) | Pixels(Hot/Mid/Dark) = \(hotPixels)/\(midPixels)/\(darkPixels)")
        }
    }

    private func filmClampParameters() -> FilmClampParameters {
        let fallback = simd_float3x3(rows: [
            simd_float3(3.2406, -1.5372, -0.4986),
            simd_float3(-0.9689, 1.8758, 0.0415),
            simd_float3(0.0557, -0.2040, 1.0570)
        ])
        guard let rgb2specDataBuffer else {
            return FilmClampParameters(maxComponentValue: 0.0,
                                       outputFromSensor: fallback,
                                       sensorFromOutput: fallback.inverse)
        }
        let index = Self.sensorParamBase + Self.sensorMaxComponentOffset
        guard rgb2specDataBuffer.length >= (index + 1) * MemoryLayout<Float>.stride else {
            return FilmClampParameters(maxComponentValue: 0.0,
                                       outputFromSensor: fallback,
                                       sensorFromOutput: fallback.inverse)
        }
        let ptr = rgb2specDataBuffer.contents().assumingMemoryBound(to: Float.self)
        let matrix: simd_float3x3
        if rgb2specDataBuffer.length >= (Self.sensorParamBase + 10) * MemoryLayout<Float>.stride {
            matrix = simd_float3x3(rows: [
                simd_float3(ptr[Self.sensorParamBase + 1], ptr[Self.sensorParamBase + 2], ptr[Self.sensorParamBase + 3]),
                simd_float3(ptr[Self.sensorParamBase + 4], ptr[Self.sensorParamBase + 5], ptr[Self.sensorParamBase + 6]),
                simd_float3(ptr[Self.sensorParamBase + 7], ptr[Self.sensorParamBase + 8], ptr[Self.sensorParamBase + 9])
            ])
        } else {
            matrix = fallback
        }
        return FilmClampParameters(maxComponentValue: ptr[index],
                                   outputFromSensor: matrix,
                                   sensorFromOutput: matrix.inverse)
    }

    private func clampMaxComponent(_ rgbIn: simd_float3, clampParameters: FilmClampParameters) -> simd_float3 {
        guard clampParameters.maxComponentValue > 0.0 else { return rgbIn }
        var sensorRGB = clampParameters.sensorFromOutput * rgbIn
        let m = max(sensorRGB.x, max(sensorRGB.y, sensorRGB.z))
        if m > clampParameters.maxComponentValue {
            sensorRGB *= clampParameters.maxComponentValue / max(m, 1e-8)
        }
        return clampParameters.outputFromSensor * sensorRGB
    }

    private static func lightSamplerModeBits(_ strategy: String) -> UInt32 {
        switch strategy.lowercased() {
        case "uniform":
            return 1
        case "power":
            return 2
        case "bvh", "exhaustive":
            return 0
        default:
            return 0
        }
    }

    private static func defaultScreenWindow(for resolution: (x: Int, y: Int)) -> Bounds3f {
        let aspect = Float(max(1, resolution.x)) / Float(max(1, resolution.y))
        if aspect > 1.0 {
            return Bounds3f(Point3f(-aspect, -1, 0), Point3f(aspect, 1, 0))
        }
        let invAspect = 1.0 / max(1e-6, aspect)
        return Bounds3f(Point3f(-1, -invAspect, 0), Point3f(1, invAspect, 0))
    }
}

private func floatToFloat16(_ value: Float) -> UInt16 {
    let bits = value.bitPattern
    let sign = (bits >> 16) & 0x8000
    let exponent = Int((bits >> 23) & 0xFF) - 127
    let mantissa = bits & 0x007FFFFF

    if exponent > 15 {
        return UInt16(sign | 0x7C00)  // Inf
    } else if exponent < -14 {
        if exponent < -24 { return UInt16(sign) }  // zero
        let shift = -1 - exponent
        let m = (mantissa | 0x00800000) >> (shift + 13)
        return UInt16(sign | UInt32(m))
    } else {
        let e = UInt32(exponent + 15) << 10
        let m = mantissa >> 13
        return UInt16(sign | e | m)
    }
}
