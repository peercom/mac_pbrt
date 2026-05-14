import Metal
import MetalKit
import Foundation
import simd

extension WavefrontIntegrator {
    struct AreaLightImagePayload {
        let image: DiffuseAreaLightImage
        let imageScale: Spectrumf
    }

    /// Cached instance data for a processed prototype (accel + metadata, without transform).
    typealias PrimitiveInstanceEntry = (accel: MTLAccelerationStructure, transform: Transform, vertexOffset: UInt32, indexOffset: UInt32, indexCount: UInt32, materialIndex: Int32, insideMediumIndex: Int32, outsideMediumIndex: Int32, areaLightTwoSided: Bool, areaLightShapeType: Float, areaLightImage: AreaLightImagePayload?, areaLightBlackbodyTemperature: Float, areaLightBlackbodyScale: Float)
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

    func transformScaleForCurveWidth(_ transform: Transform) -> Float {
        let sx = transform.apply(Vector3f(1, 0, 0)).length
        let sy = transform.apply(Vector3f(0, 1, 0)).length
        let sz = transform.apply(Vector3f(0, 0, 1)).length
        return max(sx, max(sy, sz))
    }

    func makeCurveAnalyticShape(_ curve: Curve, instanceTransform: Transform) -> (shape: GPU_AnalyticShape, bounds: Bounds3f) {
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
                diagnostics.log("[Instance] SKIPPING prototype \(protoId) — vertex budget exceeded (\(allVertices.count)/\(maxVertices))")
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
                diagnostics.log(.debug, "[Instance] Processed new prototype: \(cached.count) sub-instances, +\(addedVerts) verts (~\(String(format: "%.1f", vertsMB)) MB geometry), +\(addedTex) textures. Total verts now: \(allVertices.count)")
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


}
