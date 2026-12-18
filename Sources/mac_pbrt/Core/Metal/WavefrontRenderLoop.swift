import Metal
import MetalKit
import MetalPerformanceShaders
import Foundation
import simd

extension WavefrontIntegrator {
    @discardableResult
    func recordRenderSetupFailure(_ failure: RenderSetupFailure, message: String? = nil) -> Bool {
        lastRenderSetupFailure = failure
        diagnostics.log(message ?? "[RENDER GUARD] \(failure.errorDescription ?? "Render setup failed.")")
        return false
    }

    func missingRequiredSceneResourceNames() -> [String] {
        var missing: [String] = []

        func appendIfMissing<T>(_ resource: T?, name: String) {
            if resource == nil {
                missing.append(name)
            }
        }

        appendIfMissing(ias, name: "ias")
        appendIfMissing(vertexBuffer, name: "vertexBuffer")
        appendIfMissing(normalBuffer, name: "normalBuffer")
        appendIfMissing(indexBuffer, name: "indexBuffer")
        appendIfMissing(uvBuffer, name: "uvBuffer")
        appendIfMissing(materialBuffer, name: "materialBuffer")
        appendIfMissing(instanceDataBuffer, name: "instanceDataBuffer")
        appendIfMissing(emissiveTriangleBuffer, name: "emissiveTriangleBuffer")
        appendIfMissing(emissiveTriangleCDFBuffer, name: "emissiveTriangleCDFBuffer")
        appendIfMissing(emissivePrimitiveToLightIndexBuffer, name: "emissivePrimitiveToLightIndexBuffer")
        appendIfMissing(emissiveTriangleToAreaLightIndexBuffer, name: "emissiveTriangleToAreaLightIndexBuffer")
        appendIfMissing(lightBuffer, name: "lightBuffer")
        return missing
    }

