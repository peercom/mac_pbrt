import Metal
import Foundation
import simd

struct WavefrontMediumResources {
    var mediumNameToSlot: [String: Int32]
    var gpuMedia: [GPU_Medium]
    var densityTextures: [MTLTexture]
    var dummyDensityTexture: MTLTexture
    var allMajorantData: [Float]
    var initialCameraMediumIndex: Int32
}

extension WavefrontIntegrator {
    /// InnerProduct(CIE_Y, D65): SpectrumToPhotometric of an RGB illuminant
    /// spectrum, which is how the GPU reconstructs medium "Le" values.
    static let mediumLePhotometricD65: Float = 10567.084

    /// Convert into a reusable slab so staging never scales with volume depth.
    static func uploadVolumeSlabs<Element>(to texture: MTLTexture, count: Int,
                                           elementAt: (Int) -> Element) -> Bool {
        let planeCount = texture.width * texture.height
        guard planeCount > 0, texture.depth > 0,
              count == planeCount * texture.depth else { return false }
        let stride = MemoryLayout<Element>.stride
        let slabDepth = min(texture.depth, max(1, (4 * 1024 * 1024) / (planeCount * stride)))
        var staging = [Element](repeating: elementAt(0), count: planeCount * slabDepth)
        for z in Swift.stride(from: 0, to: texture.depth, by: slabDepth) {
            let depth = min(slabDepth, texture.depth - z)
            for i in 0..<(planeCount * depth) {
                staging[i] = elementAt(z * planeCount + i)
            }
            staging.withUnsafeBytes { bytes in
                texture.replace(region: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: z),
                                                  size: MTLSize(width: texture.width, height: texture.height, depth: depth)),
                                mipmapLevel: 0, slice: 0, withBytes: bytes.baseAddress!,
                                bytesPerRow: texture.width * stride, bytesPerImage: planeCount * stride)
            }
        }
        return true
    }

    func buildMediumResources(scene: PBRTScene) -> WavefrontMediumResources? {
        let sortedMediaNames = scene.namedMedia.keys.sorted()
        let required = scene.namedMedia.values.reduce(0) { count, medium in
            if let grid = medium as? GridMedium {
                let separateTemperature = !grid.temperatureUsesDensityGrid && !grid.temperatureGrid.isEmpty && grid.temperatureMapping != nil
                return count + 1 + (grid.leScaleGrid.count > 1 ? 1 : 0) + (separateTemperature ? 1 : 0)
            }
            if let rgb = medium as? RGBGridMedium {
                return count + 2 + (!rgb.leGrid.isEmpty && rgb.leScale > 0 ? 1 : 0)
            }
            return count
        }
        guard required <= 8 else {
            recordRenderSetupFailure(.mediumTextureCapacity(required: required))
            return nil
        }
        var mediumNameToSlot: [String: Int32] = [:]
        var gpuMedia: [GPU_Medium] = []
        var densityTextures: [MTLTexture] = []
        var allMajorantData: [Float] = []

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
                // PBRT v4 HomogeneousMedium::Create: LeScale /= SpectrumToPhotometric(Le).
                m.leScale = hm.leScale / Self.mediumLePhotometricD65
                m.pad3 = packMediumSpectralData(sigmaA: hm.sigma_a, sigmaS: hm.sigma_s)
                m.maxDensity = 0
                m.scale = 1.0
                m.worldToMedium = matrix_identity_float4x4
                gpuMedia.append(m)
            } else if let gm = medium as? GridMedium {
                let scalarTexDesc = MTLTextureDescriptor()
                scalarTexDesc.textureType = .type3D
                scalarTexDesc.pixelFormat = .r32Float
                scalarTexDesc.width = gm.nx
                scalarTexDesc.height = gm.ny
                scalarTexDesc.depth = gm.nz
                scalarTexDesc.usage = [.shaderRead]
                scalarTexDesc.storageMode = .shared

                let packsTemperatureWithDensity = !gm.temperatureGrid.isEmpty && gm.temperatureMapping == nil
                let densityTexDesc = MTLTextureDescriptor()
                densityTexDesc.textureType = .type3D
                densityTexDesc.pixelFormat = packsTemperatureWithDensity ? .rg32Float : .r32Float
                densityTexDesc.width = gm.nx
                densityTexDesc.height = gm.ny
                densityTexDesc.depth = gm.nz
                densityTexDesc.usage = [.shaderRead]
                densityTexDesc.storageMode = .shared

                guard let tex = context.device.makeTexture(descriptor: densityTexDesc) else {
                    diagnostics.log("Failed to create 3D density texture for medium '\(name)'")
                    return nil
                }
                let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0),
                                       size: MTLSize(width: gm.nx, height: gm.ny, depth: gm.nz))
                let uploadedDensity: Bool
                if packsTemperatureWithDensity {
                    uploadedDensity = gm.temperatureGrid.count == gm.densityGrid.count
                        && Self.uploadVolumeSlabs(to: tex, count: gm.densityGrid.count) { i in
                        simd_float2(gm.densityGrid[i], gm.temperatureGrid[i])
                    }
                } else {
                    uploadedDensity = gm.densityGrid.withUnsafeBufferPointer { ptr -> Bool in
                        guard let baseAddress = ptr.baseAddress else { return false }
                        tex.replace(region: region, mipmapLevel: 0, slice: 0,
                                    withBytes: baseAddress,
                                    bytesPerRow: gm.nx * MemoryLayout<Float>.stride,
                                    bytesPerImage: gm.nx * gm.ny * MemoryLayout<Float>.stride)
                        return true
                    }
                }
                guard uploadedDensity else {
                    diagnostics.log("Failed to upload empty density grid for medium '\(name)'")
                    return nil
                }
                let texIndex = Int32(densityTextures.count)
                densityTextures.append(tex)
                let densityTextureComponents = packsTemperatureWithDensity ? 2 : 1
                MemoryTracker.shared.track("MTLTexture.density3D", bytes: gm.nx * gm.ny * gm.nz * densityTextureComponents * MemoryLayout<Float>.stride)

                var leTexIndex: Int32 = -1
                func makeGridFloatTexture(_ values: [Float], label: String, dimensions: SIMD3<Int32>? = nil) -> MTLTexture? {
                    scalarTexDesc.width = dimensions.map { Int($0.x) } ?? gm.nx
                    scalarTexDesc.height = dimensions.map { Int($0.y) } ?? gm.ny
                    scalarTexDesc.depth = dimensions.map { Int($0.z) } ?? gm.nz
                    let width = scalarTexDesc.width, height = scalarTexDesc.height, depth = scalarTexDesc.depth
                    guard width > 0, height > 0, depth > 0, values.count / width / height == depth,
                          values.count == width * height * depth else { return nil }
                    let uploadRegion = MTLRegionMake3D(0, 0, 0, width, height, depth)
                    guard let leTex = context.device.makeTexture(descriptor: scalarTexDesc) else {
                        diagnostics.log("Failed to create 3D \(label) texture for medium '\(name)'")
                        return nil
                    }
                    let uploaded = values.withUnsafeBufferPointer { ptr -> Bool in
                        guard let baseAddress = ptr.baseAddress else { return false }
                        leTex.replace(region: uploadRegion, mipmapLevel: 0, slice: 0,
                                      withBytes: baseAddress,
                                      bytesPerRow: width * MemoryLayout<Float>.stride,
                                      bytesPerImage: width * height * MemoryLayout<Float>.stride)
                        return true
                    }
                    guard uploaded else {
                        diagnostics.log("Failed to upload empty 3D \(label) grid for medium '\(name)'")
                        return nil
                    }
                    MemoryTracker.shared.track("MTLTexture.grid.\(label)3D", bytes: values.count * MemoryLayout<Float>.stride)
                    return leTex
                }
                var singleVoxelLeScale: Float = 1
                if gm.leScaleGrid.count == 1 {
                    // A 1x1x1 Lescale grid (pbrt's default for uniformgrid) is
                    // evaluated analytically in the shader.
                    leTexIndex = -2
                    singleVoxelLeScale = max(0, gm.leScaleGrid[0])
                } else if !gm.leScaleGrid.isEmpty {
                    guard let leTex = makeGridFloatTexture(gm.leScaleGrid, label: "LeScale") else {
                        return nil
                    }
                    leTexIndex = Int32(densityTextures.count)
                    densityTextures.append(leTex)
                }
                var temperatureTexIndex: Int32 = -1
                var temperatureTexChannel: Float = 0
                if gm.temperatureUsesDensityGrid {
                    temperatureTexIndex = texIndex
                } else if packsTemperatureWithDensity {
                    temperatureTexIndex = texIndex
                    temperatureTexChannel = 1
                } else if !gm.temperatureGrid.isEmpty {
                    guard let tempTex = makeGridFloatTexture(gm.temperatureGrid, label: "temperature", dimensions: gm.temperatureMapping?.dimensions) else {
                        return nil
                    }
                    temperatureTexIndex = Int32(densityTextures.count)
                    densityTextures.append(tempTex)
                }

                var m = GPU_Medium()
                m.sigma_a = gm.sigma_a.toSIMD3()
                m.sigma_s = gm.sigma_s.toSIMD3()
                m.pad3 = packMediumSpectralData(sigmaA: gm.sigma_a, sigmaS: gm.sigma_s)
                m.le = gm.le.toSIMD3()
                // PBRT v4 GridMedium::Create: an "Le" spectrum is normalized by its
                // photometric value; blackbody emission from a temperature grid is not.
                m.leScale = (temperatureTexIndex >= 0 ? gm.leScale : gm.leScale / Self.mediumLePhotometricD65) * singleVoxelLeScale
                m.leTexIndex = leTexIndex
                m.temperatureTexIndex = temperatureTexIndex
                m.temperatureScale = gm.temperatureScale
                m.temperatureOffset = gm.temperatureOffset
                m.temperatureTexChannel = gm.temperatureMapping == nil ? temperatureTexChannel : 2
                if let mapping = gm.temperatureMapping { m.mediumToTemperature = mapping.mediumToTexture }
                m.g = gm.g
                m.type = 1
                m.densityTexIndex = texIndex
                m.maxDensity = gm.maxDensity
                m.scale = gm.scale
                m.worldToMedium = gm.worldToMedium
                m.textureCoordOffset = gm.textureCoordOffset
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
                    let uploaded = Self.uploadVolumeSlabs(to: tex, count: values.count) { i in
                        let v = values[i].toSIMD3()
                        return simd_float4(v.x, v.y, v.z, 0)
                    }
                    guard uploaded else {
                        diagnostics.log("Failed to upload empty 3D \(label) texture for rgbgrid medium '\(name)'")
                        return nil
                    }
                    MemoryTracker.shared.track("MTLTexture.rgbgrid.\(label)", bytes: values.count * MemoryLayout<simd_float4>.stride)
                    return tex
                }

                guard let sigmaATex = makeRGBGridTexture(rgm.sigmaAGrid, label: "sigmaA"),
                      let sigmaSTex = makeRGBGridTexture(rgm.sigmaSGrid, label: "sigmaS") else {
                    return nil
                }
                let sigmaATexIndex = Int32(densityTextures.count)
                densityTextures.append(sigmaATex)
                let sigmaSTexIndex = Int32(densityTextures.count)
                densityTextures.append(sigmaSTex)
                var leTexIndex: Int32 = -1
                if !rgm.leGrid.isEmpty, rgm.leScale > 0 {
                    guard let leTex = makeRGBGridTexture(rgm.leGrid, label: "Le") else { return nil }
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
                // pbrt-v4 RGBGridMedium uses Lescale as given and evaluates each voxel as
                // an RGBIlluminantSpectrum over the colour space's illuminant, which is
                // normalised to luminance 1. The GPU multiplies by the unnormalised D65
                // table instead, so take that table's luminance back out here.
                m.leScale = rgm.leScale * (106.856895 / Self.mediumLePhotometricD65)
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

        let dummyTexDesc = MTLTextureDescriptor()
        dummyTexDesc.textureType = .type3D
        dummyTexDesc.pixelFormat = .r32Float
        dummyTexDesc.width = 1
        dummyTexDesc.height = 1
        dummyTexDesc.depth = 1
        dummyTexDesc.usage = [.shaderRead]
        dummyTexDesc.storageMode = .shared
        guard let dummyDensityTexture = context.device.makeTexture(descriptor: dummyTexDesc) else {
            diagnostics.log("[RENDER GUARD] Failed to create dummy 3D density texture.")
            return nil
        }
        var zero: Float = 0
        dummyDensityTexture.replace(region: MTLRegion(origin: MTLOrigin(), size: MTLSize(width: 1, height: 1, depth: 1)),
                                    mipmapLevel: 0, slice: 0, withBytes: &zero,
                                    bytesPerRow: MemoryLayout<Float>.stride,
                                    bytesPerImage: MemoryLayout<Float>.stride)

        let initialCameraMediumIndex = camera.mediumName.isEmpty
            ? Int32(-1)
            : (mediumNameToSlot[camera.mediumName] ?? -1)

        return WavefrontMediumResources(
            mediumNameToSlot: mediumNameToSlot,
            gpuMedia: gpuMedia,
            densityTextures: densityTextures,
            dummyDensityTexture: dummyDensityTexture,
            allMajorantData: allMajorantData,
            initialCameraMediumIndex: initialCameraMediumIndex
        )
    }

    func packMediumSpectralData(sigmaA: Spectrumf, sigmaS: Spectrumf) -> simd_float2 {
        // A tabulated spectrum on either coefficient keeps its shape; the other one, if it
        // was given as rgb, is the same RGBUnboundedSpectrum the shaders would build.
        guard sigmaA.spectralPairs != nil || sigmaS.spectralPairs != nil else {
            return .zero
        }

        func sampler(_ spectrum: Spectrumf) -> (Float) -> Float {
            if let raw = spectrum.spectralPairs, raw.count >= 2 {
                var pairs: [(w: Float, v: Float)] = []
                pairs.reserveCapacity(raw.count / 2)
                for i in 0..<(raw.count / 2) {
                    pairs.append((w: raw[i * 2], v: raw[i * 2 + 1]))
                }
                pairs.sort { $0.w < $1.w }
                return { wavelength in
                    guard let first = pairs.first, let last = pairs.last else { return 0 }
                    if wavelength < first.w || wavelength > last.w { return 0 }
                    if wavelength == first.w { return first.v }
                    if wavelength == last.w { return last.v }
                    return Spectrumf.interpolatePairs(pairs, wavelength: wavelength)
                }
            }
            // pbrt-v4 RGBUnboundedSpectrum: scale = 2 max(r, g, b), sigmoid of rgb / scale.
            let rgb = simd_float3(max(0, spectrum.values[0]), max(0, spectrum.values[1]), max(0, spectrum.values[2]))
            let scale = 2 * max(rgb.x, max(rgb.y, rgb.z))
            guard scale > 0 else { return { _ in 0 } }
            let polynomial = RGBToSpectrumTable.shared(rgb / scale)
            return { wavelength in scale * polynomial.evaluate(lambda: wavelength) }
        }
        let sampleSigmaA = sampler(sigmaA)
        let sampleSigmaS = sampler(sigmaS)

        let offset = Int32(spectralConductorData.count)
        let lambdaMin = 360
        let lambdaMax = 830
        let denseCount = lambdaMax - lambdaMin + 1
        for lambdaNm in lambdaMin...lambdaMax {
            let lambda = Float(lambdaNm)
            let sigmaAValue = sampleSigmaA(lambda)
            let sigmaSValue = sampleSigmaS(lambda)
            spectralConductorData.append(lambda)
            spectralConductorData.append(sigmaAValue)
            spectralConductorData.append(sigmaSValue)
        }
        return simd_float2(
            Float(bitPattern: UInt32(bitPattern: offset)),
            Float(bitPattern: UInt32(bitPattern: Int32(denseCount)))
        )
    }
}
