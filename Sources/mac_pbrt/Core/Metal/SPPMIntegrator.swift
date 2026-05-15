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
    public enum RenderFailure: Equatable, LocalizedError {
        case wavefrontSetup(WavefrontIntegrator.RenderSetupFailure)
        case missingWavefrontResources([String])
        case bufferAllocation(String)
        case textureAllocation(String)
        case commandBuffer(String)
        case blitEncoder(String)
        case computeEncoder(String)

        public var errorDescription: String? {
            switch self {
            case .wavefrontSetup(let failure):
                return "Wavefront setup failed before SPPM could render: \(failure.localizedDescription)"
            case .missingWavefrontResources(let names):
                let joinedNames = names.isEmpty ? "unknown resources" : names.joined(separator: ", ")
                return "Missing required Wavefront GPU resources for SPPM: \(joinedNames)."
            case .bufferAllocation(let label):
                return "Failed to allocate \(label)."
            case .textureAllocation(let label):
                return "Failed to allocate \(label)."
            case .commandBuffer(let label):
                return "Failed to create \(label) command buffer."
            case .blitEncoder(let label):
                return "Failed to create \(label) blit encoder."
            case .computeEncoder(let label):
                return "Failed to create \(label) compute encoder."
            }
        }
    }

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
    public private(set) var lastRenderFailure: RenderFailure?
    public var textureUploadIssues: [WavefrontIntegrator.TextureUploadIssue] {
        wavefront.textureUploadIssues
    }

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
        self.generateVisiblePointsPipeline = try context.makeComputePipelineState(functionName: SPPMKernelNames.generateVisiblePoints)
        self.buildHashGridPipeline = try context.makeComputePipelineState(functionName: SPPMKernelNames.buildHashGrid)
        self.tracePhotonsPipeline = try context.makeComputePipelineState(functionName: SPPMKernelNames.tracePhotons)
        self.bdptConnectVisiblePointsPipeline = try context.makeComputePipelineState(functionName: SPPMKernelNames.bdptConnectVisiblePoints)
        self.updateStatisticsPipeline = try context.makeComputePipelineState(functionName: SPPMKernelNames.updateStatistics)
        self.writeFilmPipeline = try context.makeComputePipelineState(functionName: SPPMKernelNames.writeFilm)
    }

    private func threadgroupWidth1D(for pipeline: MTLComputePipelineState) -> Int {
        max(1, pipeline.threadExecutionWidth)
    }

    private func makeFallbackBuffer(device: MTLDevice, length: Int, label: String) -> MTLBuffer? {
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
            recordRenderFailure(.bufferAllocation("\(label) fallback buffer"))
            return nil
        }
        return buffer
    }

    private func makeDummyDensityTexture(device: MTLDevice) -> MTLTexture? {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .r32Float
        desc.width = 1
        desc.height = 1
        desc.depth = 1
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else {
            recordRenderFailure(.textureAllocation("dummy density texture"))
            return nil
        }
        var zero: Float = 0
        texture.replace(region: MTLRegion(origin: MTLOrigin(), size: MTLSize(width: 1, height: 1, depth: 1)),
                        mipmapLevel: 0, slice: 0, withBytes: &zero,
                        bytesPerRow: MemoryLayout<Float>.stride, bytesPerImage: MemoryLayout<Float>.stride)
        return texture
    }

    private func makeDummyEnvironmentMap(device: MTLDevice) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                            width: 1,
                                                            height: 1,
                                                            mipmapped: false)
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc) else {
            recordRenderFailure(.textureAllocation("dummy environment map"))
            return nil
        }
        return texture
    }

    @discardableResult
    private func recordRenderFailure(_ failure: RenderFailure, message: String? = nil) -> Bool {
        lastRenderFailure = failure
        diagnostics.log(message ?? "[SPPM] \(failure.errorDescription ?? "Render failed.")")
        return false
    }

    private func missingWavefrontResourceNames() -> [String] {
        var missing: [String] = []

        func appendIfMissing<T>(_ resource: T?, name: String) {
            if resource == nil {
                missing.append(name)
            }
        }

        appendIfMissing(wavefront.ias, name: "ias")
        appendIfMissing(wavefront.vertexBuffer, name: "vertexBuffer")
        appendIfMissing(wavefront.normalBuffer, name: "normalBuffer")
        appendIfMissing(wavefront.indexBuffer, name: "indexBuffer")
        appendIfMissing(wavefront.uvBuffer, name: "uvBuffer")
        appendIfMissing(wavefront.materialBuffer, name: "materialBuffer")
        appendIfMissing(wavefront.instanceDataBuffer, name: "instanceDataBuffer")
        appendIfMissing(wavefront.lightBuffer, name: "lightBuffer")
        appendIfMissing(wavefront.lightPMFBuffer, name: "lightPMFBuffer")
        appendIfMissing(wavefront.emissiveTriangleBuffer, name: "emissiveTriangleBuffer")
        appendIfMissing(wavefront.emissiveTriangleCDFBuffer, name: "emissiveTriangleCDFBuffer")
        appendIfMissing(wavefront.emissivePrimitiveToLightIndexBuffer, name: "emissivePrimitiveToLightIndexBuffer")
        appendIfMissing(wavefront.rgb2specDataBuffer, name: "rgb2specDataBuffer")
        return missing
    }

    private func makeCommandBuffer(label: String) -> MTLCommandBuffer? {
        guard let commandBuffer = wavefront.context.commandQueue.makeCommandBuffer() else {
            recordRenderFailure(.commandBuffer(label))
            return nil
        }
        return commandBuffer
    }

    private func makeBlitEncoder(commandBuffer: MTLCommandBuffer, label: String) -> MTLBlitCommandEncoder? {
        guard let encoder = commandBuffer.makeBlitCommandEncoder() else {
            recordRenderFailure(.blitEncoder(label))
            return nil
        }
        return encoder
    }

    private func makeComputeEncoder(commandBuffer: MTLCommandBuffer, label: String) -> MTLComputeCommandEncoder? {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            recordRenderFailure(.computeEncoder(label))
            return nil
        }
        return encoder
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
        lastRenderFailure = nil

        // Phase 0: Build reusable scene resources using WavefrontIntegrator's
        // infrastructure without tracing a separate wavefront sample.
        diagnostics.log("[SPPM] Building geometry via WavefrontIntegrator...")
        wavefront.render(scene: scene, progress: nil, shouldCancel: shouldCancel, buildOnly: true)
        if let failure = wavefront.lastRenderSetupFailure {
            recordRenderFailure(.wavefrontSetup(failure))
            return
        }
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
            recordRenderFailure(.missingWavefrontResources(missingWavefrontResourceNames()))
            return
        }
        guard let majorantBuf = wavefront.majorantGridBuffer ?? makeFallbackBuffer(device: context.device,
                                                                                   length: MemoryLayout<Float>.stride,
                                                                                   label: "majorant grid"),
              let spectralMediumBuf = wavefront.spectralConductorBuffer ?? makeFallbackBuffer(device: context.device,
                                                                                               length: MemoryLayout<Float>.stride,
                                                                                               label: "spectral medium"),
              let dummyDensityTex = wavefront.dummyDensityTexture3D ?? makeDummyDensityTexture(device: context.device) else {
            return
        }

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
            recordRenderFailure(.bufferAllocation("visible point buffer (\(vpBufferSize) bytes)"))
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
        guard let hashGridBuffer = context.device.makeBuffer(length: hashGridBufferSize, options: .storageModeShared) else {
            recordRenderFailure(.bufferAllocation("hash grid buffer (\(hashGridBufferSize) bytes)"))
            return
        }
        MemoryTracker.shared.track("SPPM.hashGrid", bytes: hashGridBufferSize)

        // List node pool for multi-cell VP insertion (each VP can be in up to 27 cells)
        let maxNodes = bdptMode ? UInt32(1) : UInt32(nPixels * 27)
        let listNodeStride = MemoryLayout<GPU_SPPMListNode>.stride
        let listNodePoolSize = Int(maxNodes) * listNodeStride
        guard let listNodePoolBuffer = context.device.makeBuffer(length: listNodePoolSize, options: .storageModeShared) else {
            recordRenderFailure(.bufferAllocation("list node pool buffer (\(listNodePoolSize) bytes)"))
            return
        }
        MemoryTracker.shared.track("SPPM.listNodePool", bytes: listNodePoolSize)

        // Atomic counter for node pool allocation
        guard let nodeCounterBuffer = context.device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            recordRenderFailure(.bufferAllocation("node counter buffer"))
            return
        }

        // Film pixel buffer. BDPT camera vertices now accumulate atomically into
        // the pixel they contribute to, so it does not need one output slot per
        // stored camera vertex.
        let pixelBufferPixelCount = nPixels
        let pixelBufferSize = pixelBufferPixelCount * MemoryLayout<GPU_FilmPixel>.stride
        guard let pixelBuffer = context.device.makeBuffer(length: pixelBufferSize, options: .storageModeShared) else {
            recordRenderFailure(.bufferAllocation("pixel buffer"))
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

        guard let analyticBuf = wavefront.analyticShapeBuffer ?? makeFallbackBuffer(device: context.device,
                                                                                    length: MemoryLayout<GPU_AnalyticShape>.stride,
                                                                                    label: "analytic shape"),
              let mediumBuf = wavefront.mediumBuffer ?? makeFallbackBuffer(device: context.device,
                                                                           length: MemoryLayout<GPU_Medium>.stride,
                                                                           label: "medium"),
              let envMapMargCDF = wavefront.envMapMarginalCDF ?? makeFallbackBuffer(device: context.device,
                                                                                    length: MemoryLayout<Float>.stride,
                                                                                    label: "environment marginal CDF"),
              let envMapCondCDF = wavefront.envMapConditionalCDF ?? makeFallbackBuffer(device: context.device,
                                                                                       length: MemoryLayout<Float>.stride,
                                                                                       label: "environment conditional CDF"),
              let measuredBRDFBuf = wavefront.measuredBRDFBuffer ?? makeFallbackBuffer(device: context.device,
                                                                                       length: MemoryLayout<Float>.stride,
                                                                                       label: "measured BRDF") else {
            return
        }

        // Dummy environment map if none exists
        let envMap: MTLTexture
        if let existingEnvMap = wavefront.environmentMap {
            envMap = existingEnvMap
        } else {
            guard let fallbackEnvMap = makeDummyEnvironmentMap(device: context.device) else { return }
            envMap = fallbackEnvMap
        }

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
            var iterationCancelled = false

            autoreleasepool {
                var iterationIndex = UInt32(iteration)

                guard let cmdBuf = makeCommandBuffer(label: "SPPM iteration") else {
                    return
                }

                // Blit: clear pixel buffer, hash grid, and node counter
                guard let blit = makeBlitEncoder(commandBuffer: cmdBuf, label: "iteration clear") else { return }
                blit.fill(buffer: pixelBuffer, range: 0..<pixelBufferSize, value: 0)
                blit.fill(buffer: hashGridBuffer, range: 0..<hashGridBufferSize, value: 0xFF)
                blit.fill(buffer: nodeCounterBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                blit.endEncoding()

                // === Phase 1: Generate visible points ===
                do {
                    guard let enc = makeComputeEncoder(commandBuffer: cmdBuf, label: "visible point generation") else { return }
                    enc.setComputePipelineState(generateVisiblePointsPipeline)
                    enc.setBuffer(visiblePointBuffer, offset: 0, index: SPPMVisiblePointGenerationBindings.visiblePoints)
                    enc.setBuffer(pixelBuffer, offset: 0, index: SPPMVisiblePointGenerationBindings.pixels)
                    enc.setBytes(&resValue, length: MemoryLayout<simd_uint2>.stride, index: SPPMVisiblePointGenerationBindings.resolution)
                    enc.setBytes(&iterationIndex, length: MemoryLayout<UInt32>.stride, index: SPPMVisiblePointGenerationBindings.iterationIndex)
                    enc.setBytes(&gpuCamera, length: MemoryLayout<GPU_Camera>.stride, index: SPPMVisiblePointGenerationBindings.camera)
                    enc.setBytes(&initialRadiusVal, length: MemoryLayout<Float>.stride, index: SPPMVisiblePointGenerationBindings.initialRadius)
                    enc.setBuffer(matBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.materials)
                    enc.setAccelerationStructure(accel, bufferIndex: SPPMVisiblePointGenerationBindings.accelerationStructure)
                    enc.setBuffer(instBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.instanceData)
                    enc.setBuffer(vBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.vertices)
                    enc.setBuffer(iBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.indices)
                    enc.setBuffer(nBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.normals)
                    enc.setBuffer(uvBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.uvs)
                    enc.setBuffer(lightBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.lights)
                    enc.setBytes(&lightCount, length: MemoryLayout<UInt32>.stride, index: SPPMVisiblePointGenerationBindings.lightCount)
                    enc.setBuffer(analyticBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.analyticShapes)
                    enc.setBytes(&analyticShapeCount, length: MemoryLayout<UInt32>.stride, index: SPPMVisiblePointGenerationBindings.analyticShapeCount)
                    enc.setBytes(&initialMediumIndex, length: MemoryLayout<Int32>.stride, index: SPPMVisiblePointGenerationBindings.initialMediumIndex)
                    var generateMaxDepthVal = maxDepthVal | (bdptMode ? 0x8000_0000 : 0)
                    enc.setBytes(&generateMaxDepthVal, length: MemoryLayout<UInt32>.stride, index: SPPMVisiblePointGenerationBindings.maxDepth)
                    enc.setBuffer(rgb2specBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.rgb2specData)
                    enc.setBuffer(envMapMargCDF, offset: 0, index: SPPMVisiblePointGenerationBindings.envMapMarginalCDF)
                    enc.setBuffer(envMapCondCDF, offset: 0, index: SPPMVisiblePointGenerationBindings.envMapConditionalCDF)
                    enc.setBuffer(lightPMFBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.lightPMF)
                    enc.setBuffer(emissiveTriBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.emissiveTriangles)
                    enc.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.stride, index: SPPMVisiblePointGenerationBindings.emissiveTriangleCount)
                    enc.setBuffer(emissiveCDFBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.emissiveTriangleCDF)

                    // Medium data for volumetric scattering
                    enc.setBuffer(mediumBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.media)
                    var medSlotCount = wavefront.mediumSlotCount
                    enc.setBytes(&medSlotCount, length: MemoryLayout<UInt32>.stride, index: SPPMVisiblePointGenerationBindings.mediumSlotCount)
                    enc.setBuffer(measuredBRDFBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.measuredBRDFData)
                    enc.setBuffer(majorantBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.majorantGridData)
                    enc.setBuffer(emissivePrimMapBuf, offset: 0, index: SPPMVisiblePointGenerationBindings.emissivePrimitiveToLightIndex)

                    if !textureArray.isEmpty {
                        enc.setTextures(textureArray, range: SPPMTextureBindings.materialTextureStart..<min(textureArray.count, SPPMTextureBindings.materialTextureCount))
                    }
                    for i in 0..<SPPMTextureBindings.mediumTextureCount {
                        let tex = i < wavefront.densityTextures3D.count ? wavefront.densityTextures3D[i] : dummyDensityTex
                        enc.setTexture(tex, index: SPPMTextureBindings.mediumTextureStart + i)
                    }
                    enc.setTexture(envMap, index: SPPMTextureBindings.environmentMap)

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
                    guard let enc = makeComputeEncoder(commandBuffer: cmdBuf, label: "BDPT visible point connection") else { return }
                    enc.setComputePipelineState(bdptConnectVisiblePointsPipeline)
                    enc.setBuffer(visiblePointBuffer, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.visiblePoints)
                    enc.setBuffer(pixelBuffer, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.pixels)
                    enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.pixelCount)
                    enc.setBuffer(matBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.materials)
                    enc.setAccelerationStructure(accel, bufferIndex: SPPMBDPTVisiblePointConnectionBindings.accelerationStructure)
                    enc.setBuffer(instBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.instanceData)
                    enc.setBuffer(vBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.vertices)
                    enc.setBuffer(iBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.indices)
                    enc.setBuffer(nBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.normals)
                    enc.setBuffer(uvBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.uvs)
                    enc.setBuffer(lightBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.lights)
                    enc.setBytes(&lightCount, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.lightCount)
                    enc.setBuffer(lightPMFBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.lightPMF)
                    enc.setBuffer(emissiveTriBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.emissiveTriangles)
                    enc.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.emissiveTriangleCount)
                    enc.setBuffer(emissiveCDFBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.emissiveTriangleCDF)
                    enc.setBytes(&iterationIndex, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.iterationIndex)
                    enc.setBytes(&maxDepthVal, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.maxDepth)
                    enc.setBuffer(analyticBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.analyticShapes)
                    enc.setBytes(&analyticShapeCount, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.analyticShapeCount)
                    enc.setBuffer(rgb2specBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.rgb2specData)
                    enc.setBuffer(measuredBRDFBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.measuredBRDFData)
                    enc.setBuffer(mediumBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.media)
                    var bdptMedSlotCount = wavefront.mediumSlotCount
                    enc.setBytes(&bdptMedSlotCount, length: MemoryLayout<UInt32>.stride, index: SPPMBDPTVisiblePointConnectionBindings.mediumSlotCount)
                    enc.setBuffer(majorantBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.majorantGridData)
                    enc.setBytes(&sceneLaunch, length: MemoryLayout<SPPMSceneLaunch>.stride, index: SPPMBDPTVisiblePointConnectionBindings.sceneLaunch)
                    enc.setBuffer(envMapMargCDF, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.envMapMarginalCDF)
                    enc.setBuffer(envMapCondCDF, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.envMapConditionalCDF)
                    enc.setBytes(&gpuCamera, length: MemoryLayout<GPU_Camera>.stride, index: SPPMBDPTVisiblePointConnectionBindings.camera)
                    enc.setBytes(&resValue, length: MemoryLayout<simd_uint2>.stride, index: SPPMBDPTVisiblePointConnectionBindings.activeResolution)
                    enc.setBuffer(spectralMediumBuf, offset: 0, index: SPPMBDPTVisiblePointConnectionBindings.spectralMediumData)

                    if !textureArray.isEmpty {
                        enc.setTextures(textureArray, range: SPPMTextureBindings.materialTextureStart..<min(textureArray.count, SPPMTextureBindings.materialTextureCount))
                    }
                    for i in 0..<SPPMTextureBindings.mediumTextureCount {
                        let tex = i < wavefront.densityTextures3D.count ? wavefront.densityTextures3D[i] : dummyDensityTex
                        enc.setTexture(tex, index: SPPMTextureBindings.mediumTextureStart + i)
                    }
                    enc.setTexture(envMap, index: SPPMTextureBindings.environmentMap)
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
                    if shouldCancel?() == true {
                        iterationCancelled = true
                        return
                    }
                    cmdBuf.commit()
                    cmdBuf.waitUntilCompleted()
                    if shouldCancel?() == true {
                        iterationCancelled = true
                        return
                    }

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

                    guard let photonCmdBuf = makeCommandBuffer(label: "SPPM photon") else {
                        return
                    }
                    guard let photonBlit = makeBlitEncoder(commandBuffer: photonCmdBuf, label: "photon grid clear") else { return }
                    photonBlit.fill(buffer: hashGridBuffer, range: 0..<hashGridBufferSize, value: 0xFF)
                    photonBlit.fill(buffer: nodeCounterBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    photonBlit.endEncoding()

                    // === Phase 2: Build hash grid ===
                    do {
                        guard let enc = makeComputeEncoder(commandBuffer: photonCmdBuf, label: "hash grid build") else { return }
                        enc.setComputePipelineState(buildHashGridPipeline)
                        enc.setBuffer(visiblePointBuffer, offset: 0, index: SPPMHashGridBuildBindings.visiblePoints)
                        enc.setBuffer(hashGridBuffer, offset: 0, index: SPPMHashGridBuildBindings.hashGrid)
                        enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: SPPMHashGridBuildBindings.pixelCount)
                        enc.setBytes(&gridSizeVal, length: MemoryLayout<UInt32>.stride, index: SPPMHashGridBuildBindings.gridSize)
                        enc.setBytes(&gridMin, length: MemoryLayout<simd_float3>.stride, index: SPPMHashGridBuildBindings.gridMin)
                        enc.setBytes(&invCellSizeVal, length: MemoryLayout<Float>.stride, index: SPPMHashGridBuildBindings.inverseCellSize)
                        enc.setBuffer(listNodePoolBuffer, offset: 0, index: SPPMHashGridBuildBindings.listNodePool)
                        enc.setBuffer(nodeCounterBuffer, offset: 0, index: SPPMHashGridBuildBindings.nodeCounter)
                        enc.setBytes(&maxNodesVal, length: MemoryLayout<UInt32>.stride, index: SPPMHashGridBuildBindings.maxNodes)

                        let tw = threadgroupWidth1D(for: buildHashGridPipeline)
                        enc.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                        enc.endEncoding()
                    }

                    // === Phase 3: Trace photons ===
                    do {
                        guard let enc = makeComputeEncoder(commandBuffer: photonCmdBuf, label: "photon tracing") else { return }
                        enc.setComputePipelineState(tracePhotonsPipeline)
                        enc.setBuffer(visiblePointBuffer, offset: 0, index: SPPMPhotonTraceBindings.visiblePoints)
                        enc.setBuffer(hashGridBuffer, offset: 0, index: SPPMPhotonTraceBindings.hashGrid)
                        enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.pixelCount)
                        enc.setBytes(&gridSizeVal, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.gridSize)
                        enc.setBytes(&gridMin, length: MemoryLayout<simd_float3>.stride, index: SPPMPhotonTraceBindings.gridMin)
                        enc.setBytes(&invCellSizeVal, length: MemoryLayout<Float>.stride, index: SPPMPhotonTraceBindings.inverseCellSize)
                        enc.setBuffer(listNodePoolBuffer, offset: 0, index: SPPMPhotonTraceBindings.listNodePool)
                        enc.setBytes(&maxNodesVal, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.maxNodes)
                        enc.setBuffer(matBuf, offset: 0, index: SPPMPhotonTraceBindings.materials)
                        enc.setAccelerationStructure(accel, bufferIndex: SPPMPhotonTraceBindings.accelerationStructure)
                        enc.setBuffer(instBuf, offset: 0, index: SPPMPhotonTraceBindings.instanceData)
                        enc.setBuffer(vBuf, offset: 0, index: SPPMPhotonTraceBindings.vertices)
                        enc.setBuffer(iBuf, offset: 0, index: SPPMPhotonTraceBindings.indices)
                        enc.setBuffer(nBuf, offset: 0, index: SPPMPhotonTraceBindings.normals)
                        enc.setBuffer(uvBuf, offset: 0, index: SPPMPhotonTraceBindings.uvs)
                        enc.setBuffer(lightBuf, offset: 0, index: SPPMPhotonTraceBindings.lights)
                        enc.setBytes(&lightCount, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.lightCount)
                        enc.setBuffer(lightPMFBuf, offset: 0, index: SPPMPhotonTraceBindings.lightPMF)
                        enc.setBuffer(emissiveTriBuf, offset: 0, index: SPPMPhotonTraceBindings.emissiveTriangles)
                        enc.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.emissiveTriangleCount)
                        enc.setBuffer(emissiveCDFBuf, offset: 0, index: SPPMPhotonTraceBindings.emissiveTriangleCDF)
                        enc.setBytes(&iterationIndex, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.iterationIndex)
                        enc.setBytes(&maxDepthVal, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.maxDepth)
                        enc.setBuffer(analyticBuf, offset: 0, index: SPPMPhotonTraceBindings.analyticShapes)
                        enc.setBytes(&analyticShapeCount, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.analyticShapeCount)
                        enc.setBytes(&sceneLaunch, length: MemoryLayout<SPPMSceneLaunch>.stride, index: SPPMPhotonTraceBindings.sceneLaunch)
                        enc.setBuffer(rgb2specBuf, offset: 0, index: SPPMPhotonTraceBindings.rgb2specData)

                        // Medium data for volumetric scattering
                        enc.setBuffer(mediumBuf, offset: 0, index: SPPMPhotonTraceBindings.media)
                        var photonMedSlotCount = wavefront.mediumSlotCount
                        enc.setBytes(&photonMedSlotCount, length: MemoryLayout<UInt32>.stride, index: SPPMPhotonTraceBindings.mediumSlotCount)
                        enc.setBuffer(measuredBRDFBuf, offset: 0, index: SPPMPhotonTraceBindings.measuredBRDFData)
                        enc.setBuffer(majorantBuf, offset: 0, index: SPPMPhotonTraceBindings.majorantGridData)

                        if !textureArray.isEmpty {
                            enc.setTextures(textureArray, range: SPPMTextureBindings.materialTextureStart..<min(textureArray.count, SPPMTextureBindings.materialTextureCount))
                        }
                        for i in 0..<SPPMTextureBindings.mediumTextureCount {
                            let tex = i < wavefront.densityTextures3D.count ? wavefront.densityTextures3D[i] : dummyDensityTex
                            enc.setTexture(tex, index: SPPMTextureBindings.mediumTextureStart + i)
                        }
                        enc.setTexture(envMap, index: SPPMTextureBindings.environmentMap)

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
                        guard let enc = makeComputeEncoder(commandBuffer: photonCmdBuf, label: "SPPM statistics update") else { return }
                        enc.setComputePipelineState(updateStatisticsPipeline)
                        enc.setBuffer(visiblePointBuffer, offset: 0, index: SPPMStatisticsUpdateBindings.visiblePoints)
                        enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: SPPMStatisticsUpdateBindings.pixelCount)
                        enc.setBytes(&alphaVal, length: MemoryLayout<Float>.stride, index: SPPMStatisticsUpdateBindings.alpha)

                        let tw = threadgroupWidth1D(for: updateStatisticsPipeline)
                        enc.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                        enc.endEncoding()
                    }

                    if shouldCancel?() == true {
                        iterationCancelled = true
                        return
                    }
                    photonCmdBuf.commit()
                    photonCmdBuf.waitUntilCompleted()
                    if shouldCancel?() == true {
                        iterationCancelled = true
                        return
                    }
                }

                if bdptMode {
                    // BDPT has no photon-density pass, so its camera/connect phases
                    // remain together in the first command buffer.
                    if shouldCancel?() == true {
                        iterationCancelled = true
                        return
                    }
                    cmdBuf.commit()
                    cmdBuf.waitUntilCompleted()
                    if shouldCancel?() == true {
                        iterationCancelled = true
                        return
                    }
                }

                if !bdptMode {
                    totalPhotonsEmitted += UInt32(photonsPerIteration)
                }

            }

            if lastRenderFailure != nil {
                return
            }
            if iterationCancelled {
                return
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
