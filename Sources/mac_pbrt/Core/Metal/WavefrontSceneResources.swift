import Metal
import MetalKit
import Foundation
import simd

extension WavefrontIntegrator {
    /// Stored at every vertex of a mesh that has no "uv" parameter. The shaders replace it
    /// with pbrt-v4's per-triangle default (0,0), (1,0), (1,1); see apply_default_triangle_uv.
    static let missingMeshUVSentinel = simd_float2(repeating: -1.0e30)
    /// Same, for a mesh whose winding ReverseOrientation swapped: the shaders then hand
    /// out pbrt's default coordinates in the file's vertex order.
    static let missingMeshUVSentinelReversed = simd_float2(-1.0e30, -2.0e30)

    struct AreaLightImagePayload {
        let image: DiffuseAreaLightImage
        let imageScale: Spectrumf
    }

    /// Cached instance data for a processed prototype (accel + metadata, without transform).
    typealias PrimitiveInstanceEntry = (accel: MTLAccelerationStructure, transform: Transform, vertexOffset: UInt32, indexOffset: UInt32, indexCount: UInt32, materialIndex: Int32, insideMediumIndex: Int32, outsideMediumIndex: Int32, areaLightTwoSided: Bool, areaLightShapeType: Float, areaLightImage: AreaLightImagePayload?, areaLightBlackbodyTemperature: Float, areaLightBlackbodyScale: Float, areaLightHitFlipped: Bool)
    typealias PrototypeInstanceEntry = PrimitiveInstanceEntry

    struct CurveBatchKey {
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