    func buildFilterCDF(filter: Filter, N: Int)
        -> (marginal: [Float], conditional: [Float], config: GPU_FilterConfig,
            cellWeights: [Float], hasNegativeLobes: Bool) {
        let rx = filter.radius.x, ry = filter.radius.y
        var grid = [[Float]](repeating: [Float](repeating: 0, count: N), count: N)
        var signedGrid = [Float](repeating: 0, count: N * N)
        var signedSum: Double = 0
        var absSum: Double = 0
        var hasNegativeLobes = false
        for j in 0..<N {
            for i in 0..<N {
                let px = rx * (2 * (Float(i) + 0.5) / Float(N) - 1)
                let py = ry * (2 * (Float(j) + 0.5) / Float(N) - 1)
                // PBRT v4 FilterSampler samples |f| and weights by f / pdf.
                let f = filter.evaluate(p: simd_float2(px, py))
                grid[j][i] = abs(f)
                signedGrid[j * N + i] = f
                signedSum += Double(f)
                absSum += Double(abs(f))
                if f < 0 { hasNegativeLobes = true }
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
        // The film divides by the sample count rather than by the weight sum,
        // so the per-sample weight f / pdf is normalised by the filter integral:
        // sign(f) * sum|f| / sum f.
        var cellWeights = [Float](repeating: 1, count: N * N)
        if hasNegativeLobes && signedSum > 0 {
            let magnitude = Float(absSum / signedSum)
            for k in 0..<(N * N) {
                cellWeights[k] = signedGrid[k] < 0 ? -magnitude : magnitude
            }
        } else {
            hasNegativeLobes = false
        }
        return (marginal, conditionalFlat, config, cellWeights, hasNegativeLobes)
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)? = nil) {
        render(scene: scene, progress: progress, shouldCancel: shouldCancel, buildOnly: false)
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)? = nil, buildOnly: Bool) {
        RenderMemoryBenchmark.shared.begin("scene-build", device: context.device)
        if shouldCancel?() == true { return }
        lastRenderSetupFailure = nil
        textureUploadIssues.removeAll(keepingCapacity: true)
        GlobalMetalTextureCache.shared.lockForRender()
        defer { GlobalMetalTextureCache.shared.unlockForRender() }
        // Clear trackers from previous render to prevent accumulation
        memoryTrackers.removeAll(keepingCapacity: true)
        memoryTrackers.append(DeallocationTracker("WavefrontIntegrator"))
        spectralConductorData.removeAll(keepingCapacity: true)
        spectralConductorBuffer = nil
        pendingMeshTangents.removeAll()
        meshTangentBase = 0
        let res = film.fullResolution
        let nPixels = res.x * res.y
        let worldBounds = scene.worldBound()
        let worldDiag = worldBounds.pMax - worldBounds.pMin
        let sceneRadius = max(0.001, simd_length(worldDiag.toSIMD3()) * 0.5)
        guard let mediumResources = buildMediumResources(scene: scene) else {
            if lastRenderSetupFailure == nil { recordRenderSetupFailure(.mediumResources) }
            return
        }
        let mediumNameToSlot = mediumResources.mediumNameToSlot
        let gpuMedia = mediumResources.gpuMedia
        let densityTextures = mediumResources.densityTextures
        let dummyDensityTexture = mediumResources.dummyDensityTexture
        let allMajorantData = mediumResources.allMajorantData
        var initialCameraMediumIndex = mediumResources.initialCameraMediumIndex
        var mediumSlotCount = UInt32(gpuMedia.count)
        self.densityTextures3D = densityTextures
        self.dummyDensityTexture3D = dummyDensityTexture
        self.initialCameraMediumIndex = initialCameraMediumIndex
        
        // 1. Build Acceleration Structure if needed
        if ias == nil {
            meshGeometryCache.removeAll()
            defer { meshGeometryCache.removeAll() }
            if shouldCancel?() == true { return }
            var allVertices: [Point3f] = []
            var allNormals: [Normal3f] = []
            var allIndices: [UInt32] = []
            var allUVs: [simd_float2] = []
            var gpuMaterials: [GPU_Material] = []
            constantAlphaByGPUMaterial.removeAll()
            alphaTextureByGPUMaterial.removeAll()
            var materialMap: [MaterialCacheKey: Int32] = [:]
            var gatheredInstances: [PrimitiveInstanceEntry] = []
            var gatheredTextures: [MTLTexture] = []
            var textureMap: [String: Int32] = [:]
            let textureLoader = MTKTextureLoader(device: context.device)
            let maxTexStr = Self.maxTextureSize > 0 ? "\(Self.maxTextureSize)px" : "unlimited"
            diagnostics.log(.debug, "[Texture] Optimization: max size=\(maxTexStr)")

            var estimatedMaterialTextureKeys = Set<String>()
            var visitedTextureMaterials = Set<ObjectIdentifier>()
            collectSceneImageTextureKeys(scene.aggregate, visitedMaterials: &visitedTextureMaterials, into: &estimatedMaterialTextureKeys)
            prioritizeBaseTextures = estimatedMaterialTextureKeys.count > Self.maxMaterialTextureSlots
            if prioritizeBaseTextures {
                diagnostics.log("[Texture] Scene references \(estimatedMaterialTextureKeys.count) unique material image textures; prioritizing base/alpha textures over bump/normal maps for the \(Self.maxMaterialTextureSlots)-slot GPU table.")
            }

            var prototypeCache: [ObjectIdentifier: [PrototypeInstanceEntry]] = [:]
            gpuAnalyticShapes.removeAll(keepingCapacity: true)
            collectPrimitives(primitive: scene.aggregate, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &gatheredTextures, textureMap: &textureMap, textureLoader: textureLoader, instances: &gatheredInstances, prototypeCache: &prototypeCache)
            guard lastRenderSetupFailure == nil else { return }
            let emissiveResources = buildAndUploadEmissiveTriangles(
                gatheredInstances: gatheredInstances,
                gpuMaterials: gpuMaterials,
                allVertices: allVertices,
                allNormals: allNormals,
                allIndices: allIndices,
                allUVs: allUVs
            )

            if !uploadCollectedSceneBuffers(allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, gatheredInstances: gatheredInstances) {
                recordRenderSetupFailure(.sceneBufferUpload)
                return
            }

            if !buildTopLevelAccelerationStructure(gatheredInstances: gatheredInstances, gpuMaterials: gpuMaterials) {
                recordRenderSetupFailure(.topLevelAccelerationStructure)
                return
            }
            
            guard var gpuLights = buildSceneLights(scene: scene, sceneRadius: sceneRadius, textureLoader: textureLoader, gatheredTextures: &gatheredTextures) else { return }
            appendEmissiveAreaLights(to: &gpuLights, resources: emissiveResources)

            if gatheredTextures.count > 127 {
                diagnostics.log("[WARNING] Scene has \(gatheredTextures.count) textures but Metal supports max 127 material texture slots. Textures at index 127+ will be unavailable — affected materials will sample fallback data.")
            }
            self.textures = gatheredTextures
            uploadLightBuffers(gpuLights: &gpuLights, sceneRadius: sceneRadius, gpuEmissiveTriangles: emissiveResources.triangles)
        }
        
        let missingSceneResources = missingRequiredSceneResourceNames()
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
              let emissiveTriToLightBuf = emissiveTriangleToAreaLightIndexBuffer,
              let requiredLightBuffer = lightBuffer else {
            recordRenderSetupFailure(.missingSceneResources(missingSceneResources))
            return
        }
        if shouldCancel?() == true { return }

        let mediumUpload = gpuMedia.isEmpty ? [GPU_Medium()] : gpuMedia
        let medBufSize = mediumUpload.count * MemoryLayout<GPU_Medium>.stride
        guard let mediumBuffer = context.device.makeBuffer(bytes: mediumUpload, length: medBufSize, options: .storageModeShared) else {
            recordRenderSetupFailure(.bufferAllocation("medium buffer"))
            return
        }
        self.mediumBuffer = mediumBuffer
        self.mediumSlotCount = UInt32(gpuMedia.count)
        MemoryTracker.shared.track("MTLBuffer.media", bytes: medBufSize)
        // Create majorant grid buffer for grid media DDA traversal
        let majorantUpload = allMajorantData.isEmpty ? [Float(0)] : allMajorantData
        let majBufSize = majorantUpload.count * MemoryLayout<Float>.stride
        guard let majorantGridBuffer = context.device.makeBuffer(bytes: majorantUpload, length: majBufSize, options: .storageModeShared) else {
            recordRenderSetupFailure(.bufferAllocation("majorant grid buffer"))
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

        let pipelines: WavefrontRenderPipelines
        let activeMediumPipelines: MediumPipelines?
        do {
            pipelines = try renderPipelines ?? WavefrontRenderPipelines(context: context)
            renderPipelines = pipelines
            if gpuMedia.isEmpty {
                activeMediumPipelines = nil
            } else {
                let options = transportOptions(for: scene)
                if mediumPipelines?.options != options {
                    mediumPipelines = try MediumPipelines(context: context, options: options)
                }
                activeMediumPipelines = mediumPipelines
            }
        } catch {
            recordRenderSetupFailure(.gpuExecution(error.localizedDescription))
            return
        }

        // 2. Allocate buffers (pooled to reduce allocation churn across render() calls)
        let rayBufferSize = nPixels * MemoryLayout<GPU_Ray>.stride
        let hitBufferSize = nPixels * MemoryLayout<GPU_Intersection>.stride
        let pixelBufferSize = nPixels * MemoryLayout<GPU_FilmPixel>.stride

        guard let rayBuffer = pooledBuffer(length: rayBufferSize, options: .storageModePrivate),
              let hitBuffer = pooledBuffer(length: hitBufferSize, options: .storageModePrivate),
              let pixelBuffer = pooledBuffer(length: pixelBufferSize, options: .storageModeShared) else {
            recordRenderSetupFailure(.bufferAllocation("ray/hit/pixel buffers"))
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
        func makeCommandBuffer(label: String) -> MTLCommandBuffer? {
            guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
                recordRenderSetupFailure(.commandBuffer(label))
                return nil
            }
            return commandBuffer
        }

        func makeBlitEncoder(_ commandBuffer: MTLCommandBuffer, label: String) -> MTLBlitCommandEncoder? {
            guard let encoder = commandBuffer.makeBlitCommandEncoder() else {
                recordRenderSetupFailure(.blitEncoder(label))
                return nil
            }
            return encoder
        }

        func makeComputeEncoder(_ commandBuffer: MTLCommandBuffer, label: String) -> MTLComputeCommandEncoder? {
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                recordRenderSetupFailure(.computeEncoder(label))
                return nil
            }
            return encoder
        }
        
        // Clear Pixel Buffer once at the start of all samples
        guard let initialCommandBuffer = makeCommandBuffer(label: "initial clear"),
              let initialBlitEncoder = makeBlitEncoder(initialCommandBuffer, label: "initial clear") else {
            return
        }
        initialBlitEncoder.fill(buffer: pixelBuffer, range: 0..<pixelBufferSize, value: 0)
        initialBlitEncoder.endEncoding()
        initialCommandBuffer.commit()
        if let failure = initialCommandBuffer.executionFailureAfterWaiting() {
            recordRenderSetupFailure(failure)
            return
        }
        
        let generateThreadsPerThreadgroup = threadgroupSize(for: pipelines.generateRaysPipeline)
        let compactThreadsPerThreadgroup = threadgroupSize(for: pipelines.compactActiveRaysPipeline)
        let compactMediumThreadsPerThreadgroupWidth = activeMediumPipelines.map { threadgroupWidth1D(for: $0.compact) } ?? 1
        let processMediumThreadsPerThreadgroupWidth = activeMediumPipelines.map { threadgroupWidth1D(for: $0.process) } ?? 1
        let nullBoundaryThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.continueNullBoundaryHitsPipeline)
        // Extra intersect/medium/null passes per bounce for rays crossing null
        // interfaces. pbrt-v4 crosses any number of them without spending path depth; a
        // ray left over after the last pass here continues in the next bounce and so
        // loses one bounce of depth. n passes cover n + 1 crossings in a row; a segment
        // crosses a convex interface shape at most twice, so the count follows the number
        // of interface shapes, between 8 and 32 (every pass is dispatched whether or not
        // any ray still needs it).
        let maxNullBoundaryPassesPerBounce = min(32, max(8, 2 * nullBoundaryInstanceCount))
        let compactHitsThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.compactSurfaceHitsPipeline)
        let escapedThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.handleEscapedRaysPipeline)
        let emissiveThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.handleEmissiveHitsPipeline)
        let intersectThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.intersectRaysPipeline)
        let shadeMeasuredThreadsPerThreadgroupWidth = shadeSurfaceMeasuredPipeline.map { threadgroupWidth1D(for: $0) } ?? 64
        let traceShadowThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.traceShadowRaysPipeline)
        let accumulateShadowThreadsPerThreadgroupWidth = threadgroupWidth1D(for: pipelines.accumulateShadowContributionsPipeline)
        let threadsPerGrid = MTLSize(width: res.x, height: res.y, depth: 1)
        // Each live surface path samples one light and belongs to one material queue.
        // Keep the larger allowance for medium scattering.
        let mediumShadowSlots = nPixels <= 1_000_000 ? 4 : 2
        let shadowQueueMultiplier = activeMediumPipelines == nil ? 1 : mediumShadowSlots
        let shadowQueueCapacity = max(nPixels, 1) * shadowQueueMultiplier
        let shadowRayStride = MemoryLayout<GPU_ShadowRay>.stride
        let queueIndexSize = nPixels * MemoryLayout<UInt32>.stride
        let counterSize = MemoryLayout<UInt32>.stride
        func materialQueueBytes(_ kind: Int) -> Int {
            materialQueueKinds.contains(kind) ? queueIndexSize : counterSize
        }
        guard let activeRayIndexBuffer = pooledBuffer(length: queueIndexSize, options: .storageModePrivate),
              let activeRayCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let matteHitIndexBuffer = pooledBuffer(length: materialQueueBytes(0), options: .storageModePrivate),
              let matteHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let mirrorHitIndexBuffer = pooledBuffer(length: materialQueueBytes(1), options: .storageModePrivate),
              let mirrorHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let glassHitIndexBuffer = pooledBuffer(length: materialQueueBytes(2), options: .storageModePrivate),
              let glassHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let metalHitIndexBuffer = pooledBuffer(length: materialQueueBytes(3), options: .storageModePrivate),
              let metalHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let plasticCoatedHitIndexBuffer = pooledBuffer(length: materialQueueBytes(4), options: .storageModePrivate),
              let plasticCoatedHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let hairHitIndexBuffer = pooledBuffer(length: materialQueueBytes(5), options: .storageModePrivate),
              let hairHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let measuredHitIndexBuffer = pooledBuffer(length: materialQueueBytes(6), options: .storageModePrivate),
              let measuredHitCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let mediumRayIndexBuffer = pooledBuffer(length: gpuMedia.isEmpty ? counterSize : queueIndexSize, options: .storageModePrivate),
              let mediumRayCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let mediumDebugCountBuffer = pooledBuffer(length: 16 * counterSize, options: .storageModeShared),
              let nullQueueIndexBufferA = pooledBuffer(length: hasNullBoundaries ? queueIndexSize : counterSize, options: .storageModePrivate),
              let nullQueueIndexBufferB = pooledBuffer(length: hasNullBoundaries ? queueIndexSize : counterSize, options: .storageModePrivate),
              let nullQueueCountBufferA = pooledBuffer(length: counterSize, options: .storageModeShared),
              let nullQueueCountBufferB = pooledBuffer(length: counterSize, options: .storageModeShared),
              let nullPassMediumCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let shadowRayBuffer = pooledBuffer(length: shadowQueueCapacity * shadowRayStride, options: .storageModePrivate),
              let shadowVisibilityBuffer = pooledBuffer(length: shadowQueueCapacity * MemoryLayout<UInt32>.stride, options: .storageModePrivate),
              let shadowRayCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared),
              let shadowOverflowCountBuffer = pooledBuffer(length: counterSize, options: .storageModeShared) else {
            recordRenderSetupFailure(.bufferAllocation("wavefront queue buffers"))
            return
        }

        // A material queue absent from the uploaded table cannot receive hits.
        // Prepare its pipeline on first use and keep only active dispatches.
        let materialQueues = [
            (WavefrontKernelNames.shadeSurfaceMatte, matteHitIndexBuffer, matteHitCountBuffer),
            (WavefrontKernelNames.shadeSurfaceMirror, mirrorHitIndexBuffer, mirrorHitCountBuffer),
            (WavefrontKernelNames.shadeSurfaceGlass, glassHitIndexBuffer, glassHitCountBuffer),
            (WavefrontKernelNames.shadeSurfaceMetal, metalHitIndexBuffer, metalHitCountBuffer),
            (WavefrontKernelNames.shadeSurfacePlasticCoated, plasticCoatedHitIndexBuffer, plasticCoatedHitCountBuffer),
            (WavefrontKernelNames.shadeSurfaceHair, hairHitIndexBuffer, hairHitCountBuffer)
        ]
        var shadePasses: [(MTLComputePipelineState, MTLBuffer, MTLBuffer, Int, Bool)] = []
        do {
            for (kind, queue) in materialQueues.enumerated() where materialQueueKinds.contains(kind) {
                let (name, indices, count) = queue
                let pipeline = try shadingPipelines[name] ?? context.makeComputePipelineState(functionName: name)
                shadingPipelines[name] = pipeline
                shadePasses.append((pipeline, indices, count, threadgroupWidth1D(for: pipeline), name == WavefrontKernelNames.shadeSurfaceMetal))
            }
        } catch {
            recordRenderSetupFailure(.gpuExecution(error.localizedDescription))
            return
        }

        // Log total transient GPU memory allocation
        let transientBytes = rayBufferSize + hitBufferSize + pixelBufferSize
            + queueIndexSize + mediumRayIndexBuffer.length
            + (0..<7).reduce(0) { $0 + materialQueueBytes($1) }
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
        let (filterMarginal, filterConditional, filterConfig, filterCellWeights, filterHasNegativeLobes) = buildFilterCDF(filter: gpuFilter, N: 32)
        let mergeFilterPipeline = filterHasNegativeLobes ? mergeFilterWeightedSamplePipeline : nil
        if filterHasNegativeLobes && mergeFilterPipeline == nil {
            diagnostics.log("[WavefrontIntegrator] Signed pixel-filter weights unavailable; negative filter lobes are ignored.")
        }
        // With signed filter weights each sample is staged separately and
        // folded into the film with its weight once its bounces are complete.
        let stagingPixelBuffer: MTLBuffer? = (mergeFilterPipeline != nil)
            ? context.device.makeBuffer(length: pixelBufferSize, options: .storageModePrivate)
            : nil
        // Per-pixel (rgbSum, weightSum) for pbrt's weight-sum normalisation; a new
        // Metal buffer starts zeroed.
        let filterSumBuffer: MTLBuffer? = (stagingPixelBuffer != nil)
            ? context.device.makeBuffer(length: max(1, nPixels) * MemoryLayout<simd_float4>.stride, options: .storageModePrivate)
            : nil
        let usesSignedFilterWeights = mergeFilterPipeline != nil && stagingPixelBuffer != nil && filterSumBuffer != nil
        let accumulationPixelBuffer: MTLBuffer = usesSignedFilterWeights ? stagingPixelBuffer! : pixelBuffer
        if let stagingPixelBuffer {
            guard let clearCommandBuffer = makeCommandBuffer(label: "staging clear"),
                  let clearEncoder = makeBlitEncoder(clearCommandBuffer, label: "staging clear") else {
                return
            }
            clearEncoder.fill(buffer: stagingPixelBuffer, range: 0..<pixelBufferSize, value: 0)
            clearEncoder.endEncoding()
            clearCommandBuffer.commit()
            if let failure = clearCommandBuffer.executionFailureAfterWaiting() {
                recordRenderSetupFailure(failure)
                return
            }
        }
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
                options: .storageModeShared),
              let filterCellWeightBuffer = context.device.makeBuffer(
                bytes: filterCellWeights,
                length: filterCellWeights.count * MemoryLayout<Float>.stride,
                options: .storageModeShared),
              let pixelFilterWeightBuffer = context.device.makeBuffer(
                length: max(1, nPixels) * MemoryLayout<Float>.stride,
                options: .storageModePrivate) else {
            recordRenderSetupFailure(.bufferAllocation("filter CDF buffers"))
            return
        }

        diagnostics.log("[RENDER] Starting \(totalSamples) samples, \(res.x)x\(res.y), maxBounces=\(maxDepth)")
        let maxComponent = filmClampParameters().maxComponentValue
        let needsReadbackHistory = denoiser != nil || (maxComponent > 0 && maxComponent < Float.greatestFiniteMagnitude)
        var rawPixelAccum = [simd_float3](repeating: .zero, count: needsReadbackHistory ? nPixels : 0)
        var filmPixelAccum = [simd_float3](repeating: .zero, count: needsReadbackHistory ? nPixels : 0)
        let filmReadbackInterval = needsReadbackHistory ? 1 : max(1, min(8, totalSamples / 16))
        var samplingOptions = scene.renderOptions
        if gpuLightCount == 1 {
            samplingOptions.lightSamplerStrategy = "uniform"
        } else if scene.integratorName.lowercased() == "bdpt", gpuLightCount > 1 {
            // The camera-path fallback can use position and normal to choose among
            // local lights. For distant and environment lights, retain the power PMF.
            let lights = requiredLightBuffer.contents().assumingMemoryBound(to: GPU_Light.self)
            let hasLocalLight = (0..<Int(gpuLightCount)).contains {
                lights[$0].type != 1 && lights[$0].type != 2
            }
            if hasLocalLight { samplingOptions.lightSamplerStrategy = "bvh" }
        }
        let cameraSeed = UInt32(truncatingIfNeeded: Int64(samplingOptions.seed))
        // Largest coordinate magnitude of the scene and the camera: sizes the ray offsets.
        var sceneExtent: Float = 0
        for v in [worldBounds.pMin.toSIMD3(), worldBounds.pMax.toSIMD3()] where v.x.isFinite && v.y.isFinite && v.z.isFinite {
            sceneExtent = max(sceneExtent, simd_reduce_max(simd_abs(v)))
        }
        let cameraOrigin = camera.cameraToWorld.m.toSIMD4x4().columns.3
        if cameraOrigin.x.isFinite && cameraOrigin.y.isFinite && cameraOrigin.z.isFinite {
            sceneExtent = max(sceneExtent, simd_reduce_max(simd_abs(simd_float3(cameraOrigin.x, cameraOrigin.y, cameraOrigin.z))))
        }
        let renderOptionBits = GPURenderOptions.pack(samplingOptions,
                                                   usesIndependentSampler: sampler is IndependentSampler,
                                                   enableGPUDiagnostics: diagnostics.gpuReadbacksEnabled,
                                                   rayEpsilonExponent: GPURenderOptions.rayEpsilonExponent(sceneExtent: sceneExtent))
        let filmFilterMetadata = makeGPUFilmFilterMetadata(scene.pixelFilter)
        let rasterOffset = simd_uint2(UInt32(max(0, film.sampleBoundsMin.x)),
                                      UInt32(max(0, film.sampleBoundsMin.y)))

        var gpuCamera: GPU_Camera
        // Lens description for a realistic camera; a zero header otherwise.
        var lensData = [Float](repeating: 0, count: 8)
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
            // pbrt-v4 RealisticCamera: every camera ray is traced through the lens
            // elements on the GPU (realistic_camera_generate_ray).
            lensData = rc.gpuLensData()
            gpuCamera = GPU_Camera(
                cameraToWorld: rc.cameraToWorld.m.toSIMD4x4(),
                rasterToCamera: matrix_identity_float4x4,
                lensRadius: 0,
                focalDistance: 1,
                type: 4,
                fullResolution: simd_uint2(UInt32(max(1, rc.fullResolution.x)),
                                           UInt32(max(1, rc.fullResolution.y))),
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
        var shadeFrame = GPU_ShadeFrame(camera: gpuCamera, emissiveNEESamples: self.emissiveNEESamples,
                                        samplesPerPixel: totalSamples)
        shadeFrame.tangentBase = meshTangentBase
        guard let lensDataBuffer = context.device.makeBuffer(
                bytes: lensData,
                length: lensData.count * MemoryLayout<Float>.stride,
                options: .storageModeShared) else {
            recordRenderSetupFailure(.bufferAllocation("camera lens buffer"))
            return
        }

        RenderMemoryBenchmark.shared.begin("render", device: context.device)
        for s in 0..<totalSamples {
            guard lastRenderSetupFailure == nil else { return }
            if shouldCancel?() == true {
                diagnostics.log("[RENDER] Cancelled at sample \(s)")
                return
            }
            autoreleasepool {
                if shouldCancel?() == true { return }
                var resValue = simd_uint2(UInt32(res.x), UInt32(res.y))
                var sampleIdx = UInt32(s)

                // Kernel A: Generate Rays once per sample.
                guard let primaryCommandBuffer = makeCommandBuffer(label: "ray generation and first bounce") else { return }
                guard let genEncoder = makeComputeEncoder(primaryCommandBuffer, label: "ray generation") else { return }
                genEncoder.setComputePipelineState(pipelines.generateRaysPipeline)
                genEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontRayGenerationBindings.rays)
                genEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: WavefrontRayGenerationBindings.resolution)
                genEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: WavefrontRayGenerationBindings.sampleIndex)

                if s == 0 {
                    diagnostics.log(.debug, "[Debug] Sending GPU_Camera with type: \(gpuCamera.type) for sample \(s)")
                }

                genEncoder.setBytes(&gpuCamera, length: MemoryLayout<GPU_Camera>.stride, index: WavefrontRayGenerationBindings.camera)
                genEncoder.setBytes(&initialCameraMediumIndex, length: MemoryLayout<Int32>.size, index: WavefrontRayGenerationBindings.initialMediumIndex)
                genEncoder.setBuffer(filterConfigBuffer, offset: 0, index: WavefrontRayGenerationBindings.filterConfig)
                genEncoder.setBuffer(filterMarginalBuffer, offset: 0, index: WavefrontRayGenerationBindings.filterMarginalCDF)
                genEncoder.setBuffer(filterConditionalBuffer, offset: 0, index: WavefrontRayGenerationBindings.filterConditionalCDF)
                genEncoder.setBuffer(filterCellWeightBuffer, offset: 0, index: WavefrontRayGenerationBindings.filterCellWeights)
                genEncoder.setBuffer(pixelFilterWeightBuffer, offset: 0, index: WavefrontRayGenerationBindings.pixelFilterWeights)
                genEncoder.setBuffer(lensDataBuffer, offset: 0, index: WavefrontRayGenerationBindings.lensData)

                genEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: generateThreadsPerThreadgroup)
                genEncoder.endEncoding()
                // PBRT v4 PathIntegrator traces maxdepth + 1 path segments: surface
                // and environment emission is collected at depths 0...maxdepth,
                // while light sampling and scattering stop at maxdepth - 1. The
                // last iteration therefore only intersects and gathers emission;
                // without it the BSDF-sampled half of the final vertex's direct
                // lighting is lost.
                for bounce in 0...maxDepth {
                    let emissionOnlyPass = bounce == maxDepth
                    if shouldCancel?() == true { return }
                    guard let commandBuffer = bounce == 0 ? primaryCommandBuffer : makeCommandBuffer(label: "bounce \(bounce)") else { return }
                    guard let prepassBlit = makeBlitEncoder(commandBuffer, label: "bounce \(bounce) prepass") else { return }
                    prepassBlit.fill(buffer: shadowRayCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: shadowOverflowCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: activeRayCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: mediumRayCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    prepassBlit.fill(buffer: mediumDebugCountBuffer, range: 0..<(16 * MemoryLayout<UInt32>.stride), value: 0)
                    prepassBlit.endEncoding()

                    // Kernel B0: Compact active rays into a queue for queued wavefront stages.
                    guard let compactEncoder = makeComputeEncoder(commandBuffer, label: "active ray compaction") else { return }
                    compactEncoder.setComputePipelineState(pipelines.compactActiveRaysPipeline)
                    compactEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontActiveRayCompactionBindings.rays)
                    compactEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: WavefrontActiveRayCompactionBindings.resolution)
                    compactEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: WavefrontActiveRayCompactionBindings.activeRayIndices)
                    compactEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: WavefrontActiveRayCompactionBindings.activeRayCount)
                    compactEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: compactThreadsPerThreadgroup)
                    compactEncoder.endEncoding()

                    var activeRayQueueCapacity = UInt32(nPixels)
                    // The intersect / medium / null-boundary stages are parameterised by
                    // the ray queue they run over so that rays crossing a null interface
                    // can be re-traced within the same bounce (PBRT v4 skips such
                    // intersections without incrementing the path depth).
                    func encodeIntersection(queueIndices: MTLBuffer, queueCount: MTLBuffer) -> Bool {
                        // Kernel B1: Ray-Surface Intersection (Hardware RT) over compacted active-ray queue.
                        guard let intersectEncoder = makeComputeEncoder(commandBuffer, label: "ray intersection") else { return false }
                        intersectEncoder.setComputePipelineState(pipelines.intersectRaysPipeline)
                        intersectEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontQueuedIntersectionBindings.rays)
                        intersectEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontQueuedIntersectionBindings.hits)
                        intersectEncoder.setBuffer(queueIndices, offset: 0, index: WavefrontQueuedIntersectionBindings.activeRayIndices)
                        intersectEncoder.setBuffer(queueCount, offset: 0, index: WavefrontQueuedIntersectionBindings.activeRayCount)
                        intersectEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontQueuedIntersectionBindings.activeRayQueueCapacity)
                        intersectEncoder.setAccelerationStructure(accel, bufferIndex: WavefrontQueuedIntersectionBindings.accelerationStructure)
                    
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
                            intersectEncoder.setBuffer(analyticBuf, offset: 0, index: WavefrontQueuedIntersectionBindings.analyticShapes)
                            var count = self.gpuAnalyticShapeCount
                            intersectEncoder.setBytes(&count, length: MemoryLayout<UInt32>.size, index: WavefrontQueuedIntersectionBindings.analyticShapeCount)
                        }
                        intersectEncoder.setBuffer(instBuf, offset: 0, index: WavefrontQueuedIntersectionBindings.instanceData)
                        intersectEncoder.setBuffer(matBuf, offset: 0, index: WavefrontQueuedIntersectionBindings.materials)
                        intersectEncoder.setBuffer(iBuf, offset: 0, index: WavefrontQueuedIntersectionBindings.indices)
                        intersectEncoder.setBuffer(uvBuf, offset: 0, index: WavefrontQueuedIntersectionBindings.uvs)
                        intersectEncoder.setBuffer(vBuf, offset: 0, index: WavefrontQueuedIntersectionBindings.vertices)
                        if !self.textures.isEmpty {
                            intersectEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                        }

                        let intersectThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let intersectTgWidth = max(1, min(intersectThreadsPerThreadgroupWidth, nPixels))
                        let intersectThreadgroup = MTLSize(width: intersectTgWidth, height: 1, depth: 1)
                        intersectEncoder.dispatchThreads(intersectThreads, threadsPerThreadgroup: intersectThreadgroup)
                        intersectEncoder.endEncoding()
                        return true
                    }
                    guard encodeIntersection(queueIndices: activeRayIndexBuffer, queueCount: activeRayCountBuffer) else { return }

                    // Capture primary depth AOV for MetalFX denoiser (bounce 0 only)
                    if bounce == 0, let dnsr = denoiser, let aovPipeline = capturePrimaryAOVPipeline {
                        guard let aovEncoder = makeComputeEncoder(commandBuffer, label: "primary AOV capture") else { return }
                        aovEncoder.setComputePipelineState(aovPipeline)
                        aovEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontPrimaryAOVBindings.hits)
                        aovEncoder.setTexture(dnsr.depthTexture, index: WavefrontPrimaryAOVBindings.depthTexture)
                        aovEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: WavefrontPrimaryAOVBindings.resolution)
                        aovEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadgroupSize(for: aovPipeline))
                        aovEncoder.endEncoding()
                    }

                    func encodeMediumPass(queueIndices: MTLBuffer, queueCount: MTLBuffer, mediumCount: MTLBuffer, nullPass: Int) -> Bool {
                        // Kernel B1.5: Medium queue pass applies transmittance along the intersected segment.
                        if let mediumPipelines = activeMediumPipelines {
                            guard let compactMediumEncoder = makeComputeEncoder(commandBuffer, label: "medium ray compaction") else { return false }
                            compactMediumEncoder.setComputePipelineState(mediumPipelines.compact)
                            compactMediumEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontMediumRayCompactionBindings.rays)
                            compactMediumEncoder.setBuffer(queueIndices, offset: 0, index: WavefrontMediumRayCompactionBindings.activeRayIndices)
                            compactMediumEncoder.setBuffer(queueCount, offset: 0, index: WavefrontMediumRayCompactionBindings.activeRayCount)
                            compactMediumEncoder.setBuffer(mediumRayIndexBuffer, offset: 0, index: WavefrontMediumRayCompactionBindings.mediumRayIndices)
                            compactMediumEncoder.setBuffer(mediumCount, offset: 0, index: WavefrontMediumRayCompactionBindings.mediumRayCount)
                            compactMediumEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontMediumRayCompactionBindings.activeRayQueueCapacity)
                            let compactMediumThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                            let compactMediumTgWidth = max(1, min(compactMediumThreadsPerThreadgroupWidth, nPixels))
                            let compactMediumThreadgroup = MTLSize(width: compactMediumTgWidth, height: 1, depth: 1)
                            compactMediumEncoder.dispatchThreads(compactMediumThreads, threadsPerThreadgroup: compactMediumThreadgroup)
                            compactMediumEncoder.endEncoding()

                            guard let processMediumEncoder = makeComputeEncoder(commandBuffer, label: "medium processing") else { return false }
                            processMediumEncoder.setComputePipelineState(mediumPipelines.process)
                            processMediumEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontMediumProcessingBindings.rays)
                            processMediumEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontMediumProcessingBindings.hits)
                            processMediumEncoder.setBuffer(mediumRayIndexBuffer, offset: 0, index: WavefrontMediumProcessingBindings.mediumRayIndices)
                            processMediumEncoder.setBuffer(mediumCount, offset: 0, index: WavefrontMediumProcessingBindings.mediumRayCount)
                            var mediumQueueCapacity = UInt32(nPixels)
                            processMediumEncoder.setBytes(&mediumQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.mediumQueueCapacity)
                            processMediumEncoder.setBuffer(mediumBuffer, offset: 0, index: WavefrontMediumProcessingBindings.media)
                            processMediumEncoder.setBytes(&mediumSlotCount, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.mediumSlotCount)
                            processMediumEncoder.setBuffer(mediumDebugCountBuffer, offset: 0, index: WavefrontMediumProcessingBindings.mediumDebugCounters)
                            processMediumEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontMediumProcessingBindings.rgb2specData)
                            processMediumEncoder.setBuffer(requiredLightBuffer, offset: 0, index: WavefrontMediumProcessingBindings.lights)
                            var lightCountMedium = self.gpuLightCount
                            processMediumEncoder.setBytes(&lightCountMedium, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.lightCount)
                            processMediumEncoder.setBuffer(self.lightPMFBuffer ?? requiredLightBuffer, offset: 0, index: WavefrontMediumProcessingBindings.lightPMF)
                            processMediumEncoder.setBuffer(self.lightBVHNodeBuffer, offset: 0, index: WavefrontMediumProcessingBindings.lightBVHNodes)
                            processMediumEncoder.setBuffer(self.lightToBVHIndexBuffer, offset: 0, index: WavefrontMediumProcessingBindings.lightToBVHIndex)
                            processMediumEncoder.setBuffer(shadowRayBuffer, offset: 0, index: WavefrontMediumProcessingBindings.shadowRays)
                            processMediumEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: WavefrontMediumProcessingBindings.shadowRayCount)
                            var shadowQueueCapacityMedium = UInt32(nPixels)
                            processMediumEncoder.setBytes(&shadowQueueCapacityMedium, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.shadowQueueCapacity)
                            var pathDepthMedium = UInt32(bounce) | (emissionOnlyPass ? 0x8000_0000 : 0)
                            processMediumEncoder.setBytes(&pathDepthMedium, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.pathDepth)
                            processMediumEncoder.setBuffer(emissiveTriBuf, offset: 0, index: WavefrontMediumProcessingBindings.emissiveTriangles)
                            processMediumEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: WavefrontMediumProcessingBindings.emissiveTriangleCDF)
                            processMediumEncoder.setBuffer(emissivePrimMapBuf, offset: 0, index: WavefrontMediumProcessingBindings.emissivePrimitiveToLightIndex)
                            var emissiveTriCountMedium = self.emissiveTriangleCount
                            processMediumEncoder.setBytes(&emissiveTriCountMedium, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.emissiveTriangleCount)
                            var rngSeedMedium = UInt32(truncatingIfNeeded: bounce * 3521 + nullPass * 7919)
                            processMediumEncoder.setBytes(&rngSeedMedium, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.rngSeedBase)
                            processMediumEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.activeRayQueueCapacity)
                            processMediumEncoder.setBuffer(queueCount, offset: 0, index: WavefrontMediumProcessingBindings.activeRayCount)
                            // Bind 3D medium grids: density, rgbgrid sigma, Lescale, and temperature.
                            for i in 0..<WavefrontMediumProcessingBindings.mediumTextureCount {
                                if i < densityTextures.count {
                                    processMediumEncoder.setTexture(densityTextures[i], index: WavefrontMediumProcessingBindings.mediumTextureStart + i)
                                } else {
                                    processMediumEncoder.setTexture(dummyDensityTexture, index: WavefrontMediumProcessingBindings.mediumTextureStart + i)
                                }
                            }
                            // Bind environment map and CDF buffers for medium NEE
                            bindEnvironment(to: processMediumEncoder, primary: environmentMap, index: WavefrontMediumProcessingBindings.environmentMapTexture)
                            if !self.textures.isEmpty {
                                let textureCount = min(self.textures.count, WavefrontMediumProcessingBindings.materialTextureCount)
                                processMediumEncoder.setTextures(self.textures, range: WavefrontMediumProcessingBindings.materialTextureStart..<(WavefrontMediumProcessingBindings.materialTextureStart + textureCount))
                            }
                            processMediumEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontMediumProcessingBindings.envMapMarginalCDF)
                            processMediumEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontMediumProcessingBindings.envMapConditionalCDF)
                            processMediumEncoder.setBuffer(majorantGridBuffer, offset: 0, index: WavefrontMediumProcessingBindings.majorantGridData)
                            processMediumEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontMediumProcessingBindings.pixels)
                            processMediumEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: WavefrontMediumProcessingBindings.sampleIndex)
                            processMediumEncoder.setBuffer(self.spectralConductorBuffer ?? mediumDebugCountBuffer, offset: 0, index: WavefrontMediumProcessingBindings.spectralMediumData)

                            let mediumThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                            let mediumTgWidth = max(1, min(processMediumThreadsPerThreadgroupWidth, nPixels))
                            let mediumThreadgroup = MTLSize(width: mediumTgWidth, height: 1, depth: 1)
                            processMediumEncoder.dispatchThreads(mediumThreads, threadsPerThreadgroup: mediumThreadgroup)
                            processMediumEncoder.endEncoding()
                        }
                        return true
                    }
                    guard encodeMediumPass(queueIndices: activeRayIndexBuffer, queueCount: activeRayCountBuffer,
                                           mediumCount: mediumRayCountBuffer, nullPass: 0) else { return }

                    func encodeNullBoundaryPass(queueIndices: MTLBuffer, queueCount: MTLBuffer,
                                                continuedIndices: MTLBuffer, continuedCount: MTLBuffer) -> Bool {
                        guard let nullBoundaryEncoder = makeComputeEncoder(commandBuffer, label: "null-boundary continuation") else { return false }
                        nullBoundaryEncoder.setComputePipelineState(pipelines.continueNullBoundaryHitsPipeline)
                        nullBoundaryEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontNullBoundaryContinuationBindings.rays)
                        nullBoundaryEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontNullBoundaryContinuationBindings.hits)
                        nullBoundaryEncoder.setBuffer(queueIndices, offset: 0, index: WavefrontNullBoundaryContinuationBindings.activeRayIndices)
                        nullBoundaryEncoder.setBuffer(queueCount, offset: 0, index: WavefrontNullBoundaryContinuationBindings.activeRayCount)
                        nullBoundaryEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontNullBoundaryContinuationBindings.activeRayQueueCapacity)
                        nullBoundaryEncoder.setBuffer(instBuf, offset: 0, index: WavefrontNullBoundaryContinuationBindings.instanceData)
                        nullBoundaryEncoder.setBuffer(vBuf, offset: 0, index: WavefrontNullBoundaryContinuationBindings.vertices)
                        nullBoundaryEncoder.setBuffer(iBuf, offset: 0, index: WavefrontNullBoundaryContinuationBindings.indices)
                        nullBoundaryEncoder.setBuffer(mediumRayCountBuffer, offset: 0, index: WavefrontNullBoundaryContinuationBindings.nullContinuationCount)
                        nullBoundaryEncoder.setBuffer(continuedIndices, offset: 0, index: WavefrontNullBoundaryContinuationBindings.continuedRayIndices)
                        nullBoundaryEncoder.setBuffer(continuedCount, offset: 0, index: WavefrontNullBoundaryContinuationBindings.continuedRayCount)
                        nullBoundaryEncoder.setBuffer(nBuf, offset: 0, index: WavefrontNullBoundaryContinuationBindings.normals)
                        let nullBoundaryThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let nullBoundaryTgWidth = max(1, min(nullBoundaryThreadsPerThreadgroupWidth, nPixels))
                        let nullBoundaryThreadgroup = MTLSize(width: nullBoundaryTgWidth, height: 1, depth: 1)
                        nullBoundaryEncoder.dispatchThreads(nullBoundaryThreads, threadsPerThreadgroup: nullBoundaryThreadgroup)
                        nullBoundaryEncoder.endEncoding()
                        return true
                    }
                    if hasNullBoundaries {
                        // Pass 0 runs over every active ray; each further pass re-traces only
                        // the rays that just crossed a null interface. Rays still crossing
                        // interfaces after the last pass continue in the next bounce.
                        var inputIndices: MTLBuffer = activeRayIndexBuffer
                        var inputCount: MTLBuffer = activeRayCountBuffer
                        for nullPass in 0...maxNullBoundaryPassesPerBounce {
                            let outputIndices = nullPass % 2 == 0 ? nullQueueIndexBufferA : nullQueueIndexBufferB
                            let outputCount = nullPass % 2 == 0 ? nullQueueCountBufferA : nullQueueCountBufferB
                            guard let nullPrepassBlit = makeBlitEncoder(commandBuffer, label: "null-boundary pass \(nullPass) prepass") else { return }
                            nullPrepassBlit.fill(buffer: outputCount, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                            if nullPass > 0 {
                                nullPrepassBlit.fill(buffer: nullPassMediumCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                            }
                            nullPrepassBlit.endEncoding()
                            if nullPass > 0 {
                                guard encodeIntersection(queueIndices: inputIndices, queueCount: inputCount) else { return }
                                guard encodeMediumPass(queueIndices: inputIndices, queueCount: inputCount,
                                                       mediumCount: nullPassMediumCountBuffer, nullPass: nullPass) else { return }
                            }
                            guard encodeNullBoundaryPass(queueIndices: inputIndices, queueCount: inputCount,
                                                         continuedIndices: outputIndices, continuedCount: outputCount) else { return }
                            inputIndices = outputIndices
                            inputCount = outputCount
                        }
                    }

                    // Kernel B2: Escaped-ray handling in a dedicated stage.
                    guard let escapedEncoder = makeComputeEncoder(commandBuffer, label: "escaped ray handling") else { return }
                    escapedEncoder.setComputePipelineState(pipelines.handleEscapedRaysPipeline)
                    escapedEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontEscapedRayBindings.rays)
                    escapedEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontEscapedRayBindings.hits)
                    escapedEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontEscapedRayBindings.pixels)
                    escapedEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: WavefrontEscapedRayBindings.activeRayIndices)
                    escapedEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: WavefrontEscapedRayBindings.activeRayCount)
                    escapedEncoder.setBuffer(requiredLightBuffer, offset: 0, index: WavefrontEscapedRayBindings.lights)
                    var lightCountValue = self.gpuLightCount
                    escapedEncoder.setBytes(&lightCountValue, length: MemoryLayout<UInt32>.size, index: WavefrontEscapedRayBindings.lightCount)
                    escapedEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontEscapedRayBindings.activeRayQueueCapacity)
                    // Always bind buffers for argument validation, even if no env-map CDFs exist.
                    escapedEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontEscapedRayBindings.envMapMarginalCDF)
                    escapedEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontEscapedRayBindings.envMapConditionalCDF)
                    escapedEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontEscapedRayBindings.rgb2specData)
                    var pathDepthEscaped = UInt32(bounce)
                    escapedEncoder.setBytes(&pathDepthEscaped, length: MemoryLayout<UInt32>.size, index: WavefrontEscapedRayBindings.pathDepth)
                    escapedEncoder.setBuffer(self.lightPMFBuffer ?? requiredLightBuffer, offset: 0, index: WavefrontEscapedRayBindings.lightPMF)
                    escapedEncoder.setBuffer(self.lightBVHNodeBuffer, offset: 0, index: WavefrontEscapedRayBindings.lightBVHNodes)
                    escapedEncoder.setBuffer(self.lightToBVHIndexBuffer, offset: 0, index: WavefrontEscapedRayBindings.lightToBVHIndex)
                    bindEnvironment(to: escapedEncoder, primary: environmentMap, index: WavefrontEscapedRayBindings.environmentMapTexture)
                    let escapedThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let escapedTgWidth = max(1, min(escapedThreadsPerThreadgroupWidth, nPixels))
                    let escapedThreadgroup = MTLSize(width: escapedTgWidth, height: 1, depth: 1)
                    escapedEncoder.dispatchThreads(escapedThreads, threadsPerThreadgroup: escapedThreadgroup)
                    escapedEncoder.endEncoding()

                    // Kernel B3: Handle emissive intersections.
                    if hasSurfaceEmission {
                        guard let emissiveEncoder = makeComputeEncoder(commandBuffer, label: "emissive hit handling") else { return }
                        emissiveEncoder.setComputePipelineState(pipelines.handleEmissiveHitsPipeline)
                        emissiveEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontEmissiveHitBindings.rays)
                        emissiveEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontEmissiveHitBindings.hits)
                        emissiveEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontEmissiveHitBindings.pixels)
                        emissiveEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: WavefrontEmissiveHitBindings.activeRayIndices)
                        emissiveEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: WavefrontEmissiveHitBindings.activeRayCount)
                        emissiveEncoder.setBuffer(matBuf, offset: 0, index: WavefrontEmissiveHitBindings.materials)
                        emissiveEncoder.setBuffer(instBuf, offset: 0, index: WavefrontEmissiveHitBindings.instanceData)
                        var emissiveTriCount = self.emissiveTriangleCount
                        emissiveEncoder.setBytes(&emissiveTriCount, length: MemoryLayout<UInt32>.size, index: WavefrontEmissiveHitBindings.emissiveTriangleCount)
                        emissiveEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontEmissiveHitBindings.activeRayQueueCapacity)
                        emissiveEncoder.setBuffer(emissiveTriBuf, offset: 0, index: WavefrontEmissiveHitBindings.emissiveTriangles)
                        emissiveEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: WavefrontEmissiveHitBindings.emissiveTriangleCDF)
                        emissiveEncoder.setBuffer(emissivePrimMapBuf, offset: 0, index: WavefrontEmissiveHitBindings.emissivePrimitiveToLightIndex)
                        var emissivePrimCount = self.emissivePrimitiveCount
                        emissiveEncoder.setBytes(&emissivePrimCount, length: MemoryLayout<UInt32>.size, index: WavefrontEmissiveHitBindings.emissivePrimitiveCount)
                        emissiveEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontEmissiveHitBindings.rgb2specData)
                        var pathDepthEmissive = UInt32(bounce)
                        emissiveEncoder.setBytes(&pathDepthEmissive, length: MemoryLayout<UInt32>.size, index: WavefrontEmissiveHitBindings.pathDepth)
                        emissiveEncoder.setBuffer(requiredLightBuffer, offset: 0, index: WavefrontEmissiveHitBindings.lights)
                        var lightCountEmissive = self.gpuLightCount
                        emissiveEncoder.setBytes(&lightCountEmissive, length: MemoryLayout<UInt32>.size, index: WavefrontEmissiveHitBindings.lightCount)
                        emissiveEncoder.setBuffer(self.lightPMFBuffer ?? requiredLightBuffer, offset: 0, index: WavefrontEmissiveHitBindings.lightPMF)
                        emissiveEncoder.setBuffer(self.lightBVHNodeBuffer, offset: 0, index: WavefrontEmissiveHitBindings.lightBVHNodes)
                        emissiveEncoder.setBuffer(self.lightToBVHIndexBuffer, offset: 0, index: WavefrontEmissiveHitBindings.lightToBVHIndex)
                        emissiveEncoder.setBuffer(emissiveTriToLightBuf, offset: 0, index: WavefrontEmissiveHitBindings.emissiveTriangleToAreaLightIndex)
                        let emissiveThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let emissiveTgWidth = max(1, min(emissiveThreadsPerThreadgroupWidth, nPixels))
                        let emissiveThreadgroup = MTLSize(width: emissiveTgWidth, height: 1, depth: 1)
                        emissiveEncoder.dispatchThreads(emissiveThreads, threadsPerThreadgroup: emissiveThreadgroup)
                        emissiveEncoder.endEncoding()
                    }

                    if emissionOnlyPass {
                        // No shading, light sampling or shadow rays at depth == maxdepth.
                        // Shadow rays the medium stage queued for this segment are dropped.
                        commandBuffer.commit()
                        if let failure = commandBuffer.executionFailureAfterWaiting() {
                            recordRenderSetupFailure(failure)
                            return
                        }
                        break
                    }

                    // Kernel B4: Compact only true surface hits for queued shading.
                    // This acts as an adapter, transforming the Array of Structures (AOS) payload (GPU_Ray/GPU_Intersection)
                    // into Structure of Arrays (SOA) style execution queues based on material type.
                    guard let compactHitsBlit = makeBlitEncoder(commandBuffer, label: "surface-hit queue clear") else { return }
                    compactHitsBlit.fill(buffer: matteHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: mirrorHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: glassHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: metalHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: plasticCoatedHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: hairHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.fill(buffer: measuredHitCountBuffer, range: 0..<MemoryLayout<UInt32>.stride, value: 0)
                    compactHitsBlit.endEncoding()

                    guard let compactHitsEncoder = makeComputeEncoder(commandBuffer, label: "surface-hit compaction") else { return }
                    compactHitsEncoder.setComputePipelineState(pipelines.compactSurfaceHitsPipeline)
                    compactHitsEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.rays)
                    compactHitsEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.hits)
                    compactHitsEncoder.setBuffer(activeRayIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.activeRayIndices)
                    compactHitsEncoder.setBuffer(activeRayCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.activeRayCount)
                    compactHitsEncoder.setBuffer(matBuf, offset: 0, index: WavefrontSurfaceHitCompactionBindings.materials)
                    compactHitsEncoder.setBuffer(instBuf, offset: 0, index: WavefrontSurfaceHitCompactionBindings.instanceData)
                    compactHitsEncoder.setBuffer(matteHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.matteHitIndices)
                    compactHitsEncoder.setBuffer(matteHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.matteHitCount)
                    compactHitsEncoder.setBuffer(mirrorHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.mirrorHitIndices)
                    compactHitsEncoder.setBuffer(mirrorHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.mirrorHitCount)
                    compactHitsEncoder.setBuffer(glassHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.glassHitIndices)
                    compactHitsEncoder.setBuffer(glassHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.glassHitCount)
                    compactHitsEncoder.setBuffer(metalHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.metalHitIndices)
                    compactHitsEncoder.setBuffer(metalHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.metalHitCount)
                    compactHitsEncoder.setBuffer(plasticCoatedHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.plasticCoatedHitIndices)
                    compactHitsEncoder.setBuffer(plasticCoatedHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.plasticCoatedHitCount)
                    compactHitsEncoder.setBuffer(hairHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.hairHitIndices)
                    compactHitsEncoder.setBuffer(hairHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.hairHitCount)
                    compactHitsEncoder.setBytes(&activeRayQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceHitCompactionBindings.activeRayQueueCapacity)
                    compactHitsEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceHitCompactionBindings.sampleIndex)
                    compactHitsEncoder.setBuffer(measuredHitIndexBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.measuredHitIndices)
                    compactHitsEncoder.setBuffer(measuredHitCountBuffer, offset: 0, index: WavefrontSurfaceHitCompactionBindings.measuredHitCount)
                    if !self.textures.isEmpty {
                        compactHitsEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                    }
                    let compactHitThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                    let compactHitTgWidth = max(1, min(compactHitsThreadsPerThreadgroupWidth, nPixels))
                    let compactHitThreadgroup = MTLSize(width: compactHitTgWidth, height: 1, depth: 1)
                    compactHitsEncoder.dispatchThreads(compactHitThreads, threadsPerThreadgroup: compactHitThreadgroup)
                    compactHitsEncoder.endEncoding()
                    
                    var shadowCapacityValue = UInt32(shadowQueueCapacity)

                    for (shadePipeline, hitIdxBuf, hitCountBuf, tgWidth, usesConductorData) in shadePasses {
                        guard let shadeEncoder = makeComputeEncoder(commandBuffer, label: "surface shading") else { return }
                        shadeEncoder.setComputePipelineState(shadePipeline)
                        shadeEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.rays)
                        shadeEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.hits)
                        shadeEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.pixels)
                        shadeEncoder.setBuffer(self.lightPMFBuffer ?? requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.lightPMF)
                        shadeEncoder.setBuffer(vBuf, offset: 0, index: WavefrontSurfaceShadingBindings.vertices)
                        shadeEncoder.setBuffer(iBuf, offset: 0, index: WavefrontSurfaceShadingBindings.indices)
                        shadeEncoder.setBuffer(nBuf, offset: 0, index: WavefrontSurfaceShadingBindings.normals)
                        shadeEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.sampleIndex)
                        shadeEncoder.setBuffer(requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.lights)
                        var lCount = self.gpuLightCount
                        shadeEncoder.setBytes(&lCount, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.lightCount)
                        shadeEncoder.setBuffer(matBuf, offset: 0, index: WavefrontSurfaceShadingBindings.materials)
                        shadeEncoder.setAccelerationStructure(accel, bufferIndex: WavefrontSurfaceShadingBindings.accelerationStructure)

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

                        shadeEncoder.setBuffer(instBuf, offset: 0, index: WavefrontSurfaceShadingBindings.instanceData)
                        shadeEncoder.setBuffer(uvBuf, offset: 0, index: WavefrontSurfaceShadingBindings.uvs)

                        if !self.textures.isEmpty {
                            shadeEncoder.setTextures(self.textures, range: WavefrontTextureBindings.materialTextureStart..<min(self.textures.count, WavefrontTextureBindings.materialTextureCount))
                        }
                        bindEnvironment(to: shadeEncoder, primary: environmentMap, index: WavefrontTextureBindings.environmentMap)
                        shadeEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.envMapMarginalCDF)
                        shadeEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.envMapConditionalCDF)
                        shadeEncoder.setBuffer(emissiveTriBuf, offset: 0, index: WavefrontSurfaceShadingBindings.emissiveTriangles)
                        var emissiveCount = self.emissiveTriangleCount
                        shadeEncoder.setBytes(&emissiveCount, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.emissiveTriangleCount)
                        shadeEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: WavefrontSurfaceShadingBindings.emissiveTriangleCDF)
                        var shadeFrameValue = shadeFrame
                        shadeEncoder.setBytes(&shadeFrameValue, length: MemoryLayout<GPU_ShadeFrame>.stride, index: WavefrontSurfaceShadingBindings.shadeFrame)
                        var pathDepthValue = UInt32(bounce)
                        shadeEncoder.setBytes(&pathDepthValue, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.pathDepth)
                        shadeEncoder.setBuffer(hitIdxBuf, offset: 0, index: WavefrontSurfaceShadingBindings.surfaceHitIndices)
                        shadeEncoder.setBuffer(hitCountBuf, offset: 0, index: WavefrontSurfaceShadingBindings.surfaceHitCount)
                        var hitQueueCapacity = UInt32(nPixels)
                        shadeEncoder.setBytes(&hitQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.surfaceHitQueueCapacity)
                        shadeEncoder.setBuffer(shadowRayBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.shadowRays)
                        shadeEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.shadowRayCount)
                        // Queue direct-light visibility so analytic curve bounds are resolved
                        // by the shadow trace kernel, which has access to analytic shape data.
                        var enableQueuedShadow: UInt32 = 1
                        shadeEncoder.setBytes(&enableQueuedShadow, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.enableQueuedShadowRays)
                        shadeEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.shadowQueueCapacity)
                        shadeEncoder.setBuffer(shadowOverflowCountBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.shadowQueueOverflowCount)
                        // Buffer 29: spectral conductor data for metal shader, diagnostics counters for others.
                        if usesConductorData, let scBuf = self.spectralConductorBuffer {
                            shadeEncoder.setBuffer(scBuf, offset: 0, index: WavefrontSurfaceShadingBindings.materialAuxiliaryData)
                        } else {
                            shadeEncoder.setBuffer(mediumDebugCountBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.materialAuxiliaryData)
                        }
                        shadeEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.rgb2specData)

                        let shadeThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let shadeTgWidth = max(1, min(tgWidth, nPixels))
                        let shadeThreadgroup = MTLSize(width: shadeTgWidth, height: 1, depth: 1)
                        shadeEncoder.dispatchThreads(shadeThreads, threadsPerThreadgroup: shadeThreadgroup)
                        shadeEncoder.endEncoding()
                    }

                    // Kernel C2: Measured material shade pass, with BRDF data bound as material auxiliary data.
                    if hasMeasuredMaterials, let measuredPipeline = shadeSurfaceMeasuredPipeline,
                       let brdfBuf = self.measuredBRDFBuffer {
                        guard let mEncoder = makeComputeEncoder(commandBuffer, label: "measured-material shading") else { return }
                        mEncoder.setComputePipelineState(measuredPipeline)
                        mEncoder.setBuffer(rayBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.rays)
                        mEncoder.setBuffer(hitBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.hits)
                        mEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.pixels)
                        mEncoder.setBuffer(self.lightPMFBuffer ?? requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.lightPMF)
                        mEncoder.setBuffer(vBuf, offset: 0, index: WavefrontSurfaceShadingBindings.vertices)
                        mEncoder.setBuffer(iBuf, offset: 0, index: WavefrontSurfaceShadingBindings.indices)
                        mEncoder.setBuffer(nBuf, offset: 0, index: WavefrontSurfaceShadingBindings.normals)
                        mEncoder.setBytes(&sampleIdx, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.sampleIndex)
                        mEncoder.setBuffer(requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.lights)
                        var lCount = self.gpuLightCount
                        mEncoder.setBytes(&lCount, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.lightCount)
                        mEncoder.setBuffer(matBuf, offset: 0, index: WavefrontSurfaceShadingBindings.materials)
                        mEncoder.setAccelerationStructure(accel, bufferIndex: WavefrontSurfaceShadingBindings.accelerationStructure)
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
                        mEncoder.setBuffer(instBuf, offset: 0, index: WavefrontSurfaceShadingBindings.instanceData)
                        mEncoder.setBuffer(uvBuf, offset: 0, index: WavefrontSurfaceShadingBindings.uvs)
                        if !self.textures.isEmpty {
                            mEncoder.setTextures(self.textures, range: WavefrontTextureBindings.materialTextureStart..<min(self.textures.count, WavefrontTextureBindings.materialTextureCount))
                        }
                        bindEnvironment(to: mEncoder, primary: environmentMap, index: WavefrontTextureBindings.environmentMap)
                        mEncoder.setBuffer((self.envMapCompensatedMarginalCDF ?? self.envMapMarginalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.envMapMarginalCDF)
                        mEncoder.setBuffer((self.envMapCompensatedConditionalCDF ?? self.envMapConditionalCDF) ?? requiredLightBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.envMapConditionalCDF)
                        mEncoder.setBuffer(emissiveTriBuf, offset: 0, index: WavefrontSurfaceShadingBindings.emissiveTriangles)
                        var emissiveCount = self.emissiveTriangleCount
                        mEncoder.setBytes(&emissiveCount, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.emissiveTriangleCount)
                        mEncoder.setBuffer(emissiveCDFBuf, offset: 0, index: WavefrontSurfaceShadingBindings.emissiveTriangleCDF)
                        var shadeFrameValue = shadeFrame
                        mEncoder.setBytes(&shadeFrameValue, length: MemoryLayout<GPU_ShadeFrame>.stride, index: WavefrontSurfaceShadingBindings.shadeFrame)
                        var pathDepthValue = UInt32(bounce)
                        mEncoder.setBytes(&pathDepthValue, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.pathDepth)
                        mEncoder.setBuffer(measuredHitIndexBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.surfaceHitIndices)
                        mEncoder.setBuffer(measuredHitCountBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.surfaceHitCount)
                        var hitQueueCapacity = UInt32(nPixels)
                        mEncoder.setBytes(&hitQueueCapacity, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.surfaceHitQueueCapacity)
                        mEncoder.setBuffer(shadowRayBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.shadowRays)
                        mEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.shadowRayCount)
                        // Queue direct-light visibility so analytic curve bounds are resolved
                        // by the shadow trace kernel, which has access to analytic shape data.
                        var enableQueuedShadow: UInt32 = 1
                        mEncoder.setBytes(&enableQueuedShadow, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.enableQueuedShadowRays)
                        mEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: WavefrontSurfaceShadingBindings.shadowQueueCapacity)
                        mEncoder.setBuffer(shadowOverflowCountBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.shadowQueueOverflowCount)
                        mEncoder.setBuffer(brdfBuf, offset: 0, index: WavefrontSurfaceShadingBindings.materialAuxiliaryData)
                        mEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontSurfaceShadingBindings.rgb2specData)

                        let shadeThreads = MTLSize(width: nPixels, height: 1, depth: 1)
                        let shadeTgWidth = max(1, min(shadeMeasuredThreadsPerThreadgroupWidth, nPixels))
                        let shadeThreadgroup = MTLSize(width: shadeTgWidth, height: 1, depth: 1)
                        mEncoder.dispatchThreads(shadeThreads, threadsPerThreadgroup: shadeThreadgroup)
                        mEncoder.endEncoding()
                    }

                    // Kernel D/E: Trace queued shadow rays and accumulate visible contributions.
                    guard let traceEncoder = makeComputeEncoder(commandBuffer, label: "shadow tracing") else { return }
                    traceEncoder.setComputePipelineState(pipelines.traceShadowRaysPipeline)
                    traceEncoder.setBuffer(shadowRayBuffer, offset: 0, index: WavefrontShadowTraceBindings.shadowRays)
                    traceEncoder.setBuffer(shadowVisibilityBuffer, offset: 0, index: WavefrontShadowTraceBindings.shadowVisibility)
                    traceEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: WavefrontShadowTraceBindings.shadowRayCount)
                    traceEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: WavefrontShadowTraceBindings.shadowQueueCapacity)
                    traceEncoder.setAccelerationStructure(accel, bufferIndex: WavefrontShadowTraceBindings.accelerationStructure)
                    if let analyticBuf = self.analyticShapeBuffer {
                        traceEncoder.setBuffer(analyticBuf, offset: 0, index: WavefrontShadowTraceBindings.analyticShapes)
                        var count = self.gpuAnalyticShapeCount
                        traceEncoder.setBytes(&count, length: MemoryLayout<UInt32>.size, index: WavefrontShadowTraceBindings.analyticShapeCount)
                    }
                    traceEncoder.setBuffer(instBuf, offset: 0, index: WavefrontShadowTraceBindings.instanceData)
                    traceEncoder.setBuffer(matBuf, offset: 0, index: WavefrontShadowTraceBindings.materials)
                    traceEncoder.setBuffer(iBuf, offset: 0, index: WavefrontShadowTraceBindings.indices)
                    traceEncoder.setBuffer(uvBuf, offset: 0, index: WavefrontShadowTraceBindings.uvs)
                    if !self.textures.isEmpty {
                        traceEncoder.setTextures(self.textures, range: 0..<min(self.textures.count, 127))
                    }
                    let shadowThreads = MTLSize(width: shadowQueueCapacity, height: 1, depth: 1)
                    let shadowTgWidth = max(1, min(traceShadowThreadsPerThreadgroupWidth, shadowQueueCapacity))
                    let shadowThreadgroup = MTLSize(width: shadowTgWidth, height: 1, depth: 1)
                    traceEncoder.dispatchThreads(shadowThreads, threadsPerThreadgroup: shadowThreadgroup)
                    traceEncoder.endEncoding()

                    // PBRT v4 TraceTransmittance: attenuate the unblocked shadow rays by
                    // every medium they cross on the way to the light.
                    if let mediumPipelines = activeMediumPipelines {
                        guard let transmittanceEncoder = makeComputeEncoder(commandBuffer, label: "shadow medium transmittance") else { return }
                        transmittanceEncoder.setComputePipelineState(mediumPipelines.shadowTransmittance)
                        transmittanceEncoder.setBuffer(shadowRayBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.shadowRays)
                        transmittanceEncoder.setBuffer(shadowVisibilityBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.shadowVisibility)
                        transmittanceEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.shadowRayCount)
                        transmittanceEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: WavefrontShadowMediumTransmittanceBindings.shadowQueueCapacity)
                        transmittanceEncoder.setAccelerationStructure(accel, bufferIndex: WavefrontShadowMediumTransmittanceBindings.accelerationStructure)
                        if let analyticBuf = self.analyticShapeBuffer {
                            transmittanceEncoder.setBuffer(analyticBuf, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.analyticShapes)
                            var count = self.gpuAnalyticShapeCount
                            transmittanceEncoder.setBytes(&count, length: MemoryLayout<UInt32>.size, index: WavefrontShadowMediumTransmittanceBindings.analyticShapeCount)
                        }
                        transmittanceEncoder.setBuffer(instBuf, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.instanceData)
                        transmittanceEncoder.setBuffer(vBuf, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.vertices)
                        transmittanceEncoder.setBuffer(iBuf, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.indices)
                        transmittanceEncoder.setBuffer(nBuf, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.normals)
                        transmittanceEncoder.setBuffer(mediumBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.media)
                        transmittanceEncoder.setBytes(&mediumSlotCount, length: MemoryLayout<UInt32>.size, index: WavefrontShadowMediumTransmittanceBindings.mediumSlotCount)
                        transmittanceEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.rgb2specData)
                        transmittanceEncoder.setBuffer(majorantGridBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.majorantGridData)
                        transmittanceEncoder.setBuffer(self.spectralConductorBuffer ?? mediumDebugCountBuffer, offset: 0, index: WavefrontShadowMediumTransmittanceBindings.spectralMediumData)
                        var shadowTransmittanceSeed = UInt32(truncatingIfNeeded: Int(sampleIdx) &* 2_654_435_761 &+ bounce &* 7919 &+ 17)
                        transmittanceEncoder.setBytes(&shadowTransmittanceSeed, length: MemoryLayout<UInt32>.size, index: WavefrontShadowMediumTransmittanceBindings.rngSeedBase)
                        for i in 0..<WavefrontShadowMediumTransmittanceBindings.mediumTextureCount {
                            let texture = i < densityTextures.count ? densityTextures[i] : dummyDensityTexture
                            transmittanceEncoder.setTexture(texture, index: WavefrontShadowMediumTransmittanceBindings.mediumTextureStart + i)
                        }
                        transmittanceEncoder.dispatchThreads(shadowThreads, threadsPerThreadgroup: shadowThreadgroup)
                        transmittanceEncoder.endEncoding()
                    }

                    guard let accumulateEncoder = makeComputeEncoder(commandBuffer, label: "shadow accumulation") else { return }
                    accumulateEncoder.setComputePipelineState(pipelines.accumulateShadowContributionsPipeline)
                    accumulateEncoder.setBuffer(shadowRayBuffer, offset: 0, index: WavefrontShadowAccumulationBindings.shadowRays)
                    accumulateEncoder.setBuffer(shadowVisibilityBuffer, offset: 0, index: WavefrontShadowAccumulationBindings.shadowVisibility)
                    accumulateEncoder.setBuffer(shadowRayCountBuffer, offset: 0, index: WavefrontShadowAccumulationBindings.shadowRayCount)
                    accumulateEncoder.setBytes(&shadowCapacityValue, length: MemoryLayout<UInt32>.size, index: WavefrontShadowAccumulationBindings.shadowQueueCapacity)
                    accumulateEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontShadowAccumulationBindings.pixels)
                    accumulateEncoder.setBuffer(self.rgb2specDataBuffer, offset: 0, index: WavefrontShadowAccumulationBindings.rgb2specData)
                    let accumulateTgWidth = max(1, min(accumulateShadowThreadsPerThreadgroupWidth, shadowQueueCapacity))
                    let accumulateThreadgroup = MTLSize(width: accumulateTgWidth, height: 1, depth: 1)
                    accumulateEncoder.dispatchThreads(shadowThreads, threadsPerThreadgroup: accumulateThreadgroup)
                    accumulateEncoder.endEncoding()

                    if shouldCancel?() == true {
                        return
                    }
                    commandBuffer.commit()
                    if let failure = commandBuffer.executionFailureAfterWaiting() {
                        recordRenderSetupFailure(failure)
                        return
                    }

                    let matteCount = matteHitCountBuffer.contents().load(as: UInt32.self)
                    let mirrorCount = mirrorHitCountBuffer.contents().load(as: UInt32.self)
                    let glassCount = glassHitCountBuffer.contents().load(as: UInt32.self)
                    let metalCount = metalHitCountBuffer.contents().load(as: UInt32.self)
                    let plasticCoatedCount = plasticCoatedHitCountBuffer.contents().load(as: UInt32.self)
                    let hairCount = hairHitCountBuffer.contents().load(as: UInt32.self)
                    let measuredCount = measuredHitCountBuffer.contents().load(as: UInt32.self)
                    let surfaceHitCount = matteCount + mirrorCount + glassCount + metalCount + plasticCoatedCount + hairCount + measuredCount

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
                    // Optional shadow queue diagnostics for first sample, first few bounces.
                    if diagnostics.gpuReadbacksEnabled && s == 0 && bounce <= 4 {
                        let shadowCount = shadowRayCountBuffer.contents().load(as: UInt32.self)
                        diagnostics.log(.debug, "[SHADOW DEBUG] s=\(s) bounce=\(bounce): shadowRays=\(shadowCount)")
                    }
                    // Medium diagnostics counters are host readbacks, so keep them out of normal rendering.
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
                            diagnostics.log(.debug, "[GPU SPOT] spotThreads=\(spotTotalCount) falloffPositive=\(falloffPositiveCount) falloff>=1=\(falloffFullCount)")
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

                if usesSignedFilterWeights, let mergePipeline = mergeFilterPipeline {
                    guard let mergeCommandBuffer = makeCommandBuffer(label: "filter weight merge"),
                          let mergeEncoder = makeComputeEncoder(mergeCommandBuffer, label: "filter weight merge") else { return }
                    var pixelCountValue = UInt32(nPixels)
                    mergeEncoder.setComputePipelineState(mergePipeline)
                    mergeEncoder.setBuffer(accumulationPixelBuffer, offset: 0, index: WavefrontFilterMergeBindings.samplePixels)
                    mergeEncoder.setBuffer(pixelBuffer, offset: 0, index: WavefrontFilterMergeBindings.pixels)
                    mergeEncoder.setBuffer(pixelFilterWeightBuffer, offset: 0, index: WavefrontFilterMergeBindings.pixelFilterWeights)
                    mergeEncoder.setBytes(&pixelCountValue, length: MemoryLayout<UInt32>.size, index: WavefrontFilterMergeBindings.pixelCount)
                    var samplesMerged = Float(s + 1)
                    mergeEncoder.setBuffer(filterSumBuffer, offset: 0, index: WavefrontFilterMergeBindings.filterSums)
                    mergeEncoder.setBytes(&samplesMerged, length: MemoryLayout<Float>.size, index: WavefrontFilterMergeBindings.samplesMerged)
                    let mergeWidth = threadgroupWidth1D(for: mergePipeline)
                    mergeEncoder.dispatchThreads(MTLSize(width: nPixels, height: 1, depth: 1),
                                                 threadsPerThreadgroup: MTLSize(width: mergeWidth, height: 1, depth: 1))
                    mergeEncoder.endEncoding()
                    mergeCommandBuffer.commit()
                    if let failure = mergeCommandBuffer.executionFailureAfterWaiting() {
                        recordRenderSetupFailure(failure)
                        return
                    }
                }

                // The GPU film buffer accumulates across samples. Read it back at a
                // bounded cadence and fold only the delta into Film storage.
                if shouldCancel?() == true { return }
                let currentSampleCount = s + 1
                let shouldReadBackFilm = currentSampleCount <= 8
                    || currentSampleCount == totalSamples
                    || currentSampleCount % filmReadbackInterval == 0

                // MetalFX temporal denoise pass
                if shouldReadBackFilm,
                   let dnsr = denoiser, let denoisedBuf = denoisedPixelBuffer,
                   let preparePipeline = prepareDenoiserInputPipeline,
                   let writePipeline = writeDenoiserOutputPipeline {
                    guard let denoiseCmd = makeCommandBuffer(label: "denoiser") else { return }

                    // Prepare: copy averaged color from pixelBuffer → colorInputTexture
                    guard let prepEncoder = makeComputeEncoder(denoiseCmd, label: "denoiser input preparation") else { return }
                    prepEncoder.setComputePipelineState(preparePipeline)
                    prepEncoder.setBuffer(pixelBuffer, offset: 0, index: WavefrontDenoiserInputBindings.pixels)
                    prepEncoder.setTexture(dnsr.colorInputTexture, index: WavefrontDenoiserInputBindings.colorTexture)
                    prepEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: WavefrontDenoiserInputBindings.resolution)
                    var invSamples = 1.0 / Float(s + 1)
                    prepEncoder.setBytes(&invSamples, length: MemoryLayout<Float>.size, index: WavefrontDenoiserInputBindings.inverseSampleCount)
                    prepEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadgroupSize(for: preparePipeline))
                    prepEncoder.endEncoding()

                    // MetalFX temporal scaler
                    dnsr.encode(commandBuffer: denoiseCmd)

                    // Write back: colorOutputTexture → denoisedPixelBuffer (re-accumulated)
                    guard let writeEncoder = makeComputeEncoder(denoiseCmd, label: "denoiser output writeback") else { return }
                    writeEncoder.setComputePipelineState(writePipeline)
                    writeEncoder.setTexture(dnsr.colorOutputTexture, index: WavefrontDenoiserOutputBindings.colorTexture)
                    writeEncoder.setBuffer(denoisedBuf, offset: 0, index: WavefrontDenoiserOutputBindings.pixels)
                    writeEncoder.setBytes(&resValue, length: MemoryLayout<simd_uint2>.size, index: WavefrontDenoiserOutputBindings.resolution)
                    var sampleCountF = Float(s + 1)
                    writeEncoder.setBytes(&sampleCountF, length: MemoryLayout<Float>.size, index: WavefrontDenoiserOutputBindings.sampleCount)
                    writeEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadgroupSize(for: writePipeline))
                    writeEncoder.endEncoding()

                    denoiseCmd.commit()
                    if let failure = denoiseCmd.executionFailureAfterWaiting() {
                        recordRenderSetupFailure(failure)
                        return
                    }

                    readBackToFilm(pixelBuffer: denoisedBuf,
                                   res: res,
                                   currentSamples: currentSampleCount,
                                   rawPixelAccum: &rawPixelAccum,
                                   filmPixelAccum: &filmPixelAccum)
                } else if shouldReadBackFilm {
                    readBackToFilm(pixelBuffer: pixelBuffer,
                                   res: res,
                                   currentSamples: currentSampleCount,
                                   rawPixelAccum: &rawPixelAccum,
                                   filmPixelAccum: &filmPixelAccum)
                }
                
                progress?(Double(currentSampleCount) / Double(totalSamples))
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
        returnToPool(nullQueueIndexBufferA, options: .storageModePrivate)
        returnToPool(nullQueueIndexBufferB, options: .storageModePrivate)
        returnToPool(nullQueueCountBufferA, options: .storageModeShared)
        returnToPool(nullQueueCountBufferB, options: .storageModeShared)
        returnToPool(nullPassMediumCountBuffer, options: .storageModeShared)
        returnToPool(shadowRayBuffer, options: .storageModePrivate)
        returnToPool(shadowVisibilityBuffer, options: .storageModePrivate)
        returnToPool(shadowRayCountBuffer, options: .storageModeShared)
        returnToPool(shadowOverflowCountBuffer, options: .storageModeShared)
    }
    

}
