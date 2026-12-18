import Foundation

// MARK: - Texture Fingerprinting

func textureFingerprint<T: MIPMapSample>(_ tex: Texture<T>?) -> String {
    guard let tex = tex else { return "nil" }

    if let ct = tex as? ConstantTexture<Float> {
        return "cf(\(ct.value.bitPattern))"
    }
    if let ct = tex as? ConstantTexture<Spectrumf> {
        let v = ct.value.values
        return "cs(\(v[0].bitPattern),\(v[1].bitPattern),\(v[2].bitPattern),\(v[3].bitPattern))"
    }
    // Conservative fallback: identity-based (no dedup across different instances)
    return "obj(\(ObjectIdentifier(tex)))"
}

// MARK: - Material Fingerprinting

func materialFingerprint(_ mat: Material) -> String {
    let base = { (m: Material) -> String in
        let d = textureFingerprint(m.displacement)
        let a = textureFingerprint(m.alphaTexture)
        let n = textureFingerprint(MaterialNormalMapStore.texture(for: m))
        return "d=\(d),a=\(a),n=\(n)"
    }

    if let m = mat as? MatteMaterial {
        return "matte(\(textureFingerprint(m.kd)),\(textureFingerprint(m.sigma)),\(base(m)))"
    }
    if let m = mat as? MirrorMaterial {
        return "mirror(\(textureFingerprint(m.kr)),\(base(m)))"
    }
    if let m = mat as? PlasticMaterial {
        return "plastic(\(textureFingerprint(m.kd)),\(textureFingerprint(m.ks)),\(textureFingerprint(m.roughness)),\(m.remapRoughness),\(base(m)))"
    }
    if let m = mat as? MixMaterial {
        return "mix(\(materialFingerprint(m.m1)),\(materialFingerprint(m.m2)),\(textureFingerprint(m.amount)),\(base(m)))"
    }
    if let m = mat as? MetalMaterial {
        return "metal(\(textureFingerprint(m.eta)),\(textureFingerprint(m.k)),\(textureFingerprint(m.uRoughness)),\(textureFingerprint(m.vRoughness)),\(m.remapRoughness),\(base(m)))"
    }
    if let m = mat as? GlassMaterial {
        return "glass(\(textureFingerprint(m.kr)),\(textureFingerprint(m.kt)),\(textureFingerprint(m.uRoughness)),\(textureFingerprint(m.vRoughness)),\(textureFingerprint(m.index)),\(textureFingerprint(m.etaSpectrum)),\(m.remapRoughness),\(base(m)))"
    }
    if let m = mat as? ThinDielectricMaterial {
        return "thindielectric(\(textureFingerprint(m.index)),\(textureFingerprint(m.etaSpectrum)),\(base(m)))"
    }
    if let m = mat as? CoatedDiffuseMaterial {
        return "coateddiffuse(\(textureFingerprint(m.etaSpectrum)),\(textureFingerprint(m.reflectance)),\(textureFingerprint(m.uRoughness)),\(textureFingerprint(m.vRoughness)),\(textureFingerprint(m.thickness)),\(textureFingerprint(m.eta)),\(textureFingerprint(m.albedo)),\(textureFingerprint(m.g)),\(m.maxDepth),\(m.nSamples),\(m.remapRoughness),\(base(m)))"
    }
    if let m = mat as? CoatedConductorMaterial {
        return "coatedconductor(\(textureFingerprint(m.interfaceEtaSpectrum)),\(textureFingerprint(m.conductorEta)),\(textureFingerprint(m.conductorK)),\(textureFingerprint(m.conductorURoughness)),\(textureFingerprint(m.conductorVRoughness)),\(textureFingerprint(m.interfaceURoughness)),\(textureFingerprint(m.interfaceVRoughness)),\(textureFingerprint(m.thickness)),\(textureFingerprint(m.interfaceEta)),\(textureFingerprint(m.albedo)),\(textureFingerprint(m.g)),\(m.maxDepth),\(m.nSamples),\(m.remapRoughness),\(base(m)))"
    }
    if let m = mat as? HairMaterial {
        return "hair(\(textureFingerprint(m.sigmaA)),\(textureFingerprint(m.color)),\(textureFingerprint(m.eumelanin)),\(textureFingerprint(m.pheomelanin)),\(textureFingerprint(m.eta)),\(textureFingerprint(m.betaM)),\(textureFingerprint(m.betaN)),\(textureFingerprint(m.alpha)),\(base(m)))"
    }
    if let m = mat as? SubsurfaceMaterial {
        return "subsurface(\(textureFingerprint(m.reflectance)),\(textureFingerprint(m.mfp)),\(textureFingerprint(m.eta)),\(textureFingerprint(m.uRoughness)),\(textureFingerprint(m.vRoughness)),\(m.remapRoughness),\(m.scale.bitPattern),\(base(m)))"
    }
    if let m = mat as? DiffuseTransmissionMaterial {
        return "diffusetransmission(\(textureFingerprint(m.reflectance)),\(textureFingerprint(m.transmittance)),\(textureFingerprint(m.scale)),\(base(m)))"
    }
    if let m = mat as? MeasuredMaterial {
        let data = m.brdfData
        return "measured(\(m.filename),phi=\(data.phiI.count),theta=\(data.thetaI.count),wl=\(data.wavelengths.count),ndf=\(data.ndf.count):\(data.ndfXSize)x\(data.ndfYSize),vndf=\(data.vndf.count):\(data.vndfXSize)x\(data.vndfYSize),lum=\(data.luminance.count):\(data.lumXSize)x\(data.lumYSize),rgb=\(data.rgb.count):\(data.rgbXSize)x\(data.rgbYSize),spec=\(data.spectra.count):\(data.spectraXSize)x\(data.spectraYSize),\(base(m)))"
    }

    // Unknown material type — use identity (no dedup)
    return "unknown(\(ObjectIdentifier(mat)))"
}