    func uploadCollectedSceneBuffers(
        allVertices: inout [Point3f],
        allNormals: inout [Normal3f],
        allIndices: inout [UInt32],
        allUVs: inout [simd_float2],
        gpuMaterials: inout [GPU_Material],
        gatheredInstances: [PrimitiveInstanceEntry]
    ) -> Bool {
        let vMB = Double(allVertices.count * MemoryLayout<Point3f>.stride) / 1_048_576.0
        let nMB = Double(allNormals.count * MemoryLayout<Normal3f>.stride) / 1_048_576.0
        let iMB = Double(allIndices.count * MemoryLayout<UInt32>.stride) / 1_048_576.0
        let uvMB = Double(allUVs.count * MemoryLayout<simd_float2>.stride) / 1_048_576.0

        diagnostics.log(.debug, "[Memory Tracker] Primitive Collection Complete.")
        diagnostics.log(.debug, "[Memory Tracker] Vertices: \(allVertices.count) (\(String(format: "%.2f", vMB)) MB)")
        diagnostics.log(.debug, "[Memory Tracker] Normals : \(allNormals.count) (\(String(format: "%.2f", nMB)) MB)")
        diagnostics.log(.debug, "[Memory Tracker] Indices : \(allIndices.count) (\(String(format: "%.2f", iMB)) MB)")
        diagnostics.log(.debug, "[Memory Tracker] UVs     : \(allUVs.count) (\(String(format: "%.2f", uvMB)) MB)")
        diagnostics.log(.debug, "[Memory Tracker] Instances: \(gatheredInstances.count)")

        if gatheredInstances.isEmpty {
            return false
        }

        clearMIPMapCache()
        diagnostics.log(.debug, "[Memory Tracker] Allocating Metal Geometry Buffers...")

        if allVertices.isEmpty {
            var dummyVtx = Point3f(0, 0, 0)
            vertexBuffer = context.device.makeBuffer(bytes: &dummyVtx, length: MemoryLayout<Point3f>.stride, options: .storageModeShared)
        } else {
            let vbSize = allVertices.count * MemoryLayout<Point3f>.stride
            vertexBuffer = context.device.makeBuffer(bytes: allVertices, length: vbSize, options: .storageModeShared)
            MemoryTracker.shared.track("MTLBuffer.vertices", bytes: vbSize)
        }

        allVertices = []
        if allNormals.isEmpty {
            var dummyN = Normal3f(0, 1, 0)
            normalBuffer = context.device.makeBuffer(bytes: &dummyN, length: MemoryLayout<Normal3f>.stride, options: .storageModeShared)
        } else {
            // Meshes with "S" tangents: one tangent per vertex follows the normals, zero
            // for every vertex without one.
            meshTangentBase = 0
            if !pendingMeshTangents.isEmpty {
                let vertexCount = allNormals.count
                var tangents = [Normal3f](repeating: Normal3f(0, 0, 0), count: vertexCount)
                for span in pendingMeshTangents where span.vertexStart + span.tangents.count <= vertexCount {
                    for (i, t) in span.tangents.enumerated() {
                        tangents[span.vertexStart + i] = Normal3f(t.x, t.y, t.z)
                    }
                }
                allNormals.append(contentsOf: tangents)
                meshTangentBase = UInt32(vertexCount)
            }
            pendingMeshTangents = []
            let nbSize = allNormals.count * MemoryLayout<Normal3f>.stride
            normalBuffer = context.device.makeBuffer(bytes: allNormals, length: nbSize, options: .storageModeShared)
            MemoryTracker.shared.track("MTLBuffer.normals", bytes: nbSize)
        }

        allNormals = []
        if allIndices.isEmpty {
            var dummyIdx: UInt32 = 0
            indexBuffer = context.device.makeBuffer(bytes: &dummyIdx, length: MemoryLayout<UInt32>.stride, options: .storageModeShared)
        } else {
            let ibSize = allIndices.count * MemoryLayout<UInt32>.stride
            indexBuffer = context.device.makeBuffer(bytes: allIndices, length: ibSize, options: .storageModeShared)
            MemoryTracker.shared.track("MTLBuffer.indices", bytes: ibSize)
        }

        allIndices = []
        if allUVs.isEmpty {
            var dummyUV = simd_float2(0, 0)
            uvBuffer = context.device.makeBuffer(bytes: &dummyUV, length: MemoryLayout<simd_float2>.stride, options: .storageModeShared)
        } else {
            let uvSize = allUVs.count * MemoryLayout<simd_float2>.stride
            uvBuffer = context.device.makeBuffer(bytes: allUVs, length: uvSize, options: .storageModeShared)
            MemoryTracker.shared.track("MTLBuffer.uvs", bytes: uvSize)
        }

        allUVs = []
        if gpuMaterials.isEmpty {
            gpuMaterials.append(GPU_Material(albedo: simd_float3(0.5, 0.5, 0.5), type: 0))
        }
        let matSize = gpuMaterials.count * MemoryLayout<GPU_Material>.stride
        // The upload includes mix children as well as top-level materials.
        materialQueueKinds = Set(gpuMaterials.map { Self.materialQueueKind(type: $0.type) })
        hasSurfaceEmission = gpuMaterials.contains { $0.emission != .zero }
        materialBuffer = context.device.makeBuffer(bytes: gpuMaterials, length: matSize, options: .storageModeShared)
        MemoryTracker.shared.track("MTLBuffer.materials", bytes: matSize)

        if !spectralConductorData.isEmpty {
            let spectralSize = spectralConductorData.count * MemoryLayout<Float>.stride
            spectralConductorBuffer = context.device.makeBuffer(bytes: spectralConductorData, length: spectralSize, options: .storageModeShared)
            diagnostics.log(.debug, "[GPU] Spectral conductor buffer: \(spectralConductorData.count / 3) wavelength samples, \(spectralSize) bytes")
        }

        packMeasuredBRDFBuffer()

        nullBoundaryInstanceCount = gatheredInstances.reduce(0) { $0 + ($1.materialIndex < 0 ? 1 : 0) }
        hasNullBoundaries = nullBoundaryInstanceCount > 0
        let gpuInstanceData = gatheredInstances.map { inst -> GPU_InstanceData in
            let objectToWorld = inst.transform.m.toSIMD4x4().toSIMD4x3()
            let worldToObject = inst.transform.inverse().m.toSIMD4x4().toSIMD4x3()
            return GPU_InstanceData(vertexOffset: inst.vertexOffset, indexOffset: inst.indexOffset, materialIndex: inst.materialIndex, insideMediumIndex: inst.insideMediumIndex, outsideMediumIndex: inst.outsideMediumIndex, objectToWorld: objectToWorld, worldToObject: worldToObject)
        }
        let instSize = gpuInstanceData.count * MemoryLayout<GPU_InstanceData>.stride
        instanceDataBuffer = context.device.makeBuffer(bytes: gpuInstanceData, length: instSize, options: .storageModeShared)
        MemoryTracker.shared.track("MTLBuffer.instances", bytes: instSize)

        if !gpuAnalyticShapes.isEmpty {
            analyticShapeBuffer = context.device.makeBuffer(bytes: gpuAnalyticShapes, length: gpuAnalyticShapes.count * MemoryLayout<GPU_AnalyticShape>.stride, options: .storageModeShared)
            gpuAnalyticShapeCount = UInt32(gpuAnalyticShapes.count)
        } else {
            analyticShapeBuffer = context.device.makeBuffer(length: MemoryLayout<GPU_AnalyticShape>.stride, options: .storageModeShared)
            gpuAnalyticShapeCount = 0
        }

        return true
    }

