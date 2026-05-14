import Metal
import MetalKit
import Foundation
import simd

private struct SPPMSceneLaunch {
    var bounds: simd_float4
    var rngSeed: UInt32
    var renderOptions: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

/// GPU SPPM (Stochastic Progressive Photon Mapping) integrator.
///
/// Reuses WavefrontIntegrator for geometry/AS building, then runs 5-phase
/// SPPM kernel loop: visible points → hash grid → photon tracing → stats update → film write.
public class SPPMIntegrator: Integrator {
    private static let rgb2specScaleCount = 64
    private static let rgb2specCoeffCount = 3 * 64 * 64 * 64 * 3
    private static let rgb2specTableStride = rgb2specScaleCount + rgb2specCoeffCount
    private static let rgb2specTableCount = 2
    private static let sensorParamBase = rgb2specTableStride * rgb2specTableCount
    private static let sensorModeOffset = 10
    private static let sensorLambdaMinOffset = 11
    private static let sensorLambdaMaxOffset = 12
    private static let sensorSampleCountOffset = 13
    private static let sensorMaxComponentOffset = 14
    private static let sensorCurveBaseOffset = 16
    private static let defaultRGBFromXYZ = simd_float3x3(rows: [
        simd_float3(3.2406, -1.5372, -0.4986),
        simd_float3(-0.9689, 1.8758, 0.0415),
        simd_float3(0.0557, -0.2040, 1.0570)
    ])

    private let wavefront: WavefrontIntegrator
    private let sppmSettings: SPPMSettings
    private let diagnostics: DiagnosticsLogger

    // SPPM pipelines
    private let generateVisiblePointsPipeline: MTLComputePipelineState
    private let buildHashGridPipeline: MTLComputePipelineState
    private let tracePhotonsPipeline: MTLComputePipelineState
    private let bdptConnectVisiblePointsPipeline: MTLComputePipelineState
    private let updateStatisticsPipeline: MTLComputePipelineState
    private let writeFilmPipeline: MTLComputePipelineState
    private let bdptMode: Bool

    private let sppmSampler: Sampler
    private let sppmFilm: Film
    private let sppmCamera: Camera
    private let sppmMaxDepth: Int
    private let sensorSettings: FilmSensorSettings

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                maxDepth: Int,
                sensorSettings: FilmSensorSettings = FilmSensorSettings(),
                sppmSettings: SPPMSettings = SPPMSettings(),
                bdptMode: Bool = false,
                diagnosticsOptions: RendererDiagnosticsOptions = .fromEnvironment()) throws {
        self.sppmSettings = sppmSettings
        self.bdptMode = bdptMode
        self.sppmSampler = sampler
        self.sppmFilm = film
        self.sppmCamera = camera
        self.sppmMaxDepth = maxDepth
        self.sensorSettings = sensorSettings
        self.diagnostics = DiagnosticsLogger(options: diagnosticsOptions)
        // Create wavefront integrator with 1-sample sampler for geometry building only
        let warmupSampler = IndependentSampler(samplesPerPixel: 1)
        let warmupFilm = Film(resolution: film.fullResolution,
                              diagonal: film.diagonal,
                              filename: film.filename,
                              filter: film.filter,
                              outputColorSpaceName: film.outputColorSpaceName,
                              sampleBoundsMin: film.sampleBoundsMin)
        self.wavefront = try WavefrontIntegrator(camera: camera,
                                                  sampler: warmupSampler,
                                                  film: warmupFilm,
                                                  maxDepth: maxDepth,
                                                  sensorSettings: sensorSettings,
                                                  diagnosticsOptions: diagnosticsOptions)

        let context = wavefront.context
        self.generateVisiblePointsPipeline = try context.makeComputePipelineState(functionName: "sppm_generate_visible_points")
        self.buildHashGridPipeline = try context.makeComputePipelineState(functionName: "sppm_build_hash_grid")
        self.tracePhotonsPipeline = try context.makeComputePipelineState(functionName: "sppm_trace_photons")
        self.bdptConnectVisiblePointsPipeline = try context.makeComputePipelineState(functionName: "bdpt_connect_visible_points")
        self.updateStatisticsPipeline = try context.makeComputePipelineState(functionName: "sppm_update_statistics")
        self.writeFilmPipeline = try context.makeComputePipelineState(functionName: "sppm_write_film")
    }