// MARK: - Material Collection

func collectMaterials(from primitive: Primitive, into materials: inout [Material]) {
    if let geo = primitive as? GeometricPrimitive {
        if let mat = geo.material {
            materials.append(mat)
            collectMixChildren(mat, into: &materials)
        }
    } else if let mesh = primitive as? MeshPrimitive {
        if let mat = mesh.material {
            materials.append(mat)
            collectMixChildren(mat, into: &materials)
        }
    } else if let bvh = primitive as? BVHAccel {
        for p in bvh.primitives {
            collectMaterials(from: p, into: &materials)
        }
    } else if let simple = primitive as? SimpleAggregate {
        for p in simple.primitives {
            collectMaterials(from: p, into: &materials)
        }
    } else if let instance = primitive as? InstancePrimitive {
        collectMaterials(from: instance.prototype, into: &materials)
    }
}

private func collectMixChildren(_ mat: Material, into materials: inout [Material]) {
    if let mix = mat as? MixMaterial {
        materials.append(mix.m1)
        collectMixChildren(mix.m1, into: &materials)
        materials.append(mix.m2)
        collectMixChildren(mix.m2, into: &materials)
    }
}

// MARK: - Deduplication Result

struct MaterialDeduplicationResult {
    let namedMaterials: [String: Material]
    let totalMaterialCount: Int
    let uniqueMaterialCount: Int
}

// MARK: - Deduplication Core