    func buildTopLevelAccelerationStructure(
        gatheredInstances: [PrimitiveInstanceEntry],
        gpuMaterials: [GPU_Material]
    ) -> Bool {
        primitiveAccelerationStructures = gatheredInstances.map { $0.accel }
        let instances = gatheredInstances.map { inst -> (accel: MTLAccelerationStructure, transform: Transform, mask: UInt32, opaque: Bool) in
            let matIdx = Int(inst.materialIndex)
            // The alpha test only sees triangles of non-opaque instances.
            let hasAlpha = matIdx >= 0
                && matIdx < gpuMaterials.count
                && gpuMaterials[matIdx].alphaTexIndex >= 0
            let isLight = matIdx >= 0
                && matIdx < gpuMaterials.count
                && length(gpuMaterials[matIdx].emission) > 0.0
            let isTransparent = matIdx >= 0
                && matIdx < gpuMaterials.count
                && (gpuMaterials[matIdx].type == 2 || gpuMaterials[matIdx].type == 5)
            let mask: UInt32 = isLight ? 0x01 : (isTransparent ? 0x02 : 0xFF)
            // Medium interfaces (no material) must also reach the shaders as candidates, so
            // shadow rays can pass through them instead of being blocked.
            let isInterface = matIdx < 0
            return (inst.accel, inst.transform, mask, !(hasAlpha || isInterface))
        }

        guard let buildResult = asBuilder.buildInstanceAccelerationStructure(instances: instances) else {
            diagnostics.log("[RENDER GUARD] Failed to build top-level instance acceleration structure.")
            return false
        }

        diagnostics.log(.debug, "[Memory Tracker] Captured top-level instance acceleration structure and buffer")
        ias = buildResult.ias
        iasDescriptorBuffer = buildResult.instanceBuffer
        memoryTrackers.append(DeallocationTracker("IASDescriptorBuffer"))
        return true
    }

    func transformScaleForCurveWidth(_ transform: Transform) -> Float {
        let sx = transform.apply(Vector3f(1, 0, 0)).length
        let sy = transform.apply(Vector3f(0, 1, 0)).length
        let sz = transform.apply(Vector3f(0, 0, 1)).length
        return max(sx, max(sy, sz))
    }

    /// One analytic record per cubic Bezier segment of the curve's control
    /// point chain; the width is interpolated along the whole curve as in
    /// PBRT v4's Curve::Create.
    func makeCurveAnalyticShapes(_ curve: Curve, instanceTransform: Transform) -> [(shape: GPU_AnalyticShape, bounds: Bounds3f)] {
        let segmentCount = max(0, (curve.p.count - 1) / 3)
        return (0..<segmentCount).map {
            makeCurveAnalyticShape(curve, segment: $0, segmentCount: segmentCount, instanceTransform: instanceTransform)
        }
    }