    private func threadgroupWidth1D(for pipeline: MTLComputePipelineState) -> Int {
        max(1, pipeline.threadExecutionWidth)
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

    private func sampleSensorCurve(channel: Int, lambda: Float, rgb2specData: [Float]) -> Float {
        let base = Self.sensorParamBase
        guard rgb2specData.count > base + Self.sensorCurveBaseOffset else {
            if let cie = Spectrumf.cieTables {
                let clamped = min(max(lambda, 360), 830)
                let x = clamped - 360
                let i0 = max(0, min(Int(floor(x)), cie.x.count - 2))
                let i1 = i0 + 1
                let t = x - Float(i0)
                switch channel {
                case 0: return cie.x[i0] + (cie.x[i1] - cie.x[i0]) * t
                case 1: return cie.y[i0] + (cie.y[i1] - cie.y[i0]) * t
                default: return cie.z[i0] + (cie.z[i1] - cie.z[i0]) * t
                }
            }
            return 0
        }

        let mode = rgb2specData[base + Self.sensorModeOffset]
        if mode < 0.5 {
            guard let cie = Spectrumf.cieTables else { return 0 }
            let clamped = min(max(lambda, 360), 830)
            let x = clamped - 360
            let i0 = max(0, min(Int(floor(x)), cie.x.count - 2))
            let i1 = i0 + 1
            let t = x - Float(i0)
            switch channel {
            case 0: return cie.x[i0] + (cie.x[i1] - cie.x[i0]) * t
            case 1: return cie.y[i0] + (cie.y[i1] - cie.y[i0]) * t
            default: return cie.z[i0] + (cie.z[i1] - cie.z[i0]) * t
            }
        }

        let lambdaMin = rgb2specData[base + Self.sensorLambdaMinOffset]
        let lambdaMax = rgb2specData[base + Self.sensorLambdaMaxOffset]
        let sampleCount = max(2, Int(rgb2specData[base + Self.sensorSampleCountOffset]))
        let clamped = min(max(lambda, lambdaMin), lambdaMax)
        let x = (clamped - lambdaMin) * (Float(sampleCount - 1) / max(1e-6, lambdaMax - lambdaMin))
        let i0 = max(0, min(Int(floor(x)), sampleCount - 2))
        let i1 = i0 + 1
        let t = x - Float(i0)
        let channelBase = base + Self.sensorCurveBaseOffset + channel * sampleCount
        let v0 = rgb2specData[channelBase + i0]
        let v1 = rgb2specData[channelBase + i1]
        return v0 + (v1 - v0) * t
    }

    private func spectralPacketToOutputRGB(_ values: simd_float4,
                                           wavelengths: GPU_SampledWavelengths,
                                           rgb2specData: [Float]) -> simd_float3 {
        var xyz = simd_float3.zero
        for i in 0..<4 {
            let pdf = wavelengths.pdf[i]
            guard pdf > 0 else { continue }
            let v = values[i] / pdf
            let lambda = wavelengths.lambda[i]
            xyz.x += v * sampleSensorCurve(channel: 0, lambda: lambda, rgb2specData: rgb2specData)
            xyz.y += v * sampleSensorCurve(channel: 1, lambda: lambda, rgb2specData: rgb2specData)
            xyz.z += v * sampleSensorCurve(channel: 2, lambda: lambda, rgb2specData: rgb2specData)
        }

        let imagingRatio: Float = rgb2specData.count > Self.sensorParamBase
            ? max(1e-6, rgb2specData[Self.sensorParamBase])
            : 1.0
        let sensorRGB = xyz * (imagingRatio * 0.25)

        let matrix: simd_float3x3
        if rgb2specData.count > Self.sensorParamBase + 9 {
            matrix = simd_float3x3(rows: [
                simd_float3(rgb2specData[Self.sensorParamBase + 1], rgb2specData[Self.sensorParamBase + 2], rgb2specData[Self.sensorParamBase + 3]),
                simd_float3(rgb2specData[Self.sensorParamBase + 4], rgb2specData[Self.sensorParamBase + 5], rgb2specData[Self.sensorParamBase + 6]),
                simd_float3(rgb2specData[Self.sensorParamBase + 7], rgb2specData[Self.sensorParamBase + 8], rgb2specData[Self.sensorParamBase + 9])
            ])
        } else {
            matrix = Self.defaultRGBFromXYZ
        }

        return Self.clampMaxComponent(matrix * sensorRGB, rgb2specData: rgb2specData)
    }

    private static func clampMaxComponent(_ rgbIn: simd_float3, rgb2specData: [Float]) -> simd_float3 {
        let matrix: simd_float3x3
        if rgb2specData.count > Self.sensorParamBase + 9 {
            matrix = simd_float3x3(rows: [
                simd_float3(rgb2specData[Self.sensorParamBase + 1], rgb2specData[Self.sensorParamBase + 2], rgb2specData[Self.sensorParamBase + 3]),
                simd_float3(rgb2specData[Self.sensorParamBase + 4], rgb2specData[Self.sensorParamBase + 5], rgb2specData[Self.sensorParamBase + 6]),
                simd_float3(rgb2specData[Self.sensorParamBase + 7], rgb2specData[Self.sensorParamBase + 8], rgb2specData[Self.sensorParamBase + 9])
            ])
        } else {
            matrix = Self.defaultRGBFromXYZ
        }
        var sensorRGB = matrix.inverse * rgbIn
        if rgb2specData.count > Self.sensorParamBase + Self.sensorMaxComponentOffset {
            let maxComponent = rgb2specData[Self.sensorParamBase + Self.sensorMaxComponentOffset]
            if maxComponent > 0 {
                let m = max(sensorRGB.x, max(sensorRGB.y, sensorRGB.z))
                if m > maxComponent {
                    sensorRGB *= maxComponent / max(m, 1e-8)
                }
            }
        }
        return matrix * sensorRGB
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)? = nil) {
        if shouldCancel?() == true { return }

        // Phase 0: Build reusable scene resources using WavefrontIntegrator's
        // infrastructure without tracing a separate wavefront sample.
        diagnostics.log("[SPPM] Building geometry via WavefrontIntegrator...")
        wavefront.render(scene: scene, progress: nil, shouldCancel: shouldCancel, buildOnly: true)
        diagnostics.log("[SPPM] Geometry built.")
        sppmFilm.clear()

        if shouldCancel?() == true { return }

        let context = wavefront.context
        let camera = sppmCamera
        let film = sppmFilm
        let res = film.fullResolution
        let nPixels = res.x * res.y
        let maxDepth = sppmMaxDepth

        // Validate required buffers exist
        guard let accel = wavefront.ias,
              let vBuf = wavefront.vertexBuffer,
              let nBuf = wavefront.normalBuffer,
              let iBuf = wavefront.indexBuffer,
              let uvBuf = wavefront.uvBuffer,
              let matBuf = wavefront.materialBuffer,
              let instBuf = wavefront.instanceDataBuffer,
              let lightBuf = wavefront.lightBuffer,
              let lightPMFBuf = wavefront.lightPMFBuffer,
              let emissiveTriBuf = wavefront.emissiveTriangleBuffer,
              let emissiveCDFBuf = wavefront.emissiveTriangleCDFBuffer,
              let emissivePrimMapBuf = wavefront.emissivePrimitiveToLightIndexBuffer,
              let rgb2specBuf = wavefront.rgb2specDataBuffer else {
            diagnostics.log("[SPPM] Error: Required geometry buffers not built.")
            return
        }
        let majorantBuf = wavefront.majorantGridBuffer ?? context.device.makeBuffer(length: MemoryLayout<Float>.stride, options: .storageModeShared)!
        let spectralMediumBuf = wavefront.spectralConductorBuffer ?? context.device.makeBuffer(length: MemoryLayout<Float>.stride, options: .storageModeShared)!
        let dummyDensityTex = wavefront.dummyDensityTexture3D ?? {
            let desc = MTLTextureDescriptor()
            desc.textureType = .type3D
            desc.pixelFormat = .r32Float
            desc.width = 1
            desc.height = 1
            desc.depth = 1
            desc.usage = [.shaderRead]
            desc.storageMode = .shared
            let tex = context.device.makeTexture(descriptor: desc)!
            var zero: Float = 0
            tex.replace(region: MTLRegion(origin: MTLOrigin(), size: MTLSize(width: 1, height: 1, depth: 1)),
                        mipmapLevel: 0, slice: 0, withBytes: &zero,
                        bytesPerRow: MemoryLayout<Float>.stride, bytesPerImage: MemoryLayout<Float>.stride)
            return tex
        }()

        // Compute scene bounds for grid and initial radius
        let worldBounds = scene.worldBound()
        let worldDiag = worldBounds.pMax - worldBounds.pMin
        let diagonal = simd_length(worldDiag.toSIMD3())
        let sceneCenter = simd_float3((worldBounds.pMin.x + worldBounds.pMax.x) * 0.5,
                                      (worldBounds.pMin.y + worldBounds.pMax.y) * 0.5,
                                      (worldBounds.pMin.z + worldBounds.pMax.z) * 0.5)
        let sceneRadius = max(diagonal * 0.5, 1.0)
        let rngSeed = UInt32(truncatingIfNeeded: Int64(sppmSettings.seed))
        let renderOptionBits: UInt32 = (scene.renderOptions.disablePixelJitter ? 1 : 0)
            | (scene.renderOptions.disableWavelengthJitter ? 2 : 0)
            | (scene.renderOptions.regularizePathBSDFs ? 4 : 0)
            | (Self.lightSamplerModeBits(scene.renderOptions.lightSamplerStrategy) << 3)
            | ((sppmSampler is IndependentSampler) ? 32 : 0)
        var sceneLaunch = SPPMSceneLaunch(bounds: simd_float4(sceneCenter.x, sceneCenter.y, sceneCenter.z, sceneRadius),
                                          rngSeed: rngSeed,
                                          renderOptions: renderOptionBits)

        // SPPM parameters
        let initialRadius = sppmSettings.initialRadius > 0 ? sppmSettings.initialRadius : 1.0
        let alpha = sppmSettings.alpha
        let photonsPerIteration = sppmSettings.photonsPerIteration > 0 ? sppmSettings.photonsPerIteration : nPixels
        let totalIterations = max(1, sppmSampler.samplesPerPixel)

        diagnostics.log("[SPPM] Initial radius: \(initialRadius)")
        diagnostics.log("[SPPM] Alpha: \(alpha)")
        diagnostics.log("[SPPM] Seed: \(sppmSettings.seed)")
        diagnostics.log("[SPPM] Photons/iteration: \(photonsPerIteration)")
        diagnostics.log("[SPPM] Iterations: \(totalIterations)")
        diagnostics.log("[SPPM] Resolution: \(res.x)x\(res.y) (\(nPixels) pixels)")

        // Allocate SPPM-specific buffers
        let vpStride = MemoryLayout<GPU_SPPMVisiblePoint>.stride
        // A BDPT camera vertex at exactly maxDepth can only pair with at least
        // one light edge, which is rejected by the max-depth constraint. Keep
        // tracing depth unchanged, but don't allocate the unreachable final slot.
        let bdptVisiblePointSlots = bdptMode ? max(1, maxDepth - 1) : 1
        let visiblePointCount = nPixels * bdptVisiblePointSlots
        let vpBufferSize = visiblePointCount * vpStride
        let visiblePointOptions: MTLResourceOptions = bdptMode ? .storageModePrivate : .storageModeShared
        guard let visiblePointBuffer = context.device.makeBuffer(length: vpBufferSize, options: visiblePointOptions) else {
            diagnostics.log("[SPPM] Failed to allocate visible point buffer (\(vpBufferSize) bytes)")
            return
        }
        MemoryTracker.shared.track("SPPM.visiblePoints", bytes: vpBufferSize)

        // Hash grid sizing — will be recomputed per iteration from VP positions/radii.
        // BDPT does not run SPPM's photon-density/hash-grid passes, so keep those
        // buffers as one-element dummies instead of allocating the full SPPM pool.
        // At full GUI resolutions the unused 27-cell list pool can otherwise put
        // macOS under severe memory pressure before the first sample is displayed.
        func nextPrime(after n: Int) -> Int {
            var candidate = max(n, 2)
            if candidate % 2 == 0 { candidate += 1 }
            outer: while true {
                let limit = Int(sqrt(Double(candidate))) + 1
                for d in 2...limit {
                    if candidate % d == 0 { candidate += 2; continue outer }
                }
                return candidate
            }
        }
        let hashSize = bdptMode ? UInt32(1) : UInt32(nextPrime(after: nPixels))
        let hashCellStride = MemoryLayout<GPU_SPPMHashCell>.stride
        let hashGridBufferSize = Int(hashSize) * hashCellStride
        let hashGridBuffer = context.device.makeBuffer(length: hashGridBufferSize, options: .storageModeShared)!
        MemoryTracker.shared.track("SPPM.hashGrid", bytes: hashGridBufferSize)

        // List node pool for multi-cell VP insertion (each VP can be in up to 27 cells)
        let maxNodes = bdptMode ? UInt32(1) : UInt32(nPixels * 27)
        let listNodeStride = MemoryLayout<GPU_SPPMListNode>.stride
        let listNodePoolSize = Int(maxNodes) * listNodeStride
        guard let listNodePoolBuffer = context.device.makeBuffer(length: listNodePoolSize, options: .storageModeShared) else {
            diagnostics.log("[SPPM] Failed to allocate list node pool buffer (\(listNodePoolSize) bytes)")
            return
        }
        MemoryTracker.shared.track("SPPM.listNodePool", bytes: listNodePoolSize)

        // Atomic counter for node pool allocation
        guard let nodeCounterBuffer = context.device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            diagnostics.log("[SPPM] Failed to allocate node counter buffer")
            return
        }