func deduplicateMaterials(
    aggregate: Primitive,
    existingNamedMaterials: [String: Material]
) -> MaterialDeduplicationResult {
    // Phase 1: Collect all materials from primitive tree
    var allMaterials: [Material] = []
    collectMaterials(from: aggregate, into: &allMaterials)

    let totalCount = allMaterials.count
    guard totalCount > 0 else {
        return MaterialDeduplicationResult(
            namedMaterials: existingNamedMaterials,
            totalMaterialCount: 0,
            uniqueMaterialCount: 0
        )
    }

    // Phase 2: Fingerprint and build canonical map
    // Register existing named materials first so they become canonical
    var fingerprintToCanonical: [String: Material] = [:]
    var namedMaterials: [String: Material] = [:]

    for (name, mat) in existingNamedMaterials {
        let fp = materialFingerprint(mat)
        if fingerprintToCanonical[fp] == nil {
            fingerprintToCanonical[fp] = mat
        }
        namedMaterials[name] = mat
    }

    // Build identity → canonical mapping
    var identityToCanonical: [ObjectIdentifier: Material] = [:]
    var autoNameCounters: [String: Int] = [:]

    for mat in allMaterials {
        let id = ObjectIdentifier(mat)
        if identityToCanonical[id] != nil { continue }

        let fp = materialFingerprint(mat)
        if let canonical = fingerprintToCanonical[fp] {
            identityToCanonical[id] = canonical
        } else {
            // New unique material — register as canonical and auto-name it
            fingerprintToCanonical[fp] = mat
            identityToCanonical[id] = mat

            let typeName = materialTypeName(mat)
            let idx = autoNameCounters[typeName, default: 0]
            autoNameCounters[typeName] = idx + 1
            namedMaterials["auto_\(typeName)_\(idx)"] = mat
        }
    }

    let uniqueCount = fingerprintToCanonical.count

    // Phase 3: Rebuild primitive tree with canonical material references
    replaceMaterials(in: aggregate, canonicalMap: identityToCanonical)

    return MaterialDeduplicationResult(
        namedMaterials: namedMaterials,
        totalMaterialCount: totalCount,
        uniqueMaterialCount: uniqueCount
    )
}

// MARK: - Primitive Tree Rebuild

private func replaceMaterials(in primitive: Primitive, canonicalMap: [ObjectIdentifier: Material]) {
    if let bvh = primitive as? BVHAccel {
        for i in 0..<bvh.primitives.count {
            let p = bvh.primitives[i]
            if let replaced = replacedPrimitive(p, canonicalMap: canonicalMap) {
                bvh.primitives[i] = replaced
            } else {
                replaceMaterials(in: p, canonicalMap: canonicalMap)
            }
        }
    } else if let simple = primitive as? SimpleAggregate {
        // SimpleAggregate has let primitives — recurse into sub-primitives
        // (only BVHAccel and its children can be mutated in-place)
        for p in simple.primitives {
            replaceMaterials(in: p, canonicalMap: canonicalMap)
        }
    } else if let instance = primitive as? InstancePrimitive {
        replaceMaterials(in: instance.prototype, canonicalMap: canonicalMap)
    }
}

private func replacedPrimitive(_ primitive: Primitive, canonicalMap: [ObjectIdentifier: Material]) -> Primitive? {
    if let geo = primitive as? GeometricPrimitive, let mat = geo.material {
        let canonical = canonicalMap[ObjectIdentifier(mat)]
        if let canonical = canonical, canonical !== mat {
            return GeometricPrimitive(
                shape: geo.shape,
                material: canonical,
                areaLight: geo.areaLight,
                insideMedium: geo.insideMedium,
                outsideMedium: geo.outsideMedium
            )
        }
    } else if let mesh = primitive as? MeshPrimitive, let mat = mesh.material {
        let canonical = canonicalMap[ObjectIdentifier(mat)]
        if let canonical = canonical, canonical !== mat {
            return MeshPrimitive(
                mesh: mesh.mesh,
                material: canonical,
                objectToWorld: mesh.objectToWorld,
                worldToObject: mesh.worldToObject,
                insideMedium: mesh.insideMedium,
                outsideMedium: mesh.outsideMedium,
                areaLightEmission: mesh.areaLightEmission,
                areaLightTwoSided: mesh.areaLightTwoSided,
                areaLightEmissionImage: mesh.areaLightEmissionImage,
                areaLightImageScale: mesh.areaLightImageScale,
                areaLightBlackbodyTemperature: mesh.areaLightBlackbodyTemperature,
                areaLightBlackbodyScale: mesh.areaLightBlackbodyScale
            )
        }
    }
    return nil
}

// MARK: - Helpers