    func makeCurveAnalyticShape(_ curve: Curve, segment: Int, segmentCount: Int, instanceTransform: Transform) -> (shape: GPU_AnalyticShape, bounds: Bounds3f) {
        let curveToWorld = instanceTransform * curve.objectToWorld
        let base = segment * 3
        let p0 = curveToWorld.apply(curve.p[base])
        let p1 = curveToWorld.apply(curve.p[base + 1])
        let p2 = curveToWorld.apply(curve.p[base + 2])
        let p3 = curveToWorld.apply(curve.p[base + 3])
        let widthScale = transformScaleForCurveWidth(curveToWorld)
        let curveWidth0 = curve.width.first ?? 0.05
        let curveWidth1 = curve.width.count > 1 ? (curve.width.last ?? 0.05) : curveWidth0
        let t0 = Float(segment) / Float(max(1, segmentCount))
        let t1 = Float(segment + 1) / Float(max(1, segmentCount))
        let width0 = (curveWidth0 + (curveWidth1 - curveWidth0) * t0) * widthScale
        let width1 = (curveWidth0 + (curveWidth1 - curveWidth0) * t1) * widthScale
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

        // phiMax carries pbrt's curve type for the shader: 0 = flat (ray-facing
        // ribbon normal), 1 = cylinder (round normal), 2 = ribbon. A ribbon's record
        // holds the normals at the two ends of its segment in worldToObject, taken to the
        // space of the control points as normals are (a ribbon without normals, as from
        // an older scene cache, is drawn flat).
        var curveKind: Float = curve.type == "cylinder" ? 1 : 0
        var endNormals = matrix_identity_float4x4.toSIMD4x3()
        if curve.type == "ribbon", curve.n.count > segment + 1 {
            let a = curveToWorld.apply(curve.n[segment]).toVector().toSIMD3()
            let b = curveToWorld.apply(curve.n[segment + 1]).toVector().toSIMD3()
            if simd_length(a) > 0, simd_length(b) > 0, simd_length(a).isFinite, simd_length(b).isFinite {
                endNormals = simd_float4x3(columns: (simd_normalize(a), simd_normalize(b), .zero, .zero))
                curveKind = 2
            }
        }
        return (GPU_AnalyticShape(radius: width0,
                                  zMin: width1,
                                  zMax: 0,
                                  phiMax: curveKind,
                                  objectToWorld: controlPoints,
                                  worldToObject: endNormals,
                                  type: 3,
                                  reverseOrientation: curve.reverseOrientation != curve.transformSwapsHandedness),
                bounds)
    }

    func flushCurveBatch(_ batch: inout [GeometricPrimitive],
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
            for curveData in makeCurveAnalyticShapes(curve, instanceTransform: instanceTransform) {
                gpuAnalyticShapes.append(curveData.shape)
                bounds.append(curveData.bounds)
            }
        }