        // Film pixel buffer. BDPT camera vertices now accumulate atomically into
        // the pixel they contribute to, so it does not need one output slot per
        // stored camera vertex.
        let pixelBufferPixelCount = nPixels
        let pixelBufferSize = pixelBufferPixelCount * MemoryLayout<GPU_FilmPixel>.stride
        guard let pixelBuffer = context.device.makeBuffer(length: pixelBufferSize, options: .storageModeShared) else {
            diagnostics.log("[SPPM] Failed to allocate pixel buffer")
            return
        }

        // Grid parameters — recomputed per iteration from VP positions/radii
        // Initial values use scene bounds + initialRadius (for iteration 0)
        var gridMin = simd_float3(worldBounds.pMin.x, worldBounds.pMin.y, worldBounds.pMin.z) - simd_float3(repeating: initialRadius)
        var invCellSizeVal: Float = 1.0 / max(initialRadius, 1e-6)
        var gridSizeVal = hashSize
        var maxNodesVal = maxNodes
        var nPixelsVal = UInt32(nPixels)

        // Camera setup
        let rasterOffset = simd_uint2(UInt32(max(0, film.sampleBoundsMin.x)),
                                      UInt32(max(0, film.sampleBoundsMin.y)))
        let filmFilterMetadata = makeGPUFilmFilterMetadata(scene.pixelFilter)
        var gpuCamera: GPU_Camera
        if let pc = camera as? PerspectiveCamera {
            gpuCamera = GPU_Camera(cameraToWorld: pc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: pc.rasterToCamera.m.toSIMD4x4(),
                                    lensRadius: pc.lensRadius,
                                    focalDistance: pc.focalDistance,
                                    type: 0,
                                    fullResolution: simd_uint2(UInt32(max(1, pc.fullResolution.x)),
                                                               UInt32(max(1, pc.fullResolution.y))),
                                    rasterOffset: rasterOffset,
                                    rngSeed: rngSeed,
                                    renderOptions: renderOptionBits)
        } else if let oc = camera as? OrthographicCamera {
            gpuCamera = GPU_Camera(cameraToWorld: oc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: oc.rasterToCamera.m.toSIMD4x4(),
                                    lensRadius: 0.0,
                                    focalDistance: 0.0,
                                    type: 1,
                                    fullResolution: simd_uint2(UInt32(max(1, oc.fullResolution.x)),
                                                               UInt32(max(1, oc.fullResolution.y))),
                                    rasterOffset: rasterOffset,
                                    rngSeed: rngSeed,
                                    renderOptions: renderOptionBits)
        } else if let sc = camera as? SphericalCamera {
            gpuCamera = GPU_Camera(cameraToWorld: sc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: matrix_identity_float4x4,
                                    lensRadius: 0.0,
                                    focalDistance: 0.0,
                                    type: sc.mapping == .equalarea ? 3 : 2,
                                    fullResolution: simd_uint2(UInt32(max(1, sc.fullResolution.x)),
                                                               UInt32(max(1, sc.fullResolution.y))),
                                    rasterOffset: rasterOffset,
                                    rngSeed: rngSeed,
                                    renderOptions: renderOptionBits)
        } else if let rc = camera as? RealisticCamera {
            let pc = rc.perspectiveApproximation(screenWindow: Self.defaultScreenWindow(for: rc.fullResolution))
            gpuCamera = GPU_Camera(cameraToWorld: pc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: pc.rasterToCamera.m.toSIMD4x4(),
                                    lensRadius: pc.lensRadius,
                                    focalDistance: pc.focalDistance,
                                    type: 0,
                                    fullResolution: simd_uint2(UInt32(max(1, pc.fullResolution.x)),
                                                               UInt32(max(1, pc.fullResolution.y))),
                                    rasterOffset: rasterOffset,
                                    rngSeed: rngSeed,
                                    renderOptions: renderOptionBits)
        } else {
            gpuCamera = GPU_Camera(cameraToWorld: matrix_identity_float4x4,
                                    rasterToCamera: matrix_identity_float4x4,
                                    lensRadius: 0.0,
                                    focalDistance: 0.0,
                                    type: 0,
                                    fullResolution: simd_uint2(UInt32(max(1, res.x)), UInt32(max(1, res.y))),
                                    rasterOffset: rasterOffset,
                                    rngSeed: rngSeed,
                                    renderOptions: renderOptionBits)
        }
        gpuCamera.filterType = filmFilterMetadata.type
        gpuCamera.filterIntegral = filmFilterMetadata.integral
        gpuCamera.filterParams = filmFilterMetadata.params

