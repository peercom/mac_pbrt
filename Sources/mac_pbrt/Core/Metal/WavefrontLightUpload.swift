import Metal
import MetalKit
import Foundation
import simd

struct WavefrontEmissiveTriangleResources {
    var triangles: [GPU_EmissiveTriangle]
    var triangleEmitterSlots: [Int32]
    var emitterTotalArea: [Float]
    var emitterTotalPower: [simd_float3]
    var emitterCentroidWeighted: [simd_float3]
    var emitterAvgNormal: [simd_float3]
    var emitterShapeType: [Float]
    var emitterRangeStart: [Int32]
    var emitterRangeEnd: [Int32]
    var emitterBoundsMin: [simd_float3]
    var emitterBoundsMax: [simd_float3]
    var emitterCosThetaO: [Float]
}

extension WavefrontIntegrator {
    func buildAndUploadEmissiveTriangles(
        gatheredInstances: [PrimitiveInstanceEntry],
        gpuMaterials: [GPU_Material],
        allVertices: [Point3f],
        allNormals: [Normal3f],
        allIndices: [UInt32],
        allUVs: [simd_float2]
    ) -> WavefrontEmissiveTriangleResources {
        var triangleEmitterSlots: [Int32] = []
        var emitterTotalArea: [Float] = []
        var emitterTotalPower: [simd_float3] = []
        var emitterCentroidWeighted: [simd_float3] = []
        var emitterAvgNormal: [simd_float3] = []
        var emitterShapeType: [Float] = []
        var emitterRangeStart: [Int32] = []
        var emitterRangeEnd: [Int32] = []
        var emitterBoundsMin: [simd_float3] = []
        var emitterBoundsMax: [simd_float3] = []
        var triangles: [GPU_EmissiveTriangle] = []
        triangles.reserveCapacity(1024)
        var primitiveToLightIndex = [Int32](repeating: -1, count: allIndices.count / 3)
        // Emission images, stored once each as linear RGB floats after the triangle array.
        var emissionImageFloats: [Float] = []
        var emissionImageEntries: [EmissionImageKey: EmissionImageEntry] = [:]
        var alphaImageEntries: [ObjectIdentifier: EmissionImageEntry] = [:]
        var emitterSlotForInstance = [Int32](repeating: -1, count: gatheredInstances.count)

        for (instIndex, inst) in gatheredInstances.enumerated() {
            let matIdx = Int(inst.materialIndex)
            if matIdx < 0 || matIdx >= gpuMaterials.count { continue }
            let baseEmission = gpuMaterials[matIdx].emission
            if length(baseEmission) <= 0 { continue }

            if (inst.vertexOffset & 0x8000_0000) != 0 { continue }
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
                    // pbrt-v4 Triangle: the normal follows the stored normals when the mesh
                    // has them, otherwise the winding, flipped under a mirroring transform.
                    var storedNormal: Normal3f? = nil
                    if allNormals.indices.contains(vOffset + i0),
                       allNormals.indices.contains(vOffset + i1),
                       allNormals.indices.contains(vOffset + i2) {
                        let n0 = allNormals[vOffset + i0]
                        let n1 = allNormals[vOffset + i1]
                        let n2 = allNormals[vOffset + i2]
                        let nObj = Normal3f((n0.x + n1.x + n2.x) / 3.0,
                                            (n0.y + n1.y + n2.y) / 3.0,
                                            (n0.z + n1.z + n2.z) / 3.0)
                        if nObj.x * nObj.x + nObj.y * nObj.y + nObj.z * nObj.z > 1e-16 {
                            storedNormal = nObj
                        }
                    }
                    if let storedNormal {
                        let nWorld = inst.transform.apply(storedNormal).normalized()
                        let ns = nWorld.toVector().toSIMD3()
                        if length(ns) > 1e-8 && dot(lightNormal, ns) < 0 {
                            lightNormal = -lightNormal
                        }
                    } else if inst.transform.swapsHandedness {
                        lightNormal = -lightNormal
                    }

                    var emission = baseEmission
                    var imageEntry: EmissionImageEntry?
                    var triUV0 = simd_float2.zero
                    var triUV1 = simd_float2.zero
                    var triUV2 = simd_float2.zero
                    // pbrt-v4 DiffuseAreaLight::L masks the light's own points with the
                    // shape's alpha texture (AlphaMasked). The texture is stored as an
                    // image over uv: multiplied into the emission image when there is one,
                    // otherwise on its own.
                    let alphaTexture = alphaTextureByGPUMaterial[inst.materialIndex]
                    let payloadImage: AreaLightImagePayload? = {
                        guard let payload = inst.areaLightImage, payload.image.width > 0, payload.image.height > 0 else { return nil }
                        return payload
                    }()
                    var alphaEntry: EmissionImageEntry?
                    var alphaMean: Float = 1
                    if payloadImage != nil || alphaTexture != nil {
                        triUV0 = allUVs.indices.contains(vOffset + i0) ? allUVs[vOffset + i0] : simd_float2.zero
                        triUV1 = allUVs.indices.contains(vOffset + i1) ? allUVs[vOffset + i1] : simd_float2.zero
                        triUV2 = allUVs.indices.contains(vOffset + i2) ? allUVs[vOffset + i2] : simd_float2.zero
                        if triUV0.x < -1.0e29 {
                            // Mesh without "uv": pbrt-v4's per-triangle default, in the file's
                            // vertex order (ReverseOrientation swapped the last two).
                            let reversed = triUV0.y < -1.5e30
                            triUV0 = simd_float2(0, 0)
                            triUV1 = reversed ? simd_float2(1, 1) : simd_float2(1, 0)
                            triUV2 = reversed ? simd_float2(1, 0) : simd_float2(1, 1)
                        }
                    }
                    if let payload = payloadImage {
                        let entry = Self.emissionImageEntry(for: payload,
                                                            alpha: alphaTexture,
                                                            entries: &emissionImageEntries,
                                                            floats: &emissionImageFloats)
                        imageEntry = entry
                        // The per-triangle value is the image's mean over the triangle. It only
                        // drives light selection and photon power; shading reads the image itself.
                        emission = Self.meanEmission(of: entry, in: emissionImageFloats,
                                                     uv0: triUV0, uv1: triUV1, uv2: triUV2)
                    } else if let alphaTexture {
                        let entry = Self.alphaImageEntry(for: alphaTexture,
                                                         entries: &alphaImageEntries,
                                                         floats: &emissionImageFloats)
                        alphaEntry = entry
                        alphaMean = Self.meanAlpha(of: entry, in: emissionImageFloats,
                                                   uv0: triUV0, uv1: triUV1, uv2: triUV2)
                    }

                    var slot = emitterSlotForInstance[instIndex]
                    if slot < 0 {
                        slot = Int32(emitterTotalArea.count)
                        emitterSlotForInstance[instIndex] = slot
                        emitterTotalArea.append(0)
                        emitterTotalPower.append(simd_float3.zero)
                        emitterCentroidWeighted.append(simd_float3.zero)
                        emitterAvgNormal.append(simd_float3.zero)
                        emitterShapeType.append(inst.areaLightShapeType)
                        emitterRangeStart.append(-1)
                        emitterRangeEnd.append(-1)
                        emitterBoundsMin.append(simd_float3(Float.greatestFiniteMagnitude,
                                                            Float.greatestFiniteMagnitude,
                                                            Float.greatestFiniteMagnitude))
                        emitterBoundsMax.append(simd_float3(-Float.greatestFiniteMagnitude,
                                                            -Float.greatestFiniteMagnitude,
                                                            -Float.greatestFiniteMagnitude))
                    }

                    let emissiveIndex = Int32(triangles.count)
                    // -1: one-sided, and a ray that hits the triangle sees the emitting side
                    // flipped relative to the side light sampling uses (mirrored quadrics).
                    let twoSidedFlag: Float = inst.areaLightTwoSided ? 1.0 : (inst.areaLightHitFlipped ? -1.0 : 0.0)
                    triangles.append(GPU_EmissiveTriangle(p0: p0, p1: p1, p2: p2, normal: lightNormal, emission: emission, area: area, twoSidedFlag: twoSidedFlag, emitterSlot: Float(slot), outsideMediumIndex: inst.outsideMediumIndex, blackbodyTemperature: gpuEmissionSpectrum(temperature: inst.areaLightBlackbodyTemperature, scale: inst.areaLightBlackbodyScale).temperature, blackbodyScale: gpuEmissionSpectrum(temperature: inst.areaLightBlackbodyTemperature, scale: inst.areaLightBlackbodyScale).scale))
                    triangleEmitterSlots.append(slot)
                    if let alpha = constantAlphaByGPUMaterial[inst.materialIndex] {
                        triangles[Int(emissiveIndex)].lightSampleScale = alpha > 0 ? alpha : -1
                    }
                    if let imageEntry {
                        // Relative to the image block for now; rebased once the triangle count is known.
                        triangles[Int(emissiveIndex)].imageOffset = Int32(imageEntry.floatOffset)
                        triangles[Int(emissiveIndex)].imageWidth = Int32(imageEntry.width)
                        triangles[Int(emissiveIndex)].imageHeight = Int32(imageEntry.height)
                        triangles[Int(emissiveIndex)].uv0 = triUV0
                        triangles[Int(emissiveIndex)].uv1 = triUV1
                        triangles[Int(emissiveIndex)].uv2 = triUV2
                    } else if let alphaEntry {
                        // A negative width marks an image of alpha values, one per texel,
                        // that scales the triangle's constant emission.
                        triangles[Int(emissiveIndex)].imageOffset = Int32(alphaEntry.floatOffset)
                        triangles[Int(emissiveIndex)].imageWidth = -Int32(alphaEntry.width)
                        triangles[Int(emissiveIndex)].imageHeight = Int32(alphaEntry.height)
                        triangles[Int(emissiveIndex)].uv0 = triUV0
                        triangles[Int(emissiveIndex)].uv1 = triUV1
                        triangles[Int(emissiveIndex)].uv2 = triUV2
                    }

                    let slotIndex = Int(slot)
                    if emitterRangeStart[slotIndex] < 0 {
                        emitterRangeStart[slotIndex] = emissiveIndex
                    }
                    emitterRangeEnd[slotIndex] = emissiveIndex + 1
                    emitterTotalArea[slotIndex] += area
                    triangles[Int(emissiveIndex)].cumulativeArea = emitterTotalArea[slotIndex]
                    emitterTotalPower[slotIndex] += emission * area * alphaMean
                    emitterCentroidWeighted[slotIndex] += ((p0 + p1 + p2) * (1.0 / 3.0)) * area
                    emitterAvgNormal[slotIndex] += lightNormal * area
                    emitterBoundsMin[slotIndex] = min(emitterBoundsMin[slotIndex], min(p0, min(p1, p2)))
                    emitterBoundsMax[slotIndex] = max(emitterBoundsMax[slotIndex], max(p0, max(p1, p2)))
                    if globalPrim >= 0 && globalPrim < primitiveToLightIndex.count {
                        primitiveToLightIndex[globalPrim] = emissiveIndex
                    }
                }
                triBase += 3
            }
        }

        emissivePrimitiveCount = UInt32(primitiveToLightIndex.count)
        var emitterCosThetaO = [Float](repeating: 1.0, count: emitterTotalArea.count)
        for i in triangles.indices {
            let slot = Int(triangles[i].emitterSlot)
            if slot >= 0 {
                let avgN = emitterAvgNormal[slot]
                let lenAvg = length(avgN)
                let avgNormal = lenAvg > 1e-8 ? avgN / lenAvg : simd_float3(0, 1, 0)

                let cosDiff = dot(triangles[i].normal, avgNormal)
                if cosDiff < emitterCosThetaO[slot] {
                    emitterCosThetaO[slot] = cosDiff
                }
            }
        }

        if !emissionImageFloats.isEmpty {
            let imageBlockStart = Int32(triangles.count * MemoryLayout<GPU_EmissiveTriangle>.stride / MemoryLayout<Float>.stride)
            for i in triangles.indices where triangles[i].imageOffset >= 0 {
                triangles[i].imageOffset += imageBlockStart
            }
        }
        uploadEmissiveTriangleBuffers(triangles: triangles, primitiveToLightIndex: primitiveToLightIndex,
                                      emissionImageFloats: emissionImageFloats)

        return WavefrontEmissiveTriangleResources(
            triangles: triangles,
            triangleEmitterSlots: triangleEmitterSlots,
            emitterTotalArea: emitterTotalArea,
            emitterTotalPower: emitterTotalPower,
            emitterCentroidWeighted: emitterCentroidWeighted,
            emitterAvgNormal: emitterAvgNormal,
            emitterShapeType: emitterShapeType,
            emitterRangeStart: emitterRangeStart,
            emitterRangeEnd: emitterRangeEnd,
            emitterBoundsMin: emitterBoundsMin,
            emitterBoundsMax: emitterBoundsMax,
            emitterCosThetaO: emitterCosThetaO
        )
    }

    struct EmissionImageKey: Hashable {
        var alpha: ObjectIdentifier? = nil
        let storage: UnsafeRawPointer?
        let width: Int
        let height: Int
        let scale: SIMD3<Float>
    }

    struct EmissionImageEntry {
        let floatOffset: Int
        let width: Int
        let height: Int
    }

    /// Longest side of an emission image on the GPU; larger images are box-filtered down.
    static let maxEmissionImageSide = 1024

    /// Appends an area light's emission image (times its scale) to `floats` once and returns
    /// where it lives. Rows are stored top-down, as in the source image.
    static func emissionImageEntry(for payload: AreaLightImagePayload,
                                   alpha: Texture<Float>? = nil,
                                   entries: inout [EmissionImageKey: EmissionImageEntry],
                                   floats: inout [Float]) -> EmissionImageEntry {
        let image = payload.image
        let scale = payload.imageScale.toSIMD3()
        let storage = image.pixels.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
        let key = EmissionImageKey(alpha: alpha.map { ObjectIdentifier($0) }, storage: storage,
                                   width: image.width, height: image.height, scale: scale)
        if let existing = entries[key] {
            return existing
        }
        let factor = max(1, Int((Float(max(image.width, image.height)) / Float(maxEmissionImageSide)).rounded(.up)))
        let width = max(1, image.width / factor)
        let height = max(1, image.height / factor)
        let offset = floats.count
        floats.reserveCapacity(offset + width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                var sum = simd_float3.zero
                var count: Float = 0
                for sy in (y * factor)..<min(image.height, (y + 1) * factor) {
                    for sx in (x * factor)..<min(image.width, (x + 1) * factor) {
                        sum += image.pixels[sy * image.width + sx]
                        count += 1
                    }
                }
                var texel = simd_max(sum / max(count, 1), simd_float3.zero) * scale
                if let alpha {
                    texel *= alphaValue(alpha, u: (Float(x) + 0.5) / Float(width), v: 1 - (Float(y) + 0.5) / Float(height))
                }
                floats.append(texel.x)
                floats.append(texel.y)
                floats.append(texel.z)
            }
        }
        let entry = EmissionImageEntry(floatOffset: offset, width: width, height: height)
        entries[key] = entry
        return entry
    }

    /// Side of the image an emitter's alpha texture is stored as.
    static let alphaImageSide = 512

    /// A float texture's value at (u, v), clamped to 0...1.
    static func alphaValue(_ texture: Texture<Float>, u: Float, v: Float) -> Float {
        let si = SurfaceInteraction(p: Point3f(0, 0, 0), n: Normal3f(0, 0, 1), wo: Vector3f(0, 0, 1), uv: (u, v),
                                    dpdu: Vector3f(1, 0, 0), dpdv: Vector3f(0, 1, 0),
                                    dndu: Normal3f(0, 0, 0), dndv: Normal3f(0, 0, 0), time: 0)
        let value = texture.evaluate(si: si)
        return value.isFinite ? min(max(value, 0), 1) : 0
    }

    /// Appends an emitter's alpha texture to `floats` once, one value per texel, rows
    /// top-down as for emission images (row y holds v = 1 - (y + 0.5) / height).
    static func alphaImageEntry(for texture: Texture<Float>,
                                entries: inout [ObjectIdentifier: EmissionImageEntry],
                                floats: inout [Float]) -> EmissionImageEntry {
        let key = ObjectIdentifier(texture)
        if let existing = entries[key] { return existing }
        let side = alphaImageSide
        let offset = floats.count
        floats.reserveCapacity(offset + side * side)
        for y in 0..<side {
            for x in 0..<side {
                floats.append(alphaValue(texture, u: (Float(x) + 0.5) / Float(side), v: 1 - (Float(y) + 0.5) / Float(side)))
            }
        }
        let entry = EmissionImageEntry(floatOffset: offset, width: side, height: side)
        entries[key] = entry
        return entry
    }

    /// Mean of a stored alpha image over a triangle.
    static func meanAlpha(of entry: EmissionImageEntry, in floats: [Float],
                          uv0: simd_float2, uv1: simd_float2, uv2: simd_float2) -> Float {
        let n = 16
        var sum: Float = 0
        var count: Float = 0
        for i in 0..<n {
            for j in 0..<(n - i) {
                let b1 = (Float(i) + 1.0 / 3.0) / Float(n)
                let b2 = (Float(j) + 1.0 / 3.0) / Float(n)
                let uv = uv0 * (1 - b1 - b2) + uv1 * b1 + uv2 * b2
                let x = min(max(Int(uv.x * Float(entry.width)), 0), entry.width - 1)
                let y = min(max(Int((1 - uv.y) * Float(entry.height)), 0), entry.height - 1)
                sum += floats[entry.floatOffset + y * entry.width + x]
                count += 1
            }
        }
        return count > 0 ? sum / count : 1
    }

    /// Bilinear, clamped lookup of a stored emission image, matching emissive_triangle_Le_rgb.
    static func emissionImageLookup(_ entry: EmissionImageEntry, in floats: [Float], uv: simd_float2) -> simd_float3 {
        let w = entry.width
        let h = entry.height
        let x = uv.x * Float(w) - 0.5
        let y = (1 - uv.y) * Float(h) - 0.5
        let fx = x.rounded(.down)
        let fy = y.rounded(.down)
        let tx = x - fx
        let ty = y - fy
        func clampIndex(_ value: Float, _ upper: Int) -> Int {
            guard value.isFinite else { return 0 }
            return min(max(Int(value), 0), upper)
        }
        let x0 = clampIndex(fx, w - 1)
        let x1 = clampIndex(fx + 1, w - 1)
        let y0 = clampIndex(fy, h - 1)
        let y1 = clampIndex(fy + 1, h - 1)
        func texel(_ px: Int, _ py: Int) -> simd_float3 {
            let i = entry.floatOffset + 3 * (py * w + px)
            return simd_float3(floats[i], floats[i + 1], floats[i + 2])
        }
        let top = simd_mix(texel(x0, y0), texel(x1, y0), simd_float3(repeating: tx))
        let bottom = simd_mix(texel(x0, y1), texel(x1, y1), simd_float3(repeating: tx))
        return simd_mix(top, bottom, simd_float3(repeating: ty))
    }

    /// Mean emission of an image over a triangle, from a regular barycentric grid.
    static func meanEmission(of entry: EmissionImageEntry, in floats: [Float],
                             uv0: simd_float2, uv1: simd_float2, uv2: simd_float2) -> simd_float3 {
        let n = 24
        var sum = simd_float3.zero
        var count: Float = 0
        for i in 0..<n {
            for j in 0..<(n - i) {
                // Centroids of the upward-pointing cells of a regular subdivision.
                let b1 = (Float(i) + 1.0 / 3.0) / Float(n)
                let b2 = (Float(j) + 1.0 / 3.0) / Float(n)
                let uv = uv0 * (1 - b1 - b2) + uv1 * b1 + uv2 * b2
                sum += emissionImageLookup(entry, in: floats, uv: uv)
                count += 1
            }
        }
        return count > 0 ? sum / count : .zero
    }

    private func uploadEmissiveTriangleBuffers(triangles: [GPU_EmissiveTriangle], primitiveToLightIndex: [Int32],
                                               emissionImageFloats: [Float] = []) {
        if triangles.isEmpty {
            let dummyTri = GPU_EmissiveTriangle(
                p0: simd_float3.zero,
                p1: simd_float3(1, 0, 0),
                p2: simd_float3(0, 1, 0),
                normal: simd_float3(0, 0, 1),
                emission: simd_float3.zero,
                area: 0
            )
            emissiveTriangleBuffer = context.device.makeBuffer(bytes: [dummyTri], length: MemoryLayout<GPU_EmissiveTriangle>.stride, options: .storageModeShared)
            emissiveTriangleCount = 0
            var dummyCDF: Float = 1.0
            emissiveTriangleCDFBuffer = context.device.makeBuffer(bytes: &dummyCDF, length: MemoryLayout<Float>.stride, options: .storageModeShared)
            var dummyMap: Int32 = -1
            emissivePrimitiveToLightIndexBuffer = context.device.makeBuffer(bytes: &dummyMap, length: MemoryLayout<Int32>.stride, options: .storageModeShared)
            emissiveTriangleToAreaLightIndexBuffer = context.device.makeBuffer(bytes: &dummyMap, length: MemoryLayout<Int32>.stride, options: .storageModeShared)
            return
        }

        let emTriSize = triangles.count * MemoryLayout<GPU_EmissiveTriangle>.stride
        let imageSize = emissionImageFloats.count * MemoryLayout<Float>.stride
        if imageSize == 0 {
            emissiveTriangleBuffer = context.device.makeBuffer(bytes: triangles, length: emTriSize, options: .storageModeShared)
        } else if let buffer = context.device.makeBuffer(length: emTriSize + imageSize, options: .storageModeShared) {
            // Triangles first, then the emission image texels they index into.
            triangles.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: emTriSize) }
            emissionImageFloats.withUnsafeBytes {
                buffer.contents().advanced(by: emTriSize).copyMemory(from: $0.baseAddress!, byteCount: imageSize)
            }
            emissiveTriangleBuffer = buffer
        } else {
            emissiveTriangleBuffer = nil
        }
        emissiveTriangleCount = UInt32(triangles.count)
        MemoryTracker.shared.track("MTLBuffer.emissiveTris", bytes: emTriSize + imageSize)

        var cdf = [Float]()
        cdf.reserveCapacity(triangles.count)
        var cumulative: Float = 0
        for tri in triangles {
            let avgEmission = max(0, (tri.emission.x + tri.emission.y + tri.emission.z) / 3.0)
            let sideFactor: Float = tri.twoSidedFlag > 0.5 ? 2.0 : 1.0
            let power = sideFactor * max(0, tri.area) * avgEmission
            cumulative += max(1e-8, power)
            cdf.append(cumulative)
        }
        if cumulative > 0 {
            let inv = 1.0 / cumulative
            for i in cdf.indices {
                cdf[i] *= inv
            }
        }
        emissiveTriangleCDFBuffer = context.device.makeBuffer(bytes: cdf, length: cdf.count * MemoryLayout<Float>.stride, options: .storageModeShared)
        emissivePrimitiveToLightIndexBuffer = context.device.makeBuffer(bytes: primitiveToLightIndex, length: primitiveToLightIndex.count * MemoryLayout<Int32>.stride, options: .storageModeShared)
    }

    func appendEmissiveAreaLights(to gpuLights: inout [GPU_Light], resources: WavefrontEmissiveTriangleResources) {
        if emissiveTriangleCount > 0 && !resources.emitterTotalArea.isEmpty {
            let baseIndex = Int32(gpuLights.count)
            for slot in resources.emitterTotalArea.indices {
                // The shaders take this as the emitter's area when they choose one of its
                // triangles and weigh a hit on it, so it has to be the real area even for
                // a scene modelled at a very small scale; 1e-8 is their own lower bound.
                let totalArea = max(resources.emitterTotalArea[slot], 1e-8)
                let avgEmission: simd_float3
                let centroid: simd_float3
                let avgNormal: simd_float3
                if resources.emitterTotalArea[slot] > 1e-8 {
                    avgEmission = resources.emitterTotalPower[slot] / resources.emitterTotalArea[slot]
                    centroid = resources.emitterCentroidWeighted[slot] / resources.emitterTotalArea[slot]
                    let nStr = resources.emitterAvgNormal[slot]
                    let len = length(nStr)
                    avgNormal = len > 1e-8 ? nStr / len : simd_float3(0, 1, 0)
                } else {
                    avgEmission = simd_float3(1, 1, 1)
                    centroid = simd_float3.zero
                    avgNormal = simd_float3(0, 1, 0)
                }

                let start = max(0, resources.emitterRangeStart[slot])
                let end = max(start, resources.emitterRangeEnd[slot])
                let boundsMin = resources.emitterBoundsMin[slot]
                let boundsMax = resources.emitterBoundsMax[slot]
                let validBounds = boundsMin.x.isFinite && boundsMin.y.isFinite && boundsMin.z.isFinite
                    && boundsMax.x.isFinite && boundsMax.y.isFinite && boundsMax.z.isFinite
                let boundsDiagClamp = validBounds
                    ? max(0.0, length(boundsMax - boundsMin) * 0.5)
                    : 0.0
                // Each slot is one emitter instance. Use its spectrum for direct
                // lighting just as a ray hitting one of its triangles does.
                let firstTriangle = resources.triangles[Int(start)]

                gpuLights.append(
                    GPU_Light(
                        color: avgEmission,
                        position: simd_float3(Float(start), Float(end), boundsDiagClamp),
                        direction: centroid,
                        type: 6,
                        coneAngles: simd_float2(totalArea, resources.emitterShapeType[slot]),
                        texIndex: Int32(slot),
                        envMapSizeIntegral: avgNormal,
                        phi: 0,
                        cosTheta_o: resources.emitterCosThetaO[slot],
                        cosTheta_e: 0.0,
                        twoSided: firstTriangle.twoSidedFlag > 0.0,
                        // z: 1 for an alpha-0 "invisible" emitter (sampled without MIS).
                        portalV0: simd_float3(firstTriangle.blackbodyTemperature, firstTriangle.blackbodyScale,
                                              firstTriangle.lightSampleScale < 0 ? 1 : 0)
                    )
                )
            }

            if !resources.triangleEmitterSlots.isEmpty {
                var triToAreaLight = [Int32](repeating: -1, count: resources.triangleEmitterSlots.count)
                for i in resources.triangleEmitterSlots.indices {
                    let slot = resources.triangleEmitterSlots[i]
                    if slot >= 0 {
                        triToAreaLight[i] = baseIndex + slot
                    }
                }
                emissiveTriangleToAreaLightIndexBuffer = context.device.makeBuffer(bytes: triToAreaLight, length: triToAreaLight.count * MemoryLayout<Int32>.stride, options: .storageModeShared)
            }
        }

        if emissiveTriangleCount > 0 && emissiveTriangleToAreaLightIndexBuffer == nil {
            let fallback = [Int32](repeating: -1, count: resources.triangles.count)
            emissiveTriangleToAreaLightIndexBuffer = context.device.makeBuffer(bytes: fallback, length: fallback.count * MemoryLayout<Int32>.stride, options: .storageModeShared)
        }
    }

    func buildSceneLights(
        scene: PBRTScene,
        sceneRadius: Float,
        textureLoader: MTKTextureLoader,
        gatheredTextures: inout [MTLTexture]
    ) -> [GPU_Light]? {
        environmentMap = nil
        secondaryEnvironmentMaps.removeAll()
        environmentImageRecords.removeAll()
        var offsetsByImage: [ObjectIdentifier: SIMD2<UInt32>] = [:]
        var images: [ImageInfiniteLight] = []
        var marginalCount = 0
        var conditionalCount = 0
        for case let image as ImageInfiniteLight in scene.lights {
            let id = ObjectIdentifier(image)
            guard offsetsByImage[id] == nil else { continue }
            guard let m = UInt32(exactly: marginalCount), let c = UInt32(exactly: conditionalCount) else {
                recordRenderSetupFailure(.bufferAllocation("environment distributions"))
                return nil
            }
            offsetsByImage[id] = SIMD2(m, c)
            marginalCount += image.gpuDistribution.pMarginal.cdf.count
            conditionalCount += image.gpuDistribution.flatConditionalCDF.count
            images.append(image)
        }
        guard uploadEnvironmentCDFs(images) else {
            recordRenderSetupFailure(.bufferAllocation("environment distributions"))
            return nil
        }
        var texturesByLight: [ObjectIdentifier: MTLTexture] = [:]
        let lights = scene.lights.compactMap { light -> GPU_Light? in
            if let pt = light as? PointLight {
                diagnostics.log(.debug, "[GPU_Light] Point: color=\(pt.i.toSIMD3()), pos=\(pt.pLight.toSIMD3())")
                return GPU_Light(color: pt.i.toSIMD3(), position: pt.pLight.toSIMD3(), direction: simd_float3(0, 0, 0), type: 0,
                                 portalV0: simd_float3(gpuEmissionSpectrum(temperature: pt.blackbodyTemperature, scale: pt.blackbodyScale).temperature, gpuEmissionSpectrum(temperature: pt.blackbodyTemperature, scale: pt.blackbodyScale).scale, 0))
            } else if let dist = light as? DistantLight {
                return GPU_Light(color: dist.l.toSIMD3(), position: simd_float3(0, 0, 0), direction: dist.wLight.toSIMD3(), type: 1, coneAngles: simd_float2(sceneRadius, 0), phi: sceneRadius,
                                 portalV0: simd_float3(gpuEmissionSpectrum(temperature: dist.blackbodyTemperature, scale: dist.blackbodyScale).temperature, gpuEmissionSpectrum(temperature: dist.blackbodyTemperature, scale: dist.blackbodyScale).scale, 0))
            } else if let envLight = light as? EnvironmentLight {
                let id = ObjectIdentifier(envLight)
                let needsImage = envLight is ImageInfiniteLight || !((envLight as? InfiniteAreaLight)?.filename ?? "").isEmpty
                var texture = texturesByLight[id]
                if needsImage, texture == nil {
                    if let image = envLight as? ImageInfiniteLight {
                        texture = makeEnvironmentTexture(image, textureLoader: textureLoader)
                    } else if let area = envLight as? InfiniteAreaLight {
                        texture = makeInfiniteAreaTexture(area, textureLoader: textureLoader)
                    }
                    guard let texture else {
                        recordRenderSetupFailure(.bufferAllocation("environment image"))
                        return nil
                    }
                    texturesByLight[id] = texture
                    if environmentMap == nil { environmentMap = texture }
                    else { secondaryEnvironmentMaps.append(texture) }
                }
                return buildEnvironmentLight(envLight, texture: texture, offsets: offsetsByImage[id] ?? .zero)
            } else if let spot = light as? SpotLight {
                let angles = simd_float2(spot.cosTotalWidth, spot.cosFalloffStart)
                let worldToLight = spot.pWorldToObj.m.toSIMD4x4()
                return GPU_Light(color: spot.I.toSIMD3(), position: spot.pLight.toSIMD3(), direction: spot.wLight.toSIMD3(), type: 3, worldToLight: worldToLight, coneAngles: angles,
                                 portalV0: simd_float3(gpuEmissionSpectrum(temperature: spot.blackbodyTemperature, scale: spot.blackbodyScale).temperature, gpuEmissionSpectrum(temperature: spot.blackbodyTemperature, scale: spot.blackbodyScale).scale, 0))
            } else if let gonio = light as? GoniometricLight {
                let mapIndex = appendLightTextureIfPresent(path: gonio.texMapName, textureLoader: textureLoader, textures: &gatheredTextures, label: "Goniometric")
                let worldToLight = gonio.pWorldToObj.m.toSIMD4x4()
                return GPU_Light(color: gonio.I.toSIMD3(), position: gonio.pLight.toSIMD3(), direction: simd_float3(0, 0, 0), type: 4, worldToLight: worldToLight, texIndex: mapIndex)
            } else if let proj = light as? ProjectionLight {
                let mapIndex = appendLightTextureIfPresent(path: proj.texMapName, textureLoader: textureLoader, textures: &gatheredTextures, label: "Projection")
                // y carries the image aspect so the shader can build PBRT's screen window.
                var projectionAspect: Float = 1
                if mapIndex >= 0, Int(mapIndex) < gatheredTextures.count {
                    let map = gatheredTextures[Int(mapIndex)]
                    if map.height > 0 { projectionAspect = Float(map.width) / Float(map.height) }
                }
                let boundsScale = simd_float2(tan(proj.fov * Float.pi / 180.0 * 0.5), projectionAspect)
                return GPU_Light(color: proj.I.toSIMD3(), position: proj.pLight.toSIMD3(), direction: proj.wLight.toSIMD3(), type: 5, worldToLight: proj.worldToLightMatrix(), coneAngles: boundsScale, texIndex: mapIndex)
            } else if let area = light as? DiffuseAreaLight {
                return buildAnalyticAreaLight(area)
            }
            return nil
        }
        return lastRenderSetupFailure == nil ? lights : nil
    }

    private func buildEnvironmentLight(_ envLight: EnvironmentLight, texture: MTLTexture?, offsets: SIMD2<UInt32>) -> GPU_Light {
        var lightL = simd_float3(1, 1, 1)
        var envMapData = simd_float3(0, 0, 0)
        var portalV0 = simd_float3.zero
        var portalV1 = simd_float3.zero
        var portalV2 = simd_float3.zero
        var portalV3 = simd_float3.zero
        var portalNormal = simd_float3.zero
        var portalArea: Float = 0
        var hasPortal: Int32 = 0

        if let imageLight = envLight as? ImageInfiniteLight {
            lightL = imageLight.L.toSIMD3()
            let distribution = imageLight.gpuDistribution
            envMapData = simd_float3(Float(distribution.pConditionalV[0].count), Float(distribution.pMarginal.count), distribution.integral)

            if let verts = imageLight.portalVertices, verts.count == 4,
               let normal = imageLight.portalNormal,
               let area = imageLight.portalArea {
                portalV0 = verts[0].toSIMD3()
                portalV1 = verts[1].toSIMD3()
                portalV2 = verts[2].toSIMD3()
                portalV3 = verts[3].toSIMD3()
                portalNormal = normal.toSIMD3()
                portalArea = area
                hasPortal = 1
                diagnostics.log(.debug, "[DEBUG] Portal encoded: v0=\(portalV0), v1=\(portalV1), v2=\(portalV2), v3=\(portalV3), normal=\(portalNormal), area=\(portalArea)")
            }
        } else if let infiniteLight = envLight as? InfiniteAreaLight {
            lightL = infiniteLight.L.toSIMD3()
            let emission = gpuEmissionSpectrum(temperature: infiniteLight.blackbodyTemperature, scale: infiniteLight.blackbodyScale)
            portalV0 = simd_float3(emission.temperature, emission.scale, 0)
        }

        let worldToLight = envLight.worldToLight.m.toSIMD4x4()
        let rgbColorSpaceIndex: Int32 = (envLight as? ImageInfiniteLight)?.gpuRGBColorSpaceIndex ?? 0
        diagnostics.log(.debug, "[DEBUG] Infinite light GPU_Light.color = \(lightL), envMapData = \(envMapData), hasEnvMap = \(environmentMap != nil)")
        var result = GPU_Light(color: lightL, position: simd_float3(0, 0, 0), direction: simd_float3(0, 1, 0), type: 2, worldToLight: worldToLight, coneAngles: simd_float2(envLight.worldRadius, 0), texIndex: rgbColorSpaceIndex, envMapSizeIntegral: envMapData,
                         phi: envLight.worldRadius,
                         portalV0: portalV0, portalV1: portalV1, portalV2: portalV2, portalV3: portalV3,
                         portalNormal: portalNormal, portalArea: portalArea, hasPortal: hasPortal,
                         rgbColorSpaceIndex: rgbColorSpaceIndex)
        if let texture {
            if texture === environmentMap {
                result.environmentMapIndex = 1
            } else {
                result.environmentMapIndex = UInt32(environmentImageRecords.count + 2)
                environmentImageRecords.append(GPU_EnvironmentImage(texture: texture.gpuResourceID,
                    marginalCDFOffset: offsets.x, conditionalCDFOffset: offsets.y))
            }
        }
        return result
    }

    private func makeEnvironmentTexture(_ imageLight: ImageInfiniteLight, textureLoader: MTKTextureLoader) -> MTLTexture? {
        let resolution = imageLight.resolution
        let pixelCount = Int(resolution.x) * Int(resolution.y)
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(resolution.x), height: Int(resolution.y), mipmapped: false)
        texDesc.usage = [.shaderRead]
        texDesc.storageMode = .managed

        if imageLight.imagePixels.count < pixelCount {
            do {
                let url = URL(fileURLWithPath: imageLight.filename)
                let options: [MTKTextureLoader.Option: Any] = [
                    .generateMipmaps: false,
                    .origin: MTKTextureLoader.Origin.topLeft
                ]
                let texture = try textureLoader.newTexture(URL: url, options: options)
                diagnostics.log(.debug, "[WavefrontIntegrator] Reloaded HDR Environment Map from file: \(imageLight.filename)")
                return texture
            } catch {
                diagnostics.log("Warning: \(imageLight.filename): unable to reload PBRT v4 image infinite light texture: \(error); using a white fallback texture.")
                return makeWhiteEnvironmentFallback(descriptor: texDesc, resolution: resolution, pixelCount: pixelCount)
            }
        }

        guard let texture = context.device.makeTexture(descriptor: texDesc) else {
            return nil
        }

        var maxLum: Float = 0.0
        var float16Data = [UInt16](repeating: 0, count: pixelCount * 4)
        for y in 0..<Int(resolution.y) {
            for x in 0..<Int(resolution.x) {
                let srcIndex = y * Int(resolution.x) + x
                let p = imageLight.imagePixels[srcIndex]
                let lum = max(p.x, max(p.y, p.z))
                if lum > maxLum {
                    maxLum = lum
                }
                float16Data[srcIndex * 4 + 0] = floatToFloat16(p.x)
                float16Data[srcIndex * 4 + 1] = floatToFloat16(p.y)
                float16Data[srcIndex * 4 + 2] = floatToFloat16(p.z)
                float16Data[srcIndex * 4 + 3] = floatToFloat16(p.w)
            }
        }

        let bytesPerRow = Int(resolution.x) * 4 * MemoryLayout<UInt16>.stride
        float16Data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, Int(resolution.x), Int(resolution.y)), mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: bytesPerRow)
        }

        let sizeMB = Double(pixelCount * 8) / (1024 * 1024)
        diagnostics.log(.debug, "[WavefrontIntegrator] Loaded HDR Environment Map from CPU cache as rgba16Float. Size: \(resolution.x)x\(resolution.y), Max Lum: \(maxLum), \(String(format: "%.1f", sizeMB)) MB")

        let pixelsMB = Double(imageLight.imagePixels.count * MemoryLayout<simd_float4>.stride) / (1024 * 1024)
        imageLight.imagePixels = []
        diagnostics.log(.debug, "[Memory] Freed CPU env map pixels (\(String(format: "%.1f", pixelsMB)) MB)")
        return texture
    }

    private func makeWhiteEnvironmentFallback(descriptor: MTLTextureDescriptor, resolution: simd_int2, pixelCount: Int) -> MTLTexture? {
        guard let fallbackTex = context.device.makeTexture(descriptor: descriptor) else {
            diagnostics.log("[WavefrontIntegrator] Warning: Failed to allocate white environment fallback texture.")
            return nil
        }

        let white = floatToFloat16(1.0)
        var float16Data = [UInt16](repeating: white, count: pixelCount * 4)
        for alphaIndex in stride(from: 3, to: float16Data.count, by: 4) {
            float16Data[alphaIndex] = white
        }
        let bytesPerRow = Int(resolution.x) * 4 * MemoryLayout<UInt16>.stride
        float16Data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            fallbackTex.replace(region: MTLRegionMake2D(0, 0, Int(resolution.x), Int(resolution.y)), mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: bytesPerRow)
        }
        return fallbackTex
    }

    private func makeInfiniteAreaTexture(_ light: InfiniteAreaLight, textureLoader: MTKTextureLoader) -> MTLTexture? {
        let file = light.filename ?? ""
        if file.isEmpty { return nil }

        do {
            let url = URL(fileURLWithPath: file)
            let options: [MTKTextureLoader.Option: Any] = [
                .generateMipmaps: false,
                .origin: MTKTextureLoader.Origin.topLeft
            ]
            let texture = try textureLoader.newTexture(URL: url, options: options)
            diagnostics.log(.debug, "[WavefrontIntegrator] Loaded EXR Environment Map fallback: \(file)")
            return texture
        } catch {
            diagnostics.log("[WavefrontIntegrator] Warning: Failed to load EXR Environment Map \(file): \(error)")
            return nil
        }
    }

    // Tables for all lights share four buffers. Offsets are measured in floats.
    // The compensated distributions use the same grid dimensions as the originals.
    private func uploadEnvironmentCDFs(_ images: [ImageInfiniteLight]) -> Bool {
        guard !images.isEmpty else { return true }
        func upload(_ tables: [[Float]]) -> MTLBuffer? {
            let bytes = tables.reduce(0) { $0 + $1.count * MemoryLayout<Float>.stride }
            guard bytes <= context.device.maxBufferLength,
                  let buffer = context.device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }
            var destination = buffer.contents()
            for table in tables {
                table.withUnsafeBytes { source in
                    destination.copyMemory(from: source.baseAddress!, byteCount: source.count)
                    destination += source.count
                }
            }
            MemoryTracker.shared.track("MTLBuffer.envMapCDF", bytes: bytes)
            return buffer
        }
        guard let marginal = upload(images.map { $0.gpuDistribution.pMarginal.cdf }),
              let conditional = upload(images.map { $0.gpuDistribution.flatConditionalCDF }),
              let compensatedMarginal = upload(images.map { $0.gpuCompensatedDistribution.pMarginal.cdf }),
              let compensatedConditional = upload(images.map { $0.gpuCompensatedDistribution.flatConditionalCDF }) else { return false }
        envMapMarginalCDF = marginal
        envMapConditionalCDF = conditional
        envMapCompensatedMarginalCDF = compensatedMarginal
        envMapCompensatedConditionalCDF = compensatedConditional
        return true
    }

    func bindEnvironment(to encoder: MTLComputeCommandEncoder, primary: MTLTexture?, index: Int) {
        encoder.setTexture(primary, index: index)
        // The primary texture is directly bound. Metal needs explicit residency
        // for texture handles read indirectly from the light buffer.
        if !secondaryEnvironmentMaps.isEmpty {
            encoder.useResources(secondaryEnvironmentMaps, usage: .read)
        }
    }

    private func appendLightTextureIfPresent(
        path: String,
        textureLoader: MTKTextureLoader,
        textures: inout [MTLTexture],
        label: String
    ) -> Int32 {
        if path.isEmpty {
            return -1
        }

        do {
            let url = URL(fileURLWithPath: path)
            let options: [MTKTextureLoader.Option: Any] = [
                .generateMipmaps: true,
                .origin: MTKTextureLoader.Origin.bottomLeft
            ]
            let texture = try textureLoader.newTexture(URL: url, options: options)
            let mapIndex = Int32(textures.count)
            textures.append(texture)
            diagnostics.log(.debug, "[WavefrontIntegrator] Loaded \(label) Map: \(path)")
            return mapIndex
        } catch {
            diagnostics.log("[WavefrontIntegrator] Warning: Failed to load \(label) Map \(path): \(error)")
            return -1
        }
    }

    /// A disk the GPU light sampler can represent exactly (no hole, full sweep).
    static func isFullDisk(_ disk: Disk) -> Bool {
        disk.innerRadius <= 0 && disk.phiMax >= 2 * Float.pi - 1e-4
    }

    /// A sphere emitter is lit by the GPU's analytic sphere light unless it carries an
    /// emission image, which only emissive triangles can show. pbrt-v4's Sphere::Sample
    /// ignores "zmin", "zmax" and "phimax", so a partial sphere is sampled as the whole
    /// sphere there too; only what a ray can hit differs.
    static func sphereEmitterUsesAnalyticLight(_ light: DiffuseAreaLight) -> Bool {
        light.emissionImage == nil && !light.hasTexturedAlpha
    }

    /// True when no part of the sphere is cut away by "zmin", "zmax" or "phimax".
    static func isWholeSphere(_ sphere: Sphere) -> Bool {
        let tolerance = 1e-5 * max(sphere.radius, 1e-20)
        return sphere.zMin <= -sphere.radius + tolerance
            && sphere.zMax >= sphere.radius - tolerance
            && sphere.phiMax >= 2 * Float.pi - 1e-4
    }

    private func buildAnalyticAreaLight(_ area: DiffuseAreaLight) -> GPU_Light? {
        // Mesh area lights are represented by emissive triangles. Analytic
        // area lights, notably sphere lights, still need a separate GPU_Light.
        // Only shapes that stay analytic on the GPU (spheres, and full disks
        // when disk tessellation is off) are skipped by the emissive-triangle
        // builder; everything else is already sampled through its triangles.
        let isAnalyticEmitter: Bool = {
            if area.shape is Sphere { return Self.sphereEmitterUsesAnalyticLight(area) }
            if let disk = area.shape as? Disk { return !tessellateDisks && Self.isFullDisk(disk) && !area.hasTexturedAlpha }
            return false
        }()
        if emissiveTriangleCount > 0 && !isAnalyticEmitter {
            return nil
        }

        let bounds = area.shape.bounds()
        var center = simd_float3(
            (bounds.pMin.x + bounds.pMax.x) * 0.5,
            (bounds.pMin.y + bounds.pMax.y) * 0.5,
            (bounds.pMin.z + bounds.pMax.z) * 0.5
        )
        let (sampleIt, _) = area.shape.sample(u: (0.5, 0.5))
        let normal = sampleIt.n.toVector().toSIMD3()
        var areaValue = max(0.0, area.shape.area())
        if let sphere = area.shape as? Sphere {
            // The shader samples a sphere of radius sqrt(area / 4 pi) around `position`.
            // pbrt-v4 Sphere::Sample uses the sphere's centre and its "radius" as given,
            // whatever part of the sphere is kept and whatever scale its transform has.
            center = sphere.objectToWorld.apply(Point3f(0, 0, 0)).toSIMD3()
            areaValue = 4 * Float.pi * sphere.radius * sphere.radius
        }
        let fallbackShapeType: Float = (area.shape is Sphere) ? 1.0 : 0.0
        // PBRT v4: ReverseOrientation makes a one-sided sphere emit inward.
        // The radius of the sphere as rays hit it, when a scale in its transform makes
        // that differ from the "radius" pbrt samples the light with (0 = the same).
        let hitRadius: Float = {
            guard let sphere = area.shape as? Sphere else { return 0 }
            let axes = [Vector3f(1, 0, 0), Vector3f(0, 1, 0), Vector3f(0, 0, 1)]
            let scales = axes.map { sphere.objectToWorld.apply($0).length }
            let scale = scales.reduce(0, +) / 3
            return scales.contains { abs($0 - 1) > 1e-4 } ? sphere.radius * scale : 0
        }()
        // A scaled sphere is hit as a larger sphere or an ellipsoid; the shader matches
        // hits to this light in the sphere's own space.
        let sphereWorldToObject = hitRadius > 0 ? (area.shape as? Sphere)?.worldToObject.m.toSIMD4x4() : nil
        // Bit 0: sampled points emit inward (Sphere::Sample flips for ReverseOrientation
        // only). Bit 1: a ray that hits the sphere sees the inward normal (Sphere::Intersect
        // also flips under a transform that swaps handedness).
        let emitsInward: Float = {
            if area.shape is Disk {
                // `direction` is already the normal Disk::Sample returns; a hit sees it
                // flipped when the transform swaps handedness.
                return area.shape.objectToWorld.swapsHandedness ? 2 : 0
            }
            guard let sphere = area.shape as? Sphere else { return 0 }
            let sampled: Float = sphere.reverseOrientation ? 1 : 0
            let hit: Float = (sphere.reverseOrientation != sphere.transformSwapsHandedness) ? 2 : 0
            return sampled + hit
        }()

        return GPU_Light(
            color: area.Lemit.toSIMD3(),
            position: center,
            direction: normal,
            type: 6,
            worldToLight: sphereWorldToObject ?? matrix_identity_float4x4,
            coneAngles: simd_float2(areaValue, fallbackShapeType),
            texIndex: -1,
            envMapSizeIntegral: .zero,
            phi: 0,
            cosTheta_o: 0,
            cosTheta_e: 0,
            twoSided: area.twoSided,
            portalV0: simd_float3(gpuEmissionSpectrum(temperature: area.blackbodyTemperature, scale: area.blackbodyScale).temperature, gpuEmissionSpectrum(temperature: area.blackbodyTemperature, scale: area.blackbodyScale).scale, emitsInward),
            // y: the shape's constant alpha (0 = none), -1 for an alpha-0 "invisible"
            // emitter, which emits fully and is sampled without MIS.
            portalV1: simd_float3(hitRadius, area.shapeAlpha >= 1 ? 0 : (area.shapeAlpha > 0 ? area.shapeAlpha : -1), 0)
        )
    }

    func uploadLightBuffers(
        gpuLights: inout [GPU_Light],
        sceneRadius: Float,
        gpuEmissiveTriangles: [GPU_EmissiveTriangle]
    ) {
        if gpuLights.isEmpty {
            // Create dummy buffers to satisfy Metal function signatures.
            var dummyLight = GPU_Light(color: .zero, position: .zero, direction: .zero, type: 0)
            lightBuffer = context.device.makeBuffer(bytes: &dummyLight, length: MemoryLayout<GPU_Light>.stride, options: .storageModeShared)
            var unit: Float = 1.0
            lightPMFBuffer = context.device.makeBuffer(bytes: &unit, length: MemoryLayout<Float>.stride, options: .storageModeShared)
            lightCDFBuffer = context.device.makeBuffer(bytes: &unit, length: MemoryLayout<Float>.stride, options: .storageModeShared)
            gpuLightCount = 0
            return
        }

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
            var light = gpuLights[i]
            let avg = averageComponent(light.color)
            var power = avg

            switch light.type {
            case 0: // PointLight::Phi ~ 4*pi*I
                power = (4.0 * pi) * avg
                // PBRT PointLight::Bounds uses an arbitrary axis with a
                // full-sphere direction cone and pi/2 emission cutoff.
                light.cosTheta_o = -1.0
                light.cosTheta_e = 0.0
            case 1: // DistantLight::Phi ~ pi*R^2*L
                power = pi * radius2 * avg
                light.cosTheta_o = 1.0
                light.cosTheta_e = -1.0
            case 2: // InfiniteLight::Phi ~ 4*pi*pi*R^2*L with map integral scale when available
                let envIntegral: Float = light.environmentMapIndex == 0 ? 1 : max(1e-6, light.envMapSizeIntegral.z)
                power = 4.0 * pi * pi * radius2 * avg * envIntegral
                light.cosTheta_o = 1.0
                light.cosTheta_e = -1.0
            case 3: // SpotLight::Phi from cone falloff integral
                let cosTotalWidth = light.coneAngles.x
                let cosFalloffStart = light.coneAngles.y
                // PBRT-v4 SpotLight::Bounds uses a conservative point-light
                // power bound and a DirectionCone based on the falloff-start
                // cone, not the full cone-integrated Phi used by Phi().
                power = (4.0 * pi) * maxComponent(light.color)
                light.cosTheta_o = cosFalloffStart
                let totalAngle = acos(max(-1.0, min(1.0, cosTotalWidth)))
                let falloffAngle = acos(max(-1.0, min(1.0, cosFalloffStart)))
                var cosThetaE = cos(totalAngle - falloffAngle)
                if cosThetaE == 1.0 && cosTotalWidth != cosFalloffStart {
                    cosThetaE = 0.999
                }
                light.cosTheta_e = cosThetaE
            case 4: // Goniometric light (point-like base)
                power = (4.0 * pi) * avg
                light.cosTheta_o = -1.0
                light.cosTheta_e = 0.0
            case 5: // Projection light (cone-like approximation)
                let t = max(0.0, light.coneAngles.x)
                let aspect = light.coneAngles.y > 0 ? light.coneAngles.y : 1
                let hx = aspect > 1 ? t * aspect : t
                let hy = aspect > 1 ? t : t / aspect
                let cosTheta = 1.0 / sqrt(max(1e-6, 1.0 + hx * hx + hy * hy))
                // PBRT-v4 ProjectionLight::Bounds: a cone about the projection axis
                // (cosTheta_o = 1) cut off at the corner of the screen window, with
                // phi = scale * mean(max channel). The image mean is not known here,
                // so the brightest texel (1) stands in for it.
                power = maxComponent(light.color)
                light.cosTheta_o = 1.0
                light.cosTheta_e = cosTheta
            case 6: // DiffuseAreaLight::Phi ~ pi * (twoSided ? 2 : 1) * area * Le
                let area = max(1e-6, light.coneAngles.x)
                let sideFactor: Float = light.twoSided ? 2.0 : 1.0
                power = sideFactor * pi * area * avg
                // Mesh lights already carry their normal cone. Sphere normals
                // cover every direction, while a disk has a single normal.
                if light.texIndex < 0 {
                    light.cosTheta_o = light.coneAngles.y == 1 ? -1 : 1
                }
                light.cosTheta_e = 0.0
            default:
                power = avg
                light.cosTheta_o = 1.0
                light.cosTheta_e = -1.0
            }

            light.phi = power
            weights[i] = max(1e-6, power)
            gpuLights[i] = light
        }

        let lightBytes = gpuLights.count * MemoryLayout<GPU_Light>.stride
        let imageStride = MemoryLayout<GPU_EnvironmentImage>.stride
        let bufferBytes = lightBytes + environmentImageRecords.count * imageStride
        if environmentImageRecords.isEmpty {
            lightBuffer = context.device.makeBuffer(bytes: gpuLights, length: lightBytes, options: .storageModeShared)
        } else {
            // Light records and image records are both aligned to 16 bytes.
            // Keeping resource handles out of GPU_Light matters in the ray loops
            // that copy and process lights without ever sampling an image.
            guard bufferBytes <= context.device.maxBufferLength,
                  let buffer = context.device.makeBuffer(length: bufferBytes, options: .storageModeShared) else {
                lightBuffer = nil
                return
            }
            let imageBase = UInt32(lightBytes / imageStride)
            for i in gpuLights.indices where gpuLights[i].environmentMapIndex >= 2 {
                gpuLights[i].environmentMapIndex += imageBase - 2
            }
            gpuLights.withUnsafeBytes { bytes in
                buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
            environmentImageRecords.withUnsafeBytes { bytes in
                (buffer.contents() + lightBytes).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
            lightBuffer = buffer
            environmentImageRecords.removeAll()
        }
        MemoryTracker.shared.track("MTLBuffer.lights", bytes: bufferBytes)

        let rawLightPower = weights
        let sumW: Float = weights.reduce(0, +)
        if sumW <= 0 {
            weights = [Float](repeating: 1.0 / Float(weights.count), count: weights.count)
        } else {
            for i in weights.indices {
                weights[i] /= sumW
            }
        }

        var cdf = [Float](repeating: 0, count: weights.count)
        var accum: Float = 0
        for i in weights.indices {
            accum += weights[i]
            cdf[i] = accum
        }
        if !cdf.isEmpty {
            cdf[cdf.count - 1] = 1.0
        }

        lightPMFBuffer = context.device.makeBuffer(bytes: weights, length: weights.count * MemoryLayout<Float>.stride, options: .storageModeShared)
        lightCDFBuffer = context.device.makeBuffer(bytes: cdf, length: cdf.count * MemoryLayout<Float>.stride, options: .storageModeShared)
        gpuLightCount = UInt32(gpuLights.count)

        uploadLightBVH(gpuLights: gpuLights, rawLightPower: rawLightPower, sceneRadius: sceneRadius, gpuEmissiveTriangles: gpuEmissiveTriangles)
    }

    private func uploadLightBVH(
        gpuLights: [GPU_Light],
        rawLightPower: [Float],
        sceneRadius: Float,
        gpuEmissiveTriangles: [GPU_EmissiveTriangle]
    ) {
        var primitives = [LightPrimitive]()
        for (idx, light) in gpuLights.enumerated() {
            let minB: simd_float3
            let maxB: simd_float3
            let position = light.position

            if light.type == 6 {
                let radius = max(0.01, sqrt(light.coneAngles.x / .pi))
                minB = position - simd_float3(radius, radius, radius)
                maxB = position + simd_float3(radius, radius, radius)
            } else if light.type == 2 {
                minB = simd_float3(-sceneRadius, -sceneRadius, -sceneRadius)
                maxB = simd_float3(sceneRadius, sceneRadius, sceneRadius)
            } else {
                minB = position
                maxB = position
            }

            let bounds = LightBounds(min: minB, max: maxB)
            let coneAxis = light.type == 1 ? -light.direction : (light.type == 6 ? light.envMapSizeIntegral : light.direction)
            let cone = DirectionCone(
                axis: normalize(coneAxis),
                cosTheta: light.cosTheta_o,
                cosThetaW: light.cosTheta_e
            )

            primitives.append(LightPrimitive(index: idx, bounds: bounds, cone: cone, flux: rawLightPower[idx], centroid: position))
        }

        for (idx, tri) in gpuEmissiveTriangles.enumerated() {
            let globalIdx = gpuLights.count + idx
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
        if flatNodes.isEmpty {
            return
        }

        let bvhNodeSize = flatNodes.count * MemoryLayout<GPU_LightBVHNode>.stride
        let bvhMapSize = lightToNodeMap.count * MemoryLayout<UInt32>.stride
        lightBVHNodeBuffer = context.device.makeBuffer(bytes: flatNodes, length: bvhNodeSize, options: .storageModeShared)
        lightToBVHIndexBuffer = context.device.makeBuffer(bytes: lightToNodeMap, length: bvhMapSize, options: .storageModeShared)
        MemoryTracker.shared.track("MTLBuffer.lightBVH", bytes: bvhNodeSize + bvhMapSize)
        diagnostics.log(.debug, "[WavefrontIntegrator] Built Stochastic LightBVH with \(flatNodes.count) nodes tracking \(primitives.count) total emitters.")
    }
}