func materialTypeName(_ mat: Material) -> String {
    switch mat {
    case is MatteMaterial: return "matte"
    case is MirrorMaterial: return "mirror"
    case is PlasticMaterial: return "plastic"
    case is MixMaterial: return "mix"
    case is MetalMaterial: return "metal"
    case is GlassMaterial: return "glass"
    case is ThinDielectricMaterial: return "thindielectric"
    case is CoatedDiffuseMaterial: return "coateddiffuse"
    case is CoatedConductorMaterial: return "coatedconductor"
    case is HairMaterial: return "hair"
    case is SubsurfaceMaterial: return "subsurface"
    case is DiffuseTransmissionMaterial: return "diffusetransmission"
    case is MeasuredMaterial: return "measured"
    default: return "unknown"
    }
}

private func spectrumSwatch(_ tex: Texture<Spectrumf>) -> (r: Float, g: Float, b: Float)? {
    guard let ct = tex as? ConstantTexture<Spectrumf> else { return nil }
    let v = ct.value.values
    return (r: v[0], g: v[1], b: v[2])
}

private func spectrumProp(_ key: String, _ tex: Texture<Spectrumf>, materialName: String? = nil) -> SceneGraphProperty {
    SceneGraphProperty(key: key, value: describeTexture(tex), swatch: spectrumSwatch(tex),
                       materialName: materialName, materialPropertyKey: materialName != nil ? key : nil)
}

private func spectrumProp(_ key: String, _ tex: Texture<Spectrumf>?, materialName: String? = nil) -> SceneGraphProperty? {
    guard let tex = tex else { return nil }
    return SceneGraphProperty(key: key, value: describeTexture(tex), swatch: spectrumSwatch(tex),
                              materialName: materialName, materialPropertyKey: materialName != nil ? key : nil)
}

