import Foundation
import CoreGraphics
import ImageIO
import simd

public class SceneBuilder {
    private final class ImageAlphaCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Bool] = [:]

        func value(for filename: String) -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            return values[filename]
        }

        func insert(_ value: Bool, for filename: String) {
            lock.lock()
            values[filename] = value
            lock.unlock()
        }
    }

    private static let imageAlphaCache = ImageAlphaCache()
    private let verboseParseLogging = ProcessInfo.processInfo.environment["PBRT_VERBOSE_PARSE"] == "1"
    private let diagnostics = DiagnosticsLogger()

    public private(set) var assetError: String?

    private func recordAssetError(_ message: String) {
        if assetError == nil { assetError = message }
        diagnostics.log(message)
    }
    public var state: ParserState
    public var primitives: [Primitive] = []
    public var lights: [Light] = []
    
    // We need to keep track of defined materials and textures
    public var namedMaterials: [String: Material] = [:]
    public var nullMaterialNames: Set<String> = []
    /// Materials whose textures (or mix sub-materials) were not defined yet when the
    /// directive was read. pbrt-v4 creates every material after the whole file is parsed
    /// (ParsedScene::CreateMaterials), so these are built in `build()`, in file order.
    private var pendingMaterials: [(name: String, type: String, params: [String: Any])] = []
    private var pendingMaterialNames: Set<String> = []
    private var unresolvedMaterialReferences = 0
    private var anonymousMaterialCounter = 0
    public var namedSpectrumTextures: [String: Texture<Spectrumf>] = [:]
    public var namedFloatTextures: [String: Texture<Float>] = [:]
    public var namedMedia: [String: Medium] = [:]
    public var instancedPrimitives: [String: [Primitive]] = [:]
    private var instanceDefinitions: [String: InstanceDefinition] = [:]
    public var cachedInstancePrototypes: [String: Primitive] {
        get { instanceDefinitions.mapValues(\.primitive) }
        set { instanceDefinitions = newValue.reduce(into: [:]) { $0[$1.key] = InstanceDefinition($1.value, name: $1.key) } }
    }
    public var activeInstanceName: String? = nil
    public var baseURL: URL?
    public var sampler: Sampler?
    public var pixelFilter: Filter?
    public var integratorName: String = "volpath"
    public var maxDepth: Int = 5
    public var sppmSettings: SPPMSettings = SPPMSettings()
    public var simplePathSettings: SimplePathSettings = SimplePathSettings()
    public var aoSettings: AOSettings = AOSettings()
    public var functionSettings: FunctionIntegratorSettings = FunctionIntegratorSettings()
    public var acceleratorName: String = "bvh"
    public var globalSeed: Int = 0
    public var disablePixelJitter: Bool = false
    public var disableTextureFiltering: Bool = false
    public var disableImageTextures: Bool = false
    public var disableWavelengthJitter: Bool = false
    public var forceDiffuse: Bool = false
    public var renderCoordinateSystem: String = "camera"
    public var regularizePathBSDFs: Bool = false
    public var lightSamplerStrategy: String = "bvh"
    private var sppmSeedExplicit: Bool = false
    private var samplerDirectiveName: String?
    private var samplerDirectiveParams: [String: Any] = [:]
    
    public init(state: ParserState) {
        self.state = state
    }
    
    public func warnUnimplemented(_ message: String) {
        diagnostics.log("Warning: Unimplemented pbrt-v4 feature: \(message)")
    }

    public func makeAccelerator(name: String, params: [String: Any]) {
        let lower = name.isEmpty ? "bvh" : name.lowercased()
        switch lower {
        case "bvh":
            acceleratorName = lower
        case "kdtree":
            acceleratorName = lower
            diagnostics.log("Info: Accelerator 'kdtree' requested; Metal rendering uses its hardware acceleration structure path.")
        default:
            acceleratorName = lower
            warnUnimplemented("Accelerator '\(name)'")
        }
    }

    public func setColorSpace(_ name: String) {
        let normalized = name.lowercased()
        switch normalized {
        case "srgb", "dci-p3", "rec2020", "aces2065-1":
            state.graphicsState.colorSpaceName = normalized
        default:
            diagnostics.log("Warning: Unknown ColorSpace '\(name)'")
        }
    }

    public func applyOption(name: String, value: String) {
        let normalized = name.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        switch normalized {
        case "seed":
            if let seed = Int(value) {
                globalSeed = seed
                if !sppmSeedExplicit {
                    sppmSettings.seed = seed
                }
            } else {
                diagnostics.log("Warning: Invalid Option seed '\(value)'")
            }
        case "disablepixeljitter":
            disablePixelJitter = optionBool(value)
        case "disabletexturefiltering":
            disableTextureFiltering = optionBool(value)
        case "disableimagetextures":
            disableImageTextures = optionBool(value)
        case "disablewavelengthjitter":
            disableWavelengthJitter = optionBool(value)
        case "forcediffuse":
            forceDiffuse = optionBool(value)
        case "rendercoordsys":
            let lower = value.lowercased()
            if lower == "camera" || lower == "cameraworld" || lower == "world" {
                renderCoordinateSystem = lower
            } else {
                diagnostics.log("Warning: Unknown Option rendercoordsys '\(value)'")
            }
        case "displacementedgescale", "msereferenceimage", "msereferenceout", "pixelstats", "wavefront":
            break
        default:
            warnUnimplemented("Option '\(name)'")
        }
    }

    private func optionBool(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower == "true" || lower == "1" { return true }
        if lower == "false" || lower == "0" { return false }
        diagnostics.log("Warning: Invalid boolean Option value '\(value)'; using false")
        return false
    }

    private func imageWrapMode(from params: [String: Any]) -> ImageWrapMode {
        guard let wrap = params["wrap"] as? String else {
            return .repeatMode
        }
        switch wrap.lowercased() {
        case "repeat":
            return .repeatMode
        case "black":
            return .black
        case "clamp":
            return .clamp
        default:
            diagnostics.log("Warning: Unknown imagemap wrap mode '\(wrap)'; using repeat")
            return .repeatMode
        }
    }

    private func textureMapping2D(from params: [String: Any]) -> TextureMapping2D {
        let mapping = (params["mapping"] as? String)?.lowercased() ?? "uv"
        switch mapping {
        case "uv":
            let uscale = (params["uscale"] as? Float) ?? 1.0
            let vscale = (params["vscale"] as? Float) ?? 1.0
            let udelta = (params["udelta"] as? Float) ?? 0.0
            let vdelta = (params["vdelta"] as? Float) ?? 0.0
            return UVMapping2D(su: uscale, sv: vscale, du: udelta, dv: vdelta)
        case "spherical":
            return SphericalMapping2D(textureFromRender: state.graphicsState.currentTransform.inverse())
        case "cylindrical":
            return CylindricalMapping2D(textureFromRender: state.graphicsState.currentTransform.inverse())
        case "planar":
            let v1 = (params["v1"] as? Vector3f) ?? Vector3f(1, 0, 0)
            let v2 = (params["v2"] as? Vector3f) ?? Vector3f(0, 1, 0)
            let udelta = (params["udelta"] as? Float) ?? 0.0
            let vdelta = (params["vdelta"] as? Float) ?? 0.0
            return PlanarMapping2D(textureFromRender: state.graphicsState.currentTransform.inverse(), vs: v1, vt: v2, ds: udelta, dt: vdelta)
        default:
            diagnostics.log("Warning: Unknown 2D texture mapping '\(mapping)'; using uv")
            return UVMapping2D()
        }
    }

    private func imageHasMeaningfulAlpha(at filename: String) -> Bool {
        if let cached = Self.imageAlphaCache.value(for: filename) {
            return cached
        }

        let hasMeaningfulAlpha: Bool = {
            let url = URL(fileURLWithPath: filename)
            // pbrt-v4 keeps an alpha channel only for RGBA PNGs and for float images. A
            // grey PNG with alpha is decoded as plain grey, and the formats read through
            // stb (TGA, BMP, JPEG, ...) keep R, G and B only (util/image.cpp).
            let ext = url.pathExtension.lowercased()
            if ext == "png" {
                if let header = pngHeaderInfo(url: url), header.colorType != 6 { return false }
            } else if !["exr", "qoi"].contains(ext) {
                return false
            }
            // Skip the full decode for files that declare no alpha channel.
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let hasAlpha = properties[kCGImagePropertyHasAlpha] as? Bool, !hasAlpha {
                return false
            }
            guard let image = decodeImageRGBA(url: url) else {
                return false
            }
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let index = y * image.bytesPerRow + x * 4 + 3
                    if image.data[index] < 255 {
                        return true
                    }
                }
            }
            return false
        }()

        Self.imageAlphaCache.insert(hasMeaningfulAlpha, for: filename)
        return hasMeaningfulAlpha
    }

    private func shapeAlphaTexture(from params: [String: Any]) -> Texture<Float>? {
        guard let alphaValue = paramValue("alpha", params: params) else {
            return nil
        }
        if let alpha = alphaValue as? Float, alpha >= 1.0 {
            return nil
        }
        return getFloatTexture(name: "alpha", params: params, defaultVal: 1.0)
    }

    private func combinedAlphaTexture(_ base: Texture<Float>?, _ shape: Texture<Float>?) -> Texture<Float>? {
        guard let shape else { return base }
        guard let base else { return shape }
        return ScaleTexture<Float>(tex: base, scale: shape, multiply: { $0 * $1 })
    }

    private func cloneMaterial(_ material: Material, alphaTexture: Texture<Float>?) -> Material {
        let clone: Material
        if let m = material as? MatteMaterial {
            clone = MatteMaterial(kd: m.kd, sigma: m.sigma)
        } else if let m = material as? MirrorMaterial {
            clone = MirrorMaterial(kr: m.kr)
        } else if let m = material as? PlasticMaterial {
            clone = PlasticMaterial(kd: m.kd, ks: m.ks, roughness: m.roughness, remapRoughness: m.remapRoughness)
        } else if let m = material as? SubsurfaceMaterial {
            clone = SubsurfaceMaterial(reflectance: m.reflectance, mfp: m.mfp, eta: m.eta,
                                       uRoughness: m.uRoughness, vRoughness: m.vRoughness,
                                       remapRoughness: m.remapRoughness, scale: m.scale)
        } else if let m = material as? DiffuseTransmissionMaterial {
            clone = DiffuseTransmissionMaterial(reflectance: m.reflectance,
                                                transmittance: m.transmittance,
                                                scale: m.scale)
        } else if let m = material as? MeasuredMaterial {
            clone = MeasuredMaterial(filename: m.filename, brdfData: m.brdfData)
        } else if let m = material as? MixMaterial {
            clone = MixMaterial(m1: m.m1, m2: m.m2, amount: m.amount)
        } else if let m = material as? MetalMaterial {
            clone = MetalMaterial(eta: m.eta, k: m.k, uRoughness: m.uRoughness,
                                  vRoughness: m.vRoughness, remapRoughness: m.remapRoughness)
        } else if let m = material as? GlassMaterial {
            clone = GlassMaterial(kr: m.kr, kt: m.kt, uRoughness: m.uRoughness,
                                  vRoughness: m.vRoughness, index: m.index,
                                  etaSpectrum: m.etaSpectrum, remapRoughness: m.remapRoughness)
        } else if let m = material as? ThinDielectricMaterial {
            let thin = ThinDielectricMaterial(index: m.index)
            thin.etaSpectrum = m.etaSpectrum
            clone = thin
        } else if let m = material as? CoatedDiffuseMaterial {
            clone = CoatedDiffuseMaterial(reflectance: m.reflectance,
                                          uRoughness: m.uRoughness,
                                          vRoughness: m.vRoughness,
                                          thickness: m.thickness,
                                          eta: m.eta,
                                          albedo: m.albedo,
                                          g: m.g,
                                          maxDepth: m.maxDepth,
                                          nSamples: m.nSamples,
                                          remapRoughness: m.remapRoughness)
            (clone as? CoatedDiffuseMaterial)?.etaSpectrum = m.etaSpectrum
        } else if let m = material as? CoatedConductorMaterial {
            clone = CoatedConductorMaterial(conductorEta: m.conductorEta,
                                            conductorK: m.conductorK,
                                            conductorURoughness: m.conductorURoughness,
                                            conductorVRoughness: m.conductorVRoughness,
                                            interfaceURoughness: m.interfaceURoughness,
                                            interfaceVRoughness: m.interfaceVRoughness,
                                            thickness: m.thickness,
                                            interfaceEta: m.interfaceEta,
                                            albedo: m.albedo,
                                            g: m.g,
                                            maxDepth: m.maxDepth,
                                            nSamples: m.nSamples,
                                            remapRoughness: m.remapRoughness)
            (clone as? CoatedConductorMaterial)?.interfaceEtaSpectrum = m.interfaceEtaSpectrum
        } else if let m = material as? HairMaterial {
            clone = HairMaterial(sigmaA: m.sigmaA, color: m.color,
                                 eumelanin: m.eumelanin, pheomelanin: m.pheomelanin,
                                 eta: m.eta, betaM: m.betaM, betaN: m.betaN, alpha: m.alpha)
        } else {
            clone = material
        }
        clone.displacement = material.displacement
        clone.alphaTexture = alphaTexture
        MaterialNormalMapStore.set(MaterialNormalMapStore.texture(for: material), for: clone)
        return clone
    }

    /// Key for the material of a `Material` directive; never collides with a user name.
    public func anonymousMaterialKey(type: String) -> String {
        anonymousMaterialCounter += 1
        var key = "\(type)#anon\(anonymousMaterialCounter)"
        while namedMaterials[key] != nil || pendingMaterialNames.contains(key) { key += "_" }
        return key
    }

    /// Creates the material for `Material` and `MakeNamedMaterial`. One that refers to a
    /// texture or material that does not exist yet is created at the end of the file
    /// instead; shapes reach it through `DeferredNamedMaterial` in the meantime.
    public func defineMaterial(name: String, type: String, params: [String: Any]) {
        let unresolvedBefore = unresolvedMaterialReferences
        let material = makeMaterial(type: type, params: params)
        if pendingMaterialNames.remove(name) != nil {
            pendingMaterials.removeAll { $0.name == name }
        }
        if unresolvedMaterialReferences > unresolvedBefore {
            namedMaterials.removeValue(forKey: name)
            pendingMaterials.append((name: name, type: type, params: params))
            pendingMaterialNames.insert(name)
        } else {
            namedMaterials[name] = material
        }
    }

    private func createPendingMaterials() {
        let pending = pendingMaterials
        pendingMaterials.removeAll()
        pendingMaterialNames.removeAll()
        for definition in pending {
            namedMaterials[definition.name] = makeMaterial(type: definition.type, params: definition.params)
        }
    }

    private var builtInDefaultMaterials: [String: Material] = [:]

    private func currentMaterialForShape(params: [String: Any]) -> Material? {
        let matName = state.graphicsState.currentMaterial
        if isNullMaterialName(matName) {
            return nil
        }
        let material: Material = {
            if let m = namedMaterials[matName] { return m }
            if !pendingMaterialNames.contains(matName), isBuiltInMaterialType(matName) {
                // A bare type name is that type's default material, unless the file
                // defines a named material of that name further down (pbrt resolves
                // NamedMaterial after parsing), so the choice is made in build().
                let key = matName.lowercased()
                let fallback = builtInDefaultMaterials[key] ?? makeMaterial(type: matName, params: [:])
                builtInDefaultMaterials[key] = fallback
                return DeferredNamedMaterial(name: matName, fallback: fallback)
            }
            return DeferredNamedMaterial(name: matName, fallback: defaultFallbackMaterial())
        }()
        if let deferred = material as? DeferredNamedMaterial,
           let shapeAlpha = shapeAlphaTexture(from: params) {
            deferred.alphaTexture = shapeAlpha
            return deferred
        }
        guard let shapeAlpha = shapeAlphaTexture(from: params) else {
            return material
        }
        return cloneMaterial(material, alphaTexture: combinedAlphaTexture(material.alphaTexture, shapeAlpha))
    }

    private func defaultFallbackMaterial() -> Material {
        MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)),
                      sigma: ConstantTexture(value: 0.0))
    }

    private func isBuiltInMaterialType(_ rawType: String) -> Bool {
        switch rawType.lowercased() {
        case "coatedconductor", "coateddiffuse", "conductor", "dielectric",
             "diffuse", "diffusetransmission", "glass", "hair", "interface",
             "matte", "measured", "metal", "mirror", "mix", "none", "plastic",
             "substrate", "subsurface", "thindielectric", "translucent":
            return true
        default:
            return false
        }
    }

    public func isNullMaterialName(_ rawName: String) -> Bool {
        let name = rawName.lowercased()
        return name.isEmpty || name == "interface" || name == "none" || nullMaterialNames.contains(rawName)
    }

    public func instancePrototype(named name: String) -> Primitive? {
        instanceDefinition(named: name)?.primitive
    }

    func instanceDefinition(named name: String) -> InstanceDefinition? {
        if let cached = instanceDefinitions[name] {
            return cached
        }
        guard let primitives = instancedPrimitives[name] else {
            return nil
        }
        let prototype: Primitive
        if primitives.count == 1 {
            prototype = primitives[0]
        } else {
            prototype = BVHAccel(primitives: primitives)
        }
        let definition = InstanceDefinition(prototype, name: name)
        instanceDefinitions[name] = definition
        return definition
    }

    public func addObjectInstance(named name: String, instanceToWorld: Transform) -> Bool {
        guard let definition = instanceDefinition(named: name) else {
            return false
        }
        primitives.append(InstancePrimitive(definition: definition, instanceToWorld: instanceToWorld))
        appendInstancedAreaLights(for: definition.primitive, instanceToWorld: instanceToWorld)
        return true
    }

    public func beginObjectDefinition(named name: String) {
        if activeInstanceName != nil {
            warnUnimplemented("nested ObjectBegin '\(name)'")
        }
        activeInstanceName = name
        instancedPrimitives[name] = []
        instanceDefinitions.removeValue(forKey: name)
    }

    public func endObjectDefinition() {
        activeInstanceName = nil
    }

    private func paramValue(_ name: String, params: [String: Any]) -> Any? {
        let lower = name.lowercased()
        if let v = params[name] { return v }
        if let v = params[lower] { return v }
        if let v = params["\(name)_ref"] { return v }
        if let v = params["\(lower)_ref"] { return v }
        return nil
    }

    /// Converts scattering coefficients to the reflectance and mean free path our
    /// subsurface model takes, the way pbrt-v4 relates the two: the mean free path is
    /// 1 / sigma_t and the reflectance is the effective albedo of pbrt's beam-diffusion
    /// profile for the single-scattering albedo sigma_s / sigma_t.
    static func subsurfaceReflectanceAndMFP(sigmaA: Spectrumf, sigmaS: Spectrumf, g: Float,
                                            scale: Float, eta: Float) -> (reflectance: Spectrumf, mfp: Spectrumf) {
        var reflectance = [Float](repeating: 1.0, count: 4)
        var mfp = [Float](repeating: 1.0, count: 4)
        for i in 0..<3 {
            let a = max(0, sigmaA.values[i]) * scale
            let s = max(0, sigmaS.values[i]) * scale
            let t = a + s
            guard t > 0, s > 0 else {
                reflectance[i] = 0
                mfp[i] = t > 0 ? 1 / t : 1.0e6
                continue
            }
            reflectance[i] = min(max(beamDiffusionEffectiveAlbedo(rho: s / t, g: g, eta: eta), 0), 1)
            mfp[i] = 1 / t
        }
        return (Spectrumf(values: reflectance), Spectrumf(values: mfp))
    }

    /// pbrt-v4 ComputeBeamDiffusionBSSRDF for one albedo: the integral over radius of
    /// 2 pi r (single scattering + multiple scattering) for sigma_s = rho, sigma_a = 1 - rho.
    static func beamDiffusionEffectiveAlbedo(rho: Float, g gIn: Float, eta etaIn: Float) -> Float {
        let rho = Double(min(max(rho, 0), 1))
        let g = Double(min(max(gIn, -0.999), 0.999))
        let eta = Double(etaIn > 0 ? etaIn : 1.33)
        let sigmaS = rho, sigmaA = 1 - rho
        let nSamples = 100

        func fresnelMoment1(_ eta: Double) -> Double {
            let e2 = eta * eta, e3 = e2 * eta, e4 = e3 * eta, e5 = e4 * eta
            if eta < 1 {
                return 0.45966 - 1.73965 * eta + 3.37668 * e2 - 3.904945 * e3 + 2.49277 * e4 - 0.68441 * e5
            }
            return -4.61686 + 11.1136 * eta - 10.4646 * e2 + 5.11455 * e3 - 1.27198 * e4 + 0.12746 * e5
        }
        func fresnelMoment2(_ eta: Double) -> Double {
            let e2 = eta * eta, e3 = e2 * eta, e4 = e3 * eta, e5 = e4 * eta
            if eta < 1 {
                return 0.27614 - 0.87350 * eta + 1.12077 * e2 - 0.65095 * e3 + 0.07883 * e4 + 0.04860 * e5
            }
            let r = 1 / eta, r2 = r * r, r3 = r2 * r
            return -547.033 + 45.3087 * r3 - 218.725 * r2 + 458.843 * r + 404.557 * eta - 189.519 * e2
                + 54.9327 * e3 - 9.00603 * e4 + 0.63942 * e5
        }
        func fresnelDielectric(_ cosIn: Double, _ etaIn: Double) -> Double {
            var cosI = min(max(cosIn, -1), 1), eta = etaIn
            if cosI < 0 { eta = 1 / eta; cosI = -cosI }
            let sin2T = (1 - cosI * cosI) / (eta * eta)
            if sin2T >= 1 { return 1 }
            let cosT = (1 - sin2T).squareRoot()
            let parallel = (eta * cosI - cosT) / (eta * cosI + cosT)
            let perpendicular = (cosI - eta * cosT) / (cosI + eta * cosT)
            return (parallel * parallel + perpendicular * perpendicular) / 2
        }
        func henyeyGreenstein(_ cosTheta: Double) -> Double {
            let denom = 1 + g * g + 2 * g * cosTheta
            return (1 - g * g) / (4 * Double.pi * denom * max(denom, 0).squareRoot())
        }
        func multipleScattering(_ r: Double) -> Double {
            let sigmapS = sigmaS * (1 - g)
            let sigmapT = sigmaA + sigmapS
            guard sigmapT > 0 else { return 0 }
            let rhop = sigmapS / sigmapT
            let dG = (2 * sigmaA + sigmapS) / (3 * sigmapT * sigmapT)
            let sigmaTr = max(sigmaA / dG, 0).squareRoot()
            let fm1 = fresnelMoment1(eta), fm2 = fresnelMoment2(eta)
            let ze = -2 * dG * (1 + 3 * fm2) / (1 - 2 * fm1)
            let cPhi = 0.25 * (1 - 2 * fm1), cE = 0.5 * (1 - 3 * fm2)
            var ed = 0.0
            for i in 0..<nSamples {
                let zr = -log(1 - (Double(i) + 0.5) / Double(nSamples)) / sigmapT
                let zv = -zr + 2 * ze
                let dr = (r * r + zr * zr).squareRoot(), dv = (r * r + zv * zv).squareRoot()
                let phiD = 1 / (4 * Double.pi) / dG * (exp(-sigmaTr * dr) / dr - exp(-sigmaTr * dv) / dv)
                let eDn = 1 / (4 * Double.pi) * (zr * (1 + sigmaTr * dr) * exp(-sigmaTr * dr) / (dr * dr * dr)
                    - zv * (1 + sigmaTr * dv) * exp(-sigmaTr * dv) / (dv * dv * dv))
                let e = phiD * cPhi + eDn * cE
                let kappa = 1 - exp(-2 * sigmapT * (dr + zr))
                ed += kappa * rhop * rhop * e
            }
            return ed / Double(nSamples)
        }
        func singleScattering(_ r: Double) -> Double {
            let sigmaT = sigmaA + sigmaS
            let tCrit = r * max(eta * eta - 1, 0).squareRoot()
            var ess = 0.0
            for i in 0..<nSamples {
                let ti = tCrit - log(1 - (Double(i) + 0.5) / Double(nSamples)) / sigmaT
                let d = (r * r + ti * ti).squareRoot()
                let cosThetaO = ti / d
                ess += rho * exp(-sigmaT * (d + tCrit)) / (d * d) * henyeyGreenstein(cosThetaO)
                    * (1 - fresnelDielectric(-cosThetaO, eta)) * abs(cosThetaO)
            }
            return ess / Double(nSamples)
        }

        // pbrt's 64 radius samples and its Catmull-Rom integration of the profile.
        var radii = [Double](repeating: 0, count: 64)
        radii[1] = 2.5e-3
        for i in 2..<radii.count { radii[i] = radii[i - 1] * 1.2 }
        let profile = radii.map { r in 2 * Double.pi * r * (singleScattering(r) + multipleScattering(r)) }
        var sum = 0.0
        for i in 0..<(radii.count - 1) {
            let x0 = radii[i], x1 = radii[i + 1]
            let f0 = profile[i], f1 = profile[i + 1]
            let width = x1 - x0
            let d0 = i > 0 ? width * (f1 - profile[i - 1]) / (x1 - radii[i - 1]) : (f1 - f0)
            let d1 = i + 2 < radii.count ? width * (profile[i + 2] - f0) / (radii[i + 2] - x0) : (f1 - f0)
            sum += width * ((f0 + f1) / 2 + (d0 - d1) / 12)
        }
        return sum.isFinite ? Float(sum) : 0
    }

    private func conductorKFromReflectanceTexture(_ reflectance: Texture<Spectrumf>) -> Texture<Spectrumf> {
        ConductorKFromReflectanceTexture(reflectance: reflectance)
    }
    
    // MARK: - API Mapping Actions
    
    public func makeNamedMedium(name: String, params: [String: Any]) {
        let type = params["type"] as? String ?? ""
        if type == "homogeneous" {
            // PBRT v4 HomogeneousMedium::Create: a preset wins over explicit
            // coefficients, both default to 1, and "scale" multiplies them.
            var presetCoefficients: (sigmaA: Spectrumf, sigmaS: Spectrumf)? = nil
            if let preset = params["preset"] as? String, !preset.isEmpty {
                presetCoefficients = MediumScatteringPresets.lookup(preset)
                if presetCoefficients == nil {
                    diagnostics.log("Warning: Medium preset '\(preset)' not found.")
                }
            }
            let sigmaScale = (params["scale"] as? Float) ?? 1.0
            let sigma_a = MediumScatteringPresets.scaled(
                presetCoefficients?.sigmaA ?? (params["sigma_a"] as? Spectrumf) ?? Spectrumf(constant: 1.0),
                by: sigmaScale)
            let sigma_s = MediumScatteringPresets.scaled(
                presetCoefficients?.sigmaS ?? (params["sigma_s"] as? Spectrumf) ?? Spectrumf(constant: 1.0),
                by: sigmaScale)
            let le = illuminantParam("Le", params: params) ?? illuminantParam("le", params: params) ?? Spectrumf(constant: 0.0)
            let leScale = (params["Lescale"] as? Float) ?? (params["lescale"] as? Float) ?? 1.0
            let g = (params["g"] as? Float) ?? 0.0
            
            let medium = HomogeneousMedium(sigma_a: sigma_a, sigma_s: sigma_s, le: le, leScale: leScale, g: g)
            namedMedia[name] = medium
            diagnostics.log(.debug, "Registered Medium: '\(name)' of type '\(type)'")
        } else if type == "uniformgrid" {
            // PBRT v4 GridMedium::Create defaults both coefficients to 1.
            let sigma_a = (params["sigma_a"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let sigma_s = (params["sigma_s"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let g = (params["g"] as? Float) ?? 0.0
            let scale = (params["scale"] as? Float) ?? 1.0
            let le = illuminantParam("Le", params: params) ?? illuminantParam("le", params: params) ?? Spectrumf(constant: 0.0)
            let leScale = (params["Lescale"] as? Float) ?? (params["lescale"] as? Float) ?? 1.0
            // pbrt-v4 GridMedium::Create: without "Lescale" the emission scale is a
            // 1x1x1 grid holding 1, which fades emission toward the bounds.
            var leScaleGrid = (params["Lescale"] as? [Float]) ?? (params["lescale"] as? [Float]) ?? []
            if leScaleGrid.isEmpty { leScaleGrid = [1.0] }
            let temperatureGrid = (params["temperature"] as? [Float]) ?? []
            let temperatureScale = (params["temperaturescale"] as? Float) ?? 1.0
            let temperatureOffset = (params["temperatureoffset"] as? Float)
                ?? (params["temperaturecutoff"] as? Float)
                ?? 0.0

            guard let density = params["density"] as? [Float], !density.isEmpty else {
                warnUnimplemented("uniformgrid medium '\(name)' missing density array")
                return
            }

            var nx = (params["nx"] as? Int) ?? 0
            var ny = (params["ny"] as? Int) ?? 0
            var nz = (params["nz"] as? Int) ?? 0

            if nx == 0 || ny == 0 || nz == 0 {
                let cubeRoot = Int(round(pow(Double(density.count), 1.0 / 3.0)))
                if cubeRoot * cubeRoot * cubeRoot == density.count {
                    nx = cubeRoot; ny = cubeRoot; nz = cubeRoot
                } else {
                    diagnostics.log("Warning: uniformgrid '\(name)' density count \(density.count) is not a perfect cube, cannot infer dimensions")
                    return
                }
            }

            guard nx * ny * nz == density.count else {
                diagnostics.log("Warning: uniformgrid '\(name)' density count \(density.count) != nx*ny*nz (\(nx)*\(ny)*\(nz)=\(nx*ny*nz))")
                return
            }
            if leScaleGrid.count > 1, leScaleGrid.count != density.count {
                diagnostics.log("Warning: uniformgrid '\(name)' Lescale count \(leScaleGrid.count) != density count \(density.count)")
                return
            }
            if !temperatureGrid.isEmpty, temperatureGrid.count != density.count {
                diagnostics.log("Warning: uniformgrid '\(name)' temperature count \(temperatureGrid.count) != density count \(density.count)")
                return
            }
            if !temperatureGrid.isEmpty, params["Le"] != nil || params["le"] != nil {
                diagnostics.log("Warning: uniformgrid '\(name)' cannot specify both Le and temperature")
                return
            }

            // p0/p1 define the grid bounding box in local space (default [0,0,0]-[1,1,1])
            let p0: Point3f = (params["p0"] as? Point3f) ?? Point3f(0, 0, 0)
            let p1: Point3f = (params["p1"] as? Point3f) ?? Point3f(1, 1, 1)

            // mediumToWorld maps [0,1]^3 → world:
            //   first Scale by (p1-p0), then Translate by p0, then apply CTM
            let ctm = state.graphicsState.currentTransform
            let sx = p1.x - p0.x
            let sy = p1.y - p0.y
            let sz = p1.z - p0.z
            let localToWorld = ctm * Transform.translate(Vector3f(p0.x, p0.y, p0.z))
                                    * Transform.scale(sx, sy, sz)
            let mediumToWorld = localToWorld.m.toSIMD4x4()
            let worldToMedium = localToWorld.inverse().m.toSIMD4x4()

            let medium = GridMedium(sigma_a: sigma_a, sigma_s: sigma_s,
                                    le: le, leScale: leScale, leScaleGrid: leScaleGrid,
                                    temperatureGrid: temperatureGrid, temperatureScale: temperatureScale, temperatureOffset: temperatureOffset,
                                    g: g,
                                    densityGrid: density, nx: nx, ny: ny, nz: nz,
                                    mediumToWorld: mediumToWorld, worldToMedium: worldToMedium, scale: scale)
            namedMedia[name] = medium
            diagnostics.log(.debug, "Registered Grid Medium: '\(name)' \(nx)x\(ny)x\(nz), scale=\(scale), maxDensity=\(medium.maxDensity)")
        } else if type == "cloud" {
            let sigma_a = (params["sigma_a"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let sigma_s = (params["sigma_s"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let g = (params["g"] as? Float) ?? 0.0
            let densityScale = (params["density"] as? Float) ?? 1.0
            let wispiness = (params["wispiness"] as? Float) ?? 1.0
            let frequency = (params["frequency"] as? Float) ?? 5.0
            let p0: Point3f = (params["p0"] as? Point3f) ?? Point3f(0, 0, 0)
            let p1: Point3f = (params["p1"] as? Point3f) ?? Point3f(1, 1, 1)
            let baseRes = max(16, min(256, (params["resolution"] as? Int) ?? 128))
            let nx = max(1, Int(ceil(abs(p1.x - p0.x) * Float(baseRes))))
            let ny = max(1, Int(ceil(abs(p1.y - p0.y) * Float(baseRes))))
            let nz = max(1, Int(ceil(abs(p1.z - p0.z) * Float(baseRes))))

            @inline(__always)
            func cloudDNoise(_ p: Point3f) -> Vector3f {
                let delta: Float = 0.01
                let n = perlinNoise(p)
                return Vector3f((perlinNoise(Point3f(p.x + delta, p.y, p.z)) - n) / delta,
                                (perlinNoise(Point3f(p.x, p.y + delta, p.z)) - n) / delta,
                                (perlinNoise(Point3f(p.x, p.y, p.z + delta)) - n) / delta)
            }

            @inline(__always)
            func cloudDensity(_ p: Point3f) -> Float {
                var pp = Point3f(p.x * frequency, p.y * frequency, p.z * frequency)
                if wispiness > 0 {
                    var vomega: Float = 0.05 * wispiness
                    var vlambda: Float = 10
                    for _ in 0..<2 {
                        let dn = cloudDNoise(Point3f(pp.x * vlambda, pp.y * vlambda, pp.z * vlambda))
                        pp = Point3f(pp.x + vomega * dn.x,
                                     pp.y + vomega * dn.y,
                                     pp.z + vomega * dn.z)
                        vomega *= 0.5
                        vlambda *= 1.99
                    }
                }

                var d: Float = 0
                var omega: Float = 0.5
                var lambda: Float = 1
                for _ in 0..<5 {
                    d += omega * perlinNoise(pp.x * lambda, pp.y * lambda, pp.z * lambda)
                    omega *= 0.5
                    lambda *= 1.99
                }

                d = min(max((1 - p.y) * 4.5 * densityScale * d, 0), 1)
                d += 2 * max(0, 0.5 - p.y)
                return min(max(d, 0), 1)
            }

            var density = [Float](repeating: 0, count: nx * ny * nz)
            for z in 0..<nz {
                let fz = (Float(z) + 0.5) / Float(nz)
                for y in 0..<ny {
                    let fy = (Float(y) + 0.5) / Float(ny)
                    for x in 0..<nx {
                        let fx = (Float(x) + 0.5) / Float(nx)
                        let p = Point3f(p0.x + (p1.x - p0.x) * fx,
                                        p0.y + (p1.y - p0.y) * fy,
                                        p0.z + (p1.z - p0.z) * fz)
                        density[x + nx * (y + ny * z)] = cloudDensity(p)
                    }
                }
            }

            let ctm = state.graphicsState.currentTransform
            let localToWorld = ctm * Transform.translate(Vector3f(p0.x, p0.y, p0.z))
                                    * Transform.scale(p1.x - p0.x, p1.y - p0.y, p1.z - p0.z)
            let medium = GridMedium(sigma_a: sigma_a, sigma_s: sigma_s, g: g,
                                    densityGrid: density, nx: nx, ny: ny, nz: nz,
                                    mediumToWorld: localToWorld.m.toSIMD4x4(),
                                    worldToMedium: localToWorld.inverse().m.toSIMD4x4(),
                                    scale: 1.0,
                                    homogeneousMajorantDensity: 1.0)
            namedMedia[name] = medium
            diagnostics.log(.debug, "Registered Cloud Medium: '\(name)' \(nx)x\(ny)x\(nz), density=\(densityScale), wispiness=\(wispiness), frequency=\(frequency), homogeneousMajorant=true, maxDensity=\(medium.maxDensity)")
        } else if type == "rgbgrid" {
            let sigmaAParam = params["sigma_a"] as? [Spectrumf]
            let sigmaSParam = params["sigma_s"] as? [Spectrumf]
            let leParam = params["Le"] as? [Spectrumf]
            guard sigmaAParam != nil || sigmaSParam != nil else {
                warnUnimplemented("rgbgrid medium '\(name)' missing sigma_a and sigma_s arrays")
                return
            }

            var nx = (params["nx"] as? Int) ?? 0
            var ny = (params["ny"] as? Int) ?? 0
            var nz = (params["nz"] as? Int) ?? 0
            let sampleCount = sigmaAParam?.count ?? sigmaSParam?.count ?? 0
            if nx == 0 || ny == 0 || nz == 0 {
                let cubeRoot = Int(round(pow(Double(sampleCount), 1.0 / 3.0)))
                if cubeRoot * cubeRoot * cubeRoot == sampleCount {
                    nx = cubeRoot; ny = cubeRoot; nz = cubeRoot
                } else {
                    diagnostics.log("Warning: rgbgrid '\(name)' sample count \(sampleCount) is not a perfect cube, cannot infer dimensions")
                    return
                }
            }
            guard nx * ny * nz == sampleCount else {
                diagnostics.log("Warning: rgbgrid '\(name)' sample count \(sampleCount) != nx*ny*nz (\(nx)*\(ny)*\(nz)=\(nx*ny*nz))")
                return
            }
            if let sigmaAParam, sigmaAParam.count != sampleCount {
                diagnostics.log("Warning: rgbgrid '\(name)' sigma_a count mismatch")
                return
            }
            if let sigmaSParam, sigmaSParam.count != sampleCount {
                diagnostics.log("Warning: rgbgrid '\(name)' sigma_s count mismatch")
                return
            }
            if let leParam {
                guard sigmaAParam != nil else {
                    diagnostics.log("Warning: rgbgrid '\(name)' requires sigma_a when Le is provided")
                    return
                }
                guard leParam.count == sampleCount else {
                    diagnostics.log("Warning: rgbgrid '\(name)' Le count mismatch")
                    return
                }
            }

            let p0: Point3f = (params["p0"] as? Point3f) ?? Point3f(0, 0, 0)
            let p1: Point3f = (params["p1"] as? Point3f) ?? Point3f(1, 1, 1)
            let ctm = state.graphicsState.currentTransform
            let localToWorld = ctm * Transform.translate(Vector3f(p0.x, p0.y, p0.z))
                                    * Transform.scale(p1.x - p0.x, p1.y - p0.y, p1.z - p0.z)
            let defaultGrid = [Spectrumf](repeating: Spectrumf(constant: 1.0), count: sampleCount)
            let medium = RGBGridMedium(sigmaAGrid: sigmaAParam ?? defaultGrid,
                                       sigmaSGrid: sigmaSParam ?? defaultGrid,
                                       leGrid: leParam ?? [],
                                       leScale: (params["Lescale"] as? Float) ?? (params["lescale"] as? Float) ?? 1.0,
                                       g: (params["g"] as? Float) ?? 0.0,
                                       nx: nx, ny: ny, nz: nz,
                                       mediumToWorld: localToWorld.m.toSIMD4x4(),
                                       worldToMedium: localToWorld.inverse().m.toSIMD4x4(),
                                       scale: (params["scale"] as? Float) ?? 1.0)
            namedMedia[name] = medium
            diagnostics.log(.debug, "Registered RGBGrid Medium: '\(name)' \(nx)x\(ny)x\(nz), scale=\(medium.scale), maxSigmaT=\(medium.maxSigmaT)")
        } else if type == "nanovdb" {
            let sigma_a = (params["sigma_a"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let sigma_s = (params["sigma_s"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let g = (params["g"] as? Float) ?? 0.0
            let scale = (params["scale"] as? Float) ?? 1.0
            let le = illuminantParam("Le", params: params) ?? illuminantParam("le", params: params) ?? Spectrumf(constant: 0.0)
            let leScale = (params["Lescale"] as? Float) ?? (params["lescale"] as? Float) ?? 1.0
            let temperatureScale = (params["temperaturescale"] as? Float) ?? 1.0
            let temperatureOffset = (params["temperatureoffset"] as? Float)
                ?? (params["temperaturecutoff"] as? Float)
                ?? 0.0

            guard let filename = params["filename"] as? String else {
                warnUnimplemented("nanovdb medium '\(name)' missing filename"); return
            }
            let gridname = (params["gridname"] as? String) ?? "density"
            let temperatureName = (params["temperaturename"] as? String) ?? "temperature"

            let fileURL: URL
            if filename.hasPrefix("/") {
                fileURL = URL(fileURLWithPath: filename)
            } else if let base = self.baseURL {
                fileURL = base.deletingLastPathComponent().appendingPathComponent(filename)
            } else {
                fileURL = URL(fileURLWithPath: filename)
            }

            let grids = NanoVDBReader.readGrids(url: fileURL, names: [gridname, temperatureName])
            guard let result = grids[gridname] else {
                diagnostics.log("Warning: Failed to read NanoVDB file '\(filename)'")
                return
            }
            let temperature = grids[temperatureName]
            var temperatureMapping: TemperatureGridMapping?
            if let t = temperature,
               t.nx != result.nx || t.ny != result.ny || t.nz != result.nz ||
                !simd_equal(t.voxelToWorld, result.voxelToWorld) {
                let dimensions = SIMD3<Int32>(Int32(t.nx), Int32(t.ny), Int32(t.nz))
                let invSize = 1 / SIMD3<Float>(dimensions)
                var voxelToTexture = simd_float4x4(diagonal: SIMD4<Float>(invSize, 1))
                voxelToTexture.columns.3 = SIMD4<Float>(0.5 * invSize, 1)
                temperatureMapping = TemperatureGridMapping(
                    dimensions: dimensions,
                    mediumToTexture: voxelToTexture * t.voxelToWorld.inverse * result.indexToWorld
                )
            }

            let ctm = state.graphicsState.currentTransform
            let s = result.indexToWorld
            let mapMat = Matrix4x4([
                [s[0][0], s[1][0], s[2][0], s[3][0]],
                [s[0][1], s[1][1], s[2][1], s[3][1]],
                [s[0][2], s[1][2], s[2][2], s[3][2]],
                [s[0][3], s[1][3], s[2][3], s[3][3]]
            ])
            let nanovdbMap = Transform(mapMat)
            let mediumToWorld = ctm * nanovdbMap
            let worldToMedium = mediumToWorld.inverse()

            let medium = GridMedium(sigma_a: sigma_a, sigma_s: sigma_s,
                                    le: le, leScale: leScale,
                                    temperatureGrid: temperature?.densityGrid ?? [],
                                    temperatureMapping: temperatureMapping,
                                    temperatureScale: temperatureScale,
                                    temperatureOffset: temperatureOffset,
                                    g: g,
                                    densityGrid: result.densityGrid,
                                    nx: result.nx, ny: result.ny, nz: result.nz,
                                    mediumToWorld: mediumToWorld.m.toSIMD4x4(),
                                    worldToMedium: worldToMedium.m.toSIMD4x4(),
                                    scale: scale,
                                    textureCoordOffset: simd_float3(
                                        0.5 / Float(result.nx),
                                        0.5 / Float(result.ny),
                                        0.5 / Float(result.nz)))
            namedMedia[name] = medium
            diagnostics.log(.debug, "Registered NanoVDB Medium: '\(name)' grid='\(gridname)' \(result.nx)x\(result.ny)x\(result.nz), maxDensity=\(result.maxDensity)")
        } else {
            warnUnimplemented("Medium type '\(type)'")
        }
    }

    public func makeMediumInterface(inside: String, outside: String) {
        state.graphicsState.currentInsideMedium = inside
        state.graphicsState.currentOutsideMedium = outside
        diagnostics.log(.debug, "Set MediumInterface: inside '\(inside)', outside '\(outside)'")
    }
    
    public func makeMaterial(type rawType: String, params: [String: Any]) -> Material {
        let requestedType = rawType.lowercased()
        let type: String
        switch requestedType {
        case "metal":
            type = "conductor"
        case "substrate":
            type = "coateddiffuse"
        case "translucent":
            type = "diffusetransmission"
        default:
            type = requestedType
        }
        diagnostics.log(.debug, "makeMaterial called for type: '\(rawType)'")
        var material: Material
        if type == "mirror" {
            let kr = getSpectrumTexture(name: "Kr", params: params, defaultVal: Spectrumf(constant: 1))
            material = MirrorMaterial(kr: kr)
        } else if type == "subsurface" {
            var reflectance = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.5))
            var mfp = getSpectrumTexture(name: "mfp", params: params, defaultVal: Spectrumf(constant: 1.0))
            let eta = getFloatTexture(name: "eta", params: params, defaultVal: 1.33)
            // pbrt-v4: uroughness and vroughness fall back to "roughness".
            let uRoughness = getFloatTexture(name: paramValue("uroughness", params: params) != nil ? "uroughness" : "roughness",
                                             params: params, defaultVal: 0.0)
            let vRoughness = getFloatTexture(name: paramValue("vroughness", params: params) != nil ? "vroughness" : "roughness",
                                             params: params, defaultVal: 0.0)
            let remap = (params["remaproughness"] as? Bool) ?? true
            var scale = (params["scale"] as? Float) ?? 1.0

            // pbrt-v4 SubsurfaceMaterial::Create: the medium is given by name, by
            // sigma_a and sigma_s, by reflectance and mfp, or defaults to whole milk.
            // Our subsurface model works from a reflectance and a mean free path, so
            // scattering coefficients are converted to that pair.
            var coefficients: (sigmaA: Spectrumf, sigmaS: Spectrumf, g: Float)? = nil
            let g = (params["g"] as? Float) ?? 0.0
            if let mediumName = params["name"] as? String, !mediumName.isEmpty {
                if let preset = MediumScatteringPresets.lookup(mediumName) {
                    // The table holds reduced scattering coefficients, so g is 0.
                    coefficients = (preset.sigmaA, preset.sigmaS, 0.0)
                } else {
                    diagnostics.log("Warning: subsurface named medium '\(mediumName)' not found; using the default medium.")
                }
            } else if paramValue("sigma_a", params: params) != nil || paramValue("sigma_s", params: params) != nil {
                if let sigmaA = paramValue("sigma_a", params: params) as? Spectrumf,
                   let sigmaS = paramValue("sigma_s", params: params) as? Spectrumf {
                    coefficients = (sigmaA, sigmaS, g)
                } else {
                    diagnostics.log("Warning: subsurface needs constant \"sigma_a\" and \"sigma_s\" together; using the default medium.")
                }
            }
            if coefficients == nil && paramValue("reflectance", params: params) == nil {
                coefficients = (Spectrumf(values: [0.0011, 0.0024, 0.014, 1.0]),
                                Spectrumf(values: [2.55, 3.21, 3.77, 1.0]), g)
            }
            if let coefficients {
                let converted = Self.subsurfaceReflectanceAndMFP(sigmaA: coefficients.sigmaA, sigmaS: coefficients.sigmaS,
                                                                 g: coefficients.g, scale: scale,
                                                                 eta: (paramValue("eta", params: params) as? Float) ?? 1.33)
                reflectance = ConstantTexture(value: converted.reflectance)
                mfp = ConstantTexture(value: converted.mfp)
                scale = 1.0
            }
            material = SubsurfaceMaterial(reflectance: reflectance, mfp: mfp, eta: eta,
                                          uRoughness: uRoughness, vRoughness: vRoughness,
                                          remapRoughness: remap, scale: scale)
        } else if type == "metal" {
            let eta = getSpectrumTexture(name: "eta", params: params, defaultVal: Spectrumf(values: [0.15, 0.15, 0.15, 1.0])) // copper-ish fallback
            let k = getSpectrumTexture(name: "k", params: params, defaultVal: Spectrumf(values: [3.0, 3.0, 3.0, 1.0]))
            let uRoughness = getFloatTexture(name: "uroughness", params: params, defaultVal: 0.0)
            let vRoughness = getFloatTexture(name: "vroughness", params: params, defaultVal: 0.0)
            let remap = (params["remaproughness"] as? Bool) ?? true
            material = MetalMaterial(eta: eta, k: k, uRoughness: uRoughness, vRoughness: vRoughness, remapRoughness: remap)
        } else if type == "glass" {
            let kr = getSpectrumTexture(name: "Kr", params: params, defaultVal: Spectrumf(constant: 1.0))
            let kt = getSpectrumTexture(name: "Kt", params: params, defaultVal: Spectrumf(constant: 1.0))
            let uRoughness = getFloatTexture(name: "uroughness", params: params, defaultVal: 0.0)
            let vRoughness = getFloatTexture(name: "vroughness", params: params, defaultVal: 0.0)
            let index = getFloatTexture(name: "eta", params: params, defaultVal: 1.5)
            let etaSpectrum = getSpectrumTexture(name: "eta", params: params, defaultVal: Spectrumf(constant: 1.5))
            let remap = (params["remaproughness"] as? Bool) ?? true
            material = GlassMaterial(kr: kr, kt: kt, uRoughness: uRoughness, vRoughness: vRoughness, index: index, etaSpectrum: etaSpectrum, remapRoughness: remap)
        } else if type == "diffusetransmission" {
            let reflectance = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.25))
            let transmittance: Texture<Spectrumf>
            if requestedType == "translucent" && paramValue("transmittance", params: params) == nil && paramValue("Kd", params: params) != nil {
                transmittance = getSpectrumTexture(name: "Kd", params: params, defaultVal: Spectrumf(constant: 0.25))
            } else {
                transmittance = getSpectrumTexture(name: "transmittance", params: params, defaultVal: Spectrumf(constant: 0.25))
            }
            let scale = getFloatTexture(name: "scale", params: params, defaultVal: 1.0)
            material = DiffuseTransmissionMaterial(reflectance: reflectance, transmittance: transmittance, scale: scale)
        } else if type == "diffuse" || type == "matte" {
            var kd = getSpectrumTexture(name: "Kd", params: params, defaultVal: Spectrumf(constant: 0.5))
            if paramValue("Kd", params: params) == nil && paramValue("reflectance", params: params) != nil {
                kd = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.5))
            }
            // PBRT diffuse models roughness primarily as `sigma` but sometimes `roughness`
            var sigma = getFloatTexture(name: "sigma", params: params, defaultVal: 0.0)
            if paramValue("sigma", params: params) == nil && paramValue("roughness", params: params) != nil {
                sigma = getFloatTexture(name: "roughness", params: params, defaultVal: 0.0)
            }
            material = MatteMaterial(kd: kd, sigma: sigma)
        } else if type == "dielectric" {
            let eta = getFloatTexture(name: "eta", params: params, defaultVal: 1.5)
            let etaSpectrum = getSpectrumTexture(name: "eta", params: params, defaultVal: Spectrumf(constant: 1.5))
            let remap = (params["remaproughness"] as? Bool) ?? true
            // PBRT dielectric uses U/V roughness with fallback to shared "roughness".
            // Keep this aligned with pbrt-v4 DielectricMaterial::Create().
            var uRoughness = getFloatTexture(name: "uroughness", params: params, defaultVal: 0.0)
            var vRoughness = getFloatTexture(name: "vroughness", params: params, defaultVal: 0.0)
            if paramValue("uroughness", params: params) == nil {
                uRoughness = getFloatTexture(name: "roughness", params: params, defaultVal: 0.0)
            }
            if paramValue("vroughness", params: params) == nil {
                vRoughness = getFloatTexture(name: "roughness", params: params, defaultVal: 0.0)
            }
            material = GlassMaterial(kr: ConstantTexture(value: Spectrumf(constant: 1.0)), kt: ConstantTexture(value: Spectrumf(constant: 1.0)), uRoughness: uRoughness, vRoughness: vRoughness, index: eta, etaSpectrum: etaSpectrum, remapRoughness: remap)
        } else if type == "thindielectric" {
            let eta = getFloatTexture(name: "eta", params: params, defaultVal: 1.5)
            let thin = ThinDielectricMaterial(index: eta)
            thin.etaSpectrum = etaSpectrumTexture(name: "eta", params: params)
            material = thin
        } else if type == "conductor" {
            let defaultCuEta = Spectrumf.getNamedSpectrum("metal-Cu-eta") ?? Spectrumf(values: [0.15, 0.15, 0.15, 1.0])
            let defaultCuK = Spectrumf.getNamedSpectrum("metal-Cu-k") ?? Spectrumf(values: [3.0, 3.0, 3.0, 1.0])
            let hasEtaOrK = paramValue("eta", params: params) != nil || paramValue("k", params: params) != nil
            let eta: Texture<Spectrumf>
            let k: Texture<Spectrumf>
            if paramValue("reflectance", params: params) != nil && !hasEtaOrK {
                let reflectance = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.0))
                eta = ConstantTexture(value: Spectrumf(constant: 1.0))
                k = conductorKFromReflectanceTexture(reflectance)
            } else {
                eta = getSpectrumTexture(name: "eta", params: params, defaultVal: defaultCuEta)
                k = getSpectrumTexture(name: "k", params: params, defaultVal: defaultCuK)
            }
            var uRoughness = getFloatTexture(name: "uroughness", params: params, defaultVal: 0.0)
            var vRoughness = getFloatTexture(name: "vroughness", params: params, defaultVal: 0.0)
            // Fall back to "roughness" when "uroughness"/"vroughness" aren't specified
            if paramValue("uroughness", params: params) == nil {
                uRoughness = getFloatTexture(name: "roughness", params: params, defaultVal: 0.0)
            }
            if paramValue("vroughness", params: params) == nil {
                vRoughness = getFloatTexture(name: "roughness", params: params, defaultVal: 0.0)
            }
            let remap = (params["remaproughness"] as? Bool) ?? true
            material = MetalMaterial(eta: eta, k: k, uRoughness: uRoughness, vRoughness: vRoughness, remapRoughness: remap)
        } else if type == "plastic" {
            var kd = getSpectrumTexture(name: "Kd", params: params, defaultVal: Spectrumf(constant: 0.25))
            if paramValue("Kd", params: params) == nil && paramValue("reflectance", params: params) != nil {
                kd = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.25))
            }
            let ks = getSpectrumTexture(name: "Ks", params: params, defaultVal: Spectrumf(constant: 0.25))
            let roughness = getFloatTexture(name: "roughness", params: params, defaultVal: 0.1)
            let remap = (params["remaproughness"] as? Bool) ?? true
            material = PlasticMaterial(kd: kd, ks: ks, roughness: roughness, remapRoughness: remap)
        } else if type == "coatedconductor" {
            // Conductor base eta/k — default to copper spectral data (matches pbrt-v4)
            let defaultCuEta = Spectrumf.getNamedSpectrum("metal-Cu-eta") ?? Spectrumf(values: [0.15, 0.15, 0.15, 1.0])
            let defaultCuK = Spectrumf.getNamedSpectrum("metal-Cu-k") ?? Spectrumf(values: [3.0, 3.0, 3.0, 1.0])
            var cEta: Texture<Spectrumf>
            var cK: Texture<Spectrumf>
            let hasConductorEtaOrK = paramValue("conductor.eta", params: params) != nil
                || paramValue("conductor.k", params: params) != nil
                || paramValue("eta", params: params) != nil
                || paramValue("k", params: params) != nil
            if paramValue("reflectance", params: params) != nil && !hasConductorEtaOrK {
                let reflectance = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.0))
                cEta = ConstantTexture(value: Spectrumf(constant: 1.0))
                cK = conductorKFromReflectanceTexture(reflectance)
            } else {
                if paramValue("conductor.eta", params: params) != nil {
                    cEta = getSpectrumTexture(name: "conductor.eta", params: params, defaultVal: defaultCuEta)
                } else {
                    cEta = getSpectrumTexture(name: "eta", params: params, defaultVal: defaultCuEta)
                }
                if paramValue("conductor.k", params: params) != nil {
                    cK = getSpectrumTexture(name: "conductor.k", params: params, defaultVal: defaultCuK)
                } else {
                    cK = getSpectrumTexture(name: "k", params: params, defaultVal: defaultCuK)
                }
            }

            // pbrt-v4 CoatedConductorMaterial::Create: each of "<layer>.uroughness" and
            // "<layer>.vroughness" falls back on its own to "<layer>.roughness" (default 0).
            // A bare "roughness" for the conductor is accepted as before.
            func layerRoughness(_ layer: String, _ axis: String, legacyName: String?) -> Texture<Float> {
                for name in ["\(layer).\(axis)roughness", "\(layer).roughness"] where paramValue(name, params: params) != nil {
                    return getFloatTexture(name: name, params: params, defaultVal: 0.0)
                }
                if let legacyName, paramValue(legacyName, params: params) != nil {
                    return getFloatTexture(name: legacyName, params: params, defaultVal: 0.0)
                }
                return ConstantTexture(value: 0.0)
            }
            let condUR = layerRoughness("conductor", "u", legacyName: "roughness")
            let condVR = layerRoughness("conductor", "v", legacyName: "roughness")
            let intUR = layerRoughness("interface", "u", legacyName: nil)
            let intVR = layerRoughness("interface", "v", legacyName: nil)

            let thickness = getFloatTexture(name: "thickness", params: params, defaultVal: 0.01)
            let intEta = getFloatTexture(name: "interface.eta", params: params, defaultVal: 1.5)
            let ccAlbedo = getSpectrumTexture(name: "albedo", params: params, defaultVal: Spectrumf(constant: 0.0))
            let ccG = getFloatTexture(name: "g", params: params, defaultVal: 0.0)
            let maxDepth = (params["maxdepth"] as? Int) ?? 10
            let nSamples = (params["nsamples"] as? Int) ?? 1
            let remap = (params["remaproughness"] as? Bool) ?? true

            let coatedConductor = CoatedConductorMaterial(
                conductorEta: cEta, conductorK: cK,
                conductorURoughness: condUR, conductorVRoughness: condVR,
                interfaceURoughness: intUR, interfaceVRoughness: intVR,
                thickness: thickness, interfaceEta: intEta,
                albedo: ccAlbedo, g: ccG,
                maxDepth: maxDepth, nSamples: nSamples, remapRoughness: remap)
            coatedConductor.interfaceEtaSpectrum = etaSpectrumTexture(name: "interface.eta", params: params)
            material = coatedConductor
        } else if type == "coateddiffuse" {
            var reflectance = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.5))
            if paramValue("reflectance", params: params) == nil && paramValue("Kd", params: params) != nil {
                reflectance = getSpectrumTexture(name: "Kd", params: params, defaultVal: Spectrumf(constant: 0.5))
            }

            // pbrt-v4: uroughness defaults to roughness, vroughness defaults to roughness, roughness defaults to 0
            let roughnessFallback = getFloatTexture(name: "roughness", params: params, defaultVal: 0.0)
            var ur: Texture<Float>
            var vr: Texture<Float>
            if paramValue("uroughness", params: params) != nil {
                ur = getFloatTexture(name: "uroughness", params: params, defaultVal: 0.0)
            } else {
                ur = roughnessFallback
            }
            if paramValue("vroughness", params: params) != nil {
                vr = getFloatTexture(name: "vroughness", params: params, defaultVal: 0.0)
            } else {
                vr = roughnessFallback
            }

            let thickness = getFloatTexture(name: "thickness", params: params, defaultVal: 0.01)
            let eta = getFloatTexture(name: "eta", params: params, defaultVal: 1.5)
            let albedo = getSpectrumTexture(name: "albedo", params: params, defaultVal: Spectrumf(constant: 0.0))
            let g = getFloatTexture(name: "g", params: params, defaultVal: 0.0)
            let maxDepth = (params["maxdepth"] as? Int) ?? 10
            let nSamples = (params["nsamples"] as? Int) ?? 1
            let remap = (params["remaproughness"] as? Bool) ?? true

            let coatedDiffuse = CoatedDiffuseMaterial(reflectance: reflectance, uRoughness: ur, vRoughness: vr, thickness: thickness, eta: eta, albedo: albedo, g: g, maxDepth: maxDepth, nSamples: nSamples, remapRoughness: remap)
            coatedDiffuse.etaSpectrum = etaSpectrumTexture(name: "eta", params: params)
            material = coatedDiffuse
        } else if type == "hair" {
            var sigmaA: Texture<Spectrumf>? = nil
            if paramValue("sigma_a", params: params) != nil {
                sigmaA = getSpectrumTexture(name: "sigma_a", params: params, defaultVal: Spectrumf(constant: 0.0))
            }
            // PBRT v4 reads "reflectance" first and falls back to "color".
            var color: Texture<Spectrumf>? = nil
            if paramValue("reflectance", params: params) != nil {
                color = getSpectrumTexture(name: "reflectance", params: params, defaultVal: Spectrumf(constant: 0.0))
            } else if paramValue("color", params: params) != nil {
                color = getSpectrumTexture(name: "color", params: params, defaultVal: Spectrumf(constant: 0.0))
            }
            var eumelanin: Texture<Float>? = nil
            if paramValue("eumelanin", params: params) != nil {
                eumelanin = getFloatTexture(name: "eumelanin", params: params, defaultVal: 0.0)
            }
            var pheomelanin: Texture<Float>? = nil
            if paramValue("pheomelanin", params: params) != nil {
                pheomelanin = getFloatTexture(name: "pheomelanin", params: params, defaultVal: 0.0)
            }
            if sigmaA == nil && color == nil && eumelanin == nil && pheomelanin == nil {
                // PBRT v4 default: SigmaAFromConcentration(1.3, 0), i.e. brown hair.
                eumelanin = getFloatTexture(name: "eumelanin", params: params, defaultVal: 1.3)
            }

            let eta = getFloatTexture(name: "eta", params: params, defaultVal: 1.55)
            let betaM = getFloatTexture(name: "beta_m", params: params, defaultVal: 0.3)
            let betaN = getFloatTexture(name: "beta_n", params: params, defaultVal: 0.3)
            let alpha = getFloatTexture(name: "alpha", params: params, defaultVal: 2.0)

            material = HairMaterial(sigmaA: sigmaA, color: color, eumelanin: eumelanin, pheomelanin: pheomelanin, eta: eta, betaM: betaM, betaN: betaN, alpha: alpha)
        } else if type == "mix" {
            let amount = getFloatTexture(name: "amount", params: params, defaultVal: 0.5)

            if let matNames = params["materials"] as? [String] {
                if matNames.count >= 2 {
                    let m1name = matNames[0]
                    let m2name = matNames[1]

                    let fallbackMat = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0.0))
                    if namedMaterials[m1name] == nil { unresolvedMaterialReferences += 1 }
                    if namedMaterials[m2name] == nil { unresolvedMaterialReferences += 1 }
                    let m1 = namedMaterials[m1name] ?? fallbackMat
                    let m2 = namedMaterials[m2name] ?? fallbackMat

                    material = MixMaterial(m1: m1, m2: m2, amount: amount)
                } else if matNames.count == 1 {
                    material = namedMaterials[matNames[0]] ?? MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0.0))
                } else {
                    material = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0.0))
                }
            } else {
                material = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0.0))
            }
        } else if type == "interface" || type == "none" || type.isEmpty {
            // Transparent medium boundary — glass with eta=1.0 (no Fresnel reflection)
            material = GlassMaterial(
                kr: ConstantTexture(value: Spectrumf(constant: 1.0)),
                kt: ConstantTexture(value: Spectrumf(constant: 1.0)),
                uRoughness: ConstantTexture(value: 0.0),
                vRoughness: ConstantTexture(value: 0.0),
                index: ConstantTexture(value: 1.0),
                etaSpectrum: ConstantTexture(value: Spectrumf(constant: 1.0)),
                remapRoughness: false)
        } else if type == "measured" {
            if let fn = params["filename"] as? String {
                // Resolve path relative to scene file
                let resolvedPath: String
                if fn.hasPrefix("/") {
                    resolvedPath = fn
                } else if let base = baseURL {
                    resolvedPath = base.deletingLastPathComponent().appendingPathComponent(fn).path
                } else {
                    resolvedPath = fn
                }
                if let brdfData = BSDFLoader.load(path: resolvedPath) {
                    material = MeasuredMaterial(filename: fn, brdfData: brdfData)
                } else {
                    diagnostics.log("  [Measured] WARNING: Failed to load '\(fn)', falling back to grey matte")
                    material = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)),
                                           sigma: ConstantTexture(value: 0.0))
                }
            } else if let id = (params["id"] as? String) ?? (params["name"] as? String) {
                let catalog = params["catalog"] as? String ?? "rgl"
                let variantName = params["variant"] as? String ?? "spectral"
                let variant = MeasuredMaterialVariant(rawValue: variantName.lowercased()) ?? .spectral
                let localPathParam = params["localpath"] as? String
                let localPath: String?
                if let localPathParam, !localPathParam.hasPrefix("/"), let base = baseURL {
                    localPath = base.deletingLastPathComponent().appendingPathComponent(localPathParam).path
                } else {
                    localPath = localPathParam
                }
                let remoteURL = params["url"] as? String
                let downloadIfNeeded = (params["download"] as? Bool) ?? true
                let reference = MeasuredMaterialReference(
                    catalog: catalog,
                    id: id,
                    variant: variant,
                    localPath: localPath,
                    remoteURL: remoteURL,
                    downloadIfNeeded: downloadIfNeeded
                )

                do {
                    material = try MeasuredMaterialResolver.shared.material(for: reference)
                } catch {
                    diagnostics.log("  [Measured] WARNING: Failed to resolve catalog material '\(catalog)/\(id)': \(error.localizedDescription), falling back to grey matte")
                    material = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)),
                                           sigma: ConstantTexture(value: 0.0))
                }
            } else {
                diagnostics.log("  [Measured] WARNING: No filename or catalog id parameter, falling back to grey matte")
                material = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)),
                                       sigma: ConstantTexture(value: 0.0))
            }
        } else {
            // Default to parsed reflectance if available
            if let paramsRefl = params["reflectance"] as? Spectrumf {
                material = MatteMaterial(kd: ConstantTexture(value: paramsRefl), sigma: ConstantTexture(value: 0.0))
            } else {
                warnUnimplemented("Material '\(type)'")

                // Otherwise, deterministic color based on type/name hash, to make objects visible
                var hash: UInt32 = 5381
                for char in type.utf8 {
                    hash = ((hash &<< 5) &+ hash) &+ UInt32(char)
                }
                let r = Float((hash & 0xFF0000) >> 16) / 255.0
                let g = Float((hash & 0x00FF00) >> 8) / 255.0
                let b = Float(hash & 0x0000FF) / 255.0
                let spec = Spectrumf(values: [r * 0.8 + 0.2, g * 0.8 + 0.2, b * 0.8 + 0.2, 1.0])

                material = MatteMaterial(kd: ConstantTexture(value: spec), sigma: ConstantTexture(value: 0.0))
            }
        }

        if forceDiffuse && type != "interface" && type != "none" {
            material = forceDiffuseMaterial(from: material)
        }

        // The alpha channel of a reflectance image is not a cutout (pbrt-v4 ignores it);
        // a cutout needs an explicit "alpha" on the shape or, as an extension, here.
        if type != "hair", paramValue("alpha", params: params) != nil {
            material.alphaTexture = getFloatTexture(name: "alpha", params: params, defaultVal: 1.0)
        }

        // PBRT material displacement is a float texture parameter used for
        // bump mapping unless geometry has been displaced upstream.
        if paramValue("displacement", params: params) != nil {
            material.displacement = getFloatTexture(name: "displacement", params: params, defaultVal: 0.0)
        } else if paramValue("bumpmap", params: params) != nil {
            material.displacement = getFloatTexture(name: "bumpmap", params: params, defaultVal: 0.0)
        }

        if let normalTexName = paramValue("normalmap", params: params) as? String {
            if let normalTex = namedSpectrumTextures[normalTexName] {
                MaterialNormalMapStore.set(normalTex, for: material)
            } else {
                let url: URL
                if normalTexName.hasPrefix("/") || normalTexName.hasPrefix("http") {
                    url = URL(string: normalTexName) ?? URL(fileURLWithPath: normalTexName)
                } else if let b = baseURL {
                    url = b.deletingLastPathComponent().appendingPathComponent(normalTexName)
                } else {
                    url = URL(fileURLWithPath: normalTexName)
                }
                let normalTex = ImageTexture<Spectrumf>(mapping: UVMapping2D(), filename: url.path, disableFiltering: disableTextureFiltering, disableImageTextures: disableImageTextures, encoding: .linear) { spec in spec }
                MaterialNormalMapStore.set(normalTex, for: material)
            }
        }

        return material
    }

    private func forceDiffuseMaterial(from material: Material) -> Material {
        let kd: Texture<Spectrumf>
        if let matte = material as? MatteMaterial {
            kd = matte.kd
        } else if let plastic = material as? PlasticMaterial {
            kd = plastic.kd
        } else if let subsurface = material as? SubsurfaceMaterial {
            kd = subsurface.reflectance
        } else if let diffuseTransmission = material as? DiffuseTransmissionMaterial {
            kd = diffuseTransmission.reflectance
        } else if let coatedDiffuse = material as? CoatedDiffuseMaterial {
            kd = coatedDiffuse.reflectance
        } else if let mirror = material as? MirrorMaterial {
            kd = mirror.kr
        } else if let glass = material as? GlassMaterial {
            kd = glass.kr
        } else if let hair = material as? HairMaterial, let color = hair.color {
            kd = color
        } else if let mix = material as? MixMaterial {
            return MixMaterial(
                m1: forceDiffuseMaterial(from: mix.m1),
                m2: forceDiffuseMaterial(from: mix.m2),
                amount: mix.amount)
        } else {
            kd = ConstantTexture(value: Spectrumf(constant: 0.5))
        }
        return MatteMaterial(kd: kd, sigma: ConstantTexture(value: 0.0))
    }
    
    private func getFloatTexture(name: String, params: [String: Any], defaultVal: Float) -> Texture<Float> {
        let lookupName = name.lowercased()
        let texNameRaw = paramValue(name, params: params)
        if let texName = texNameRaw as? String, let tex = namedFloatTextures[texName] {
            return tex
        } else if let texName = texNameRaw as? String, let spec = Spectrumf.getNamedSpectrum(texName) {
            return ConstantTexture(value: scalarValue(from: spec))
        } else if let val = texNameRaw as? Float {
            return ConstantTexture(value: val)
        }
        // Sometimes roughness is specified unified, so try the unified fallback if u/v aren't found
        if lookupName == "uroughness" || lookupName == "vroughness" {
            let roughnessRaw = paramValue("roughness", params: params)
            if let texName = roughnessRaw as? String, let tex = namedFloatTextures[texName] { return tex }
            if let val = roughnessRaw as? Float { return ConstantTexture(value: val) }
        }
        if texNameRaw is String { unresolvedMaterialReferences += 1 }
        return ConstantTexture(value: defaultVal)
    }

    /// An index of refraction given as a spectrum: inline wavelength-value pairs, a named
    /// spectrum or a spectrum file. pbrt-v4 reads "eta" with GetOneSpectrum, evaluates it at
    /// the first wavelength and drops the others when it is not constant. Nil for a float
    /// or a float texture, which `getFloatTexture` covers.
    private func etaSpectrumTexture(name: String, params: [String: Any]) -> Texture<Spectrumf>? {
        guard let raw = paramValue(name, params: params), !(raw is Float) else { return nil }
        if let texName = raw as? String, namedFloatTextures[texName] != nil { return nil }
        return getSpectrumTexture(name: name, params: params, defaultVal: Spectrumf(constant: 1.5))
    }

    private func scalarValue(from spec: Spectrumf) -> Float {
        (spec.values[0] + spec.values[1] + spec.values[2]) / 3.0
    }
    
    private func getSpectrumTexture(name: String, params: [String: Any], defaultVal: Spectrumf) -> Texture<Spectrumf> {
        if let texName = paramValue(name, params: params) as? String {
            if let tex = namedSpectrumTextures[texName] {
                return tex
            }
            if let tex = namedFloatTextures[texName] {
                return FloatToSpectrumTexture(tex: tex)
            }
            if let spec = Spectrumf.getNamedSpectrum(texName) {
                return ConstantTexture(value: spec)
            }
            let resolvedPath: String
            if texName.hasPrefix("/") || texName.hasPrefix("http") {
                resolvedPath = texName
            } else if let b = baseURL {
                resolvedPath = b.deletingLastPathComponent().appendingPathComponent(texName).path
            } else {
                resolvedPath = texName
            }
            if let spec = Spectrumf.loadSPDSpectrum(from: resolvedPath) {
                return ConstantTexture(value: spec)
            }
            unresolvedMaterialReferences += 1
            diagnostics.log("[WARNING] getSpectrumTexture: '\(texName)' not found in namedSpectrumTextures, named spectra, or SPD files (param '\(name)'); falling back to default \(defaultVal)")
        } else if let val = paramValue(name, params: params) as? Spectrumf {
            return ConstantTexture(value: val)
        } else if let val = paramValue(name, params: params) as? Float {
            return ConstantTexture(value: Spectrumf(constant: val))
        }
        return ConstantTexture(value: defaultVal)
    }
    
    public func addTexture(name: String, type: String, texClass: String, params: [String: Any]) {
        if type == "spectrum" || type == "color" {
            let tex = makeSpectrumTexture(texClass: texClass, params: params)
            namedSpectrumTextures[name] = tex
        } else if type == "float" {
            var floatParams = params
            if name.lowercased().hasPrefix("alpha:") {
                floatParams["_mac_pbrt_channel"] = "alpha"
            }
            let tex = makeFloatTexture(texClass: texClass, params: floatParams)
            namedFloatTextures[name] = tex
        }
    }
    
    /// pbrt-v4 imagemap "filter" "point": the nearest texel, with no interpolation.
    private static func usesPointFilter(_ params: [String: Any]) -> Bool {
        (params["filter"] as? String)?.lowercased() == "point"
    }

    private func makeSpectrumTexture(texClass: String, params: [String: Any]) -> Texture<Spectrumf> {
        let mapping = textureMapping2D(from: params)
        let wrapMode = imageWrapMode(from: params)
        if texClass == "imagemap" {
            if let filename = params["filename"] as? String {
                let url: URL
                if filename.hasPrefix("/") || filename.hasPrefix("http") {
                    url = URL(string: filename) ?? URL(fileURLWithPath: filename)
                } else if let b = baseURL {
                    url = b.deletingLastPathComponent().appendingPathComponent(filename)
                } else {
                    url = URL(fileURLWithPath: filename)
                }
                let encoding = ImageTextureEncoding.parse(params["encoding"], filename: url.path)
                var tex: Texture<Spectrumf> = ImageTexture<Spectrumf>(mapping: mapping, filename: url.path, wrapMode: wrapMode, disableFiltering: disableTextureFiltering || Self.usesPointFilter(params), disableImageTextures: disableImageTextures, encoding: encoding) { spec in spec }
                if let scale = params["scale"] as? Float, scale != 1.0 {
                    tex = ScaleTexture<Spectrumf>(tex: tex, scale: ConstantTexture(value: Spectrumf(constant: scale)), multiply: { a, b in a * b })
                } else if let scaleSpec = params["scale"] as? Spectrumf {
                    tex = ScaleTexture<Spectrumf>(tex: tex, scale: ConstantTexture(value: scaleSpec), multiply: { a, b in a * b })
                }
                if (params["invert"] as? Bool) == true {
                    tex = InvertSpectrumTexture(tex: tex)
                }
                return tex
            }
        } else if texClass == "constant" {
            // pbrt-v4 SpectrumConstantTexture::Create: "value" may be any spectrum,
            // a named one included, and defaults to a constant 1.
            if let value = params["value"] as? Spectrumf {
                return ConstantTexture(value: value)
            }
            if params["value"] is String {
                return getSpectrumTexture(name: "value", params: params, defaultVal: Spectrumf(constant: 1.0))
            }
            return ConstantTexture(value: Spectrumf(constant: 1.0))
        } else if texClass == "scale" {
            let tex = getSpectrumTexture(name: "tex", params: params, defaultVal: Spectrumf(constant: 1.0))
            let scale = getSpectrumTexture(name: "scale", params: params, defaultVal: Spectrumf(constant: 1.0))
            return ScaleTexture<Spectrumf>(tex: tex, scale: scale, multiply: { a, b in a * b })
        } else if texClass == "checkerboard" {
            let tex1 = getSpectrumTexture(name: "tex1", params: params, defaultVal: Spectrumf(constant: 1.0))
            let tex2 = getSpectrumTexture(name: "tex2", params: params, defaultVal: Spectrumf(constant: 0.0))
            if (params["dimension"] as? Int) == 3 {
                return Checkerboard3DTexture<Spectrumf>(textureToWorld: state.graphicsState.currentTransform, tex1: tex1, tex2: tex2)
            }
            return CheckerboardTexture<Spectrumf>(mapping: mapping, tex1: tex1, tex2: tex2)
        } else if texClass == "dots" {
            let inside = getSpectrumTexture(name: "inside", params: params, defaultVal: Spectrumf(constant: 1.0))
            let outside = getSpectrumTexture(name: "outside", params: params, defaultVal: Spectrumf(constant: 0.0))
            // PBRT v4's Create() passes ("inside", "outside") to a constructor
            // declared (outsideDot, insideDot), so the "inside" value is what
            // it renders outside the dots. Match what pbrt actually renders.
            return DotsTexture<Spectrumf>(mapping: mapping, inside: outside, outside: inside)
        } else if texClass == "bilerp" {
            let v00 = (params["v00"] as? Spectrumf) ?? Spectrumf(constant: 0.0)
            let v01 = (params["v01"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            let v10 = (params["v10"] as? Spectrumf) ?? Spectrumf(constant: 0.0)
            let v11 = (params["v11"] as? Spectrumf) ?? Spectrumf(constant: 1.0)
            return BilerpTexture<Spectrumf>(mapping: mapping, v00: v00, v01: v01, v10: v10, v11: v11) { v00, v01, v10, v11, s, t in
                let sClamped = min(max(s, 0.0), 1.0)
                let tClamped = min(max(t, 0.0), 1.0)
                return v00 * ((1.0 - sClamped) * (1.0 - tClamped))
                    + v10 * (sClamped * (1.0 - tClamped))
                    + v01 * ((1.0 - sClamped) * tClamped)
                    + v11 * (sClamped * tClamped)
            }
        } else if texClass == "mix" {
            let tex1 = getSpectrumTexture(name: "tex1", params: params, defaultVal: Spectrumf(constant: 0.0))
            let tex2 = getSpectrumTexture(name: "tex2", params: params, defaultVal: Spectrumf(constant: 1.0))
            let amount = getFloatTexture(name: "amount", params: params, defaultVal: 0.5)
            return MixTexture<Spectrumf>(tex1: tex1, tex2: tex2, amount: amount, lerp: { t1, t2, a in
                t1 * (1.0 - a) + t2 * a
            })
        } else if texClass == "directionmix" {
            let tex1 = getSpectrumTexture(name: "tex1", params: params, defaultVal: Spectrumf(constant: 0.0))
            let tex2 = getSpectrumTexture(name: "tex2", params: params, defaultVal: Spectrumf(constant: 1.0))
            // PBRT v4: the direction is given in texture space (the CTM).
            let dir = state.graphicsState.currentTransform.apply((params["dir"] as? Vector3f) ?? Vector3f(0, 1, 0))
            return DirectionMixTexture<Spectrumf>(tex1: tex1, tex2: tex2, dir: dir, lerp: { t1, t2, a in
                // PBRT v4 DirectionMixTexture: amt * tex1 + (1 - amt) * tex2
                t1 * a + t2 * (1.0 - a)
            })
        } else if texClass == "marble" {
            let octaves = (params["octaves"] as? Int) ?? 8
            let roughness = (params["roughness"] as? Float) ?? 0.5
            let scale = (params["scale"] as? Float) ?? 1.0
            let variation = (params["variation"] as? Float) ?? 0.2
            return MarbleTexture(textureToWorld: state.graphicsState.currentTransform, octaves: octaves, omega: roughness, scale: scale, variation: variation)
        }
        warnUnimplemented("Spectrum Texture '\(texClass)'")
        return ConstantTexture(value: Spectrumf(constant: 0.5))
    }
    
    private func makeFloatTexture(texClass: String, params: [String: Any]) -> Texture<Float> {
        let mapping = textureMapping2D(from: params)
        let wrapMode = imageWrapMode(from: params)
        if texClass == "imagemap" {
            if let filename = params["filename"] as? String {
                let url: URL
                if filename.hasPrefix("/") || filename.hasPrefix("http") {
                    url = URL(string: filename) ?? URL(fileURLWithPath: filename)
                } else if let b = baseURL {
                    url = b.deletingLastPathComponent().appendingPathComponent(filename)
                } else {
                    url = URL(fileURLWithPath: filename)
                }
                // pbrt-v4 MIPMap::Bilerp<Float>: a four-channel image yields its alpha channel
                // (an all-opaque alpha is dropped at load), otherwise the mean of R, G and B.
                let channelHint: ImageTextureChannel
                var alphaUsesImageEncoding = false
                if (params["_mac_pbrt_channel"] as? String)?.lowercased() == "alpha" {
                    channelHint = .alpha
                } else if !disableImageTextures, imageHasMeaningfulAlpha(at: url.path) {
                    channelHint = .alpha
                    // pbrt-v4's Image::GetChannel decodes every 8-bit channel, alpha included,
                    // with the image's colour encoding.
                    alphaUsesImageEncoding = true
                } else {
                    channelHint = .average
                }
                let encoding: ImageTextureEncoding = (channelHint == .alpha && !alphaUsesImageEncoding) ? .linear : ImageTextureEncoding.parse(params["encoding"], filename: url.path)
                var tex: Texture<Float> = ImageTexture<Float>(mapping: mapping, filename: url.path, wrapMode: wrapMode, channelHint: channelHint, disableFiltering: disableTextureFiltering || Self.usesPointFilter(params), disableImageTextures: disableImageTextures, encoding: encoding) { spec in
                    switch channelHint {
                    case .alpha: return spec.values[3]
                    case .average: return (spec.values[0] + spec.values[1] + spec.values[2]) / 3
                    case .red: return spec.values[0]
                    }
                }
                if let scale = params["scale"] as? Float, scale != 1.0 {
                    tex = ScaleTexture<Float>(tex: tex, scale: ConstantTexture(value: scale), multiply: { a, b in a * b })
                }
                if (params["invert"] as? Bool) == true {
                    tex = InvertFloatTexture(tex: tex)
                }
                return tex
            }
        } else if texClass == "constant" {
            // pbrt-v4 FloatConstantTexture::Create: "value" defaults to 1.
            return ConstantTexture(value: (params["value"] as? Float) ?? 1.0)
        } else if texClass == "scale" {
            let tex = getFloatTexture(name: "tex", params: params, defaultVal: 1.0)
            let scale = getFloatTexture(name: "scale", params: params, defaultVal: 1.0)
            return ScaleTexture<Float>(tex: tex, scale: scale, multiply: { a, b in a * b })
        } else if texClass == "checkerboard" {
            let tex1 = getFloatTexture(name: "tex1", params: params, defaultVal: 1.0)
            let tex2 = getFloatTexture(name: "tex2", params: params, defaultVal: 0.0)
            if (params["dimension"] as? Int) == 3 {
                return Checkerboard3DTexture<Float>(textureToWorld: state.graphicsState.currentTransform, tex1: tex1, tex2: tex2)
            }
            return CheckerboardTexture<Float>(mapping: mapping, tex1: tex1, tex2: tex2)
        } else if texClass == "dots" {
            let inside = getFloatTexture(name: "inside", params: params, defaultVal: 1.0)
            let outside = getFloatTexture(name: "outside", params: params, defaultVal: 0.0)
            // PBRT v4's Create() passes ("inside", "outside") to a constructor
            // declared (outsideDot, insideDot), so the "inside" value is what
            // it renders outside the dots. Match what pbrt actually renders.
            return DotsTexture<Float>(mapping: mapping, inside: outside, outside: inside)
        } else if texClass == "bilerp" {
            let v00 = (params["v00"] as? Float) ?? 0.0
            let v01 = (params["v01"] as? Float) ?? 1.0
            let v10 = (params["v10"] as? Float) ?? 0.0
            let v11 = (params["v11"] as? Float) ?? 1.0
            return BilerpTexture<Float>(mapping: mapping, v00: v00, v01: v01, v10: v10, v11: v11) { v00, v01, v10, v11, s, t in
                let sClamped = min(max(s, 0.0), 1.0)
                let tClamped = min(max(t, 0.0), 1.0)
                return (1.0 - sClamped) * (1.0 - tClamped) * v00
                    + sClamped * (1.0 - tClamped) * v10
                    + (1.0 - sClamped) * tClamped * v01
                    + sClamped * tClamped * v11
            }
        } else if texClass == "mix" {
            let tex1 = getFloatTexture(name: "tex1", params: params, defaultVal: 0.0)
            let tex2 = getFloatTexture(name: "tex2", params: params, defaultVal: 1.0)
            let amount = getFloatTexture(name: "amount", params: params, defaultVal: 0.5)
            return MixTexture<Float>(tex1: tex1, tex2: tex2, amount: amount, lerp: { t1, t2, a in
                t1 * (1.0 - a) + t2 * a
            })
        } else if texClass == "directionmix" {
            let tex1 = getFloatTexture(name: "tex1", params: params, defaultVal: 0.0)
            let tex2 = getFloatTexture(name: "tex2", params: params, defaultVal: 1.0)
            // PBRT v4: the direction is given in texture space (the CTM).
            let dir = state.graphicsState.currentTransform.apply((params["dir"] as? Vector3f) ?? Vector3f(0, 1, 0))
            return DirectionMixTexture<Float>(tex1: tex1, tex2: tex2, dir: dir, lerp: { t1, t2, a in
                // PBRT v4 DirectionMixTexture: amt * tex1 + (1 - amt) * tex2
                t1 * a + t2 * (1.0 - a)
            })
        } else if texClass == "wrinkled" {
            let octaves = (params["octaves"] as? Int) ?? 8
            let roughness = (params["roughness"] as? Float) ?? 0.5
            return WrinkledTexture(textureToWorld: state.graphicsState.currentTransform, octaves: octaves, omega: roughness)
        } else if texClass == "fbm" {
            let octaves = (params["octaves"] as? Int) ?? 8
            let roughness = (params["roughness"] as? Float) ?? 0.5
            return FBmTexture(textureToWorld: state.graphicsState.currentTransform, octaves: octaves, omega: roughness)
        } else if texClass == "windy" {
            return WindyTexture(textureToWorld: state.graphicsState.currentTransform)
        }
        warnUnimplemented("Float Texture '\(texClass)'")
        return ConstantTexture(value: 1.0)
    }
    
    private func textureCoordinates(from params: [String: Any]) -> [(u: Float, v: Float)]? {
        for key in ["uv", "st"] {
            if let uv = params[key] as? [(u: Float, v: Float)] {
                return uv
            }
            if let uv = params[key] as? (u: Float, v: Float) {
                return [uv]
            }
            if let values = params[key] as? [Float] {
                var uv: [(u: Float, v: Float)] = []
                uv.reserveCapacity(values.count / 2)
                for i in stride(from: 0, to: values.count - 1, by: 2) {
                    uv.append((values[i], values[i + 1]))
                }
                if !uv.isEmpty {
                    return uv
                }
            }
        }
        return nil
    }

    /// pbrt-v4 creates one area light per shape — every triangle of a mesh, every patch of a
    /// bilinear mesh — and normalises "power" by that shape's own area, so each triangle
    /// emits the full power. Returns one single-shape parameter set per triangle or patch,
    /// or nil when the shape needs no splitting.
    private func perShapePowerPieces(type: String, params: [String: Any]) -> [[String: Any]]? {
        let verticesPerShape: Int
        switch type {
        case "trianglemesh": verticesPerShape = 3
        case "bilinearmesh": verticesPerShape = 4
        default: return nil
        }
        guard let indices = params["indices"] as? [Int],
              let points = params["P"] as? [Point3f],
              indices.count > verticesPerShape,
              indices.count % verticesPerShape == 0,
              indices.allSatisfy({ $0 >= 0 && $0 < points.count }) else {
            return nil
        }
        let shapeCount = indices.count / verticesPerShape
        guard shapeCount <= 4096 else {
            diagnostics.log("Warning: area light \"power\" on a mesh of \(shapeCount) shapes is normalised by the whole mesh's area; pbrt-v4 normalises per shape.")
            return nil
        }
        let uvTuples = textureCoordinates(from: params)
        let normals = params["N"] as? [Normal3f]
        let tangents = params["S"] as? [Vector3f]
        var pieces: [[String: Any]] = []
        pieces.reserveCapacity(shapeCount)
        for shape in 0..<shapeCount {
            let corner = indices[(shape * verticesPerShape)..<((shape + 1) * verticesPerShape)]
            var piece = params
            piece["indices"] = Array(0..<verticesPerShape)
            piece["P"] = corner.map { points[$0] }
            if let normals, normals.count == points.count { piece["N"] = corner.map { normals[$0] } }
            if let tangents, tangents.count == points.count { piece["S"] = corner.map { tangents[$0] } }
            piece["st"] = nil
            if let uvTuples, uvTuples.count == points.count {
                piece["uv"] = corner.map { uvTuples[$0] }
            } else {
                piece["uv"] = nil
            }
            piece["faceIndices"] = nil
            pieces.append(piece)
        }
        return pieces
    }

    /// Port of pbrt-v4 `TriQuadMesh::Displace` as used for `plymesh` with a
    /// `displacement` texture: split every edge longer than `edgeLength` (measured
    /// after the object transform) at its midpoint, move each vertex along its normal
    /// by the texture value, then recompute the normals. Returns nil without uvs.
    static func displacedMesh(_ mesh: TriangleMesh, displacement: Texture<Float>, edgeLength: Float,
                              objectToWorld: Transform, reverseOrientation: Bool) -> TriangleMesh? {
        guard let meshUV = mesh.uv, meshUV.count == mesh.p.count, edgeLength > 0 else { return nil }
        var p = mesh.p.map { $0.toSIMD3() }
        var uv = meshUV.map { simd_float2($0.u, $0.v) }

        func computeNormals(_ indices: [Int]) -> [simd_float3] {
            var n = [simd_float3](repeating: .zero, count: p.count)
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = indices[i], b = indices[i + 1], c = indices[i + 2]
                let vn = simd_cross(p[b] - p[a], p[c] - p[b])
                if simd_length_squared(vn) > 0 {
                    let unit = simd_normalize(vn)
                    n[a] += unit; n[b] += unit; n[c] += unit
                }
            }
            return n.map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 }
        }

        var n: [simd_float3]
        if let meshN = mesh.n, meshN.count == mesh.p.count {
            n = meshN.map { simd_float3($0.x, $0.y, $0.z) }
        } else {
            n = computeNormals(mesh.vertexIndices)
        }

        var worldP = p.map { objectToWorld.apply(Point3f($0.x, $0.y, $0.z)).toSIMD3() }
        var edgeSplit: [UInt64: Int] = [:]
        var out: [Int] = []
        out.reserveCapacity(mesh.vertexIndices.count)
        // Explicit stack instead of pbrt's recursion; children are pushed so that they
        // are emitted in the same order.
        var stack: [(Int, Int, Int)] = []
        for i in stride(from: mesh.vertexIndices.count - 3, through: 0, by: -3) {
            stack.append((mesh.vertexIndices[i], mesh.vertexIndices[i + 1], mesh.vertexIndices[i + 2]))
        }
        let maxVertices = 50_000_000
        while let (v0, v1, v2) = stack.popLast() {
            let d01 = simd_distance(worldP[v0], worldP[v1])
            let d12 = simd_distance(worldP[v1], worldP[v2])
            let d20 = simd_distance(worldP[v2], worldP[v0])
            if (d01 < edgeLength && d12 < edgeLength && d20 < edgeLength) || p.count >= maxVertices {
                out.append(v0); out.append(v1); out.append(v2)
                continue
            }
            // Order so that the first two vertices span the longest edge.
            let v: (Int, Int, Int)
            if d01 > d12 {
                v = d01 > d20 ? (v0, v1, v2) : (v2, v0, v1)
            } else {
                v = d12 > d20 ? (v1, v2, v0) : (v2, v0, v1)
            }
            let lo = min(v.0, v.1), hi = max(v.0, v.1)
            let key = (UInt64(lo) << 32) | UInt64(hi)
            let vmid: Int
            if let existing = edgeSplit[key] {
                vmid = existing
            } else {
                vmid = p.count
                edgeSplit[key] = vmid
                p.append((p[v.0] + p[v.1]) * 0.5)
                worldP.append(objectToWorld.apply(Point3f(p[vmid].x, p[vmid].y, p[vmid].z)).toSIMD3())
                let nn = n[v.0] + n[v.1]
                n.append(simd_length_squared(nn) > 0 ? simd_normalize(nn) : nn)
                uv.append((uv[v.0] + uv[v.1]) * 0.5)
            }
            stack.append((vmid, v.1, v.2))
            stack.append((v.0, vmid, v.2))
        }

        for i in 0..<p.count {
            let si = SurfaceInteraction(p: Point3f(p[i].x, p[i].y, p[i].z),
                                        n: Normal3f(n[i].x, n[i].y, n[i].z),
                                        wo: Vector3f(0, 0, 1), uv: (u: uv[i].x, v: uv[i].y),
                                        dpdu: Vector3f(0, 0, 0), dpdv: Vector3f(0, 0, 0),
                                        dndu: Normal3f(0, 0, 0), dndv: Normal3f(0, 0, 0), time: 0)
            p[i] += displacement.evaluate(si: si) * n[i]
        }
        let finalN = computeNormals(out)
        return TriangleMesh(nTriangles: out.count / 3, nVertices: p.count, vertexIndices: out,
                            p: p.map { Point3f($0.x, $0.y, $0.z) },
                            n: finalN.map { Normal3f($0.x, $0.y, $0.z) },
                            uv: uv.map { (u: $0.x, v: $0.y) },
                            reverseOrientation: reverseOrientation)
    }

    public func addShape(type: String, params suppliedParams: [String: Any]) {
        var params = suppliedParams
        // pbrt-v4 Shape::Create "trianglemesh": without "indices", three points are one
        // triangle.
        if type == "trianglemesh", params["indices"] == nil,
           let points = params["P"] as? [Point3f], points.count == 3 {
            params["indices"] = [0, 1, 2]
        }
        // pbrt-v4 BasicSceneBuilder::Shape: "Area lights not supported with object
        // instancing". Shapes inside ObjectBegin/ObjectEnd are plain geometry.
        // The same function also drops the light of a shape whose material is "interface":
        // "Ignoring area light specification for shape with \"interface\" material."
        let interfaceAreaLight = isNullMaterialName(state.graphicsState.currentMaterial)
        let instancedAreaLight = (activeInstanceName != nil || interfaceAreaLight)
            ? state.graphicsState.currentAreaLight : nil
        if instancedAreaLight != nil {
            if activeInstanceName != nil {
                warnUnimplemented("AreaLightSource inside ObjectBegin (pbrt ignores it; the shape will not emit)")
            } else {
                diagnostics.log("Warning: ignoring area light on a shape with \"interface\" material (as pbrt does)")
            }
            state.graphicsState.currentAreaLight = nil
        }
        defer {
            if let instancedAreaLight { state.graphicsState.currentAreaLight = instancedAreaLight }
        }
        if let lightParams = state.graphicsState.currentAreaLight, lightParams["power"] != nil,
           let pieces = perShapePowerPieces(type: type, params: params) {
            for piece in pieces { addShape(type: type, params: piece) }
            return
        }
        var shape: Shape?
        let currentTransform = state.graphicsState.currentTransform
        
        if verboseParseLogging { diagnostics.log(.debug, "Parsing shape: \(type)") }
        
        switch type {
        case "sphere":
            let radius = (params["radius"] as? Float) ?? 1.0
            let zMin = (params["zmin"] as? Float) ?? -radius
            let zMax = (params["zmax"] as? Float) ?? radius
            let phiMax = (params["phimax"] as? Float) ?? 360.0
            shape = Sphere(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                radius: radius,
                zMin: zMin,
                zMax: zMax,
                phiMax: phiMax
            )
        case "cylinder":
            let radius = (params["radius"] as? Float) ?? 1.0
            let zMin = (params["zmin"] as? Float) ?? -1.0
            let zMax = (params["zmax"] as? Float) ?? 1.0
            let phiMax = (params["phimax"] as? Float) ?? 360.0
            shape = Cylinder(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                radius: radius,
                zMin: zMin,
                zMax: zMax,
                phiMax: phiMax
            )
        case "disk":
            let height = (params["height"] as? Float) ?? 0.0
            let radius = (params["radius"] as? Float) ?? 1.0
            let innerRadius = (params["innerradius"] as? Float) ?? 0.0
            let phiMax = (params["phimax"] as? Float) ?? 360.0
            shape = Disk(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                height: height,
                radius: radius,
                innerRadius: innerRadius,
                phiMax: phiMax
            )
        case "cone":
            let radius = (params["radius"] as? Float) ?? 1.0
            let height = (params["height"] as? Float) ?? 1.0
            let phiMax = (params["phimax"] as? Float) ?? 360.0
            shape = Cone(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                radius: radius,
                height: height,
                phiMax: phiMax
            )
        case "paraboloid":
            let radius = (params["radius"] as? Float) ?? 1.0
            let zMin = (params["zmin"] as? Float) ?? 0.0
            let zMax = (params["zmax"] as? Float) ?? 1.0
            let phiMax = (params["phimax"] as? Float) ?? 360.0
            shape = Paraboloid(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                radius: radius,
                zMin: zMin,
                zMax: zMax,
                phiMax: phiMax
            )
        case "hyperboloid":
            let p1 = (params["p1"] as? Point3f) ?? Point3f(0, 0, 0)
            let p2 = (params["p2"] as? Point3f) ?? Point3f(1, 1, 1)
            let phiMax = (params["phimax"] as? Float) ?? 360.0
            shape = Hyperboloid(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                p1: p1,
                p2: p2,
                phiMax: phiMax
            )
        case "bilinearmesh":
            if verboseParseLogging { diagnostics.log(.debug, "Parsing bilinearmesh") }
            var indices = params["indices"] as? [Int]
            guard var points = params["P"] as? [Point3f] else {
                diagnostics.log("Warning: Missing 'P' arrays in bilinear mesh")
                return
            }
            
            // Implicit indices if omitted
            if indices == nil {
                if points.count == 4 {
                    indices = [0, 1, 2, 3]
                } else {
                    diagnostics.log("Error: Vertex indices 'indices' must be provided with bilinear patch mesh shape if points.count != 4.")
                    return
                }
            }
            
            guard var validIndices = indices else { return }
            
            // pbrt-v4 BilinearPatch::CreateMesh drops the excess indices.
            if validIndices.count % 4 != 0 {
                diagnostics.log("Warning: Bilinear mesh indices count \(validIndices.count) is not a multiple of 4. Discarding \(validIndices.count % 4) excess.")
                validIndices.removeLast(validIndices.count % 4)
            }
            // Nothing left to draw. pbrt-v4 stops with "unable to create shape"; skip
            // the shape so the rest of the scene still renders.
            guard !validIndices.isEmpty else {
                diagnostics.log("Error: Bilinear mesh has no complete patch. Skipping this shape.")
                return
            }
            
            guard validIndices.allSatisfy({ $0 >= 0 && $0 < points.count }) else {
                diagnostics.log("Error: Bilinear mesh has a vertex index outside its 'P' array.")
                return
            }

            // pbrt-v4 BilinearPatch: each patch is the bilinear surface through its four
            // corners, shaded with the surface's own normal (or the interpolated "N") and
            // textured with the interpolated "uv", or the patch's own (u, v) without one.
            var triIndices: [Int] = []
            var patchNormals = params["N"] as? [Normal3f]
            if patchNormals?.count != points.count { patchNormals = nil }
            var triUVs = textureCoordinates(from: params)
            if triUVs?.count != points.count { triUVs = nil }
            BilinearPatchTessellation.append(quadIndices: validIndices,
                                             p: &points,
                                             n: &patchNormals,
                                             uv: &triUVs,
                                             triIndices: &triIndices)

            let nTriangles = triIndices.count / 3
            let mesh = TriangleMesh(
                nTriangles: nTriangles,
                nVertices: points.count,
                vertexIndices: triIndices,
                p: points,
                n: patchNormals,
                uv: triUVs,
                reverseOrientation: state.graphicsState.reverseOrientation
            )
            
            let material = currentMaterialForShape(params: params)

            var areaEmission: Spectrumf? = nil
            var areaTwoSided = false
            var areaEmissionInfo: AreaLightEmissionInfo? = nil
            if let lightParams = state.graphicsState.currentAreaLight {
                let area = (lightParams["power"] != nil) ? meshArea(mesh, transform: currentTransform) : Float(0)
                areaEmissionInfo = areaLightEmission(params: lightParams, shapeArea: area)
                areaEmission = areaEmissionInfo?.L
                areaTwoSided = areaEmissionInfo?.twoSided ?? false
            }

            let meshPrim = MeshPrimitive(mesh: mesh,
                                         material: material,
                                         objectToWorld: currentTransform,
                                         worldToObject: currentTransform.inverse(),
                                         insideMedium: state.graphicsState.currentInsideMedium,
                                         outsideMedium: state.graphicsState.currentOutsideMedium,
                                         areaLightEmission: areaEmission,
                                         areaLightTwoSided: areaTwoSided,
                                         areaLightEmissionImage: areaEmissionInfo?.image,
                                         areaLightImageScale: areaEmissionInfo?.imageScale,
                                         areaLightBlackbodyTemperature: areaEmissionInfo?.blackbodyTemperature ?? 0,
                                         areaLightBlackbodyScale: areaEmissionInfo?.blackbodyScale ?? 0)
            if activeInstanceName == nil {
                appendTriangleAreaLights(for: mesh,
                                         objectToWorld: currentTransform,
                                         worldToObject: currentTransform.inverse(),
                                         emission: areaEmission,
                                         twoSided: areaTwoSided,
                                         emissionImage: areaEmissionInfo?.image,
                                         imageScale: areaEmissionInfo?.imageScale)
            }

            if let activeInstance = activeInstanceName {
                instancedPrimitives[activeInstance, default: []].append(meshPrim)
            } else {
                primitives.append(meshPrim)
            }
            
            return
        case "curve":
            if verboseParseLogging { diagnostics.log(.debug, "Parsing curve") }
            let curveType = (params["type"] as? String) ?? "flat"
            let basis = (params["basis"] as? String) ?? "bezier"
            guard let rawP = params["P"] as? [Point3f] else {
                diagnostics.log("Warning: Missing 'P' array in curve")
                return
            }

            // PBRT v4 Curve::Create: "width" (default 1) is the default for
            // both "width0" and "width1".
            func curveFloat(_ name: String) -> Float? {
                if let v = params[name] as? Float { return v }
                if let v = params[name] as? [Float], let first = v.first { return first }
                return nil
            }
            let baseWidth = curveFloat("width") ?? 1.0
            let widthArray: [Float] = [curveFloat("width0") ?? baseWidth,
                                       curveFloat("width1") ?? baseWidth]

            let degree: Int
            if let d = params["degree"] as? Int {
                degree = d
            } else if let d = params["degree"] as? [Int], let first = d.first {
                degree = first
            } else {
                degree = 3
            }
            guard degree == 2 || degree == 3 else {
                diagnostics.log("Error: Invalid curve degree \(degree): only degree 2 and 3 curves are supported.")
                return
            }
            guard basis == "bezier" || basis == "bspline" else {
                diagnostics.log("Error: Invalid curve basis \"\(basis)\": only \"bezier\" and \"bspline\" are supported.")
                return
            }

            // Convert every segment to cubic Bezier control points, as PBRT v4
            // does, and store them as one chain of 3n+1 points.
            func mix(_ t: Float, _ a: Point3f, _ b: Point3f) -> Point3f {
                return Point3f(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
            }
            func elevate(_ c: [Point3f]) -> [Point3f] {
                return [c[0], mix(2.0 / 3.0, c[0], c[1]), mix(1.0 / 3.0, c[1], c[2]), c[2]]
            }
            var segments: [[Point3f]] = []
            if basis == "bezier" {
                guard rawP.count >= degree + 1, (rawP.count - 1 - degree) % degree == 0 else {
                    diagnostics.log("Error: Invalid number of curve control points \(rawP.count) for the degree \(degree) Bezier basis.")
                    return
                }
                let nSegments = (rawP.count - 1) / degree
                for seg in 0..<nSegments {
                    let o = seg * degree
                    segments.append(degree == 2 ? elevate(Array(rawP[o..<(o + 3)])) : Array(rawP[o..<(o + 4)]))
                }
            } else {
                guard rawP.count >= degree + 1 else {
                    diagnostics.log("Error: Invalid number of curve control points \(rawP.count) for the degree \(degree) b-spline basis.")
                    return
                }
                for o in 0..<(rawP.count - degree) {
                    if degree == 2 {
                        segments.append(elevate([mix(0.5, rawP[o], rawP[o + 1]), rawP[o + 1], mix(0.5, rawP[o + 1], rawP[o + 2])]))
                    } else {
                        let p122 = mix(2.0 / 3.0, rawP[o], rawP[o + 1])
                        let p223 = mix(1.0 / 3.0, rawP[o + 1], rawP[o + 2])
                        let p233 = mix(2.0 / 3.0, rawP[o + 1], rawP[o + 2])
                        let p334 = mix(1.0 / 3.0, rawP[o + 2], rawP[o + 3])
                        segments.append([mix(0.5, p122, p223), p223, p233, mix(0.5, p233, p334)])
                    }
                }
            }
            var P: [Point3f] = []
            P.reserveCapacity(segments.count * 3 + 1)
            for (i, seg) in segments.enumerated() {
                P.append(contentsOf: i == 0 ? seg : Array(seg.dropFirst()))
            }

            // pbrt-v4 Curve::Create: a ribbon needs one normal per segment end; other
            // curve types ignore "N".
            var curveNormals: [Normal3f] = []
            if curveType == "ribbon" {
                guard let normals = params["N"] as? [Normal3f], !normals.isEmpty else {
                    diagnostics.log("Error: Must provide normals \"N\" at curve endpoints with ribbon curves.")
                    return
                }
                guard normals.count == segments.count + 1 else {
                    diagnostics.log("Error: Invalid number of normals \(normals.count): must provide \(segments.count + 1) normals for ribbon curves with \(segments.count) segments.")
                    return
                }
                curveNormals = normals
            } else if params["N"] != nil {
                diagnostics.log("Warning: Curve normals are only used with \"ribbon\" type curves. Discarding.")
            }

            shape = Curve(
                objectToWorld: currentTransform,
                worldToObject: currentTransform.inverse(),
                reverseOrientation: state.graphicsState.reverseOrientation,
                type: curveType,
                basis: "bezier",
                p: P,
                width: widthArray,
                n: curveNormals
            )
        case "trianglemesh":
            if verboseParseLogging { diagnostics.log(.debug, "Parsing trianglemesh") }
            // 1. Extract raw arrays
            if var indices = params["indices"] as? [Int],
               let points = params["P"] as? [Point3f] {
                
                // 2. Validate data, as pbrt-v4 Triangle::CreateMesh does: excess indices
                // are dropped, and "N" and "uv" whose count differs from "P" are discarded.
                if indices.count % 3 != 0 {
                    diagnostics.log("Warning: Triangle mesh indices count \(indices.count) is not a multiple of 3. Discarding \(indices.count % 3) excess.")
                    indices.removeLast(indices.count % 3)
                }
                // Nothing left to draw. pbrt-v4 stops with "unable to create shape"; skip
                // the shape so the rest of the scene still renders.
                guard !indices.isEmpty else {
                    diagnostics.log("Error: trianglemesh has no complete triangle. Skipping this shape.")
                    return
                }
                guard indices.allSatisfy({ $0 >= 0 && $0 < points.count }) else {
                    diagnostics.log("Error: trianglemesh has a vertex index outside its \"P\" array (\(points.count) values). Discarding this mesh.")
                    return
                }
                var meshNormals = params["N"] as? [Normal3f]
                if let normals = meshNormals, normals.count != points.count {
                    diagnostics.log("Warning: Number of \"N\"s for triangle mesh must match \"P\"s. Discarding \"N\"s.")
                    meshNormals = nil
                }
                var meshUVs = textureCoordinates(from: params)
                if let uvs = meshUVs, uvs.count != points.count {
                    diagnostics.log("Warning: Number of \"uv\"s for triangle mesh must match \"P\"s. Discarding uvs.")
                    meshUVs = nil
                }
                
                let nTriangles = indices.count / 3
                let mesh = TriangleMesh(
                    nTriangles: nTriangles,
                    nVertices: points.count,
                    vertexIndices: indices,
                    p: points,
                    n: meshNormals,
                    uv: meshUVs,
                    reverseOrientation: state.graphicsState.reverseOrientation
                )
                if let tangents = params["S"] as? [Vector3f], tangents.count == points.count {
                    mesh.s = tangents
                }
                
                let material = currentMaterialForShape(params: params)
                
                var areaEmission: Spectrumf? = nil
                var areaTwoSided = false
                var areaEmissionInfo: AreaLightEmissionInfo? = nil
                if let lightParams = state.graphicsState.currentAreaLight {
                    let area = (lightParams["power"] != nil) ? meshArea(mesh, transform: currentTransform) : Float(0)
                    areaEmissionInfo = areaLightEmission(params: lightParams, shapeArea: area)
                    areaEmission = areaEmissionInfo?.L
                    areaTwoSided = areaEmissionInfo?.twoSided ?? false
                }

                let meshPrim = MeshPrimitive(mesh: mesh,
                                             material: material,
                                             objectToWorld: currentTransform,
                                             worldToObject: currentTransform.inverse(),
                                             insideMedium: state.graphicsState.currentInsideMedium,
                                             outsideMedium: state.graphicsState.currentOutsideMedium,
                                             areaLightEmission: areaEmission,
                                             areaLightTwoSided: areaTwoSided,
                                             areaLightEmissionImage: areaEmissionInfo?.image,
                                             areaLightImageScale: areaEmissionInfo?.imageScale,
                                             areaLightBlackbodyTemperature: areaEmissionInfo?.blackbodyTemperature ?? 0,
                                             areaLightBlackbodyScale: areaEmissionInfo?.blackbodyScale ?? 0)
                if activeInstanceName == nil {
                    appendTriangleAreaLights(for: mesh,
                                             objectToWorld: currentTransform,
                                             worldToObject: currentTransform.inverse(),
                                             emission: areaEmission,
                                             twoSided: areaTwoSided,
                                             emissionImage: areaEmissionInfo?.image,
                                             imageScale: areaEmissionInfo?.imageScale)
                }
                
                if let activeInstance = activeInstanceName {
                    instancedPrimitives[activeInstance, default: []].append(meshPrim)
                } else {
                    primitives.append(meshPrim)
                }
                
                if primitives.count % 100_000 == 0 {
                    diagnostics.log(.debug, "[Memory Tracker] SceneBuilder holds \(primitives.count) primitives so far...")
                }
                
                // 4. Return early since we process an array of shapes rather than a single shape
                return
            } else {
                diagnostics.log("Warning: Missing 'indices' or 'P' arrays in triangle mesh")
                return
            }
        case "plymesh":
            guard let filename = params["filename"] as? String else {
                recordAssetError("Missing filename for plymesh.")
                return
            }
            
            let url: URL
            if filename.hasPrefix("/") {
                url = URL(fileURLWithPath: filename)
            } else if let baseURL = self.baseURL {
                url = baseURL.deletingLastPathComponent().appendingPathComponent(filename)
            } else {
                url = URL(fileURLWithPath: filename)
            }
            
            let plyDisplacement: Texture<Float>? = (paramValue("displacement", params: params) as? String)
                .flatMap { namedFloatTextures[$0] }
            if paramValue("displacement", params: params) != nil && plyDisplacement == nil {
                diagnostics.log("[Shape] plymesh displacement texture not found; mesh left undisplaced.")
            }
            guard let parsedPLY = PLYParser.parseWithFaces(url: url,
                                                           reverseOrientation: plyDisplacement == nil && state.graphicsState.reverseOrientation,
                                                           quadsAsPatches: plyDisplacement == nil) else {
                recordAssetError("Failed to read PLY mesh at \(url.path).")
                return
            }
            var mesh = parsedPLY.mesh
            var trianglesPerFace = parsedPLY.trianglesPerFace
            if let plyDisplacement {
                let edgeLength = (params["edgelength"] as? Float) ?? 1.0
                if let displaced = Self.displacedMesh(mesh, displacement: plyDisplacement, edgeLength: edgeLength,
                                                      objectToWorld: currentTransform,
                                                      reverseOrientation: state.graphicsState.reverseOrientation) {
                    mesh = displaced
                    trianglesPerFace = [Int](repeating: 1, count: displaced.nTriangles)
                } else {
                    diagnostics.log("[Shape] plymesh displacement needs vertex uvs (as in pbrt); mesh left undisplaced.")
                    if state.graphicsState.reverseOrientation {
                        mesh = TriangleMesh(nTriangles: mesh.nTriangles, nVertices: mesh.nVertices,
                                            vertexIndices: mesh.vertexIndices, p: mesh.p, n: mesh.n, uv: mesh.uv,
                                            reverseOrientation: true)
                    }
                }
            }
            
            let material = currentMaterialForShape(params: params)
            if verboseParseLogging { diagnostics.log(.debug, "Binding PLYMesh to material: \(state.graphicsState.currentMaterial) -> \(String(describing: material)), alpha=\(material?.alphaTexture != nil)") }

            // pbrt-v4 makes every triangle and every quad of the file a shape with an area
            // light of its own, so "power" is emitted by each face, not by the mesh.
            var emitterMeshes = [mesh]
            if state.graphicsState.currentAreaLight?["power"] != nil, trianglesPerFace.count > 1,
               trianglesPerFace.reduce(0, +) == mesh.nTriangles {
                if trianglesPerFace.count <= 4096 {
                    emitterMeshes.removeAll(keepingCapacity: true)
                    var firstTriangle = 0
                    for count in trianglesPerFace {
                        emitterMeshes.append(mesh.subMesh(firstTriangle: firstTriangle, triangleCount: count))
                        firstTriangle += count
                    }
                } else {
                    diagnostics.log("Warning: area light \"power\" on a PLY mesh of \(trianglesPerFace.count) faces is normalised by the whole mesh's area; pbrt-v4 normalises per face.")
                }
            }
            for mesh in emitterMeshes {
                var areaEmission: Spectrumf? = nil
                var areaTwoSided = false
                var areaEmissionInfo: AreaLightEmissionInfo? = nil
                if let lightParams = state.graphicsState.currentAreaLight {
                    let area = (lightParams["power"] != nil) ? meshArea(mesh, transform: currentTransform) : Float(0)
                    areaEmissionInfo = areaLightEmission(params: lightParams, shapeArea: area)
                    areaEmission = areaEmissionInfo?.L
                    areaTwoSided = areaEmissionInfo?.twoSided ?? false
                }
                let meshPrim = MeshPrimitive(mesh: mesh,
                                             material: material,
                                             objectToWorld: currentTransform,
                                             worldToObject: currentTransform.inverse(),
                                             insideMedium: state.graphicsState.currentInsideMedium,
                                             outsideMedium: state.graphicsState.currentOutsideMedium,
                                             areaLightEmission: areaEmission,
                                             areaLightTwoSided: areaTwoSided,
                                             areaLightEmissionImage: areaEmissionInfo?.image,
                                             areaLightImageScale: areaEmissionInfo?.imageScale,
                                             areaLightBlackbodyTemperature: areaEmissionInfo?.blackbodyTemperature ?? 0,
                                             areaLightBlackbodyScale: areaEmissionInfo?.blackbodyScale ?? 0)
                if activeInstanceName == nil {
                    appendTriangleAreaLights(for: mesh,
                                             objectToWorld: currentTransform,
                                             worldToObject: currentTransform.inverse(),
                                             emission: areaEmission,
                                             twoSided: areaTwoSided,
                                             emissionImage: areaEmissionInfo?.image,
                                             imageScale: areaEmissionInfo?.imageScale)
                }
            
                if let activeInstance = activeInstanceName {
                    instancedPrimitives[activeInstance, default: []].append(meshPrim)
                } else {
                    primitives.append(meshPrim)
                }
            
            }

            if primitives.count % 100_000 == 0 {
                diagnostics.log(.debug, "[Memory Tracker] SceneBuilder holds \(primitives.count) primitives so far...")
            }
            
            return
        case "loopsubdiv":
            let nLevels = (params["levels"] as? Int) ?? (params["nlevels"] as? Int) ?? 3
            guard let loopIndices = params["indices"] as? [Int],
                  let loopPoints = params["P"] as? [Point3f] else {
                diagnostics.log("Warning: Missing 'indices' or 'P' for loopsubdiv")
                return
            }
            let mesh = loopSubdivide(
                nLevels: nLevels,
                indices: loopIndices,
                points: loopPoints,
                reverseOrientation: state.graphicsState.reverseOrientation
            )

            let material = currentMaterialForShape(params: params)

            // pbrt-v4 turns the subdivided surface into a triangle mesh, and every triangle
            // into a shape with an area light of its own, so "power" is emitted by each
            // triangle, not by the mesh.
            var emitterMeshes = [mesh]
            if let power = state.graphicsState.currentAreaLight?["power"] as? Float, power > 0, mesh.nTriangles > 1 {
                if mesh.nTriangles <= 4096 {
                    emitterMeshes = (0..<mesh.nTriangles).map { mesh.subMesh(firstTriangle: $0, triangleCount: 1) }
                } else {
                    diagnostics.log("Warning: area light \"power\" on a loopsubdiv mesh of \(mesh.nTriangles) triangles is normalised by the whole mesh's area; pbrt-v4 normalises per triangle.")
                }
            }
            for mesh in emitterMeshes {
                var areaEmission: Spectrumf? = nil
                var areaTwoSided = false
                var areaEmissionInfo: AreaLightEmissionInfo? = nil
                if let lightParams = state.graphicsState.currentAreaLight {
                    let area = (lightParams["power"] != nil) ? meshArea(mesh, transform: currentTransform) : Float(0)
                    areaEmissionInfo = areaLightEmission(params: lightParams, shapeArea: area)
                    areaEmission = areaEmissionInfo?.L
                    areaTwoSided = areaEmissionInfo?.twoSided ?? false
                }

                let meshPrim = MeshPrimitive(mesh: mesh,
                                             material: material,
                                             objectToWorld: currentTransform,
                                             worldToObject: currentTransform.inverse(),
                                             insideMedium: state.graphicsState.currentInsideMedium,
                                             outsideMedium: state.graphicsState.currentOutsideMedium,
                                             areaLightEmission: areaEmission,
                                             areaLightTwoSided: areaTwoSided,
                                             areaLightEmissionImage: areaEmissionInfo?.image,
                                             areaLightImageScale: areaEmissionInfo?.imageScale,
                                             areaLightBlackbodyTemperature: areaEmissionInfo?.blackbodyTemperature ?? 0,
                                             areaLightBlackbodyScale: areaEmissionInfo?.blackbodyScale ?? 0)
                if activeInstanceName == nil {
                    appendTriangleAreaLights(for: mesh,
                                             objectToWorld: currentTransform,
                                             worldToObject: currentTransform.inverse(),
                                             emission: areaEmission,
                                             twoSided: areaTwoSided,
                                             emissionImage: areaEmissionInfo?.image,
                                             imageScale: areaEmissionInfo?.imageScale)
                }

                if let activeInstance = activeInstanceName {
                    instancedPrimitives[activeInstance, default: []].append(meshPrim)
                } else {
                    primitives.append(meshPrim)
                }
            }
            return
        case "nurbs":
            guard let mesh = buildNURBSMesh(params: params,
                                            reverseOrientation: state.graphicsState.reverseOrientation) else {
                diagnostics.log("Warning: Failed to tessellate nurbs shape")
                return
            }

            let material = currentMaterialForShape(params: params)

            var areaEmission: Spectrumf? = nil
            var areaTwoSided = false
            var areaEmissionInfo: AreaLightEmissionInfo? = nil
            if let lightParams = state.graphicsState.currentAreaLight {
                let area = (lightParams["power"] != nil) ? meshArea(mesh, transform: currentTransform) : Float(0)
                areaEmissionInfo = areaLightEmission(params: lightParams, shapeArea: area)
                areaEmission = areaEmissionInfo?.L
                areaTwoSided = areaEmissionInfo?.twoSided ?? false
            }

            let meshPrim = MeshPrimitive(mesh: mesh,
                                         material: material,
                                         objectToWorld: currentTransform,
                                         worldToObject: currentTransform.inverse(),
                                         insideMedium: state.graphicsState.currentInsideMedium,
                                         outsideMedium: state.graphicsState.currentOutsideMedium,
                                         areaLightEmission: areaEmission,
                                         areaLightTwoSided: areaTwoSided,
                                         areaLightEmissionImage: areaEmissionInfo?.image,
                                         areaLightImageScale: areaEmissionInfo?.imageScale,
                                         areaLightBlackbodyTemperature: areaEmissionInfo?.blackbodyTemperature ?? 0,
                                         areaLightBlackbodyScale: areaEmissionInfo?.blackbodyScale ?? 0)
            if activeInstanceName == nil {
                appendTriangleAreaLights(for: mesh,
                                         objectToWorld: currentTransform,
                                         worldToObject: currentTransform.inverse(),
                                         emission: areaEmission,
                                         twoSided: areaTwoSided,
                                         emissionImage: areaEmissionInfo?.image,
                                         imageScale: areaEmissionInfo?.imageScale)
            }

            if let activeInstance = activeInstanceName {
                instancedPrimitives[activeInstance, default: []].append(meshPrim)
            } else {
                primitives.append(meshPrim)
            }
            return
        default:
            warnUnimplemented("Shape '\(type)'")
        }
        
        if let s = shape {
            let material = currentMaterialForShape(params: params)
            
            var areaLight: AreaLight?
            if let lightParams = state.graphicsState.currentAreaLight {
                let emission = areaLightEmission(params: lightParams, shapeArea: s.area())
                let light = DiffuseAreaLight(Lemit: emission.L,
                                             shape: s,
                                             twoSided: emission.twoSided,
                                             emissionImage: emission.image,
                                             imageScale: emission.imageScale,
                                             blackbodyTemperature: emission.blackbodyTemperature,
                                             blackbodyScale: emission.blackbodyScale)
                if let alpha = material?.alphaTexture {
                    if let constant = alpha as? ConstantTexture<Float> {
                        light.shapeAlpha = min(max(constant.value, 0), 1)
                    } else {
                        light.hasTexturedAlpha = true
                    }
                }
                areaLight = light
                if verboseParseLogging { diagnostics.log(.debug, "DEBUG: Attached AreaLight to shape '\(type)' with normalized L=\(emission.L)") }
                if activeInstanceName == nil {
                    lights.append(light)
                }
            }
            
            if verboseParseLogging { diagnostics.log(.debug, "Finished Parsing shape: \(type)") }
            let primitive = GeometricPrimitive(shape: s, material: material, areaLight: areaLight, insideMedium: state.graphicsState.currentInsideMedium, outsideMedium: state.graphicsState.currentOutsideMedium)
            if let activeInstance = activeInstanceName {
                instancedPrimitives[activeInstance, default: []].append(primitive)
            } else {
                primitives.append(primitive)
            }
        }
    }
    
    // PBRT-v4 normalizes RGBIlluminantSpectrum lights by the D65 illuminant:
    // InnerProduct(CIE_Y, D65) ≈ 10567.08.  The current GPU light path stores
    // compact RGB and reconstructs lights as RGBIlluminantSpectrum/D65, so keep
    // this normalization here until light spectra are uploaded explicitly.
    private static let spectrumToPhotometricD65: Float = 10567.084

    /// Normalize light scale by SpectrumToPhotometric(illuminant), matching pbrt-v4.
    /// Emission parameter ("L", "I", "Le") as the RGB of an RGB illuminant spectrum.
    ///
    /// pbrt-v4 divides a light's scale by SpectrumToPhotometric(spectrum). For "rgb" values that
    /// integral only involves the colour space's illuminant, which `lightScale` accounts for.
    /// A tabulated, named or file spectrum is instead normalised by its own photometric
    /// integral, so here it becomes a unit-luminance RGB with the spectrum's chromaticity.
    private func illuminantParam(_ name: String, params: [String: Any]) -> Spectrumf? {
        if params["__blackbody_\(name)"] != nil {
            return params[name] as? Spectrumf
        }
        if let spectrum = params[name] as? Spectrumf {
            if let pairs = spectrum.spectralPairs, pairs.count >= 4 {
                return Spectrumf.illuminantFromInterleavedSpectrum(pairs)
            }
            return spectrum
        }
        if let spectrumName = params[name] as? String {
            if let named = Spectrumf.getNamedIlluminant(spectrumName) {
                return named
            }
            let resolvedPath: String
            if spectrumName.hasPrefix("/") {
                resolvedPath = spectrumName
            } else if let b = baseURL {
                resolvedPath = b.deletingLastPathComponent().appendingPathComponent(spectrumName).path
            } else {
                resolvedPath = spectrumName
            }
            if let file = Spectrumf.loadSPDSpectrum(from: resolvedPath), let pairs = file.spectralPairs, pairs.count >= 4 {
                return Spectrumf.illuminantFromInterleavedSpectrum(pairs)
            }
            diagnostics.log("[WARNING] Emission spectrum '\(spectrumName)' for parameter '\(name)' is not a named spectrum or a readable spectrum file; using the default")
        }
        return nil
    }

    private func lightScale(params: [String: Any], paramName: String, scale: Float) -> Float {
        return scale / Self.spectrumToPhotometricD65
    }

    private func blackbodyLightMetadata(params: [String: Any], paramName: String, scale: Float) -> (temperature: Float, scale: Float) {
        guard let temperature = params["__blackbody_temperature_\(paramName)"] as? Float,
              let photometric = params["__blackbody_photometric_\(paramName)"] as? Float,
              temperature > 100.0,
              photometric > 1e-8 else {
            // A tabulated, named or file spectrum is emitted per wavelength as well:
            // pbrt-v4 evaluates it directly and divides by its own photometric integral.
            if let table = emissionSpectrumTable(params: params, paramName: paramName) {
                return (table.code, scale / table.photometric)
            }
            return (0, 0)
        }
        return (temperature, scale / photometric)
    }

    private func emissionSpectrumTable(params: [String: Any], paramName: String) -> (code: Float, photometric: Float)? {
        guard params["__blackbody_\(paramName)"] == nil,
              let pairs = illuminantParam(paramName, params: params)?.spectralPairs, pairs.count >= 4 else {
            return nil
        }
        return Spectrumf.registerEmissionSpectrum(pairs: pairs)
    }

    /// Compute total surface area of a triangle mesh in world space.
    private func meshArea(_ mesh: TriangleMesh, transform: Transform) -> Float {
        var totalArea: Float = 0
        for i in 0..<mesh.nTriangles {
            let i0 = mesh.vertexIndices[i * 3]
            let i1 = mesh.vertexIndices[i * 3 + 1]
            let i2 = mesh.vertexIndices[i * 3 + 2]
            let p0 = transform.apply(mesh.p[i0])
            let p1 = transform.apply(mesh.p[i1])
            let p2 = transform.apply(mesh.p[i2])
            let e1 = (p1 - p0)
            let e2 = (p2 - p0)
            totalArea += 0.5 * e1.cross(e2).length
        }
        return totalArea
    }

    /// Register mesh-backed area emission as sampleable triangle lights for CPU integrators.
    private func appendTriangleAreaLights(for mesh: TriangleMesh,
                                          objectToWorld: Transform,
                                          worldToObject: Transform,
                                          emission: Spectrumf?,
                                          twoSided: Bool,
                                          emissionImage: DiffuseAreaLightImage? = nil,
                                          imageScale: Spectrumf? = nil) {
        guard let emission, !emission.isBlack() else { return }
        for triangleIndex in 0..<mesh.nTriangles {
            let triangle = Triangle(objectToWorld: objectToWorld,
                                    worldToObject: worldToObject,
                                    reverseOrientation: false,
                                    mesh: mesh,
                                    triangleIndex: triangleIndex)
            lights.append(DiffuseAreaLight(Lemit: emission,
                                           shape: triangle,
                                           twoSided: twoSided,
                                           emissionImage: emissionImage,
                                           imageScale: imageScale))
        }
    }

    func appendInstancedAreaLights(for primitive: Primitive, instanceToWorld: Transform) {
        if let meshPrim = primitive as? MeshPrimitive {
            guard let emission = meshPrim.areaLightEmission, !emission.isBlack() else { return }
            appendTriangleAreaLights(for: meshPrim.mesh,
                                     objectToWorld: instanceToWorld * meshPrim.objectToWorld,
                                     worldToObject: meshPrim.worldToObject * instanceToWorld.inverse(),
                                     emission: emission,
                                     twoSided: meshPrim.areaLightTwoSided,
                                     emissionImage: meshPrim.areaLightEmissionImage,
                                     imageScale: meshPrim.areaLightImageScale)
            return
        }

        if let geo = primitive as? GeometricPrimitive,
           let areaLight = geo.areaLight as? DiffuseAreaLight {
            let shape = TransformedShape(shape: areaLight.shape, transform: instanceToWorld)
            let instanced = DiffuseAreaLight(Lemit: areaLight.Lemit,
                                             shape: shape,
                                             twoSided: areaLight.twoSided,
                                             emissionImage: areaLight.emissionImage,
                                             imageScale: areaLight.imageScale,
                                             blackbodyTemperature: areaLight.blackbodyTemperature,
                                             blackbodyScale: areaLight.blackbodyScale)
            instanced.shapeAlpha = areaLight.shapeAlpha
            instanced.hasTexturedAlpha = areaLight.hasTexturedAlpha
            lights.append(instanced)
            return
        }

        if let aggregate = primitive as? SimpleAggregate {
            for child in aggregate.primitives {
                appendInstancedAreaLights(for: child, instanceToWorld: instanceToWorld)
            }
            return
        }

        if let bvh = primitive as? BVHAccel {
            for child in bvh.primitives {
                appendInstancedAreaLights(for: child, instanceToWorld: instanceToWorld)
            }
            return
        }

        if let nested = primitive as? InstancePrimitive {
            appendInstancedAreaLights(for: nested.prototype,
                                      instanceToWorld: instanceToWorld * nested.instanceToWorld)
        }
    }

    private struct NURBSControlPoint {
        var x: Float
        var y: Float
        var z: Float
        var w: Float
    }

    private func buildNURBSMesh(params: [String: Any], reverseOrientation: Bool) -> TriangleMesh? {
        guard let nu = params["nu"] as? Int,
              let nv = params["nv"] as? Int,
              let uOrder = params["uorder"] as? Int,
              let vOrder = params["vorder"] as? Int,
              let uKnots = params["uknots"] as? [Float],
              let vKnots = params["vknots"] as? [Float],
              nu > 0, nv > 0, uOrder > 0, vOrder > 0,
              uKnots.count >= nu + uOrder,
              vKnots.count >= nv + vOrder else {
            return nil
        }

        let controlPoints: [NURBSControlPoint]
        if let pw = params["Pw"] as? [Float], pw.count >= nu * nv * 4 {
            controlPoints = stride(from: 0, to: nu * nv * 4, by: 4).map { i in
                NURBSControlPoint(x: pw[i], y: pw[i + 1], z: pw[i + 2], w: pw[i + 3])
            }
        } else if let points = params["P"] as? [Point3f], points.count >= nu * nv {
            if let weights = params["weights"] as? [Float], weights.count >= nu * nv {
                controlPoints = points.indices.prefix(nu * nv).map { i in
                    NURBSControlPoint(x: points[i].x * weights[i],
                                      y: points[i].y * weights[i],
                                      z: points[i].z * weights[i],
                                      w: weights[i])
                }
            } else {
                controlPoints = points.prefix(nu * nv).map { p in
                    NURBSControlPoint(x: p.x, y: p.y, z: p.z, w: 1.0)
                }
            }
        } else if let pwPoints = params["Pw"] as? [Point3f], pwPoints.count >= nu * nv {
            controlPoints = pwPoints.prefix(nu * nv).map { p in
                NURBSControlPoint(x: p.x, y: p.y, z: p.z, w: 1.0)
            }
        } else {
            return nil
        }

        let uStart = (params["u0"] as? Float) ?? uKnots[uOrder - 1]
        let uEnd = (params["u1"] as? Float) ?? uKnots[nu]
        let vStart = (params["v0"] as? Float) ?? vKnots[vOrder - 1]
        let vEnd = (params["v1"] as? Float) ?? vKnots[nv]
        guard uEnd > uStart, vEnd > vStart else { return nil }

        let uSteps = min(max((nu - 1) * 6, 16), 96)
        let vSteps = min(max((nv - 1) * 6, 16), 96)
        var points: [Point3f] = []
        var uvs: [(u: Float, v: Float)] = []
        points.reserveCapacity((uSteps + 1) * (vSteps + 1))
        uvs.reserveCapacity((uSteps + 1) * (vSteps + 1))

        for j in 0...vSteps {
            let fv = Float(j) / Float(vSteps)
            let v = vStart + (vEnd - vStart) * fv
            for i in 0...uSteps {
                let fu = Float(i) / Float(uSteps)
                let u = uStart + (uEnd - uStart) * fu
                points.append(evaluateNURBS(u: u, v: v,
                                            nu: nu, nv: nv,
                                            uOrder: uOrder, vOrder: vOrder,
                                            uKnots: uKnots, vKnots: vKnots,
                                            controlPoints: controlPoints))
                uvs.append((fu, fv))
            }
        }

        var indices: [Int] = []
        indices.reserveCapacity(uSteps * vSteps * 6)
        let row = uSteps + 1
        for j in 0..<vSteps {
            for i in 0..<uSteps {
                let v00 = j * row + i
                let v10 = v00 + 1
                let v01 = v00 + row
                let v11 = v01 + 1
                indices.append(v00)
                indices.append(v10)
                indices.append(v11)
                indices.append(v00)
                indices.append(v11)
                indices.append(v01)
            }
        }

        let normals = vertexNormals(points: points, indices: indices)
        return TriangleMesh(nTriangles: indices.count / 3,
                            nVertices: points.count,
                            vertexIndices: indices,
                            p: points,
                            n: normals,
                            uv: uvs,
                            reverseOrientation: reverseOrientation)
    }

    private func evaluateNURBS(u: Float, v: Float,
                               nu: Int, nv: Int,
                               uOrder: Int, vOrder: Int,
                               uKnots: [Float], vKnots: [Float],
                               controlPoints: [NURBSControlPoint]) -> Point3f {
        let uBasis = bsplineBasisValues(t: u, order: uOrder, nControl: nu, knots: uKnots)
        let vBasis = bsplineBasisValues(t: v, order: vOrder, nControl: nv, knots: vKnots)
        var x: Float = 0
        var y: Float = 0
        var z: Float = 0
        var w: Float = 0

        for vv in 0..<nv {
            for uu in 0..<nu {
                let b = uBasis[uu] * vBasis[vv]
                if b == 0 { continue }
                let cp = controlPoints[vv * nu + uu]
                x += b * cp.x
                y += b * cp.y
                z += b * cp.z
                w += b * cp.w
            }
        }

        if abs(w) <= 1e-8 {
            return Point3f(x, y, z)
        }
        return Point3f(x / w, y / w, z / w)
    }

    private func bsplineBasisValues(t: Float, order: Int, nControl: Int, knots: [Float]) -> [Float] {
        var basis = [Float](repeating: 0, count: nControl)
        for i in 0..<nControl {
            let lastKnot = knots[min(i + 1, knots.count - 1)]
            let isLastControl = i == nControl - 1 && t == knots[min(nControl, knots.count - 1)]
            basis[i] = ((knots[i] <= t && t < lastKnot) || isLastControl) ? 1.0 : 0.0
        }
        if order <= 1 { return basis }

        for k in 2...order {
            var next = [Float](repeating: 0, count: nControl)
            for i in 0..<nControl {
                var value: Float = 0
                let leftDenom = knots[i + k - 1] - knots[i]
                if leftDenom != 0 {
                    value += ((t - knots[i]) / leftDenom) * basis[i]
                }
                if i + 1 < nControl {
                    let rightDenom = knots[i + k] - knots[i + 1]
                    if rightDenom != 0 {
                        value += ((knots[i + k] - t) / rightDenom) * basis[i + 1]
                    }
                }
                next[i] = value
            }
            basis = next
        }
        return basis
    }

    private func vertexNormals(points: [Point3f], indices: [Int]) -> [Normal3f] {
        var accum = [Vector3f](repeating: Vector3f(0, 0, 0), count: points.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let i0 = indices[i]
            let i1 = indices[i + 1]
            let i2 = indices[i + 2]
            let n = (points[i1] - points[i0]).cross(points[i2] - points[i0])
            accum[i0] = accum[i0] + n
            accum[i1] = accum[i1] + n
            accum[i2] = accum[i2] + n
        }
        return accum.map { v in
            let len = v.length
            if len > 1e-8 {
                return Normal3f(v.x / len, v.y / len, v.z / len)
            }
            return Normal3f(0, 1, 0)
        }
    }

    private struct AreaLightEmissionInfo {
        let L: Spectrumf
        let twoSided: Bool
        let image: DiffuseAreaLightImage?
        let imageScale: Spectrumf?
        let blackbodyTemperature: Float
        let blackbodyScale: Float
    }

    /// Compute area light emission from params, with optional power specification.
    /// pbrt-v4: L = power / (area * π) for one-sided, L = power / (area * 2π) for two-sided.
    /// If PBRT's image emission form is used, L stores its average RGB emission for
    /// compact light payloads while decoded image data is retained for UV-aware CPU
    /// sampling and GPU emissive-triangle setup.
    private func areaLightEmission(params: [String: Any], shapeArea: Float) -> AreaLightEmissionInfo {
        let scale = (params["scale"] as? Float) ?? 1.0
        let twoSided = (params["twosided"] as? Bool) ?? false
        let image = areaLightImage(params: params)
        // An emission image replaces "L"; otherwise a tabulated spectrum is emitted per
        // wavelength through the same fields a blackbody uses.
        let spectrumTable = image == nil ? emissionSpectrumTable(params: params, paramName: "L") : nil
        let blackbodyTemperature = (params["__blackbody_temperature_L"] as? Float) ?? spectrumTable?.code
        let imageAverage = image.map { averageAreaLightImageRGB(image: $0) }
        var L: Spectrumf
        var imageAverageY: Float? = nil
        if let imageAverage {
            L = Spectrumf(values: [imageAverage.x, imageAverage.y, imageAverage.z, 1.0])
            imageAverageY = imageAverage.x * 0.2126 + imageAverage.y * 0.7152 + imageAverage.z * 0.0722
        } else {
            L = illuminantParam("L", params: params) ?? Spectrumf(constant: 1.0)
        }
        if let power = params["power"] as? Float, power > 0, shapeArea > 0 {
            let baseDivisor = twoSided ? (shapeArea * 2.0 * .pi) : (shapeArea * .pi)
            let divisor = baseDivisor * max(imageAverageY ?? 1.0, 1e-8)
            let powerScale = scale * power / max(divisor, 1e-8)
            L = L * (powerScale / Self.spectrumToPhotometricD65)
        } else {
            L = L * lightScale(params: params, paramName: "L", scale: scale)
        }
        let blackbodyPhotometric = (params["__blackbody_photometric_L"] as? Float) ?? spectrumTable?.photometric
        let blackbodyScale: Float = {
            guard blackbodyTemperature != nil, let blackbodyPhotometric, blackbodyPhotometric > 1e-8 else {
                return 0
            }
            if let power = params["power"] as? Float, power > 0, shapeArea > 0 {
                let baseDivisor = twoSided ? (shapeArea * 2.0 * .pi) : (shapeArea * .pi)
                let divisor = baseDivisor * max(imageAverageY ?? 1.0, 1e-8)
                return scale * power / max(divisor * blackbodyPhotometric, 1e-8)
            }
            return scale / blackbodyPhotometric
        }()
        let imageScale: Spectrumf?
        if let imageAverage, image != nil {
            let sx = abs(imageAverage.x) > 1e-8 ? L.values[0] / imageAverage.x : 0
            let sy = abs(imageAverage.y) > 1e-8 ? L.values[1] / imageAverage.y : sx
            let sz = abs(imageAverage.z) > 1e-8 ? L.values[2] / imageAverage.z : sx
            imageScale = Spectrumf(values: [sx, sy, sz, 1.0])
        } else {
            imageScale = nil
        }
        return AreaLightEmissionInfo(L: L, twoSided: twoSided, image: image, imageScale: imageScale, blackbodyTemperature: blackbodyTemperature ?? 0, blackbodyScale: blackbodyScale)
    }

    private func areaLightImage(params: [String: Any]) -> DiffuseAreaLightImage? {
        let filename = resolveLightTextureFilename(params: params)
        // pbrt-v4 reads 8-bit images as sRGB-encoded and looks them up as linear values.
        guard let image = loadLightImageRGB(filename: filename, linearize8Bit: true), !image.pixels.isEmpty else {
            return nil
        }
        return DiffuseAreaLightImage(width: image.width, height: image.height, pixels: image.pixels)
    }

    private func averageAreaLightImageRGB(image: DiffuseAreaLightImage) -> simd_float3 {
        let sum = image.pixels.reduce(simd_float3.zero, +)
        return sum / Float(image.pixels.count)
    }

    private func resolveLightTextureFilename(params: [String: Any]) -> String {
        guard let texName = (params["filename"] as? String) ?? (params["mapname"] as? String) else {
            return ""
        }
        if texName.hasPrefix("/") || texName.hasPrefix("http") {
            return texName
        }
        if let base = self.baseURL {
            return base.deletingLastPathComponent().appendingPathComponent(texName).path
        }
        return texName
    }

    private func loadLightImageRGB(filename: String, linearize8Bit: Bool = false) -> (width: Int, height: Int, pixels: [simd_float3])? {
        guard !filename.isEmpty else { return nil }
        let url = filename.hasPrefix("file://") || filename.hasPrefix("http")
            ? (URL(string: filename) ?? URL(fileURLWithPath: filename))
            : URL(fileURLWithPath: filename)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let data = cgImage.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            return nil
        }

        let width = cgImage.width
        let height = cgImage.height
        let len = CFDataGetLength(data)
        var pixels = [simd_float3](repeating: .zero, count: width * height)
        if cgImage.bitsPerComponent == 32 {
            let floatPtr = ptr.withMemoryRebound(to: Float.self, capacity: len / 4) { $0 }
            let comps = max(1, cgImage.bitsPerPixel / 32)
            let rowStride = max(1, cgImage.bytesPerRow / 4)
            for y in 0..<height {
                for x in 0..<width {
                    let idx = y * rowStride + x * comps
                    let r = max(0.0, floatPtr[idx])
                    let g = comps > 1 ? max(0.0, floatPtr[idx + 1]) : r
                    let b = comps > 2 ? max(0.0, floatPtr[idx + 2]) : r
                    pixels[y * width + x] = simd_float3(r, g, b)
                }
            }
        } else if cgImage.bitsPerComponent == 16 {
            let halfPtr = ptr.withMemoryRebound(to: UInt16.self, capacity: len / 2) { $0 }
            let comps = max(1, cgImage.bitsPerPixel / 16)
            let rowStride = max(1, cgImage.bytesPerRow / 2)
            for y in 0..<height {
                for x in 0..<width {
                    let idx = y * rowStride + x * comps
                    let r = max(0.0, ImageInfiniteLight.float16BitsToFloat(halfPtr[idx]))
                    let g = comps > 1 ? max(0.0, ImageInfiniteLight.float16BitsToFloat(halfPtr[idx + 1])) : r
                    let b = comps > 2 ? max(0.0, ImageInfiniteLight.float16BitsToFloat(halfPtr[idx + 2])) : r
                    pixels[y * width + x] = simd_float3(r, g, b)
                }
            }
        } else {
            let comps = max(1, cgImage.bitsPerPixel / 8)
            var decode = [Float](repeating: 0, count: 256)
            for i in 0..<256 {
                let v = Float(i) / 255.0
                decode[i] = linearize8Bit ? (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) : v
            }
            for y in 0..<height {
                for x in 0..<width {
                    let idx = y * cgImage.bytesPerRow + x * comps
                    let r = decode[Int(ptr[idx])]
                    let g = comps > 1 ? decode[Int(ptr[idx + 1])] : r
                    let b = comps > 2 ? decode[Int(ptr[idx + 2])] : r
                    pixels[y * width + x] = simd_float3(r, g, b)
                }
            }
        }
        return (width, height, pixels)
    }

    private func averageGoniometricMapY(filename: String) -> Float? {
        // 8-bit images are sRGB encoded; pbrt-v4 averages the decoded values.
        guard let image = loadLightImageRGB(filename: filename, linearize8Bit: true), !image.pixels.isEmpty else {
            return nil
        }
        let sum = image.pixels.reduce(Float(0)) { $0 + (($1.x + $1.y + $1.z) / 3.0) }
        return sum / Float(image.pixels.count)
    }

    private func projectionMapKe(filename: String, fov: Float) -> Float? {
        // 8-bit images are sRGB encoded; pbrt-v4 integrates the decoded values.
        guard let image = loadLightImageRGB(filename: filename, linearize8Bit: true), !image.pixels.isEmpty else {
            return nil
        }
        let aspect = Float(image.width) / Float(max(image.height, 1))
        let xMin: Float = aspect > 1 ? -aspect : -1.0
        let xMax: Float = aspect > 1 ? aspect : 1.0
        let yMin: Float = aspect > 1 ? -1.0 : -1.0 / max(aspect, 1e-8)
        let yMax: Float = aspect > 1 ? 1.0 : 1.0 / max(aspect, 1e-8)
        let tanHalfFov = tan(fov * Float.pi / 360.0)
        let area = 4.0 * pow(tanHalfFov, 2.0) * (aspect > 1 ? aspect : (1.0 / max(aspect, 1e-8)))
        var sum: Float = 0
        for y in 0..<image.height {
            let v = (Float(y) + 0.5) / Float(image.height)
            let py = yMin + (yMax - yMin) * v
            for x in 0..<image.width {
                let u = (Float(x) + 0.5) / Float(image.width)
                let px = xMin + (xMax - xMin) * u
                // pbrt-v4 maps the screen point back through the perspective projection,
                // so the screen window is scaled by tan(fov / 2) in light space.
                let w = simd_normalize(simd_float3(px * tanHalfFov, py * tanHalfFov, 1.0))
                let dwdA = pow(max(w.z, 0.0), 3.0)
                let p = image.pixels[y * image.width + x]
                let luminance = p.x * 0.2126 + p.y * 0.7152 + p.z * 0.0722
                sum += luminance * dwdA
            }
        }
        let average = sum / Float(image.width * image.height)
        return max(area * average, 1e-8)
    }

    public func addLightSource(type: String, params: [String: Any]) {
        let currentTransform = state.graphicsState.currentTransform
        let isBlackbodyI = params["__blackbody_I"] != nil
        let isBlackbodyL = params["__blackbody_L"] != nil
        diagnostics.log(.debug, "[Light] type=\(type), isBlackbodyI=\(isBlackbodyI), isBlackbodyL=\(isBlackbodyL), scale=\(params["scale"] ?? "nil")")

        switch type {
        case "point":
            var I = illuminantParam("I", params: params) ?? Spectrumf(constant: 1)
            let scale = (params["scale"] as? Float) ?? 1.0
            var blackbody = blackbodyLightMetadata(params: params, paramName: "I", scale: scale)
            if let power = params["power"] as? Float, power > 0 {
                // pbrt-v4: Phi = 4π * I → I = power / 4π
                let powerScale = power / (4.0 * .pi)
                I = I * (scale * powerScale / Self.spectrumToPhotometricD65)
                blackbody.scale *= powerScale
            } else {
                I = I * lightScale(params: params, paramName: "I", scale: scale)
            }
            let from = (params["from"] as? Point3f) ?? Point3f(0, 0, 0)
            let pLight = currentTransform.apply(from)
            diagnostics.log(.debug, "  [Point] pos=\(pLight), I=\(I.toSIMD3())")
            lights.append(PointLight(pLight: pLight, i: I, blackbodyTemperature: blackbody.temperature, blackbodyScale: blackbody.scale))
        case "distant":
            var L = illuminantParam("L", params: params) ?? Spectrumf(constant: 1)
            let scale = (params["scale"] as? Float) ?? 1.0
            var blackbody = blackbodyLightMetadata(params: params, paramName: "L", scale: scale)
            if let illuminance = params["illuminance"] as? Float, illuminance > 0 {
                // pbrt-v4: illuminance (lux) directly sets the scale
                // E = L * spectrumToPhotometric → L = illuminance / spectrumToPhotometric
                L = L * (scale * illuminance / Self.spectrumToPhotometricD65)
                blackbody.scale *= illuminance
            } else {
                L = L * lightScale(params: params, paramName: "L", scale: scale)
            }
            let from = (params["from"] as? Point3f) ?? Point3f(0, 0, 0)
            let to = (params["to"] as? Point3f) ?? Point3f(0, 0, 1)
            // Transform directly applying to direction in parser world space
            let dir = currentTransform.apply(from - to).normalized()
            lights.append(DistantLight(wLight: dir, l: L, blackbodyTemperature: blackbody.temperature, blackbodyScale: blackbody.scale))
        case "infinite":
            var L = illuminantParam("L", params: params) ?? Spectrumf(constant: 1)
            let scale = (params["scale"] as? Float) ?? 1.0
            var envScale = lightScale(params: params, paramName: "L", scale: scale)
            var blackbody = blackbodyLightMetadata(params: params, paramName: "L", scale: scale)
            var filename: String? = nil
            let portalPts = params["portal"] as? [Point3f]
            if let texName = params["filename"] as? String {
                if texName.hasPrefix("/") || texName.hasPrefix("http") {
                    filename = texName
                } else if let base = self.baseURL {
                    filename = base.deletingLastPathComponent().appendingPathComponent(texName).path
                } else {
                    filename = texName
                }
            }
            if filename == nil, params["L"] != nil, let portalPts, portalPts.count == 4 {
                // pbrt-v4: "L" with a "portal" is a 1x1 image of L's colour, lit only
                // through the portal (PortalImageInfiniteLight).
                filename = ImageInfiniteLight.uniformImageName(rgb: L.toSIMD3())
            }
            if let fn = filename {
                if params["L"] != nil && portalPts == nil {
                    diagnostics.log("Warning: PBRT v4 ImageInfiniteLight cannot use both emission \"L\" and \"filename\"; using the image map and scale.")
                }
                let light = ImageInfiniteLight(
                    lightToWorld: currentTransform,
                    L: Spectrumf(constant: envScale),
                    filename: fn,
                    illuminance: params["illuminance"] as? Float)
                // Parse portal quad vertices if specified
                if let portalPts, portalPts.count == 4 {
                    // pbrt-v4 reads "portal" as world-space points
                    // (cameraTransform.RenderFromWorld); the CTM does not apply.
                    light.setPortal(vertices: portalPts)
                }
                lights.append(light)
            } else {
                if let illuminance = params["illuminance"] as? Float, illuminance > 0 {
                    // pbrt-v4 scales uniform infinite lights so upper-hemisphere
                    // illuminance is the requested lux value: E = pi * L_v.
                    envScale *= illuminance / Float.pi
                    blackbody.scale *= illuminance / Float.pi
                }
                L = L * envScale
                diagnostics.log(.debug, "  [Infinite] L=\(L.toSIMD3())")
                let light = InfiniteAreaLight(lightToWorld: currentTransform, L: L, filename: nil, blackbodyTemperature: blackbody.temperature, blackbodyScale: blackbody.scale)
                lights.append(light)
            }
        case "spot":
            var I = illuminantParam("I", params: params) ?? Spectrumf(constant: 1)
            let scale = (params["scale"] as? Float) ?? 1.0
            var blackbody = blackbodyLightMetadata(params: params, paramName: "I", scale: scale)
            let coneAngle = (params["coneangle"] as? Float) ?? 30.0
            let coneDelta = (params["conedeltaangle"] as? Float) ?? 5.0
            if let power = params["power"] as? Float, power > 0 {
                // pbrt-v4: Phi = I * 2π * (1 - (cosFalloffStart + cosTotalWidth) / 2)
                let cosTotalWidth = cos((coneAngle * .pi / 180.0))
                let cosFalloffStart = cos(((coneAngle - coneDelta) * .pi / 180.0))
                let solidAngle = 2.0 * Float.pi * (1.0 - (cosFalloffStart + cosTotalWidth) / 2.0)
                let powerScale = power / max(solidAngle, 1e-8)
                I = I * (scale * powerScale / Self.spectrumToPhotometricD65)
                blackbody.scale *= powerScale
            } else {
                I = I * lightScale(params: params, paramName: "I", scale: scale)
            }
            let from = (params["from"] as? Point3f) ?? Point3f(0, 0, 0)
            let to = (params["to"] as? Point3f) ?? Point3f(0, 0, 1)
            let dir = (to - from).normalized()
            let up = abs(dir.z) < 0.999 ? Vector3f(0,0,1) : Vector3f(1,0,0)
            let right = up.cross(dir).normalized()
            let lightUp = dir.cross(right).normalized()
            let lightToWorld = Matrix4x4([
                [right.x, lightUp.x, dir.x, from.x],
                [right.y, lightUp.y, dir.y, from.y],
                [right.z, lightUp.z, dir.z, from.z],
                [0, 0, 0, 1]
            ])
            let objToWorld = currentTransform * Transform(lightToWorld)
            
            let light = SpotLight(pObjToWorld: objToWorld, I: I, totalWidth: coneAngle, falloffStart: coneAngle - coneDelta, blackbodyTemperature: blackbody.temperature, blackbodyScale: blackbody.scale)
            diagnostics.log(.debug, "  [Spot] pos=\(light.pLight), I=\(I.toSIMD3()), cone=\(coneAngle), from=\(from), to=\(to)")
            lights.append(light)
        case "goniometric":
            var I = illuminantParam("I", params: params) ?? Spectrumf(constant: 1)
            let scale = (params["scale"] as? Float) ?? 1.0
            let filename = resolveLightTextureFilename(params: params)
            if let power = params["power"] as? Float, power > 0 {
                let averageY = averageGoniometricMapY(filename: filename) ?? 1.0
                let kE = 4.0 * Float.pi * max(averageY, 1e-8)
                I = I * (scale * power / kE / Self.spectrumToPhotometricD65)
            } else {
                I = I * lightScale(params: params, paramName: "I", scale: scale)
            }
            let swapYZ = Transform(Matrix4x4([
                [1, 0, 0, 0],
                [0, 0, 1, 0],
                [0, 1, 0, 0],
                [0, 0, 0, 1]
            ]))
            let light = GoniometricLight(pObjToWorld: currentTransform * swapYZ, I: I, texMapName: filename)
            lights.append(light)
        case "projection":
            var I = illuminantParam("I", params: params) ?? Spectrumf(constant: 1)
            let scale = (params["scale"] as? Float) ?? 1.0
            let fov = (params["fov"] as? Float) ?? 90.0
            let filename = resolveLightTextureFilename(params: params)
            if let power = params["power"] as? Float, power > 0 {
                let kE = projectionMapKe(filename: filename, fov: fov) ?? (4.0 * Float.pi)
                I = I * (scale * power / max(kE, 1e-8) / Self.spectrumToPhotometricD65)
            } else {
                I = I * lightScale(params: params, paramName: "I", scale: scale)
            }
            let flipY = Transform(Matrix4x4([
                [1, 0, 0, 0],
                [0, -1, 0, 0],
                [0, 0, 1, 0],
                [0, 0, 0, 1]
            ]))
            let light = ProjectionLight(pObjToWorld: currentTransform * flipY, I: I, texMapName: filename, fov: fov)
            lights.append(light)
        default:
            warnUnimplemented("LightSource '\(type)'")
        }
    }
    
    public func makeSampler(name: String, params: [String: Any]) {
        samplerDirectiveName = name
        samplerDirectiveParams = params
        self.sampler = makeSamplerInstance(name: name,
                                           params: params,
                                           fullResolution: state.filmResolution,
                                           announce: true)
    }

    private func makeSamplerInstance(name: String,
                                     params: [String: Any],
                                     fullResolution: (x: Int, y: Int),
                                     announce: Bool) -> Sampler {
        let lowerName = name.lowercased()
        let pixelsamples = (params["pixelsamples"] as? Int) ?? 16
        if lowerName == "halton" || lowerName == "bestcandidate" {
            let randomization = makeHaltonRandomization(params["randomization"] as? String)
            let seed = (params["seed"] as? Int) ?? globalSeed
            let fullRes = simd_int2(Int32(fullResolution.x), Int32(fullResolution.y))
            if announce {
                if lowerName == "bestcandidate" {
                    diagnostics.log(.debug, "Configured legacy BestCandidate sampler as HaltonSampler with \(pixelsamples) samples per pixel.")
                } else {
                    diagnostics.log(.debug, "Configured HaltonSampler with \(pixelsamples) samples per pixel.")
                }
            }
            return HaltonSampler(samplesPerPixel: pixelsamples,
                                 fullResolution: fullRes,
                                 randomization: randomization,
                                 seed: seed)
        } else if lowerName == "sobol" {
            let randomization = makeSobolRandomization(params["randomization"] as? String,
                                                       samplerName: "SobolSampler")
            let seed = (params["seed"] as? Int) ?? globalSeed
            if announce {
                diagnostics.log(.debug, "Configured SobolSampler with \(pixelsamples) samples per pixel.")
            }
            return SobolSampler(samplesPerPixel: pixelsamples,
                                fullResolution: fullResolution,
                                randomization: randomization,
                                seed: seed)
        } else if lowerName == "paddedsobol" {
            let randomization = makeSobolRandomization(params["randomization"] as? String,
                                                       samplerName: "PaddedSobolSampler")
            let seed = (params["seed"] as? Int) ?? globalSeed
            if announce {
                diagnostics.log(.debug, "Configured PaddedSobolSampler with \(pixelsamples) samples per pixel.")
            }
            return PaddedSobolSampler(samplesPerPixel: pixelsamples, randomization: randomization, seed: seed)
        } else if lowerName == "zsobol" {
            let randomization = makeSobolRandomization(params["randomization"] as? String,
                                                       samplerName: "ZSobolSampler")
            let seed = (params["seed"] as? Int) ?? globalSeed
            if announce {
                diagnostics.log(.debug, "Configured ZSobolSampler with \(pixelsamples) samples per pixel.")
            }
            return ZSobolSampler(samplesPerPixel: pixelsamples,
                                 fullResolution: fullResolution,
                                 randomization: randomization,
                                 seed: seed)
        } else if lowerName == "pmj02bn" {
            let sampleCount = validatedPMJ02BNSamples(pixelsamples, announce: announce)
            let seed = (params["seed"] as? Int) ?? globalSeed
            if announce {
                diagnostics.log(.debug, "Configured PMJ02BNSampler with \(sampleCount) samples per pixel.")
            }
            return PMJ02BNSampler(samplesPerPixel: sampleCount, seed: seed)
        } else if lowerName == "stratified" {
            let defaultSide = max(1, Int((Float(pixelsamples).squareRoot()).rounded(.down)))
            let xSamples = (params["xsamples"] as? Int) ?? defaultSide
            let ySamples = (params["ysamples"] as? Int) ?? max(1, pixelsamples / defaultSide)
            let jitter = (params["jitter"] as? Bool) ?? !disablePixelJitter
            let seed = (params["seed"] as? Int) ?? globalSeed
            if announce {
                diagnostics.log(.debug, "Configured StratifiedSampler with \(max(1, xSamples))x\(max(1, ySamples)) samples per pixel.")
            }
            return StratifiedSampler(xSamples: xSamples, ySamples: ySamples, jitter: jitter, seed: seed)
        } else if lowerName == "independent" {
            let seed = (params["seed"] as? Int) ?? globalSeed
            if announce {
                diagnostics.log(.debug, "Configured IndependentSampler with \(pixelsamples) samples per pixel.")
            }
            return IndependentSampler(samplesPerPixel: pixelsamples, seed: seed)
        } else {
            if announce {
                warnUnimplemented("Sampler '\(name)'")
            }
            return IndependentSampler(samplesPerPixel: pixelsamples, seed: globalSeed)
        }
    }

    private func validatedPMJ02BNSamples(_ pixelsamples: Int, announce: Bool) -> Int {
        guard pixelsamples > 0 else { return 1 }
        var n = pixelsamples
        while n > 1 && n % 4 == 0 {
            n /= 4
        }
        if announce && n != 1 {
            diagnostics.log("Warning: PMJ02BNSampler results are best with power-of-4 samples per pixel (1, 4, 16, 64, ...)")
        }
        if pixelsamples > pbrtPMJ02BNMaxSamples {
            diagnostics.log(
                "Warning: PMJ02BNSampler only supports up to \(pbrtPMJ02BNMaxSamples) samples per pixel; " +
                "clamping \(pixelsamples) to \(pbrtPMJ02BNMaxSamples)."
            )
            return pbrtPMJ02BNMaxSamples
        }
        return pixelsamples
    }

    private func makeHaltonRandomization(_ value: String?) -> SobolRandomization {
        guard let value else { return .permuteDigits }
        let lowerValue = value.lowercased()
        if lowerValue == "fastowen" {
            diagnostics.log("Warning: \"fastowen\" randomization is not supported by Halton sampler; using \"permutedigits\".")
            return .permuteDigits
        }
        switch lowerValue {
        case "none":
            return .none
        case "permutedigits":
            return .permuteDigits
        case "owen":
            return .owen
        default:
            diagnostics.log("Warning: \(value): unknown randomization strategy given to HaltonSampler; using \"permutedigits\".")
            return .permuteDigits
        }
    }

    private func makeSobolRandomization(_ value: String?, samplerName: String) -> SobolRandomization {
        guard let value else { return .fastOwen }
        switch value.lowercased() {
        case "none":
            return .none
        case "permutedigits":
            return .permuteDigits
        case "fastowen":
            return .fastOwen
        case "owen":
            return .owen
        default:
            diagnostics.log("Warning: \(value): unknown randomization strategy given to \(samplerName); using \"fastowen\".")
            return .fastOwen
        }
    }
    
    public func makePixelFilter(name: String, params: [String: Any]) {
        if name == "gaussian" {
            let xradius = filterRadius(params, radiusName: "xradius", legacyWidthName: "xwidth", defaultValue: 1.5)
            let yradius = filterRadius(params, radiusName: "yradius", legacyWidthName: "ywidth", defaultValue: 1.5)
            let filter: GaussianFilter
            if let sigma = params["sigma"] as? Float, sigma > 0 {
                filter = GaussianFilter(radius: simd_float2(xradius, yradius), sigma: sigma)
            } else {
                let alpha = (params["alpha"] as? Float) ?? 2.0
                filter = GaussianFilter(radius: simd_float2(xradius, yradius), alpha: alpha)
            }
            self.pixelFilter = filter
            diagnostics.log(.debug, "Configured GaussianFilter with radius [\(xradius), \(yradius)] and sigma \(filter.sigma)")
        } else if name == "triangle" {
            let xradius = filterRadius(params, radiusName: "xradius", legacyWidthName: "xwidth", defaultValue: 2.0)
            let yradius = filterRadius(params, radiusName: "yradius", legacyWidthName: "ywidth", defaultValue: 2.0)
            self.pixelFilter = TriangleFilter(radius: simd_float2(xradius, yradius))
            diagnostics.log(.debug, "Configured TriangleFilter with radius [\(xradius), \(yradius)]")
        } else if name == "box" {
            let xr = filterRadius(params, radiusName: "xradius", legacyWidthName: "xwidth", defaultValue: 0.5)
            let yr = filterRadius(params, radiusName: "yradius", legacyWidthName: "ywidth", defaultValue: 0.5)
            self.pixelFilter = BoxFilter(radius: simd_float2(xr, yr))
            diagnostics.log(.debug, "Configured BoxFilter with radius [\(xr), \(yr)]")
        } else if name == "mitchell" || name == "catmull-rom" {
            let xr = filterRadius(params, radiusName: "xradius", legacyWidthName: "xwidth", defaultValue: 2.0)
            let yr = filterRadius(params, radiusName: "yradius", legacyWidthName: "ywidth", defaultValue: 2.0)
            let B: Float = name == "catmull-rom" ? 0.0 : ((params["B"] as? Float) ?? (1.0/3.0))
            let C: Float = name == "catmull-rom" ? 0.5 : ((params["C"] as? Float) ?? (1.0/3.0))
            self.pixelFilter = MitchellFilter(radius: simd_float2(xr, yr), B: B, C: C)
            diagnostics.log(.debug, "Configured MitchellFilter (B=\(B), C=\(C)) with radius [\(xr), \(yr)]")
        } else if name == "sinc" || name == "lanczosSinc" {
            let xr = filterRadius(params, radiusName: "xradius", legacyWidthName: "xwidth", defaultValue: 4.0)
            let yr = filterRadius(params, radiusName: "yradius", legacyWidthName: "ywidth", defaultValue: 4.0)
            let tau = (params["tau"] as? Float) ?? 3.0
            self.pixelFilter = LanczosSincFilter(radius: simd_float2(xr, yr), tau: tau)
            diagnostics.log(.debug, "Configured LanczosSincFilter (tau=\(tau)) with radius [\(xr), \(yr)]")
        } else {
            warnUnimplemented("PixelFilter '\(name)'")
        }
    }

    private func filterRadius(_ params: [String: Any],
                              radiusName: String,
                              legacyWidthName: String,
                              defaultValue: Float) -> Float {
        (params[radiusName] as? Float) ?? (params[legacyWidthName] as? Float) ?? defaultValue
    }
    
    public func makeIntegrator(name: String, params: [String: Any]) {
        self.integratorName = name
        if let depth = params["maxdepth"] as? Int {
            self.maxDepth = depth
        }
        if let regularize = params["regularize"] as? Bool {
            self.regularizePathBSDFs = regularize
        }
        if let strategy = params["lightsampler"] as? String {
            let normalized = strategy.lowercased()
            switch normalized {
            case "uniform", "power", "bvh", "exhaustive":
                self.lightSamplerStrategy = normalized
            default:
                warnUnimplemented("LightSampler '\(strategy)'")
                self.lightSamplerStrategy = "bvh"
            }
        }
        if name.lowercased() == "sppm" {
            if let photons = params["photonsperiteration"] as? Int {
                sppmSettings.photonsPerIteration = photons
            }
            if let radius = params["radius"] as? Float {
                sppmSettings.initialRadius = radius
            }
            if let a = params["alpha"] as? Float {
                sppmSettings.alpha = a
            }
            if let seed = params["seed"] as? Int {
                sppmSettings.seed = seed
                sppmSeedExplicit = true
            } else if !sppmSeedExplicit {
                sppmSettings.seed = globalSeed
            }
            // SPPM uses its own depth default (typically 5), don't override
            diagnostics.log(.debug, "Configured SPPM Integrator: photonsPerIteration=\(sppmSettings.photonsPerIteration), radius=\(sppmSettings.initialRadius), alpha=\(sppmSettings.alpha), seed=\(sppmSettings.seed), maxDepth=\(self.maxDepth)")
        } else if name.lowercased() == "simplepath" {
            if let sampleLights = params["samplelights"] as? Bool {
                simplePathSettings.sampleLights = sampleLights
            }
            if let sampleBSDF = params["samplebsdf"] as? Bool {
                simplePathSettings.sampleBSDF = sampleBSDF
            }
            diagnostics.log(.debug, "Configured SimplePath Integrator: sampleLights=\(simplePathSettings.sampleLights), sampleBSDF=\(simplePathSettings.sampleBSDF), maxDepth=\(self.maxDepth)")
        } else if name.lowercased() == "ambientocclusion" || name.lowercased() == "ao" {
            if let cosSample = params["cossample"] as? Bool {
                aoSettings.cosSample = cosSample
            }
            if let maxDistance = params["maxdistance"] as? Float {
                aoSettings.maxDistance = maxDistance
            }
            diagnostics.log(.debug, "Configured Ambient Occlusion Integrator: cosSample=\(aoSettings.cosSample), maxDistance=\(aoSettings.maxDistance)")
        } else if name.lowercased() == "function" {
            if let functionName = params["function"] as? String {
                let normalized = functionName.lowercased()
                if FunctionIntegratorSettings.supportedFunctionNames.contains(normalized) {
                    functionSettings.functionName = normalized
                } else {
                    diagnostics.log("Warning: \(functionName): function for FunctionIntegrator unknown; using \"step\".")
                    functionSettings.functionName = "step"
                }
            }
            if let filename = params["filename"] as? String {
                functionSettings.filename = filename
            }
            if let imageFilename = params["imagefilename"] as? String {
                functionSettings.imageFilename = imageFilename
            }
            if let skipBad = params["skipbad"] as? Bool {
                functionSettings.skipBad = skipBad
            }
            diagnostics.log(.debug, "Configured Function Integrator: function=\(functionSettings.functionName), filename=\(functionSettings.filename), imageFilename=\(functionSettings.imageFilename), skipBad=\(functionSettings.skipBad)")
        }
        diagnostics.log(.debug, "Configured Integrator '\(name)' with max depth \(self.maxDepth).")
    }

    private func resolveDeferredNamedMaterials() {
        var warnedMissing = Set<String>()
        var definitions: [ObjectIdentifier: InstanceDefinition] = [:]
        primitives = primitives.map { resolveDeferredNamedMaterials(in: $0, warnedMissing: &warnedMissing, definitions: &definitions) }
        instancedPrimitives = instancedPrimitives.mapValues { primitives in
            primitives.map { resolveDeferredNamedMaterials(in: $0, warnedMissing: &warnedMissing, definitions: &definitions) }
        }
        instanceDefinitions.removeAll()
    }

    private func resolveDeferredNamedMaterials(in primitive: Primitive,
                                               warnedMissing: inout Set<String>,
                                               definitions: inout [ObjectIdentifier: InstanceDefinition]) -> Primitive {
        if let geo = primitive as? GeometricPrimitive {
            return GeometricPrimitive(shape: geo.shape,
                                      material: resolveDeferredMaterial(geo.material, warnedMissing: &warnedMissing),
                                      areaLight: geo.areaLight,
                                      insideMedium: geo.insideMedium,
                                      outsideMedium: geo.outsideMedium)
        }
        if let mesh = primitive as? MeshPrimitive {
            return MeshPrimitive(mesh: mesh.mesh,
                                 material: resolveDeferredMaterial(mesh.material, warnedMissing: &warnedMissing),
                                 objectToWorld: mesh.objectToWorld,
                                 worldToObject: mesh.worldToObject,
                                 insideMedium: mesh.insideMedium,
                                 outsideMedium: mesh.outsideMedium,
                                 areaLightEmission: mesh.areaLightEmission,
                                 areaLightTwoSided: mesh.areaLightTwoSided,
                                 areaLightEmissionImage: mesh.areaLightEmissionImage,
                                 areaLightImageScale: mesh.areaLightImageScale,
                                 areaLightBlackbodyTemperature: mesh.areaLightBlackbodyTemperature,
                                 areaLightBlackbodyScale: mesh.areaLightBlackbodyScale)
        }
        if let simple = primitive as? SimpleAggregate {
            return SimpleAggregate(primitives: simple.primitives.map {
                resolveDeferredNamedMaterials(in: $0, warnedMissing: &warnedMissing, definitions: &definitions)
            })
        }
        if let bvh = primitive as? BVHAccel {
            bvh.primitives = bvh.primitives.map {
                resolveDeferredNamedMaterials(in: $0, warnedMissing: &warnedMissing, definitions: &definitions)
            }
            return bvh
        }
        if let instance = primitive as? InstancePrimitive {
            let key = ObjectIdentifier(instance.definition)
            if let shared = definitions[key] {
                return InstancePrimitive(definition: shared, instanceToWorld: instance.instanceToWorld)
            }
            let resolved = resolveDeferredNamedMaterials(in: instance.prototype, warnedMissing: &warnedMissing, definitions: &definitions)
            let definition = InstanceDefinition(resolved, name: instance.definition.name)
            definitions[key] = definition
            return InstancePrimitive(definition: definition, instanceToWorld: instance.instanceToWorld)
        }
        return primitive
    }

    private func resolveDeferredMaterial(_ material: Material?,
                                         warnedMissing: inout Set<String>) -> Material? {
        guard let deferred = material as? DeferredNamedMaterial else {
            return material
        }
        let builtInDefault = namedMaterials[deferred.name] == nil
            && !isNullMaterialName(deferred.name) && isBuiltInMaterialType(deferred.name)
        if builtInDefault, deferred.alphaTexture == nil, deferred.displacement == nil {
            // The type's default material, shared by every shape that uses it.
            deferred.resolved = deferred.fallback
            return deferred.fallback
        }
        guard let resolved = namedMaterials[deferred.name] ?? (builtInDefault ? deferred.fallback : nil) else {
            if isNullMaterialName(deferred.name) {
                deferred.resolved = nil
                return nil
            }
            if warnedMissing.insert(deferred.name).inserted {
                diagnostics.log("[WARNING] Named material '\(deferred.name)' was never defined; using fallback")
            }
            deferred.resolved = deferred.fallback
            return deferred
        }

        let materialAlpha = combinedAlphaTexture(resolved.alphaTexture, deferred.alphaTexture)
        let clone = cloneMaterial(resolved, alphaTexture: materialAlpha)
        if let displacement = deferred.displacement {
            clone.displacement = displacement
        }
        deferred.resolved = clone
        return clone
    }
    
    public func build() -> PBRTScene {
        createPendingMaterials()
        resolveDeferredNamedMaterials()
        let aggregate: Primitive
        if primitives.count > 1 {
            aggregate = BVHAccel(primitives: primitives)
        } else {
            aggregate = SimpleAggregate(primitives: primitives)
        }
        let dedup = deduplicateMaterials(aggregate: aggregate, existingNamedMaterials: namedMaterials)
        if dedup.totalMaterialCount > dedup.uniqueMaterialCount {
            diagnostics.log(.debug, "Material dedup: \(dedup.totalMaterialCount) -> \(dedup.uniqueMaterialCount) unique")
        }

        let sceneSampler: Sampler
        if let samplerDirectiveName {
            sceneSampler = makeSamplerInstance(name: samplerDirectiveName,
                                               params: samplerDirectiveParams,
                                               fullResolution: state.filmResolution,
                                               announce: false)
        } else if let sampler {
            sceneSampler = sampler
        } else {
            sceneSampler = ZSobolSampler(samplesPerPixel: 16,
                                         fullResolution: state.filmResolution,
                                         seed: globalSeed)
        }

        let normalizedIntegratorName = integratorName.lowercased()
        let resolvedLightSamplerStrategy: String
        if normalizedIntegratorName == "bdpt" {
            // pbrt-v4's BDPTIntegrator constructs a PowerLightSampler directly and
            // does not expose the generic "lightsampler" parameter.
            resolvedLightSamplerStrategy = "power"
        } else {
            resolvedLightSamplerStrategy = (lights.count == 1) ? "uniform" : lightSamplerStrategy
        }

        return PBRTScene(aggregate: aggregate,
                         lights: lights,
                         namedMedia: namedMedia,
                         namedMaterials: dedup.namedMaterials,
                         sampler: sceneSampler,
                         pixelFilter: pixelFilter ?? GaussianFilter(radius: simd_float2(1.5, 1.5), alpha: 2.0),
                         integratorName: integratorName,
                         maxDepth: maxDepth,
                         filmSettings: state.filmSettings,
                         filmSensorSettings: state.filmSensorSettings,
                         filmCropWindow: state.filmCropWindow,
                         sppmSettings: sppmSettings,
                         simplePathSettings: simplePathSettings,
                         aoSettings: aoSettings,
                         functionSettings: functionSettings,
                         renderOptions: RenderOptions(seed: globalSeed,
                                                      disablePixelJitter: disablePixelJitter,
                                                      disableWavelengthJitter: disableWavelengthJitter,
                                                      renderCoordinateSystem: renderCoordinateSystem,
                                                      regularizePathBSDFs: regularizePathBSDFs,
                                                      lightSamplerStrategy: resolvedLightSamplerStrategy))
    }
}
