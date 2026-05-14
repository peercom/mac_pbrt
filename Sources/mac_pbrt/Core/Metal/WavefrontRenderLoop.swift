import Metal
import MetalKit
import MetalPerformanceShaders
import Foundation
import simd

extension WavefrontIntegrator {
    func buildFilterCDF(filter: Filter, N: Int)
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
                    diagnostics.log("Failed to create 3D density texture for medium '\(name)'")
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
                        diagnostics.log("Failed to create 3D \(label) texture for medium '\(name)'")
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
                diagnostics.log(.debug, "[GridMedium] '\(name)': \(gm.nx)x\(gm.ny)x\(gm.nz), majorant grid \(gm.majorantRes.0)x\(gm.majorantRes.1)x\(gm.majorantRes.2), homogeneousMajorant=\(gm.usesHomogeneousMajorant)")
                diagnostics.log(.debug, "  sigma_a=\(m.sigma_a), sigma_s=\(m.sigma_s), g=\(m.g)")
                diagnostics.log(.debug, "  maxDensity=\(gm.maxDensity), scale=\(gm.scale), texIndex=\(texIndex)")
                diagnostics.log(.debug, "  worldToMedium col0=\(m.worldToMedium.columns.0)")
                diagnostics.log(.debug, "  worldToMedium col1=\(m.worldToMedium.columns.1)")
                diagnostics.log(.debug, "  worldToMedium col2=\(m.worldToMedium.columns.2)")
                diagnostics.log(.debug, "  worldToMedium col3=\(m.worldToMedium.columns.3)")
                diagnostics.log(.debug, "  GPU_Medium type=\(m.type), densityTexIdx=\(m.densityTexIndex)")
                diagnostics.log(.debug, "  MemoryLayout<GPU_Medium>.size=\(MemoryLayout<GPU_Medium>.size), stride=\(MemoryLayout<GPU_Medium>.stride)")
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
                        diagnostics.log("Failed to create 3D \(label) texture for rgbgrid medium '\(name)'")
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
                diagnostics.log(.debug, "[RGBGridMedium] '\(name)': \(rgm.nx)x\(rgm.ny)x\(rgm.nz), majorant grid \(rgm.majorantRes.0)x\(rgm.majorantRes.1)x\(rgm.majorantRes.2)")
                diagnostics.log(.debug, "  maxSigmaT=\(rgm.maxSigmaT), scale=\(rgm.scale), sigmaAtex=\(sigmaATexIndex), sigmaStex=\(sigmaSTexIndex), LeTex=\(leTexIndex), LeScale=\(rgm.leScale)")
            }
        }
        // Create a dummy 1x1x1 3D texture for unused density texture slots
        let dummyTexDesc = MTLTextureDescriptor()
        dummyTexDesc.textureType = .type3D
        dummyTexDesc.pixelFormat = .r32Float
        dummyTexDesc.width = 1; dummyTexDesc.height = 1; dummyTexDesc.depth = 1
        dummyTexDesc.usage = [.shaderRead]
        dummyTexDesc.storageMode = .shared
        guard let dummyDensityTexture = context.device.makeTexture(descriptor: dummyTexDesc) else {
            diagnostics.log("[RENDER GUARD] Failed to create dummy 3D density texture.")
            return
        }
        var zero: Float = 0
        dummyDensityTexture.replace(region: MTLRegion(origin: MTLOrigin(), size: MTLSize(width: 1, height: 1, depth: 1)),
                                     mipmapLevel: 0, slice: 0, withBytes: &zero,
                                     bytesPerRow: MemoryLayout<Float>.stride, bytesPerImage: MemoryLayout<Float>.stride)
        self.densityTextures3D = densityTextures
        self.dummyDensityTexture3D = dummyDensityTexture
        if densityTextures.count > 8 {
            diagnostics.log("[WARNING] Scene needs \(densityTextures.count) 3D medium textures, but GPU medium kernels currently bind 8 slots. Medium grids at index 8+ will sample as black until the renderer moves them to argument-buffer binding.")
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
            
            let vMB = Double(allVertices.count * MemoryLayout<Point3f>.stride) / 1_048_576.0
            let nMB = Double(allNormals.count * MemoryLayout<Normal3f>.stride) / 1_048_576.0
            let iMB = Double(allIndices.count * MemoryLayout<UInt32>.stride) / 1_048_576.0
            let uvMB = Double(allUVs.count * MemoryLayout<simd_float2>.stride) / 1_048_576.0
            // Debug: print materials with non-zero emission

            diagnostics.log(.debug, "[Memory Tracker] Primitive Collection Complete.")
            diagnostics.log(.debug, "[Memory Tracker] Vertices: \(allVertices.count) (\(String(format: "%.2f", vMB)) MB)")
            diagnostics.log(.debug, "[Memory Tracker] Normals : \(allNormals.count) (\(String(format: "%.2f", nMB)) MB)")
            diagnostics.log(.debug, "[Memory Tracker] Indices : \(allIndices.count) (\(String(format: "%.2f", iMB)) MB)")
            diagnostics.log(.debug, "[Memory Tracker] UVs     : \(allUVs.count) (\(String(format: "%.2f", uvMB)) MB)")
            diagnostics.log(.debug, "[Memory Tracker] Instances: \(gatheredInstances.count)")
            
            if gatheredInstances.isEmpty { return }
            if gatheredTextures.count > 127 {
                diagnostics.log("[WARNING] Scene has \(gatheredTextures.count) textures but Metal supports max 127 material texture slots. Textures at index 127+ will be unavailable — affected materials will sample fallback data.")
            }
            self.textures = gatheredTextures

            // Free CPU-side MIPMap texture cache — GPU textures have the data now
            clearMIPMapCache()

            // Create global geometry buffers (use minimum 1-element placeholder when empty
            // so makeBuffer doesn't return nil — needed for analytic-shape-only scenes)
            diagnostics.log(.debug, "[Memory Tracker] Allocating Metal Geometry Buffers...")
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
                diagnostics.log(.debug, "[GPU] Spectral conductor buffer: \(spectralConductorData.count / 3) wavelength samples, \(spectralSize) bytes")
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
            diagnostics.log(.debug, "[Memory] Freed CPU vertices (\(String(format: "%.1f", verticesMB)) MB), normals (\(String(format: "%.1f", normalsMB)) MB), indices (\(String(format: "%.1f", indicesMB)) MB), and UVs (\(String(format: "%.1f", retainedUVsMB)) MB)")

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
                diagnostics.log(.debug, "[Memory Tracker] Captured top-level instance acceleration structure and buffer")
                ias = buildResult.ias
                self.iasDescriptorBuffer = buildResult.instanceBuffer
                self.memoryTrackers.append(DeallocationTracker("IASDescriptorBuffer"))
            }
            
            // Build Light Buffer
            var gpuLights = scene.lights.compactMap { light -> GPU_Light? in
                if let pt = light as? PointLight {
                    diagnostics.log(.debug, "[GPU_Light] Point: color=\(pt.i.toSIMD3()), pos=\(pt.pLight.toSIMD3())")
                    return GPU_Light(color: pt.i.toSIMD3(), position: pt.pLight.toSIMD3(), direction: simd_float3(0,0,0), type: 0,
                                     portalV0: simd_float3(pt.blackbodyTemperature, pt.blackbodyScale, 0))
                } else if let dist = light as? DistantLight {
                    return GPU_Light(color: dist.l.toSIMD3(), position: simd_float3(0,0,0), direction: dist.wLight.toSIMD3(), type: 1, coneAngles: simd_float2(sceneRadius, 0), phi: sceneRadius,
                                     portalV0: simd_float3(dist.blackbodyTemperature, dist.blackbodyScale, 0))
                } else if let envLight = light as? EnvironmentLight {
                    if let imageLight = envLight as? ImageInfiniteLight {
                        if self.environmentMap != nil {
                            // Reuse GPU texture from previous render (CPU pixels already freed)
                            diagnostics.log(.debug, "[WavefrontIntegrator] Reusing cached HDR Environment Map texture.")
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
                                    diagnostics.log(.debug, "[WavefrontIntegrator] Reloaded HDR Environment Map from file: \(imageLight.filename)")
                                } catch {
                                    diagnostics.log("Warning: \(imageLight.filename): unable to reload PBRT v4 image infinite light texture: \(error); using a white fallback texture.")
                                    if let fallbackTex = context.device.makeTexture(descriptor: texDesc) {
                                        let white = floatToFloat16(1.0)
                                        var float16Data = [UInt16](repeating: white, count: pixelCount * 4)
                                        for alphaIndex in stride(from: 3, to: float16Data.count, by: 4) {
                                            float16Data[alphaIndex] = white
                                        }
                                        let bytesPerRow = Int(res.x) * 4 * MemoryLayout<UInt16>.stride
                                        float16Data.withUnsafeBytes { rawBuffer in
                                            guard let baseAddress = rawBuffer.baseAddress else { return }
                                            fallbackTex.replace(region: MTLRegionMake2D(0, 0, Int(res.x), Int(res.y)), mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: bytesPerRow)
                                        }
                                        self.environmentMap = fallbackTex
                                    }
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
                                diagnostics.log(.debug, "[WavefrontIntegrator] Loaded HDR Environment Map from CPU cache as rgba16Float. Size: \(res.x)x\(res.y), Max Lum: \(maxLum), \(String(format: "%.1f", sizeMB)) MB")

                                // Free CPU-side env map pixels — GPU texture has the data now
                                let pixelsMB = Double(imageLight.imagePixels.count * MemoryLayout<simd_float4>.stride) / (1024 * 1024)
                                imageLight.imagePixels = []
                                diagnostics.log(.debug, "[Memory] Freed CPU env map pixels (\(String(format: "%.1f", pixelsMB)) MB)")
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
                                diagnostics.log(.debug, "[WavefrontIntegrator] Loaded EXR Environment Map fallback: \(file)")
                            } catch {
                                diagnostics.log("[WavefrontIntegrator] Warning: Failed to load EXR Environment Map \(file): \(error)")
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
                    diagnostics.log(.debug, "[DEBUG] Infinite light GPU_Light.color = \(lightL), envMapData = \(envMapData), hasEnvMap = \(self.environmentMap != nil)")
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
                        diagnostics.log(.debug, "[DEBUG] Portal encoded: v0=\(pV0), v1=\(pV1), v2=\(pV2), v3=\(pV3), normal=\(pNormal), area=\(pArea)")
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
                            diagnostics.log(.debug, "[WavefrontIntegrator] Loaded Goniometric Map: \(gonio.texMapName)")
                        } catch {
                            diagnostics.log("[WavefrontIntegrator] Warning: Failed to load Goniometric Map \(gonio.texMapName): \(error)")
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
                            diagnostics.log("[WavefrontIntegrator] Warning: Failed to load Projection Map \(proj.texMapName): \(error)")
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
                    diagnostics.log(.debug, "[WavefrontIntegrator] Built Stochastic LightBVH with \(flatNodes.count) nodes tracking \(primitives.count) total emitters.")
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
    

}