        guard !bounds.isEmpty else {
            batch.removeAll(keepingCapacity: true)
            key = nil
            return
        }
        guard let buildResult = asBuilder.buildBoundingBoxAccelerationStructure(bounds: bounds) else {
            recordRenderSetupFailure(.geometryBuild)
            batch.removeAll(keepingCapacity: true)
            key = nil
            return
        }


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
                          areaLightBlackbodyScale: 0,
                          areaLightHitFlipped: false))

        if batch.count >= 1000 {
            let curveBytes = batch.count * MemoryLayout<GPU_AnalyticShape>.stride
            diagnostics.log(.debug, "[CurveBatch] Batched \(batch.count) native curves (~\(String(format: "%.2f", Double(curveBytes) / 1_048_576.0)) MB metadata).")
        }
        batch.removeAll(keepingCapacity: true)
        key = nil
    }

    func collectPrimitives(primitive: Primitive,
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
        guard lastRenderSetupFailure == nil else { return }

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
            let protoId = ObjectIdentifier(instance.definition)

            if let cachedEntries = prototypeCache[protoId] {
                // Reuse previously processed prototype — just add new instances with this transform
                for entry in cachedEntries {
                    instances.append((accel: entry.accel, transform: composedTransform * entry.transform, vertexOffset: entry.vertexOffset, indexOffset: entry.indexOffset, indexCount: entry.indexCount, materialIndex: entry.materialIndex, insideMediumIndex: entry.insideMediumIndex, outsideMediumIndex: entry.outsideMediumIndex, areaLightTwoSided: entry.areaLightTwoSided, areaLightShapeType: entry.areaLightShapeType, areaLightImage: entry.areaLightImage, areaLightBlackbodyTemperature: entry.areaLightBlackbodyTemperature, areaLightBlackbodyScale: entry.areaLightBlackbodyScale, areaLightHitFlipped: entry.areaLightHitFlipped))
                }
            } else {
                // First time seeing this prototype — process it in local prototype space and cache the resulting entries
                let vertsBefore = allVertices.count
                let texsBefore = textures.count
                var localInstances: [PrimitiveInstanceEntry] = []
                collectPrimitives(primitive: instance.prototype, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &localInstances, instanceTransform: Transform(), prototypeCache: &prototypeCache)

                var cached: [PrototypeInstanceEntry] = []
                cached.reserveCapacity(localInstances.count)
                for inst in localInstances {
                    cached.append((accel: inst.accel, transform: inst.transform, vertexOffset: inst.vertexOffset, indexOffset: inst.indexOffset, indexCount: inst.indexCount, materialIndex: inst.materialIndex, insideMediumIndex: inst.insideMediumIndex, outsideMediumIndex: inst.outsideMediumIndex, areaLightTwoSided: inst.areaLightTwoSided, areaLightShapeType: inst.areaLightShapeType, areaLightImage: inst.areaLightImage, areaLightBlackbodyTemperature: inst.areaLightBlackbodyTemperature, areaLightBlackbodyScale: inst.areaLightBlackbodyScale, areaLightHitFlipped: inst.areaLightHitFlipped))
                    instances.append((accel: inst.accel, transform: composedTransform * inst.transform, vertexOffset: inst.vertexOffset, indexOffset: inst.indexOffset, indexCount: inst.indexCount, materialIndex: inst.materialIndex, insideMediumIndex: inst.insideMediumIndex, outsideMediumIndex: inst.outsideMediumIndex, areaLightTwoSided: inst.areaLightTwoSided, areaLightShapeType: inst.areaLightShapeType, areaLightImage: inst.areaLightImage, areaLightBlackbodyTemperature: inst.areaLightBlackbodyTemperature, areaLightBlackbodyScale: inst.areaLightBlackbodyScale, areaLightHitFlipped: inst.areaLightHitFlipped))
                }
                prototypeCache[protoId] = cached
                let addedVerts = allVertices.count - vertsBefore
                let addedTex = textures.count - texsBefore
                let vertsMB = Double(addedVerts * MemoryLayout<Point3f>.stride * 4) / 1_048_576.0
                diagnostics.log(.debug, "[Instance] Processed new prototype: \(cached.count) sub-instances, +\(addedVerts) verts (~\(String(format: "%.1f", vertsMB)) MB geometry), +\(addedTex) textures. Total verts now: \(allVertices.count)")
            }
        } else if let meshPrim = primitive as? MeshPrimitive {
            let mesh = meshPrim.mesh
            
            let geometry: (accel: MTLAccelerationStructure, vertexOffset: UInt32, indexOffset: UInt32)
            let meshID = ObjectIdentifier(mesh)
            // Emissive hit MIS currently indexes lights by the global triangle
            // offset. Distinct emitters therefore still need distinct ranges.
            let canShareGeometry = meshPrim.areaLightEmission?.isBlack() ?? true
            if canShareGeometry, let cached = meshGeometryCache[meshID] {
                geometry = cached
            } else {
                guard mesh.p.count <= vertexBudget - allVertices.count else {
                    recordRenderSetupFailure(.geometryBudget(vertexBudget))
                    return
                }
                guard let built = asBuilder.buildPrimitiveAccelerationStructure(mesh: mesh) else {
                    recordRenderSetupFailure(.geometryBuild)
                    return
                }
                geometry = (built.accel, UInt32(allVertices.count), UInt32(allIndices.count))
                if let tangents = mesh.s, tangents.count == mesh.p.count {
                    pendingMeshTangents.append((vertexStart: allVertices.count, tangents: tangents))
                }
                allVertices.append(contentsOf: mesh.p)
                if let meshNormals = mesh.n {
                    allNormals.append(contentsOf: meshNormals)
                } else {
                    // pbrt-v4 Triangle: a mesh without "N" is shaded with each triangle's own
                    // geometric normal. A zero normal tells the shaders to use it; averaging
                    // face normals here would round off every hard edge.
                    allNormals.append(contentsOf: [Normal3f](repeating: Normal3f(0, 0, 0), count: mesh.p.count))
                }
                allIndices.append(contentsOf: mesh.vertexIndices.map { UInt32($0) })
            
                if let meshUVs = mesh.uv {
                    allUVs.append(contentsOf: meshUVs.map { simd_float2($0.u, $0.v) })
                } else {
                    allUVs.append(contentsOf: [simd_float2](repeating: mesh.windingReversed ? Self.missingMeshUVSentinelReversed : Self.missingMeshUVSentinel, count: mesh.p.count))
                }

                if canShareGeometry { meshGeometryCache[meshID] = geometry }
            }
            let vOffset = geometry.vertexOffset
            let iOffset = geometry.indexOffset
            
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
            instances.append((accel: geometry.accel, transform: finalTransform, vertexOffset: vOffset, indexOffset: iOffset, indexCount: UInt32(mesh.vertexIndices.count), materialIndex: matIdx, insideMediumIndex: insideMediumIndex, outsideMediumIndex: outsideMediumIndex, areaLightTwoSided: meshPrim.areaLightTwoSided, areaLightShapeType: 0, areaLightImage: areaLightImage, areaLightBlackbodyTemperature: meshPrim.areaLightBlackbodyTemperature, areaLightBlackbodyScale: meshPrim.areaLightBlackbodyScale, areaLightHitFlipped: false))
        } else if let geo = primitive as? GeometricPrimitive {
            // A curve that is not part of an aggregate (a lone curve in an object definition)
            // is drawn as a curve too, not as a tessellated tube.
            if geo.shape is Curve, geo.areaLight == nil {
                var loneCurve = [geo]
                var loneCurveKey: CurveBatchKey? = CurveBatchKey(materialId: geo.material.map { ObjectIdentifier($0) },
                                                                 insideMedium: geo.insideMedium,
                                                                 outsideMedium: geo.outsideMedium)
                flushCurveBatch(&loneCurve, key: &loneCurveKey, allVertices: &allVertices, allNormals: &allNormals, allIndices: &allIndices, allUVs: &allUVs, gpuMaterials: &gpuMaterials, materialMap: &materialMap, mediumNameToSlot: mediumNameToSlot, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader, instances: &instances, instanceTransform: instanceTransform)
                return
            }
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
                // Emissive cylinders and partial disks have no analytic light
                // sampler, so tessellate them and light them as emissive triangles.
                let isEmitter = geo.areaLight is DiffuseAreaLight
                if let sphere = geo.shape as? Sphere {
                    // An emitting sphere stays analytic only when it is whole and has one
                    // radiance: a partial one must not glow on its inner face (triangles
                    // carry the emitting side), and an emission image needs triangles.
                    if let light = geo.areaLight as? DiffuseAreaLight,
                       !(Self.isWholeSphere(sphere) && Self.sphereEmitterUsesAnalyticLight(light)) { return false }
                    return !tessellateSpheres
                }
                if geo.shape is Cylinder { return !tessellateCylinders && !isEmitter }
                if let disk = geo.shape as? Disk {
                    let texturedAlpha = (geo.areaLight as? DiffuseAreaLight)?.hasTexturedAlpha ?? false
                    return !tessellateDisks && (!isEmitter || (Self.isFullDisk(disk) && !texturedAlpha))
                }
                return false
            }()

            if useAnalytic {
                // Intercept Analytic Shapes - use Hardware Bounding Box Intersections
                guard let buildResult = asBuilder.buildAnalyticAccelerationStructure(bounds: geo.shape.bounds()) else {
                    recordRenderSetupFailure(.geometryBuild)
                    return
                }

                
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
                instances.append((accel: buildResult.accel, transform: instanceTransform, vertexOffset: 0x8000_0000 | analyticIdx, indexOffset: 0, indexCount: 0, materialIndex: matIdx, insideMediumIndex: insideMediumIndex, outsideMediumIndex: outsideMediumIndex, areaLightTwoSided: twoSidedAreaLight, areaLightShapeType: (geo.shape is Sphere && diffuseArea != nil) ? 1 : 0, areaLightImage: nil, areaLightBlackbodyTemperature: diffuseArea?.blackbodyTemperature ?? 0, areaLightBlackbodyScale: diffuseArea?.blackbodyScale ?? 0, areaLightHitFlipped: false))
            } else {
                // Tessellate shape to TriangleMesh (analytic shapes when configured, plus Hyperboloid/Cone/etc.)
                let mesh = geo.shape.tesselate()
                
                guard mesh.p.count <= vertexBudget - allVertices.count else {
                    recordRenderSetupFailure(.geometryBudget(vertexBudget))
                    return
                }
                guard let buildResult = asBuilder.buildPrimitiveAccelerationStructure(mesh: mesh) else {
                    recordRenderSetupFailure(.geometryBuild)
                    return
                }
                
                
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
                    allUVs.append(contentsOf: [simd_float2](repeating: mesh.windingReversed ? Self.missingMeshUVSentinelReversed : Self.missingMeshUVSentinel, count: mesh.p.count))
                }
                
                let diffuseArea = geo.areaLight as? DiffuseAreaLight
                let twoSidedAreaLight = diffuseArea?.twoSided ?? false
                // A tessellated sphere emitter is still lit by the analytic sphere light,
                // unless it has an emission image: then its triangles are the light.
                let analyticSphereLight: Bool = {
                    guard geo.shape is Sphere, let diffuseArea else { return false }
                    return Self.sphereEmitterUsesAnalyticLight(diffuseArea)
                }()
                // pbrt-v4 Sphere, Cylinder and Disk: Sample() flips the normal for
                // ReverseOrientation only, Intersect() also under a transform that swaps
                // handedness. A one-sided emitter of these shapes under such a transform
                // is therefore seen from one side and lights the other.
                let quadricHitFlipped = diffuseArea != nil
                    && (geo.shape is Sphere || geo.shape is Cylinder || geo.shape is Disk)
                    && geo.shape.objectToWorld.swapsHandedness
                let areaLightImage = diffuseArea.flatMap { areaLight in
                    areaLight.emissionImage.flatMap { image in
                        areaLight.imageScale.map { AreaLightImagePayload(image: image, imageScale: $0) }
                    }
                }
                instances.append((accel: buildResult.accel, transform: instanceTransform * geo.shape.objectToWorld, vertexOffset: vOffset, indexOffset: iOffset, indexCount: UInt32(mesh.vertexIndices.count), materialIndex: matIdx, insideMediumIndex: insideMediumIndex, outsideMediumIndex: outsideMediumIndex, areaLightTwoSided: twoSidedAreaLight, areaLightShapeType: analyticSphereLight ? 1 : 0, areaLightImage: areaLightImage, areaLightBlackbodyTemperature: diffuseArea?.blackbodyTemperature ?? 0, areaLightBlackbodyScale: diffuseArea?.blackbodyScale ?? 0, areaLightHitFlipped: quadricHitFlipped))
            }
        }
    }


}
