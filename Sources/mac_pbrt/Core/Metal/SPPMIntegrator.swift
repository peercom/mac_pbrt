import Metal
import MetalKit
import Foundation
import simd

/// GPU SPPM (Stochastic Progressive Photon Mapping) integrator.
///
/// Reuses WavefrontIntegrator for geometry/AS building, then runs 5-phase
/// SPPM kernel loop: visible points → hash grid → photon tracing → stats update → film write.
public class SPPMIntegrator: Integrator {
    private let wavefront: WavefrontIntegrator
    private let sppmSettings: SPPMSettings

    // SPPM pipelines
    private let generateVisiblePointsPipeline: MTLComputePipelineState
    private let buildHashGridPipeline: MTLComputePipelineState
    private let tracePhotonsPipeline: MTLComputePipelineState
    private let updateStatisticsPipeline: MTLComputePipelineState
    private let writeFilmPipeline: MTLComputePipelineState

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
                sppmSettings: SPPMSettings = SPPMSettings()) throws {
        self.sppmSettings = sppmSettings
        self.sppmSampler = sampler
        self.sppmFilm = film
        self.sppmCamera = camera
        self.sppmMaxDepth = maxDepth
        self.sensorSettings = sensorSettings
        // Create wavefront integrator with 1-sample sampler for geometry building only
        let warmupSampler = IndependentSampler(samplesPerPixel: 1)
        self.wavefront = try WavefrontIntegrator(camera: camera,
                                                  sampler: warmupSampler,
                                                  film: film,
                                                  maxDepth: maxDepth,
                                                  sensorSettings: sensorSettings)

        let context = wavefront.context
        self.generateVisiblePointsPipeline = try context.makeComputePipelineState(functionName: "sppm_generate_visible_points")
        self.buildHashGridPipeline = try context.makeComputePipelineState(functionName: "sppm_build_hash_grid")
        self.tracePhotonsPipeline = try context.makeComputePipelineState(functionName: "sppm_trace_photons")
        self.updateStatisticsPipeline = try context.makeComputePipelineState(functionName: "sppm_update_statistics")
        self.writeFilmPipeline = try context.makeComputePipelineState(functionName: "sppm_write_film")
    }

    private func threadgroupWidth1D(for pipeline: MTLComputePipelineState) -> Int {
        max(1, pipeline.threadExecutionWidth)
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)? = nil) {
        if shouldCancel?() == true { return }

        // Phase 0: Build geometry using WavefrontIntegrator's infrastructure.
        // The wavefront integrator was created with a 1-sample sampler, so this is fast.
        print("[SPPM] Building geometry via WavefrontIntegrator...")
        wavefront.render(scene: scene, progress: nil)
        print("[SPPM] Geometry built.")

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
              let rgb2specBuf = wavefront.rgb2specDataBuffer else {
            print("[SPPM] Error: Required geometry buffers not built.")
            return
        }

        // Compute scene bounds for grid and initial radius
        let worldBounds = scene.worldBound()
        let worldDiag = worldBounds.pMax - worldBounds.pMin
        let diagonal = simd_length(worldDiag.toSIMD3())

        // SPPM parameters
        let initialRadius: Float
        // Always use a generous radius for good photon-VP matching.
        // Scene-specified radius is often too small for GPU SPPM.
        // Progressive shrinkage will reduce bias over time.
        initialRadius = max(sppmSettings.initialRadius, diagonal / 200.0)
        let alpha = sppmSettings.alpha
        // Default to 4× nPixels for denser photon coverage per iteration.
        // More photons per iteration reduces noise faster than more iterations with fewer photons.
        let photonsPerIteration = sppmSettings.photonsPerIteration > 0 ? sppmSettings.photonsPerIteration : nPixels * 4
        let totalIterations = max(1, sppmSampler.samplesPerPixel)

        print("[SPPM] Initial radius: \(initialRadius)")
        print("[SPPM] Alpha: \(alpha)")
        print("[SPPM] Photons/iteration: \(photonsPerIteration)")
        print("[SPPM] Iterations: \(totalIterations)")
        print("[SPPM] Resolution: \(res.x)x\(res.y) (\(nPixels) pixels)")

        // Allocate SPPM-specific buffers
        let vpStride = MemoryLayout<GPU_SPPMVisiblePoint>.stride
        let vpBufferSize = nPixels * vpStride
        guard let visiblePointBuffer = context.device.makeBuffer(length: vpBufferSize, options: .storageModeShared) else {
            print("[SPPM] Failed to allocate visible point buffer (\(vpBufferSize) bytes)")
            return
        }
        MemoryTracker.shared.track("SPPM.visiblePoints", bytes: vpBufferSize)

        // Hash grid sizing — will be recomputed per iteration from VP positions/radii
        // Use next prime >= nPixels for hash size (better distribution than gridRes^3)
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
        let hashSize = UInt32(nextPrime(after: nPixels))
        let hashCellStride = MemoryLayout<GPU_SPPMHashCell>.stride
        let hashGridBufferSize = Int(hashSize) * hashCellStride
        let hashGridBuffer = context.device.makeBuffer(length: hashGridBufferSize, options: .storageModeShared)!
        MemoryTracker.shared.track("SPPM.hashGrid", bytes: hashGridBufferSize)

        // List node pool for multi-cell VP insertion (each VP can be in up to 27 cells)
        let maxNodes = UInt32(nPixels * 27)
        let listNodeStride = MemoryLayout<GPU_SPPMListNode>.stride
        let listNodePoolSize = Int(maxNodes) * listNodeStride
        guard let listNodePoolBuffer = context.device.makeBuffer(length: listNodePoolSize, options: .storageModeShared) else {
            print("[SPPM] Failed to allocate list node pool buffer (\(listNodePoolSize) bytes)")
            return
        }
        MemoryTracker.shared.track("SPPM.listNodePool", bytes: listNodePoolSize)

        // Atomic counter for node pool allocation
        guard let nodeCounterBuffer = context.device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            print("[SPPM] Failed to allocate node counter buffer")
            return
        }

        // Film pixel buffer
        let pixelBufferSize = nPixels * MemoryLayout<GPU_FilmPixel>.stride
        guard let pixelBuffer = context.device.makeBuffer(length: pixelBufferSize, options: .storageModeShared) else {
            print("[SPPM] Failed to allocate pixel buffer")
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
        var gpuCamera: GPU_Camera
        if let pc = camera as? PerspectiveCamera {
            gpuCamera = GPU_Camera(cameraToWorld: pc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: pc.rasterToCamera.m.toSIMD4x4(),
                                    lensRadius: pc.lensRadius,
                                    focalDistance: pc.focalDistance,
                                    type: 0)
        } else if let oc = camera as? OrthographicCamera {
            gpuCamera = GPU_Camera(cameraToWorld: oc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: oc.rasterToCamera.m.toSIMD4x4(),
                                    lensRadius: 0.0,
                                    focalDistance: 0.0,
                                    type: 1)
        } else if let sc = camera as? SphericalCamera {
            gpuCamera = GPU_Camera(cameraToWorld: sc.cameraToWorld.m.toSIMD4x4(),
                                    rasterToCamera: matrix_identity_float4x4,
                                    lensRadius: 0.0,
                                    focalDistance: 0.0,
                                    type: 2)
        } else {
            gpuCamera = GPU_Camera(cameraToWorld: matrix_identity_float4x4,
                                    rasterToCamera: matrix_identity_float4x4,
                                    lensRadius: 0.0,
                                    focalDistance: 0.0,
                                    type: 0)
        }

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

        // Accumulated direct lighting on CPU (averaged over iterations)
        var directLightAccum = [simd_float3](repeating: .zero, count: nPixels)

        // Build texture argument array (same as wavefront)
        let textureArray = wavefront.textures

        print("[SPPM] Starting render loop...")
        var totalPhotonsEmitted: UInt32 = 0

        for iteration in 0..<totalIterations {
            if shouldCancel?() == true { return }

            autoreleasepool {
                var iterationIndex = UInt32(iteration)

                guard let cmdBuf = context.commandQueue.makeCommandBuffer() else { return }

                // === Per-iteration grid recomputation ===
                // After iteration 0, recompute grid from actual VP positions and current maxRadius
                if iteration > 0 {
                    let vpPtr = visiblePointBuffer.contents().assumingMemoryBound(to: GPU_SPPMVisiblePoint.self)
                    var maxR: Float = 0
                    var boundsMin = simd_float3(repeating: Float.greatestFiniteMagnitude)
                    var boundsMax = simd_float3(repeating: -Float.greatestFiniteMagnitude)
                    var anyValid = false
                    for i in 0..<nPixels {
                        if vpPtr[i].valid != 0 {
                            anyValid = true
                            let p = vpPtr[i].position
                            let r = vpPtr[i].searchRadius
                            maxR = max(maxR, r)
                            boundsMin = simd_min(boundsMin, p)
                            boundsMax = simd_max(boundsMax, p)
                        }
                    }
                    if anyValid && maxR > 1e-8 {
                        // cellSize = maxRadius (matches pbrt-v4)
                        invCellSizeVal = 1.0 / maxR
                        // Expand bounds by maxRadius so edge VPs are fully covered
                        gridMin = boundsMin - simd_float3(repeating: maxR)
                    }
                }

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
                    enc.setBytes(&maxDepthVal, length: MemoryLayout<UInt32>.stride, index: 18)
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

                    if !textureArray.isEmpty {
                        enc.setTextures(textureArray, range: 0..<min(textureArray.count, 127))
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

                // === Phase 2: Build hash grid ===
                do {
                    let enc = cmdBuf.makeComputeCommandEncoder()!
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
                    let enc = cmdBuf.makeComputeCommandEncoder()!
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
                    var nPhotonsVal = UInt32(photonsPerIteration)
                    enc.setBytes(&nPhotonsVal, length: MemoryLayout<UInt32>.stride, index: 25)
                    enc.setBuffer(rgb2specBuf, offset: 0, index: 26)

                    // Medium data for volumetric scattering
                    let photonMedBuf = wavefront.mediumBuffer ?? context.device.makeBuffer(length: MemoryLayout<GPU_Medium>.stride, options: .storageModeShared)!
                    enc.setBuffer(photonMedBuf, offset: 0, index: 27)
                    var photonMedSlotCount = wavefront.mediumSlotCount
                    enc.setBytes(&photonMedSlotCount, length: MemoryLayout<UInt32>.stride, index: 28)

                    if !textureArray.isEmpty {
                        enc.setTextures(textureArray, range: 0..<min(textureArray.count, 127))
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
                    let enc = cmdBuf.makeComputeCommandEncoder()!
                    enc.setComputePipelineState(updateStatisticsPipeline)
                    enc.setBuffer(visiblePointBuffer, offset: 0, index: 0)
                    enc.setBytes(&nPixelsVal, length: MemoryLayout<UInt32>.stride, index: 1)
                    enc.setBytes(&alphaVal, length: MemoryLayout<Float>.stride, index: 2)

                    let tw = threadgroupWidth1D(for: updateStatisticsPipeline)
                    enc.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
                    enc.endEncoding()
                }

                // Submit all phases as a single command buffer
                cmdBuf.commit()
                cmdBuf.waitUntilCompleted()

                totalPhotonsEmitted += UInt32(photonsPerIteration)

            }

            // Read back pixel buffer and accumulate direct lighting
            let pixelPtr = pixelBuffer.contents().assumingMemoryBound(to: GPU_FilmPixel.self)
            for i in 0..<nPixels {
                let px = pixelPtr[i]
                directLightAccum[i] += simd_float3(px.color.x, px.color.y, px.color.z)
            }

            // Write combined result (averaged direct + photon) to film
            let invIterations = 1.0 / Float(iteration + 1)
            let vpPtr = visiblePointBuffer.contents().assumingMemoryBound(to: GPU_SPPMVisiblePoint.self)
            for y in 0..<res.y {
                for x in 0..<res.x {
                    let idx = y * res.x + x
                    // Averaged direct lighting
                    let direct = directLightAccum[idx] * invIterations
                    // Photon contribution from visible point
                    var photon = simd_float3.zero
                    if vpPtr[idx].valid != 0 {
                        let r = vpPtr[idx].searchRadius
                        let tau = simd_float3(vpPtr[idx].tau.x, vpPtr[idx].tau.y, vpPtr[idx].tau.z)
                        let isVolumetric = vpPtr[idx].mediumIndex >= 0
                        // Surface VP: disk area = pi*r^2. Volumetric VP: sphere volume = (4/3)*pi*r^3
                        let kernelSize = isVolumetric ? (4.0 / 3.0) * Float.pi * r * r * r : Float.pi * r * r
                        let denom = kernelSize * max(Float(totalPhotonsEmitted), 1.0)
                        // throughput is already converted to output RGB on GPU
                        let tRGB = simd_float3(vpPtr[idx].throughput.x, vpPtr[idx].throughput.y, vpPtr[idx].throughput.z)
                        photon = tau / denom * tRGB
                    }
                    let combined = direct + photon
                    let L = Spectrumf(values: [combined.x, combined.y, combined.z, 1.0])
                    film.setPixel(x: x, y: y, L: L, weight: 1.0)
                }
            }

            // Diagnostics every 64 iterations
            if (iteration + 1) % 64 == 0 || iteration == 0 {
                var sumDirect = simd_float3.zero
                var sumPhoton = simd_float3.zero
                var totalM: Float = 0
                var totalRadius: Float = 0
                var maxR: Float = 0
                var validCount = 0
                for i in 0..<nPixels {
                    let d = directLightAccum[i] * invIterations
                    sumDirect += d
                    if vpPtr[i].valid != 0 {
                        validCount += 1
                        totalM += vpPtr[i].M
                        totalRadius += vpPtr[i].searchRadius
                        maxR = max(maxR, vpPtr[i].searchRadius)
                        let r = vpPtr[i].searchRadius
                        let tau = simd_float3(vpPtr[i].tau.x, vpPtr[i].tau.y, vpPtr[i].tau.z)
                        let isVol = vpPtr[i].mediumIndex >= 0
                        let ks = isVol ? (4.0 / 3.0) * Float.pi * r * r * r : Float.pi * r * r
                        let denom = ks * max(Float(totalPhotonsEmitted), 1.0)
                        let tRGB = simd_float3(vpPtr[i].throughput.x, vpPtr[i].throughput.y, vpPtr[i].throughput.z)
                        sumPhoton += tau / denom * tRGB
                    }
                }
                let avgD = sumDirect / Float(max(nPixels, 1))
                let avgP = sumPhoton / Float(max(nPixels, 1))
                let avgM = validCount > 0 ? totalM / Float(validCount) : 0
                let avgR = validCount > 0 ? totalRadius / Float(validCount) : 0
                print("[SPPM] Iter \(iteration+1): direct=\(avgD) photon=\(avgP) avgM=\(avgM) avgR=\(avgR) maxR=\(maxR) valid=\(validCount)/\(nPixels)")
            }

            let frac = Double(iteration + 1) / Double(totalIterations)
            progress?(frac)
            print("[SPPM] Iteration \(iteration + 1)/\(totalIterations) complete. Total photons: \(totalPhotonsEmitted)")
        }

        print("[SPPM] Render complete.")
    }
}
