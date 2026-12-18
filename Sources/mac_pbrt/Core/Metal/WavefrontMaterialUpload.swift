import Metal
import MetalKit
import Foundation
import simd

extension WavefrontIntegrator {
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
        if let constantAlpha = mat.alphaTexture as? ConstantTexture<Float>, constantAlpha.value < 1 {
            constantAlphaByGPUMaterial[matIdx] = max(0, constantAlpha.value)
        } else if let alphaTexture = mat.alphaTexture, !(alphaTexture is ConstantTexture<Float>),
                  simd_length(emission) > 0 {
            alphaTextureByGPUMaterial[matIdx] = alphaTexture
        }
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
        // Texture programs (per-hit texture trees); 0 = none.
        var albedoProgram: Int32 = 0
        var alphaProgram: Int32 = 0
        var displacementProgram: Int32 = 0
        var textureProgramSlot: Int32 = -1

        let loadDetailTextures = !prioritizeBaseTextures

        if loadDetailTextures, let dispTex = mat.displacement {
            let bumpTexInfo = loadGPUFloatTextureWithInfo(tex: dispTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            bumpTexIndex = bumpTexInfo.index
            bumpTexTransform = gpuTextureTransform(bumpTexInfo)
            bumpWrapMode = bumpTexInfo.wrapMode
            // Displacement is evaluated per hit, at the shifted points bump mapping needs
            // and under the pixel's footprint (pbrt-v4 BumpMap); images included, which
            // the program reads with exact bilinear weights and any mapping.
            if !(dispTex is ConstantTexture<Float>),
               let program = compileTextureProgram(dispTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader) {
                displacementProgram = program.ref
                textureProgramSlot = program.slot
            }
            // Extract scale from ScaleTexture<Float> wrapper (e.g. floor-bump scale=-0.05)
            if let scaleTex = dispTex as? ScaleTexture<Float>,
               let scaledImage = scaleTex.tex as? ImageTexture<Float>,
               !scaledImage.mipmap.disableImageTextures {
                let scaleVal = evaluateFloatOrDefault(scaleTex.scale, si: dummySI, defaultValue: 1.0)
                bumpScale = scaleVal
                diagnostics.log(.debug, "[GPU] Bump scale from ScaleTexture: \(bumpScale)")
            }
        }
        if let alphaTex = mat.alphaTexture {
            let alphaTexInfo = loadGPUFloatTextureWithInfo(tex: alphaTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            alphaTexIdx = alphaTexInfo.index
            alphaTexTransform = gpuTextureTransform(alphaTexInfo)
            alphaWrapMode = alphaTexInfo.wrapMode
            // Anything but an image or a constant (3D procedurals above all) is evaluated
            // at the hit point; the texture baked over uv stays as the fallback.
            if !isPlainGPUTexture(alphaTex) || imageUsesNonUVMapping(alphaTex),
               let program = compileTextureProgram(alphaTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader) {
                alphaProgram = program.ref
                textureProgramSlot = program.slot
            }
        }
        if loadDetailTextures, let normalTex = MaterialNormalMapStore.texture(for: mat) {
            let normalTexInfo = loadGPUTextureWithInfo(tex: normalTex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            normalTexIndex = normalTexInfo.index
            normalTexTransform = gpuTextureTransform(normalTexInfo)
            normalWrapMode = normalTexInfo.wrapMode
            diagnostics.log(.debug, "[GPU] Normal map texture index: \(normalTexIndex)")
        }
        if normalTexIndex >= 0 {
            // pbrt-v4 materials: `if (normalMap) NormalMap(...) else BumpMap(...)`.
            // A normal map replaces the displacement; the two are never combined.
            bumpTexIndex = -1
            displacementProgram = 0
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
            // pbrt-v4: emission belongs to the shape, whatever its material. The mix slot
            // itself carries it; the sub-materials stay non-emissive.
            gpuMaterials[Int(matIdx)] = GPU_Material(albedo: .zero, type: 9,
                albedoTexIndex: subIdx1,
                roughness: simd_float2(amount, 0),
                emission: emission,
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
            // pbrt-v4 evaluates the amount texture at the hit: procedurals, 3D textures
            // and non-uv mappings go through a texture program (target 14).
            var mixProgramSlot = textureProgramSlot
            var amountEntry: Int32 = 0
            if !(mix.amount is ConstantTexture<Float>),
               !isPlainGPUTexture(mix.amount) || imageUsesNonUVMapping(mix.amount),
               let program = compileTextureProgram(mix.amount, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader) {
                amountEntry = (14 << 16) | (program.ref & 0xFFFF)
                mixProgramSlot = program.slot
            }
            if (amountEntry != 0 || alphaProgram != 0), mixProgramSlot >= 0 {
                gpuMaterials[Int(matIdx)].paramPrograms0 = simd_int4(amountEntry, 0, 0, 0)
                gpuMaterials[Int(matIdx)].textureProgramInfo = ((alphaProgram & 0xFFFF) << 16) | (mixProgramSlot << 8)
            }
            return matIdx
        }

        var appendedMaterial = false
        // Diffuse transmission (type 11): rgb factor on the transmittance image's texels.
        var transmittanceTexelScale = simd_float3(1, 1, 1)
        if let matte = mat as? MatteMaterial {
            type = 0
            if let constant = matte.kd as? ConstantTexture<Spectrumf> {
                // Match the nonnegative RGB formerly written to the procedural texture.
                albedoColor = simd_max(.zero, constant.value.toSIMD3())
            } else {
                albedoColor = clampAlbedo(evaluateOrDefault(matte.kd, si: dummySI))
                let texInfo = loadGPUTextureWithInfo(tex: matte.kd, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
                albedoTexIndex = texInfo.index; albedoProgram = texInfo.program; if texInfo.program != 0 { textureProgramSlot = texInfo.programSlot }; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
            }
        } else if let plastic = mat as? PlasticMaterial {
            type = 4
            albedoColor = evaluateOrDefault(plastic.kd, si: dummySI)
            let texInfo = loadGPUTextureWithInfo(tex: plastic.kd, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = texInfo.index; albedoProgram = texInfo.program; if texInfo.program != 0 { textureProgramSlot = texInfo.programSlot }; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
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
            albedoTexIndex = texInfo.index; albedoProgram = texInfo.program; if texInfo.program != 0 { textureProgramSlot = texInfo.programSlot }; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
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
            if let etaSpectrum = coatedDiffuse.etaSpectrum {
                eta = evaluateOrDefault(etaSpectrum, si: dummySI)
            }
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
            diagnostics.log(.debug, "[GPU] CoatedDiffuse mat[\(gpuMaterials.count-1)]: albedo=\(albedoColor), roughness=\(roughness), eta=\(eta), coatAlbedo=\(coatAlb), thickness=\(coatThickness), g=\(coatG), maxDepth=\(coatMaxDepth), nSamples=\(coatSamples), texIdx=\(albedoTexIndex)")
        } else if let cc = mat as? CoatedConductorMaterial {
            type = 8
            albedoColor = evaluateOrDefault(cc.conductorEta, si: dummySI)
            albedoTexIndex = -1
            k = evaluateOrDefault(cc.conductorK, si: dummySI)
            // A textured `reflectance` is sampled at the hit; conductorParams.z flags it for the
            // shader, which then derives the conductor's eta and k from the sample.
            var conductorReflectanceFlag: Float = 0
            if let fromReflectance = cc.conductorK as? ConductorKFromReflectanceTexture,
               !(fromReflectance.reflectance is ConstantTexture<Spectrumf>) {
                let texInfo = loadGPUTextureWithInfo(tex: fromReflectance.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
                albedoTexIndex = texInfo.index; albedoProgram = texInfo.program; if texInfo.program != 0 { textureProgramSlot = texInfo.programSlot }; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
                conductorReflectanceFlag = 1
            } else if cc.conductorK is ConductorKFromReflectanceTexture {
                // A constant `reflectance`: the shader recovers it from k and derives k per
                // wavelength from the reflectance spectrum, as pbrt-v4 does.
                conductorReflectanceFlag = 2
            }
            var iur = evaluateFloatOrDefault(cc.interfaceURoughness, si: dummySI, defaultValue: 0.1)
            var ivr = evaluateFloatOrDefault(cc.interfaceVRoughness, si: dummySI, defaultValue: 0.1)
            if cc.remapRoughness {
                iur = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: iur)
                ivr = TrowbridgeReitzDistribution.roughnessToAlpha(roughness: ivr)
            }
            roughness = simd_float2(iur, ivr)
            var iEta = evaluateFloatOrDefault(cc.interfaceEta, si: dummySI, defaultValue: 1.5)
            eta = simd_float3(iEta, iEta, iEta)
            if let etaSpectrum = cc.interfaceEtaSpectrum {
                eta = evaluateOrDefault(etaSpectrum, si: dummySI)
                iEta = eta.x  // the shader divides the conductor's eta and k by mat.eta.x
            }
            // PBRT v4 CoatedConductorMaterial: the conductor sits under the
            // coating, so its eta and k are relative to the interface IOR.
            let conductorRelativeIOR = iEta == 0 ? Float(1) : iEta
            albedoColor /= conductorRelativeIOR
            k /= conductorRelativeIOR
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
                    emission: emission,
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
            gpuMaterials[gpuMaterials.count - 1].conductorParams = simd_float4(cur, cvr, conductorReflectanceFlag, 0)
            appendedMaterial = true
        } else if let mirror = mat as? MirrorMaterial {
            type = 1
            albedoColor = evaluateOrDefault(mirror.kr, si: dummySI)
        } else if let glass = mat as? GlassMaterial {
            type = 2
            albedoColor = evaluateOrDefault(glass.kt, si: dummySI)
            let glassTexInfo = loadGPUTextureWithInfo(tex: glass.kt, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = glassTexInfo.index; albedoProgram = glassTexInfo.program; if glassTexInfo.program != 0 { textureProgramSlot = glassTexInfo.programSlot }; texUScale = glassTexInfo.uScale; texVScale = glassTexInfo.vScale; texUOffset = glassTexInfo.uOffset; texVOffset = glassTexInfo.vOffset; texScaleRGB = glassTexInfo.rgbScale; albedoWrapMode = glassTexInfo.wrapMode; texMappingType = glassTexInfo.mappingType; textureFromRender = glassTexInfo.textureFromRender; planarS = glassTexInfo.planarS; planarT = glassTexInfo.planarT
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
            if let etaSpectrum = thin.etaSpectrum {
                eta = evaluateOrDefault(etaSpectrum, si: dummySI)
            }
            albedoColor = simd_float3(1.0, 1.0, 1.0)
        } else if let metal = mat as? MetalMaterial {
            type = 3
            eta = evaluateOrDefault(metal.eta, si: dummySI)
            k = evaluateOrDefault(metal.k, si: dummySI)
            if let fromReflectance = metal.k as? ConductorKFromReflectanceTexture,
               !(fromReflectance.reflectance is ConstantTexture<Spectrumf>) {
                let texInfo = loadGPUTextureWithInfo(tex: fromReflectance.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
                albedoTexIndex = texInfo.index; albedoProgram = texInfo.program; if texInfo.program != 0 { textureProgramSlot = texInfo.programSlot }; texUScale = texInfo.uScale; texVScale = texInfo.vScale; texUOffset = texInfo.uOffset; texVOffset = texInfo.vOffset; texScaleRGB = texInfo.rgbScale; albedoWrapMode = texInfo.wrapMode; texMappingType = texInfo.mappingType; textureFromRender = texInfo.textureFromRender; planarS = texInfo.planarS; planarT = texInfo.planarT
            }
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
            // pbrt-v4 ConductorMaterial with `reflectance`: k is derived from the reflectance
            // at each wavelength. A count of -2 tells the shader to do that from the RGB
            // reflectance in `albedo` instead of upsampling an RGB k.
            if metal.k is ConductorKFromReflectanceTexture {
                spectralOffset = -1
                spectralCount = -2
            }
            // Store spectral data reference in sigmaA (unused for conductors)
            sigmaA = simd_float3(Float(bitPattern: UInt32(bitPattern: spectralOffset)),
                                 Float(bitPattern: UInt32(bitPattern: spectralCount)),
                                 0.0)
            diagnostics.log(.debug, "[GPU] Conductor mat[\(gpuMaterials.count)]: eta=\(eta), k=\(k), R0=\(albedoColor), roughness=\(roughness), spectral=\(spectralCount) samples")
        } else if let hair = mat as? HairMaterial {
            type = 6
            let sigA = hair.getSigmaA(si: dummySI)
            let bm = max(Float(0.01), min(Float(1.0), evaluateFloatOrDefault(hair.betaM, si: dummySI, defaultValue: 0.3)))
            let bn = max(Float(0.01), min(Float(1.0), evaluateFloatOrDefault(hair.betaN, si: dummySI, defaultValue: 0.3)))
            let a = evaluateFloatOrDefault(hair.alpha, si: dummySI, defaultValue: 2.0)
            let e = evaluateFloatOrDefault(hair.eta, si: dummySI, defaultValue: 1.55)
            gpuMaterials.append(GPU_Material(albedo: simd_float3(0,0,0), type: type, albedoTexIndex: -1, roughness: .zero, eta: .zero, k: .zero, emission: emission, sigmaA: sigA, betaM: bm, betaN: bn, hairEta: e, alpha: a, bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex, bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform, normalTexTransform: normalTexTransform, transmittanceTexTransform: transmittanceTexTransform, bumpWrapMode: bumpWrapMode, alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode))
            // The path tracer evaluates hair per wavelength: a hair coloured by reflectance
            // keeps that colour (conductorParams.x = 1), and the constant melanin
            // concentrations ride in k.xy for when the other one is textured.
            if hair.sigmaA == nil, let color = hair.color {
                gpuMaterials[gpuMaterials.count - 1].albedo = clampAlbedo(evaluateOrDefault(color, si: dummySI))
                gpuMaterials[gpuMaterials.count - 1].conductorParams.x = 1
            }
            gpuMaterials[gpuMaterials.count - 1].k = simd_float3(
                max(0, hair.eumelanin?.evaluate(si: dummySI) ?? 0),
                max(0, hair.pheomelanin?.evaluate(si: dummySI) ?? 0), 0)
            appendedMaterial = true
        } else if let sss = mat as? SubsurfaceMaterial {
            type = 10
            let reflColor = clampAlbedo(evaluateOrDefault(sss.reflectance, si: dummySI))
            let sssTexInfo = loadGPUTextureWithInfo(tex: sss.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = sssTexInfo.index; albedoProgram = sssTexInfo.program; if sssTexInfo.program != 0 { textureProgramSlot = sssTexInfo.programSlot }; texUScale = sssTexInfo.uScale; texVScale = sssTexInfo.vScale; texUOffset = sssTexInfo.uOffset; texVOffset = sssTexInfo.vOffset; texScaleRGB = sssTexInfo.rgbScale; albedoWrapMode = sssTexInfo.wrapMode; texMappingType = sssTexInfo.mappingType; textureFromRender = sssTexInfo.textureFromRender; planarS = sssTexInfo.planarS; planarT = sssTexInfo.planarT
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
            // pbrt-v4 DiffuseTransmissionMaterial: r = Clamp(scale * reflectance(lambda), 0, 1)
            // per wavelength, so "scale" stays separate (roughness.y) and the shader applies
            // it to the sampled spectra.
            albedoColor = clampAlbedo(evaluateOrDefault(dt.reflectance, si: dummySI))
            let dtTexInfo = loadGPUTextureWithInfo(tex: dt.reflectance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            albedoTexIndex = dtTexInfo.index; albedoProgram = dtTexInfo.program; if dtTexInfo.program != 0 { textureProgramSlot = dtTexInfo.programSlot }; texUScale = dtTexInfo.uScale; texVScale = dtTexInfo.vScale; texUOffset = dtTexInfo.uOffset; texVOffset = dtTexInfo.vOffset; texScaleRGB = dtTexInfo.rgbScale; albedoWrapMode = dtTexInfo.wrapMode; texMappingType = dtTexInfo.mappingType; textureFromRender = dtTexInfo.textureFromRender; planarS = dtTexInfo.planarS; planarT = dtTexInfo.planarT
            k = clampAlbedo(evaluateOrDefault(dt.transmittance, si: dummySI))
            let transTexInfo = loadGPUTextureWithInfo(tex: dt.transmittance, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            roughness = simd_float2(Float(bitPattern: UInt32(bitPattern: transTexInfo.index)), scaleVal)
            // The image's own "scale" (a ScaleTexture around it) multiplies each texel.
            transmittanceTexelScale = transTexInfo.rgbScale
            transmittanceTexTransform = gpuTextureTransform(transTexInfo)
            transmittanceWrapMode = transTexInfo.wrapMode
        } else if let measured = mat as? MeasuredMaterial {
            type = 12
            // albedoTexIndex repurposed as index into GPU_MeasuredBRDF array
            let brdfIdx = registerMeasuredBRDF(measured)
            albedoTexIndex = Int32(brdfIdx)
            albedoColor = simd_float3(0.5, 0.5, 0.5) // placeholder
        } else {
            gpuMaterials.append(GPU_Material(albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex, roughness: roughness, eta: eta, k: k, emission: emission, sigmaA: sigmaA, bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex, texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset, bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform, normalTexTransform: normalTexTransform, transmittanceTexTransform: transmittanceTexTransform, texMappingType: texMappingType, textureFromRender: textureFromRender, planarS: planarS, planarT: planarT, texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z, albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode, alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode, transmittanceWrapMode: transmittanceWrapMode))
            appendedMaterial = true
        }

        if !appendedMaterial {
            defer {
                if type == 11 {
                    gpuMaterials[gpuMaterials.count - 1].conductorParams = simd_float4(transmittanceTexelScale, 0)
                }
            }
            gpuMaterials.append(GPU_Material(albedo: albedoColor, type: type, albedoTexIndex: albedoTexIndex, roughness: roughness, eta: eta, k: k, emission: emission, sigmaA: sigmaA, bumpTexIndex: bumpTexIndex, bumpScale: bumpScale, alphaTexIndex: alphaTexIdx, normalTexIndex: normalTexIndex, texUScale: texUScale, texVScale: texVScale, texUOffset: texUOffset, texVOffset: texVOffset, bumpTexTransform: bumpTexTransform, alphaTexTransform: alphaTexTransform, normalTexTransform: normalTexTransform, transmittanceTexTransform: transmittanceTexTransform, texMappingType: texMappingType, textureFromRender: textureFromRender, planarS: planarS, planarT: planarT, texScaleR: texScaleRGB.x, texScaleG: texScaleRGB.y, texScaleB: texScaleRGB.z, albedoWrapMode: albedoWrapMode, bumpWrapMode: bumpWrapMode, alphaWrapMode: alphaWrapMode, normalWrapMode: normalWrapMode, transmittanceWrapMode: transmittanceWrapMode))
        }
        // Texture programs: per-hit albedo, displacement and roughness.
        do {
            var roughnessU: Texture<Float>?
            var roughnessV: Texture<Float>?
            var conductorRoughnessU: Texture<Float>?
            var conductorRoughnessV: Texture<Float>?
            var remapRoughness = false
            if let plastic = mat as? PlasticMaterial {
                roughnessU = plastic.roughness; roughnessV = plastic.roughness
                remapRoughness = plastic.remapRoughness
            } else if let coated = mat as? CoatedDiffuseMaterial {
                roughnessU = coated.uRoughness; roughnessV = coated.vRoughness
                remapRoughness = coated.remapRoughness
            } else if let coated = mat as? CoatedConductorMaterial {
                roughnessU = coated.interfaceURoughness; roughnessV = coated.interfaceVRoughness
                conductorRoughnessU = coated.conductorURoughness; conductorRoughnessV = coated.conductorVRoughness
                remapRoughness = coated.remapRoughness
            } else if let glass = mat as? GlassMaterial {
                roughnessU = glass.uRoughness; roughnessV = glass.vRoughness
                remapRoughness = glass.remapRoughness
            } else if let metal = mat as? MetalMaterial {
                roughnessU = metal.uRoughness; roughnessV = metal.vRoughness
                remapRoughness = metal.remapRoughness
            } else if let subsurface = mat as? SubsurfaceMaterial {
                roughnessU = subsurface.uRoughness; roughnessV = subsurface.vRoughness
                remapRoughness = subsurface.remapRoughness
            }

            // Constant roughness is already in the material record; anything
            // else (image maps included) is evaluated per hit. Roughness maps
            // count as detail textures when the texture table is tight.
            func roughnessProgram(_ tex: Texture<Float>?) -> Int32 {
                guard loadDetailTextures, let tex, !(tex is ConstantTexture<Float>),
                      let program = compileTextureProgram(tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader) else {
                    return 0
                }
                textureProgramSlot = program.slot
                return program.ref
            }
            let roughnessPrograms = roughnessProgram(roughnessU) | (roughnessProgram(roughnessV) << 16)
            let conductorRoughnessPrograms = roughnessProgram(conductorRoughnessU) | (roughnessProgram(conductorRoughnessV) << 16)
            let texturePrograms = albedoProgram | (displacementProgram << 16)

            // The other parameters pbrt-v4 evaluates at every hit: (target << 16) | program,
            // with the targets listed at GPU_Material.paramPrograms0 in ShaderTypes.h.
            var paramEntries: [Int32] = []
            func addParam<T: MIPMapSample>(_ target: Int32, _ tex: Texture<T>?) {
                guard paramEntries.count < 8, loadDetailTextures, let tex, !(tex is ConstantTexture<T>),
                      let program = compileTextureProgram(tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader) else {
                    return
                }
                textureProgramSlot = program.slot
                paramEntries.append((target << 16) | (program.ref & 0xFFFF))
            }
            if let coated = mat as? CoatedDiffuseMaterial {
                addParam(1, coated.thickness); addParam(2, coated.g); addParam(3, coated.albedo)
            } else if let coated = mat as? CoatedConductorMaterial {
                addParam(1, coated.thickness); addParam(2, coated.g); addParam(3, coated.albedo)
                if !(coated.conductorK is ConductorKFromReflectanceTexture) {
                    addParam(4, coated.conductorEta); addParam(5, coated.conductorK)
                }
            } else if let metal = mat as? MetalMaterial, !(metal.k is ConductorKFromReflectanceTexture) {
                addParam(4, metal.eta); addParam(5, metal.k)
            } else if let hair = mat as? HairMaterial {
                // pbrt-v4 HairMaterial: sigma_a wins over the colour, which wins over melanin.
                if hair.sigmaA != nil {
                    addParam(6, hair.sigmaA)
                } else if hair.color != nil {
                    addParam(7, hair.color)
                } else {
                    addParam(8, hair.eumelanin); addParam(9, hair.pheomelanin)
                }
                addParam(10, hair.betaM); addParam(11, hair.betaN); addParam(12, hair.alpha); addParam(13, hair.eta)
            } else if let dt = mat as? DiffuseTransmissionMaterial,
                      !isPlainGPUTexture(dt.transmittance) || imageUsesNonUVMapping(dt.transmittance) {
                // Target 15: the transmittance tree (3D procedurals, mixes, non-uv mappings).
                addParam(15, dt.transmittance)
            }
            while paramEntries.count < 8 { paramEntries.append(0) }

            if (texturePrograms != 0 || roughnessPrograms != 0 || conductorRoughnessPrograms != 0 || alphaProgram != 0
                || paramEntries[0] != 0),
               textureProgramSlot >= 0, Int(matIdx) < gpuMaterials.count {
                gpuMaterials[Int(matIdx)].paramPrograms0 = simd_int4(paramEntries[0], paramEntries[1], paramEntries[2], paramEntries[3])
                gpuMaterials[Int(matIdx)].paramPrograms1 = simd_int4(paramEntries[4], paramEntries[5], paramEntries[6], paramEntries[7])
                gpuMaterials[Int(matIdx)].texturePrograms = texturePrograms
                gpuMaterials[Int(matIdx)].roughnessPrograms = roughnessPrograms
                gpuMaterials[Int(matIdx)].conductorRoughnessPrograms = conductorRoughnessPrograms
                gpuMaterials[Int(matIdx)].textureProgramInfo = ((alphaProgram & 0xFFFF) << 16) | (textureProgramSlot << 8) | (remapRoughness ? 1 : 0)
                diagnostics.log(.debug, "[GPU MAT] mat[\(matIdx)] texture programs: albedo/displacement=\(texturePrograms) roughness=\(roughnessPrograms) conductorRoughness=\(conductorRoughnessPrograms) slot=\(textureProgramSlot)")
            }
        }
        // Debug: log non-default material texture params
        if bumpScale != 1.0 || texUScale != 1.0 || texVScale != 1.0 || texUOffset != 0.0 || texVOffset != 0.0 || texScaleRGB != simd_float3(1, 1, 1) {
            diagnostics.log(.debug, "[GPU MAT] mat[\(matIdx)] type=\(type) bumpScale=\(bumpScale) uvTransform=(\(texUScale),\(texVScale),\(texUOffset),\(texVOffset)) texScale=\(texScaleRGB)")
        }
        return matIdx
    }


    /// Register a measured BRDF for GPU upload. Returns the index into the GPU BRDF array.
    func registerMeasuredBRDF(_ material: MeasuredMaterial) -> Int {
        let bsdf = material.brdfData
        let key = Self.measuredBRDFCacheKey(for: material)
        if let existing = measuredBRDFMap[key] { return existing }
        let idx = measuredBRDFGPUList.count
        let gpuData = MeasuredBRDFBuilder.build(from: bsdf)
        measuredBRDFGPUList.append(gpuData)
        measuredBRDFMap[key] = idx
        hasMeasuredMaterials = true
        return idx
    }

    static func measuredBRDFCacheKey(for material: MeasuredMaterial) -> String {
        "\(normalizedMeasuredBRDFSource(material.filename))|\(measuredBRDFContentSignature(material.brdfData))"
    }

    private static func normalizedMeasuredBRDFSource(_ filename: String) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "<memory>" }

        if let url = URL(string: trimmed), url.scheme != nil {
            return url.standardized.absoluteString
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    private static func measuredBRDFContentSignature(_ bsdf: BSDFData) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037

        func mix(_ value: UInt64) {
            hash ^= value
            hash &*= 1_099_511_628_211
        }

        func mixInt(_ value: Int) {
            mix(UInt64(truncatingIfNeeded: value))
        }

        func mixFloats(_ values: [Float]) {
            mixInt(values.count)
            for value in values {
                mix(UInt64(value.bitPattern))
            }
        }

        mixInt(bsdf.nPhi)
        mixInt(bsdf.nTheta)
        mixInt(bsdf.ndfXSize)
        mixInt(bsdf.ndfYSize)
        mixInt(bsdf.vndfXSize)
        mixInt(bsdf.vndfYSize)
        mixInt(bsdf.lumXSize)
        mixInt(bsdf.lumYSize)
        mixInt(bsdf.rgbXSize)
        mixInt(bsdf.rgbYSize)
        mixInt(bsdf.spectraXSize)
        mixInt(bsdf.spectraYSize)

        mixFloats(bsdf.phiI)
        mixFloats(bsdf.thetaI)
        mixFloats(bsdf.wavelengths)
        mixFloats(bsdf.ndf)
        mixFloats(bsdf.sigma)
        mixFloats(bsdf.vndf)
        mixFloats(bsdf.luminance)
        mixFloats(bsdf.rgb)
        mixFloats(bsdf.spectra)

        return String(hash, radix: 16)
    }

    /// Pack all registered measured BRDFs into a single Metal buffer.
    /// The buffer layout: [GPU_MeasuredBRDF headers...] [float data for BRDF 0...] [float data for BRDF 1...] ...
    /// Each header's offsets are adjusted to be global (from buffer start).
    func packMeasuredBRDFBuffer() {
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
        allFloats.withUnsafeMutableBufferPointer { floatPtr in
            headers.withUnsafeBytes { headerBytes in
                guard let floatBase = floatPtr.baseAddress,
                      let headerBase = headerBytes.baseAddress else { return }
                memcpy(floatBase, headerBase, headers.count * headerSize)
            }
        }

        let totalBytes = allFloats.count * MemoryLayout<Float>.stride
        let totalMB = Double(totalBytes) / (1024 * 1024)
        diagnostics.log(.debug, "[Measured] Packed \(measuredBRDFGPUList.count) BRDFs into \(String(format: "%.1f", totalMB)) MB GPU buffer (\(allFloats.count) floats)")

        self.measuredBRDFBuffer = context.device.makeBuffer(bytes: allFloats, length: totalBytes, options: .storageModeShared)
        MemoryTracker.shared.track("MTLBuffer.measuredBRDF", bytes: totalBytes)

        // Create the measured pipeline now that we know we need it
        if shadeSurfaceMeasuredPipeline == nil {
            shadeSurfaceMeasuredPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfaceMeasured)
            if shadeSurfaceMeasuredPipeline == nil {
                diagnostics.log("[Measured] WARNING: Failed to create shade_surface_measured pipeline")
            }
        }
    }

    /// Compute transport albedo from reflectance and mean free path using
    /// the Christensen-Burley diffusion approximation (Grosjean's method).
    func computeTransportAlbedo(reflectance: simd_float3, mfp: simd_float3, eta: Float) -> simd_float3 {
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


}