        var initialRadiusVal = initialRadius
        var alphaVal = alpha
        var lightCount = wavefront.gpuLightCount
        var emissiveTriCount = wavefront.emissiveTriangleCount
        var analyticShapeCount = wavefront.gpuAnalyticShapeCount
        var initialMediumIndex: Int32 = wavefront.initialCameraMediumIndex
        var maxDepthVal = UInt32(maxDepth)
        var resValue = simd_uint2(UInt32(res.x), UInt32(res.y))

        let analyticBuf = wavefront.analyticShapeBuffer ?? context.device.makeBuffer(length: MemoryLayout<GPU_AnalyticShape>.stride, options: .storageModeShared)!

        // Dummy environment map if none exists
        let envMap: MTLTexture
        if let existingEnvMap = wavefront.environmentMap {
            envMap = existingEnvMap
        } else {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            desc.usage = .shaderRead
            envMap = context.device.makeTexture(descriptor: desc)!
        }
        let envMapMargCDF = wavefront.envMapMarginalCDF ?? context.device.makeBuffer(length: MemoryLayout<Float>.stride, options: .storageModeShared)!
        let envMapCondCDF = wavefront.envMapConditionalCDF ?? context.device.makeBuffer(length: MemoryLayout<Float>.stride, options: .storageModeShared)!
        let measuredBRDFBuf = wavefront.measuredBRDFBuffer ?? context.device.makeBuffer(length: MemoryLayout<Float>.stride, options: .storageModeShared)!