func materialProperties(_ mat: Material, materialName: String? = nil) -> [SceneGraphProperty] {
    var props: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: mat))")
    ]

    if let m = mat as? MatteMaterial {
        props.append(spectrumProp("kd", m.kd, materialName: materialName))
        props.append(SceneGraphProperty(key: "sigma", value: describeTexture(m.sigma)))
    } else if let m = mat as? MirrorMaterial {
        props.append(spectrumProp("kr", m.kr, materialName: materialName))
    } else if let m = mat as? PlasticMaterial {
        props.append(spectrumProp("kd", m.kd, materialName: materialName))
        props.append(spectrumProp("ks", m.ks, materialName: materialName))
        props.append(SceneGraphProperty(key: "roughness", value: describeTexture(m.roughness)))
        props.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = mat as? GlassMaterial {
        props.append(spectrumProp("kr", m.kr, materialName: materialName))
        props.append(spectrumProp("kt", m.kt, materialName: materialName))
        props.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        props.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        props.append(SceneGraphProperty(key: "index", value: describeTexture(m.index)))
        props.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = mat as? MetalMaterial {
        props.append(spectrumProp("eta", m.eta, materialName: materialName))
        props.append(spectrumProp("k", m.k, materialName: materialName))
        props.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        props.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        props.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = mat as? ThinDielectricMaterial {
        props.append(SceneGraphProperty(key: "index", value: describeTexture(m.index)))
    } else if let m = mat as? CoatedDiffuseMaterial {
        props.append(spectrumProp("reflectance", m.reflectance, materialName: materialName))
        props.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        props.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        props.append(SceneGraphProperty(key: "thickness", value: describeTexture(m.thickness)))
        props.append(SceneGraphProperty(key: "eta", value: describeTexture(m.eta)))
        props.append(spectrumProp("albedo", m.albedo, materialName: materialName))
        props.append(SceneGraphProperty(key: "g", value: describeTexture(m.g)))
        props.append(SceneGraphProperty(key: "maxDepth", value: "\(m.maxDepth)"))
        props.append(SceneGraphProperty(key: "nSamples", value: "\(m.nSamples)"))
        props.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = mat as? CoatedConductorMaterial {
        props.append(spectrumProp("conductorEta", m.conductorEta, materialName: materialName))
        props.append(spectrumProp("conductorK", m.conductorK, materialName: materialName))
        props.append(SceneGraphProperty(key: "conductorURoughness", value: describeTexture(m.conductorURoughness)))
        props.append(SceneGraphProperty(key: "conductorVRoughness", value: describeTexture(m.conductorVRoughness)))
        props.append(SceneGraphProperty(key: "interfaceURoughness", value: describeTexture(m.interfaceURoughness)))
        props.append(SceneGraphProperty(key: "interfaceVRoughness", value: describeTexture(m.interfaceVRoughness)))
        props.append(SceneGraphProperty(key: "thickness", value: describeTexture(m.thickness)))
        props.append(SceneGraphProperty(key: "interfaceEta", value: describeTexture(m.interfaceEta)))
        props.append(spectrumProp("albedo", m.albedo, materialName: materialName))
        props.append(SceneGraphProperty(key: "g", value: describeTexture(m.g)))
        props.append(SceneGraphProperty(key: "maxDepth", value: "\(m.maxDepth)"))
        props.append(SceneGraphProperty(key: "nSamples", value: "\(m.nSamples)"))
        props.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = mat as? HairMaterial {
        if let p = spectrumProp("sigmaA", m.sigmaA, materialName: materialName) { props.append(p) }
        if let p = spectrumProp("color", m.color, materialName: materialName) { props.append(p) }
        props.append(SceneGraphProperty(key: "eta", value: describeTexture(m.eta)))
        props.append(SceneGraphProperty(key: "betaM", value: describeTexture(m.betaM)))
        props.append(SceneGraphProperty(key: "betaN", value: describeTexture(m.betaN)))
        props.append(SceneGraphProperty(key: "alpha", value: describeTexture(m.alpha)))
        if let eumelanin = m.eumelanin {
            props.append(SceneGraphProperty(key: "eumelanin", value: describeTexture(eumelanin)))
        }
        if let pheomelanin = m.pheomelanin {
            props.append(SceneGraphProperty(key: "pheomelanin", value: describeTexture(pheomelanin)))
        }
    } else if let m = mat as? SubsurfaceMaterial {
        props.append(spectrumProp("reflectance", m.reflectance, materialName: materialName))
        props.append(spectrumProp("mfp", m.mfp, materialName: materialName))
        props.append(SceneGraphProperty(key: "eta", value: describeTexture(m.eta)))
        props.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        props.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        props.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
        props.append(SceneGraphProperty(key: "scale", value: "\(m.scale)"))
    } else if let m = mat as? DiffuseTransmissionMaterial {
        props.append(spectrumProp("reflectance", m.reflectance, materialName: materialName))
        props.append(spectrumProp("transmittance", m.transmittance, materialName: materialName))
        props.append(SceneGraphProperty(key: "scale", value: describeTexture(m.scale)))
    } else if let m = mat as? MeasuredMaterial {
        let data = m.brdfData
        props.append(SceneGraphProperty(key: "filename", value: m.filename))
        props.append(SceneGraphProperty(key: "phiSamples", value: "\(data.phiI.count)"))
        props.append(SceneGraphProperty(key: "thetaSamples", value: "\(data.thetaI.count)"))
        props.append(SceneGraphProperty(key: "wavelengthSamples", value: "\(data.wavelengths.count)"))
        props.append(SceneGraphProperty(key: "spectralTensor", value: "\(data.spectraXSize)x\(data.spectraYSize), \(data.spectra.count) values"))
    } else if let m = mat as? MixMaterial {
        props.append(SceneGraphProperty(key: "amount", value: describeTexture(m.amount)))
        props.append(SceneGraphProperty(key: "m1", value: materialTypeName(m.m1)))
        props.append(SceneGraphProperty(key: "m2", value: materialTypeName(m.m2)))
    }

    if let disp = mat.displacement {
        props.append(SceneGraphProperty(key: "displacement", value: describeTexture(disp)))
    }
    if let alpha = mat.alphaTexture {
        props.append(SceneGraphProperty(key: "alphaTexture", value: describeTexture(alpha)))
    }

    return props
}

func getMaterialColor(_ material: Material, propertyKey: String) -> (r: Float, g: Float, b: Float)? {
    func extract(_ tex: Texture<Spectrumf>) -> (r: Float, g: Float, b: Float)? {
        guard let ct = tex as? ConstantTexture<Spectrumf> else { return nil }
        let v = ct.value.values
        return (r: v[0], g: v[1], b: v[2])
    }

    if let m = material as? MatteMaterial, propertyKey == "kd" { return extract(m.kd) }
    if let m = material as? MirrorMaterial, propertyKey == "kr" { return extract(m.kr) }
    if let m = material as? PlasticMaterial {
        switch propertyKey {
        case "kd": return extract(m.kd)
        case "ks": return extract(m.ks)
        default: break
        }
    }
    if let m = material as? MetalMaterial {
        switch propertyKey {
        case "eta": return extract(m.eta)
        case "k": return extract(m.k)
        default: break
        }
    }
    if let m = material as? GlassMaterial {
        switch propertyKey {
        case "kr": return extract(m.kr)
        case "kt": return extract(m.kt)
        default: break
        }
    }
    if let m = material as? CoatedDiffuseMaterial {
        switch propertyKey {
        case "reflectance": return extract(m.reflectance)
        case "albedo": return extract(m.albedo)
        default: break
        }
    }
    if let m = material as? CoatedConductorMaterial {
        switch propertyKey {
        case "conductorEta": return extract(m.conductorEta)
        case "conductorK": return extract(m.conductorK)
        case "albedo": return extract(m.albedo)
        default: break
        }
    }
    if let m = material as? HairMaterial {
        switch propertyKey {
        case "sigmaA": if let t = m.sigmaA { return extract(t) }
        case "color": if let t = m.color { return extract(t) }
        default: break
        }
    }
    if let m = material as? SubsurfaceMaterial {
        switch propertyKey {
        case "reflectance": return extract(m.reflectance)
        default: break
        }
    }
    if let m = material as? DiffuseTransmissionMaterial {
        switch propertyKey {
        case "reflectance": return extract(m.reflectance)
        case "transmittance": return extract(m.transmittance)
        default: break
        }
    }
    return nil
}

func setMaterialColor(_ material: Material, propertyKey: String, r: Float, g: Float, b: Float) -> Bool {
    let newTex = ConstantTexture<Spectrumf>(value: Spectrumf(values: [r, g, b, 1.0]))

    if let m = material as? MatteMaterial, propertyKey == "kd" {
        m.kd = newTex; return true
    } else if let m = material as? MirrorMaterial, propertyKey == "kr" {
        m.kr = newTex; return true
    } else if let m = material as? PlasticMaterial {
        switch propertyKey {
        case "kd": m.kd = newTex; return true
        case "ks": m.ks = newTex; return true
        default: break
        }
    } else if let m = material as? MetalMaterial {
        switch propertyKey {
        case "eta": m.eta = newTex; return true
        case "k": m.k = newTex; return true
        default: break
        }
    } else if let m = material as? GlassMaterial {
        switch propertyKey {
        case "kr": m.kr = newTex; return true
        case "kt": m.kt = newTex; return true
        default: break
        }
    } else if let m = material as? CoatedDiffuseMaterial {
        switch propertyKey {
        case "reflectance": m.reflectance = newTex; return true
        case "albedo": m.albedo = newTex; return true
        default: break
        }
    } else if let m = material as? CoatedConductorMaterial {
        switch propertyKey {
        case "conductorEta": m.conductorEta = newTex; return true
        case "conductorK": m.conductorK = newTex; return true
        case "albedo": m.albedo = newTex; return true
        default: break
        }
    } else if let m = material as? HairMaterial {
        switch propertyKey {
        case "sigmaA": m.sigmaA = newTex; return true
        case "color": m.color = newTex; return true
        default: break
        }
    } else if let m = material as? SubsurfaceMaterial {
        switch propertyKey {
        case "reflectance": m.reflectance = newTex; return true
        default: break
        }
    } else if let m = material as? DiffuseTransmissionMaterial {
        switch propertyKey {
        case "reflectance": m.reflectance = newTex; return true
        case "transmittance": m.transmittance = newTex; return true
        default: break
        }
    }

    return false
}