        // SPPM needs a CPU direct-light accumulator to combine with progressive
        // photon flux. BDPT has no photon-density pass, so it can update the
        // film with a running average directly and avoid this extra full-frame buffer.
        var directLightAccum = bdptMode ? [] : [simd_float3](repeating: .zero, count: nPixels)
        let rgb2specCount = rgb2specBuf.length / MemoryLayout<Float>.stride
        let rgb2specData = Array(UnsafeBufferPointer(
            start: rgb2specBuf.contents().assumingMemoryBound(to: Float.self),
            count: rgb2specCount
        ))

        // Build texture argument array (same as wavefront)
        let textureArray = wavefront.textures
        if textureArray.count > 119 {
            diagnostics.log("[SPPM] Warning: \(textureArray.count) 2D textures present, but SPPM reserves 8 Metal texture slots for grid media. Textures above index 118 will be unavailable in SPPM.")
        }

        diagnostics.log("[SPPM] Starting render loop...")
        var totalPhotonsEmitted: UInt32 = 0

        for iteration in 0..<totalIterations {
            if shouldCancel?() == true { return }

            autoreleasepool {
                var iterationIndex = UInt32(iteration)

                guard let cmdBuf = context.commandQueue.makeCommandBuffer() else { return }

                // Blit: clear pixel buffer, hash grid, and node counter
                let blit = cmdBuf.makeBlitCommandEncoder()!
                blit.fill(buffer: pixelBuffer, range: 0..<pixelBufferSize, value: 0)
                blit.fill(buffer: hashGridBuffer, range: 0..<hashGridBufferSize, value: 0xFF)
                blit.fill(buffer: nodeCounterBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                blit.endEncoding()

                // === Phase 1: Generate visible points ===
                do {
                    let enc = cmdBuf.makeComputeCommandEncoder()!
                    enc.setComputePipelineState(generateVisiblePointsPipeline)
                    enc.setBuffer(visiblePointBuffer, offset: 0, index: 0)
                    enc.setBuffer(pixelBuffer, offset: 0, index: 1)
                    enc.setBytes(&resValue, length: MemoryLayout<simd_uint2>.stride, index: 2)
                    enc.setBytes(&iterationIndex, length: MemoryLayout<UInt32>.stride, index: 3)
                    enc.setBytes(&gpuCamera, length: MemoryLayout<GPU_Camera>.stride, index: 4)
                    enc.setBytes(&initialRadiusVal, length: MemoryLayout<Float>.stride, index: 5)
                    enc.setBuffer(matBuf, offset: 0, index: 6)
                    enc.setAccelerationStructure(accel, bufferIndex: 7)
                    enc.setBuffer(instBuf, offset: 0, index: 8)
                    enc.setBuffer(vBuf, offset: 0, index: 9)
                    enc.setBuffer(iBuf, offset: 0, index: 10)
                    enc.setBuffer(nBuf, offset: 0, index: 11)
                    enc.setBuffer(uvBuf, offset: 0, index: 12)
                    enc.setBuffer(lightBuf, offset: 0, index: 13)
                    enc.setBytes(&lightCount, length: MemoryLayout<UInt32>.stride, index: 14)
                    enc.setBuffer(analyticBuf, offset: 0, index: 15)
                    enc.setBytes(&analyticShapeCount, length: MemoryLayout<UInt32>.stride, index: 16)
                    enc.setBytes(&initialMediumIndex, length: MemoryLayout<Int32>.stride, index: 17)
                    var generateMaxDepthVal = maxDepthVal | (bdptMode ? 0x8000_0000 : 0)
                    enc.setBytes(&generateMaxDepthVal, length: MemoryLayout<UInt32>.stride, index: 18)
                    enc.setBuffer(rgb2specBuf, offset: 0, index: 19)
                    enc.setBuffer(envMapMargCDF, offset: 0, index: 20)
                    enc.setBuffer(envMapCondCDF, offset: 0, index: 21)
                    enc.setBuffer(lightPMFBuf, offset: 0, index: 22)
                    enc.setBuffer(emissiveTriBuf, offset: 0, index: 23)
                    enc.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.stride, index: 24)
                    enc.setBuffer(emissiveCDFBuf, offset: 0, index: 25)

                    // Medium data for volumetric scattering
                    let medBuf = wavefront.mediumBuffer ?? context.device.makeBuffer(length: MemoryLayout<GPU_Medium>.stride, options: .storageModeShared)!
                    enc.setBuffer(medBuf, offset: 0, index: 26)
                    var medSlotCount = wavefront.mediumSlotCount
                    enc.setBytes(&medSlotCount, length: MemoryLayout<UInt32>.stride, index: 27)
                    enc.setBuffer(measuredBRDFBuf, offset: 0, index: 28)
                    enc.setBuffer(majorantBuf, offset: 0, index: 29)
                    enc.setBuffer(emissivePrimMapBuf, offset: 0, index: 30)

                    if !textureArray.isEmpty {
                        enc.setTextures(textureArray, range: 0..<min(textureArray.count, 119))
                    }
                    for i in 0..<8 {
                        let tex = i < wavefront.densityTextures3D.count ? wavefront.densityTextures3D[i] : dummyDensityTex
                        enc.setTexture(tex, index: 119 + i)
                    }
                    enc.setTexture(envMap, index: 127)

                    if #available(macOS 13.0, iOS 16.0, *) {
                        enc.useResources(wavefront.primitiveAccelerationStructures, usage: .read)
                    } else {
                        for pas in wavefront.primitiveAccelerationStructures { enc.useResource(pas, usage: .read) }
                    }
                    if let descBuf = wavefront.iasDescriptorBuffer { enc.useResource(descBuf, usage: .read) }

                    let threadsPerGrid = MTLSize(width: res.x, height: res.y, depth: 1)
                    let w = generateVisiblePointsPipeline.threadExecutionWidth
                    let h = max(1, generateVisiblePointsPipeline.maxTotalThreadsPerThreadgroup / w)
                    enc.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                    enc.endEncoding()
                }

                if bdptMode {
                    let enc = cmdBuf.makeComputeCommandEncoder()!
                    enc.setComputePipelineState(bdptConnectVisiblePointsPipeline)
                    enc.setBuffer(visiblePointBuffer, offset: 0, index: 0)
                    enc.setBuffer(pixelBuffer, offset: 0, index: 1)
                    enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: 2)
                    enc.setBuffer(matBuf, offset: 0, index: 3)
                    enc.setAccelerationStructure(accel, bufferIndex: 4)
                    enc.setBuffer(instBuf, offset: 0, index: 5)
                    enc.setBuffer(vBuf, offset: 0, index: 6)
                    enc.setBuffer(iBuf, offset: 0, index: 7)
                    enc.setBuffer(nBuf, offset: 0, index: 8)
                    enc.setBuffer(uvBuf, offset: 0, index: 9)
                    enc.setBuffer(lightBuf, offset: 0, index: 10)
                    enc.setBytes(&lightCount, length: MemoryLayout<UInt32>.stride, index: 11)
                    enc.setBuffer(lightPMFBuf, offset: 0, index: 12)
                    enc.setBuffer(emissiveTriBuf, offset: 0, index: 13)
                    enc.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.stride, index: 14)
                    enc.setBuffer(emissiveCDFBuf, offset: 0, index: 15)
                    enc.setBytes(&iterationIndex, length: MemoryLayout<UInt32>.stride, index: 16)
                    enc.setBytes(&maxDepthVal, length: MemoryLayout<UInt32>.stride, index: 17)
                    enc.setBuffer(analyticBuf, offset: 0, index: 18)
                    enc.setBytes(&analyticShapeCount, length: MemoryLayout<UInt32>.stride, index: 19)
                    enc.setBuffer(rgb2specBuf, offset: 0, index: 20)
                    enc.setBuffer(measuredBRDFBuf, offset: 0, index: 21)
                    let bdptMedBuf = wavefront.mediumBuffer ?? context.device.makeBuffer(length: MemoryLayout<GPU_Medium>.stride, options: .storageModeShared)!
                    enc.setBuffer(bdptMedBuf, offset: 0, index: 22)
                    var bdptMedSlotCount = wavefront.mediumSlotCount
                    enc.setBytes(&bdptMedSlotCount, length: MemoryLayout<UInt32>.stride, index: 23)
                    enc.setBuffer(majorantBuf, offset: 0, index: 24)
                    enc.setBytes(&sceneLaunch, length: MemoryLayout<SPPMSceneLaunch>.stride, index: 25)
                    enc.setBuffer(envMapMargCDF, offset: 0, index: 26)
                    enc.setBuffer(envMapCondCDF, offset: 0, index: 27)
                    enc.setBytes(&gpuCamera, length: MemoryLayout<GPU_Camera>.stride, index: 28)
                    enc.setBytes(&resValue, length: MemoryLayout<simd_uint2>.stride, index: 29)
                    enc.setBuffer(spectralMediumBuf, offset: 0, index: 30)

                    if !textureArray.isEmpty {
                        enc.setTextures(textureArray, range: 0..<min(textureArray.count, 119))
                    }
                    for i in 0..<8 {
                        let tex = i < wavefront.densityTextures3D.count ? wavefront.densityTextures3D[i] : dummyDensityTex
                        enc.setTexture(tex, index: 119 + i)
                    }
                    enc.setTexture(envMap, index: 127)
                    if #available(macOS 13.0, iOS 16.0, *) {
                        enc.useResources(wavefront.primitiveAccelerationStructures, usage: .read)
                    } else {
                        for pas in wavefront.primitiveAccelerationStructures { enc.useResource(pas, usage: .read) }
                    }
                    if let descBuf = wavefront.iasDescriptorBuffer { enc.useResource(descBuf, usage: .read) }

                    let tw = threadgroupWidth1D(for: bdptConnectVisiblePointsPipeline)
                    enc.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                    enc.endEncoding()
                }

                if !bdptMode {
                    // PBRT builds the SPPM grid from this iteration's freshly generated
                    // visible points. Finish the camera pass before reading them back.
                    if shouldCancel?() == true { return }
                    cmdBuf.commit()
                    cmdBuf.waitUntilCompleted()
                    if shouldCancel?() == true { return }

                    let vpPtr = visiblePointBuffer.contents().assumingMemoryBound(to: GPU_SPPMVisiblePoint.self)
                    var maxR: Float = 0
                    var boundsMin = simd_float3(repeating: Float.greatestFiniteMagnitude)
                    var anyValid = false
                    for i in 0..<nPixels {
                        if vpPtr[i].valid != 0 {
                            anyValid = true
                            let p = vpPtr[i].position
                            let r = vpPtr[i].searchRadius
                            maxR = max(maxR, r)
                            boundsMin = simd_min(boundsMin, p)
                        }
                    }
                    if anyValid && maxR > 1e-8 {
                        invCellSizeVal = 1.0 / maxR
                        gridMin = boundsMin - simd_float3(repeating: maxR)
                    }

                    guard let photonCmdBuf = context.commandQueue.makeCommandBuffer() else { return }
                    let photonBlit = photonCmdBuf.makeBlitCommandEncoder()!
                    photonBlit.fill(buffer: hashGridBuffer, range: 0..<hashGridBufferSize, value: 0xFF)
                    photonBlit.fill(buffer: nodeCounterBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    photonBlit.endEncoding()

                    // === Phase 2: Build hash grid ===
                    do {
                        let enc = photonCmdBuf.makeComputeCommandEncoder()!
                        enc.setComputePipelineState(buildHashGridPipeline)
                        enc.setBuffer(visiblePointBuffer, offset: 0, index: 0)
                        enc.setBuffer(hashGridBuffer, offset: 0, index: 1)
                        enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: 2)
                        enc.setBytes(&gridSizeVal, length: MemoryLayout<UInt32>.stride, index: 3)
                        enc.setBytes(&gridMin, length: MemoryLayout<simd_float3>.stride, index: 4)
                        enc.setBytes(&invCellSizeVal, length: MemoryLayout<Float>.stride, index: 5)
                        enc.setBuffer(listNodePoolBuffer, offset: 0, index: 6)
                        enc.setBuffer(nodeCounterBuffer, offset: 0, index: 7)
                        enc.setBytes(&maxNodesVal, length: MemoryLayout<UInt32>.stride, index: 8)

                        let tw = threadgroupWidth1D(for: buildHashGridPipeline)
                        enc.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                        enc.endEncoding()
                    }

                    // === Phase 3: Trace photons ===
                    do {
                        let enc = photonCmdBuf.makeComputeCommandEncoder()!
                        enc.setComputePipelineState(tracePhotonsPipeline)
                        enc.setBuffer(visiblePointBuffer, offset: 0, index: 0)
                        enc.setBuffer(hashGridBuffer, offset: 0, index: 1)
                        enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: 2)
                        enc.setBytes(&gridSizeVal, length: MemoryLayout<UInt32>.stride, index: 3)
                        enc.setBytes(&gridMin, length: MemoryLayout<simd_float3>.stride, index: 4)
                        enc.setBytes(&invCellSizeVal, length: MemoryLayout<Float>.stride, index: 5)
                        enc.setBuffer(listNodePoolBuffer, offset: 0, index: 6)
                        enc.setBytes(&maxNodesVal, length: MemoryLayout<UInt32>.stride, index: 7)
                        enc.setBuffer(matBuf, offset: 0, index: 8)
                        enc.setAccelerationStructure(accel, bufferIndex: 9)
                        enc.setBuffer(instBuf, offset: 0, index: 10)
                        enc.setBuffer(vBuf, offset: 0, index: 11)
                        enc.setBuffer(iBuf, offset: 0, index: 12)
                        enc.setBuffer(nBuf, offset: 0, index: 13)
                        enc.setBuffer(uvBuf, offset: 0, index: 14)
                        enc.setBuffer(lightBuf, offset: 0, index: 15)
                        enc.setBytes(&lightCount, length: MemoryLayout<UInt32>.stride, index: 16)
                        enc.setBuffer(lightPMFBuf, offset: 0, index: 17)
                        enc.setBuffer(emissiveTriBuf, offset: 0, index: 18)
                        enc.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.stride, index: 19)
                        enc.setBuffer(emissiveCDFBuf, offset: 0, index: 20)
                        enc.setBytes(&iterationIndex, length: MemoryLayout<UInt32>.stride, index: 21)
                        enc.setBytes(&maxDepthVal, length: MemoryLayout<UInt32>.stride, index: 22)
                        enc.setBuffer(analyticBuf, offset: 0, index: 23)
                        enc.setBytes(&analyticShapeCount, length: MemoryLayout<UInt32>.stride, index: 24)
                        enc.setBytes(&sceneLaunch, length: MemoryLayout<SPPMSceneLaunch>.stride, index: 25)
                        enc.setBuffer(rgb2specBuf, offset: 0, index: 26)

                        // Medium data for volumetric scattering
                        let photonMedBuf = wavefront.mediumBuffer ?? context.device.makeBuffer(length: MemoryLayout<GPU_Medium>.stride, options: .storageModeShared)!
                        enc.setBuffer(photonMedBuf, offset: 0, index: 27)
                        var photonMedSlotCount = wavefront.mediumSlotCount
                        enc.setBytes(&photonMedSlotCount, length: MemoryLayout<UInt32>.stride, index: 28)
                        enc.setBuffer(measuredBRDFBuf, offset: 0, index: 29)
                        enc.setBuffer(majorantBuf, offset: 0, index: 30)

                        if !textureArray.isEmpty {
                            enc.setTextures(textureArray, range: 0..<min(textureArray.count, 119))
                        }
                        for i in 0..<8 {
                            let tex = i < wavefront.densityTextures3D.count ? wavefront.densityTextures3D[i] : dummyDensityTex
                            enc.setTexture(tex, index: 119 + i)
                        }
                        enc.setTexture(envMap, index: 127)

                        if #available(macOS 13.0, iOS 16.0, *) {
                            enc.useResources(wavefront.primitiveAccelerationStructures, usage: .read)
                        } else {
                            for pas in wavefront.primitiveAccelerationStructures { enc.useResource(pas, usage: .read) }
                        }
                        if let descBuf = wavefront.iasDescriptorBuffer { enc.useResource(descBuf, usage: .read) }

                        let nPhotons = photonsPerIteration
                        let tw = threadgroupWidth1D(for: tracePhotonsPipeline)
                        enc.dispatchThreads(MTLSize(width: nPhotons, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                        enc.endEncoding()
                    }

                    // === Phase 4: Update statistics ===
                    do {
                        let enc = photonCmdBuf.makeComputeCommandEncoder()!
                        enc.setComputePipelineState(updateStatisticsPipeline)
                        enc.setBuffer(visiblePointBuffer, offset: 0, index: 0)
                        enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: 1)
                        enc.setBytes(&alphaVal, length: MemoryLayout<Float>.stride, index: 2)

                        let tw = threadgroupWidth1D(for: updateStatisticsPipeline)
                        enc.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                        enc.endEncoding()
                    }

                    if shouldCancel?() == true { return }
                    photonCmdBuf.commit()
                    photonCmdBuf.waitUntilCompleted()
                    if shouldCancel?() == true { return }
                }

                if bdptMode {
                    // BDPT has no photon-density pass, so its camera/connect phases
                    // remain together in the first command buffer.
                    if shouldCancel?() == true { return }
                    cmdBuf.commit()
                    cmdBuf.waitUntilCompleted()
                    if shouldCancel?() == true { return }
                }

                if !bdptMode {
                    totalPhotonsEmitted += UInt32(photonsPerIteration)
                }

            }

            // Read back pixel buffer and accumulate direct lighting
            let pixelPtr = pixelBuffer.contents().assumingMemoryBound(to: GPU_FilmPixel.self)
            if !bdptMode {
                for i in 0..<nPixels {
                    let px = pixelPtr[i]
                    let iterationRGB = simd_float3(px.color.x, px.color.y, px.color.z)
                    directLightAccum[i] += iterationRGB
                }
            }

            // Write combined result (averaged direct + photon) to film
            let invIterations = 1.0 / Float(iteration + 1)
            let vpPtr = bdptMode ? nil : visiblePointBuffer.contents().assumingMemoryBound(to: GPU_SPPMVisiblePoint.self)
            for y in 0..<res.y {
                for x in 0..<res.x {
                    let idx = y * res.x + x
                    // Averaged direct lighting
                    let direct: simd_float3
                    if bdptMode {
                        let px = pixelPtr[idx]
                        let iterationRGB = Self.clampMaxComponent(simd_float3(px.color.x, px.color.y, px.color.z),
                                                                   rgb2specData: rgb2specData)
                        let previous = film.getPixel(x: x, y: y)
                        let previousRGB = simd_float3(previous.values[0], previous.values[1], previous.values[2])
                        direct = (previousRGB * Float(iteration) + iterationRGB) * invIterations
                    } else {
                        direct = directLightAccum[idx] * invIterations
                    }
                    // Photon contribution from visible point
                    var photon = simd_float3.zero
                    if !bdptMode, let vpPtr {
                        let r = vpPtr[idx].searchRadius
                        let tau = vpPtr[idx].tau
                        let isVolumetric = vpPtr[idx].mediumIndex >= 0
                        // Surface VP: disk area = pi*r^2. Volumetric VP: sphere volume = (4/3)*pi*r^3
                        let kernelSize = isVolumetric ? (4.0 / 3.0) * Float.pi * r * r * r : Float.pi * r * r
                        let denom = kernelSize * max(Float(totalPhotonsEmitted), 1.0)
                        photon = simd_float3(tau.x, tau.y, tau.z) / denom
                    }
                    let combined = direct + photon
                    let L = Spectrumf(values: [combined.x, combined.y, combined.z, 1.0])
                    film.setPixel(x: x, y: y, L: L, weight: 1.0)
                }
            }

            // Diagnostics every 64 iterations
            if diagnostics.allows(.debug) && ((iteration + 1) % 64 == 0 || iteration == 0) {
                var sumDirect = simd_float3.zero
                var sumPhoton = simd_float3.zero
                var totalM: Float = 0
                var totalRadius: Float = 0
                var maxR: Float = 0
                var validCount = 0
                for i in 0..<nPixels {
                    if bdptMode {
                        let x = i % res.x
                        let y = i / res.x
                        let p = film.getPixel(x: x, y: y)
                        sumDirect += simd_float3(p.values[0], p.values[1], p.values[2])
                    } else {
                        sumDirect += directLightAccum[i] * invIterations
                    }
                }
                let diagVisibleCount = bdptMode ? 0 : nPixels
                for i in 0..<diagVisibleCount {
                    if let vpPtr, vpPtr[i].valid != 0 {
                        validCount += 1
                        totalM += vpPtr[i].M
                        totalRadius += vpPtr[i].searchRadius
                        maxR = max(maxR, vpPtr[i].searchRadius)
                    }
                    if !bdptMode, let vpPtr {
                        let r = vpPtr[i].searchRadius
                        let tau = vpPtr[i].tau
                        let isVol = vpPtr[i].mediumIndex >= 0
                        let ks = isVol ? (4.0 / 3.0) * Float.pi * r * r * r : Float.pi * r * r
                        let denom = ks * max(Float(totalPhotonsEmitted), 1.0)
                        sumPhoton += simd_float3(tau.x, tau.y, tau.z) / denom
                    }
                }
                let avgD = sumDirect / Float(max(nPixels, 1))
                let avgP = sumPhoton / Float(max(nPixels, 1))
                let avgM = validCount > 0 ? totalM / Float(validCount) : 0
                let avgR = validCount > 0 ? totalRadius / Float(validCount) : 0
                diagnostics.log(.debug, "[SPPM] Iter \(iteration+1): direct=\(avgD) photon=\(avgP) avgM=\(avgM) avgR=\(avgR) maxR=\(maxR) valid=\(validCount)/\(diagVisibleCount)")
            }

            let frac = Double(iteration + 1) / Double(totalIterations)
            progress?(frac)
            let emittedLabel = bdptMode ? "BDPT photon-density pass disabled" : "Total photons: \(totalPhotonsEmitted)"
            diagnostics.log(.debug, "[SPPM] Iteration \(iteration + 1)/\(totalIterations) complete. \(emittedLabel)")
        }

        diagnostics.log("[SPPM] Render complete.")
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
