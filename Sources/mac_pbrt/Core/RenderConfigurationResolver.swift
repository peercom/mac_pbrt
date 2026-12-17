import Foundation
import AppKit
import ImageIO
import simd

struct ResolvedIntegratorConfiguration: Equatable {
    let sceneName: String
    let mappedName: String
    let effectiveName: String
    let wasMapped: Bool

    var displayName: String {
        RenderConfigurationResolver.integratorDisplayName(for: effectiveName) ?? effectiveName
    }
}

enum RenderIntegratorOverride: String, CaseIterable, Identifiable, Equatable {
    case scene
    case path
    case bdpt
    case gpuBDPT = "gpubdpt"
    case simplePath = "simplepath"
    case ambientOcclusion = "ambientocclusion"
    case sppm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .scene:
            return "Use Scene Default"
        case .path:
            return "Path Tracer (GPU)"
        case .bdpt:
            return "Wavefront (BDPT fallback)"
        case .gpuBDPT:
            return "GPU BDPT (Experimental)"
        case .simplePath:
            return "SimplePath (CPU)"
        case .ambientOcclusion:
            return "Ambient Occlusion (CPU)"
        case .sppm:
            return "SPPM (GPU)"
        }
    }

    static func effectiveName(from overrideName: String?) -> String? {
        let normalized = overrideName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let normalized, !normalized.isEmpty, normalized != scene.rawValue else {
            return nil
        }
        return RenderIntegratorOverride(rawValue: normalized)?.rawValue ?? normalized
    }
}

enum RenderSamplerOverride: String, CaseIterable, Identifiable, Equatable {
    case scene
    case independent
    case halton
    case sobol
    case paddedSobol = "paddedsobol"
    case zSobol = "zsobol"
    case pmj02bn
    case stratified

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .scene:
            return "Use Scene Default"
        case .independent:
            return "Independent"
        case .halton:
            return "Halton"
        case .sobol:
            return "Sobol"
        case .paddedSobol:
            return "Padded Sobol"
        case .zSobol:
            return "z-Sobol"
        case .pmj02bn:
            return "PMJ02BN"
        case .stratified:
            return "Stratified"
        }
    }

    static func fromOverrideName(_ name: String?) -> RenderSamplerOverride? {
        let normalized = name?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let normalized, !normalized.isEmpty else {
            return .scene
        }
        return RenderSamplerOverride(rawValue: normalized)
    }
}

struct RenderSetupWarning: Equatable {
    enum Kind: String, Equatable {
        case cameraApproximation
        case filmOutputFallback
        case samplerApproximation
    }

    let kind: Kind
    let message: String

    var logMessage: String {
        switch kind {
        case .cameraApproximation:
            return "[Camera Warning] \(message)"
        case .filmOutputFallback:
            return "[Film Warning] \(message)"
        case .samplerApproximation:
            return "[Sampler Warning] \(message)"
        }
    }
}

struct RenderCompletionReport: Equatable {
    struct Warning: Equatable {
        enum Kind: String, Equatable {
            case camera
            case film
            case sampler
            case texture

            static let displayOrder: [Kind] = [.camera, .film, .sampler, .texture]

            var singularTitle: String {
                switch self {
                case .camera:
                    return "Camera"
                case .film:
                    return "Film"
                case .sampler:
                    return "Sampler"
                case .texture:
                    return "Texture"
                }
            }

            var summaryName: String {
                singularTitle.lowercased()
            }
        }

        let kind: Kind
        let message: String
    }

    let failureMessage: String?
    let warnings: [Warning]

    var warningMessages: [String] {
        warnings.map(\.message)
    }

    var hasFailure: Bool {
        failureMessage != nil
    }

    var finishedStatusMessage: String {
        warnings.isEmpty
            ? "Finished"
            : "Finished with \(warningSummary)"
    }

    var warningSummary: String {
        let groupedCounts = Warning.Kind.displayOrder.compactMap { kind -> String? in
            let count = warnings.filter { $0.kind == kind }.count
            guard count > 0 else { return nil }
            return "\(count) \(kind.summaryName) warning\(count == 1 ? "" : "s")"
        }
        if groupedCounts.isEmpty {
            return "0 warnings"
        }
        return groupedCounts.joined(separator: ", ")
    }
}

struct ResolvedRenderSetup {
    let fullCameraResolution: (x: Int, y: Int)
    let resolution: (x: Int, y: Int)
    let samplesPerPixel: Int
    let film: Film
    let sampler: Sampler
    let integratorConfiguration: ResolvedIntegratorConfiguration
    let effectiveMaxDepth: Int
    let setupWarnings: [RenderSetupWarning]
}

enum RenderConfigurationResolver {
    static func cameraFullResolution(_ camera: Camera,
                                     fallback: (x: Int, y: Int) = (1280, 720)) -> (x: Int, y: Int) {
        if let perspective = camera as? PerspectiveCamera { return perspective.fullResolution }
        if let orthographic = camera as? OrthographicCamera { return orthographic.fullResolution }
        if let spherical = camera as? SphericalCamera { return spherical.fullResolution }
        if let realistic = camera as? RealisticCamera { return realistic.fullResolution }
        return fallback
    }

    static func resolveIntegratorName(sceneName: String,
                                      overrideName: String? = nil) -> ResolvedIntegratorConfiguration {
        let sceneName = sceneName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedSceneName = sceneName.isEmpty ? "volpath" : sceneName
        let mappedName: String
        switch normalizedSceneName {
        case "mlt":
            mappedName = "sppm"
        case "lightpath":
            mappedName = "bdpt"
        default:
            mappedName = normalizedSceneName
        }

        let effectiveName = RenderIntegratorOverride.effectiveName(from: overrideName) ?? mappedName

        return ResolvedIntegratorConfiguration(sceneName: normalizedSceneName,
                                               mappedName: mappedName,
                                               effectiveName: effectiveName,
                                               wasMapped: mappedName != normalizedSceneName)
    }

    static func resolveMaxDepth(sceneMaxDepth: Int,
                                overrideDepth: Int? = nil) -> Int {
        guard let overrideDepth else { return sceneMaxDepth }
        return max(overrideDepth, 1)
    }

    static func resolveSetup(scene: PBRTScene,
                             camera: Camera,
                             resolution: (x: Int, y: Int),
                             samplesPerPixel: Int,
                             samplerOverrideName: String? = nil,
                             preserveSceneStratifiedShape: Bool,
                             integratorOverrideName: String? = nil,
                             maxDepthOverride: Int? = nil,
                             cameraResolutionFallback: (x: Int, y: Int) = (1280, 720)) -> ResolvedRenderSetup {
        let fullResolution = cameraFullResolution(camera, fallback: cameraResolutionFallback)
        let film = makeFilm(scene: scene,
                            camera: camera,
                            resolution: resolution,
                            cameraResolutionFallback: cameraResolutionFallback)
        let sampler = makeSampler(sceneSampler: scene.sampler,
                                  samplesPerPixel: samplesPerPixel,
                                  fullResolution: fullResolution,
                                  samplerOverrideName: samplerOverrideName,
                                  preserveSceneStratifiedShape: preserveSceneStratifiedShape,
                                  defaultSeed: scene.renderOptions.seed)
        let integratorConfiguration = resolveIntegratorName(sceneName: scene.integratorName,
                                                            overrideName: integratorOverrideName)
        let effectiveMaxDepth = resolveMaxDepth(sceneMaxDepth: scene.maxDepth,
                                                overrideDepth: maxDepthOverride)
        let warnings = setupWarnings(camera: camera,
                                     filmSettings: scene.filmSettings,
                                     sampler: sampler,
                                     integratorName: integratorConfiguration.effectiveName)

        return ResolvedRenderSetup(fullCameraResolution: fullResolution,
                                   resolution: resolution,
                                   samplesPerPixel: max(1, samplesPerPixel),
                                   film: film,
                                   sampler: sampler,
                                   integratorConfiguration: integratorConfiguration,
                                   effectiveMaxDepth: effectiveMaxDepth,
                                   setupWarnings: warnings)
    }

    static func makeFilm(scene: PBRTScene,
                         camera: Camera,
                         resolution: (x: Int, y: Int),
                         cameraResolutionFallback: (x: Int, y: Int) = (1280, 720)) -> Film {
        let fullCameraResolution = cameraFullResolution(camera, fallback: cameraResolutionFallback)
        return Film(resolution: resolution,
                    diagonal: scene.filmSettings.diagonal,
                    filename: scene.filmSettings.filename,
                    filter: scene.pixelFilter,
                    outputColorSpaceName: scene.filmSensorSettings.outputColorSpaceName,
                    sampleBoundsMin: scene.filmCropWindow.sampleBoundsMin(fullResolution: fullCameraResolution))
    }

    static func usesGPUCameraApproximation(integratorName: String) -> Bool {
        switch integratorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "simplepath", "randomwalk", "function", "ambientocclusion", "ao":
            return false
        default:
            return true
        }
    }

    /// The path tracers trace a realistic camera's lens on the GPU; the integrators that
    /// connect paths to the camera (BDPT, SPPM and those mapped onto them) use a matched
    /// perspective camera instead.
    static func usesPerspectiveStandInForRealisticCamera(integratorName: String) -> Bool {
        switch integratorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bdpt", "sppm", "mlt", "lightpath":
            return true
        default:
            return false
        }
    }

    static func setupWarnings(camera: Camera,
                              filmSettings: FilmSettings? = nil,
                              sampler: Sampler? = nil,
                              integratorName: String) -> [RenderSetupWarning] {
        var warnings: [RenderSetupWarning] = []
        if let filmWarning = filmSettings?.rgbOutputFallbackWarning {
            warnings.append(RenderSetupWarning(kind: .filmOutputFallback,
                                               message: filmWarning))
        }
        if let realisticCamera = camera as? RealisticCamera,
           usesPerspectiveStandInForRealisticCamera(integratorName: integratorName) {
            warnings.append(RenderSetupWarning(kind: .cameraApproximation,
                                               message: realisticCamera.gpuApproximationWarning))
        }
        if let sampler,
           usesGPUCameraApproximation(integratorName: integratorName),
           samplerNeedsGPUApproximationWarning(sampler) {
            warnings.append(RenderSetupWarning(kind: .samplerApproximation,
                                               message: gpuSamplerApproximationWarning(for: sampler)))
        }
        return warnings
    }

    static func samplerNeedsGPUApproximationWarning(_ sampler: Sampler) -> Bool {
        !(sampler is IndependentSampler)
    }

    static func gpuSamplerApproximationWarning(for sampler: Sampler) -> String {
        let samplerName: String
        switch sampler {
        case is HaltonSampler:
            samplerName = "Halton"
        case is SobolSampler:
            samplerName = "Sobol"
        case is PaddedSobolSampler:
            samplerName = "Padded Sobol"
        case is ZSobolSampler:
            samplerName = "Z-Sobol"
        case is StratifiedSampler:
            samplerName = "Stratified"
        case is PMJ02BNSampler:
            samplerName = "PMJ02BN"
        default:
            samplerName = "Scene"
        }
        return "\(samplerName) sampler is approximated by the current GPU wavefront path, including surface BSDF/direct-light sampling; use the independent sampler for exact GPU sampler selection until PBRT-style sampler parity is implemented."
    }

    static func textureUploadWarningMessages(from integrator: Integrator) -> [String] {
        if let wavefront = integrator as? WavefrontIntegrator {
            return wavefront.textureUploadIssues.map(\.localizedDescription)
        }
        if let bdpt = integrator as? GPUBDPTIntegrator {
            return bdpt.textureUploadIssues.map(\.localizedDescription)
        }
        if let sppm = integrator as? SPPMIntegrator {
            return sppm.textureUploadIssues.map(\.localizedDescription)
        }
        return []
    }

    static func textureUploadWarnings(from integrator: Integrator) -> [RenderCompletionReport.Warning] {
        textureUploadWarnings(from: textureUploadWarningMessages(from: integrator))
    }

    static func textureUploadWarnings(from messages: [String]) -> [RenderCompletionReport.Warning] {
        messages.map {
            RenderCompletionReport.Warning(kind: .texture, message: $0)
        }
    }

    static func completionReport(for integrator: Integrator,
                                 setupWarnings: [RenderSetupWarning] = []) -> RenderCompletionReport {
        let failureMessage: String?
        if let failure = (integrator as? WavefrontIntegrator)?.lastRenderSetupFailure {
            failureMessage = "Render failed: \(failure.localizedDescription)"
        } else if let failure = (integrator as? GPUBDPTIntegrator)?.lastRenderFailure {
            failureMessage = "Render failed: \(failure.localizedDescription)"
        } else if let failure = (integrator as? SPPMIntegrator)?.lastRenderFailure {
            failureMessage = "Render failed: \(failure.localizedDescription)"
        } else {
            failureMessage = nil
        }

        let warnings = setupWarnings.map {
            RenderCompletionReport.Warning(kind: $0.completionWarningKind, message: $0.message)
        } + textureUploadWarnings(from: integrator)

        return RenderCompletionReport(failureMessage: failureMessage,
                                      warnings: warnings)
    }

    static func integratorDisplayName(for integratorName: String) -> String? {
        switch integratorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bdpt":
            return "Wavefront (BDPT fallback)"
        case "gpubdpt":
            return "GPU BDPT (Experimental)"
        case "simplepath":
            return "SimplePath"
        case "randomwalk":
            return "RandomWalk"
        case "function":
            return "Function"
        case "ambientocclusion", "ao":
            return "Ambient Occlusion"
        case "sppm":
            return "SPPM"
        default:
            return nil
        }
    }

    static func makeIntegrator(effectiveIntegratorName: String,
                               scene: PBRTScene,
                               camera: Camera,
                               sampler: Sampler,
                               film: Film,
                               maxDepth: Int,
                               diagnosticsOptions: RendererDiagnosticsOptions,
                               functionDefaultOutputFilename: String? = nil,
                               buildOnly: Bool = false) throws -> Integrator {
        switch effectiveIntegratorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bdpt":
            return try WavefrontIntegrator(camera: camera,
                                           sampler: sampler,
                                           film: film,
                                           maxDepth: maxDepth,
                                           sensorSettings: scene.filmSensorSettings,
                                           diagnosticsOptions: diagnosticsOptions,
                                           prepareRenderPipelines: !buildOnly)
        case "gpubdpt":
            return try GPUBDPTIntegrator(camera: camera,
                                         sampler: sampler,
                                         film: film,
                                         maxDepth: maxDepth,
                                         sensorSettings: scene.filmSensorSettings,
                                         sceneSPPMSettings: scene.sppmSettings,
                                         diagnosticsOptions: diagnosticsOptions)
        case "simplepath":
            return SimplePathIntegrator(camera: camera,
                                        sampler: sampler,
                                        film: film,
                                        maxDepth: maxDepth,
                                        sampleLights: scene.simplePathSettings.sampleLights,
                                        sampleBSDF: scene.simplePathSettings.sampleBSDF)
        case "randomwalk":
            return RandomWalkIntegrator(camera: camera,
                                        sampler: sampler,
                                        film: film,
                                        maxDepth: maxDepth)
        case "function":
            return FunctionIntegrator(sampler: sampler,
                                      film: film,
                                      settings: scene.functionSettings,
                                      defaultOutputFilename: functionDefaultOutputFilename)
        case "ambientocclusion", "ao":
            return AmbientOcclusionIntegrator(camera: camera,
                                              sampler: sampler,
                                              film: film,
                                              cosSample: scene.aoSettings.cosSample,
                                              maxDistance: scene.aoSettings.maxDistance)
        case "sppm":
            return try SPPMIntegrator(camera: camera,
                                      sampler: sampler,
                                      film: film,
                                      maxDepth: maxDepth,
                                      sensorSettings: scene.filmSensorSettings,
                                      sppmSettings: scene.sppmSettings,
                                      diagnosticsOptions: diagnosticsOptions)
        default:
            return try WavefrontIntegrator(camera: camera,
                                           sampler: sampler,
                                           film: film,
                                           maxDepth: maxDepth,
                                           sensorSettings: scene.filmSensorSettings,
                                           diagnosticsOptions: diagnosticsOptions,
                                           prepareRenderPipelines: !buildOnly)
        }
    }

    static func makeSampler(sceneSampler: Sampler?,
                            samplesPerPixel: Int,
                            fullResolution: (x: Int, y: Int),
                            samplerOverrideName: String? = nil,
                            preserveSceneStratifiedShape: Bool,
                            defaultSeed: Int) -> Sampler {
        let spp = max(1, samplesPerPixel)
        let override = RenderSamplerOverride.fromOverrideName(samplerOverrideName)

        switch override {
        case .halton?:
            return HaltonSampler(samplesPerPixel: spp,
                                 fullResolution: simd_int2(Int32(fullResolution.x), Int32(fullResolution.y)),
                                 seed: defaultSeed)
        case .sobol?:
            return SobolSampler(samplesPerPixel: spp,
                                fullResolution: fullResolution,
                                seed: defaultSeed)
        case .paddedSobol?:
            return PaddedSobolSampler(samplesPerPixel: spp, seed: defaultSeed)
        case .zSobol?:
            return ZSobolSampler(samplesPerPixel: spp,
                                 fullResolution: fullResolution,
                                 seed: defaultSeed)
        case .pmj02bn?:
            return PMJ02BNSampler(samplesPerPixel: min(spp, pbrtPMJ02BNMaxSamples),
                                  seed: defaultSeed)
        case .stratified?:
            let side = max(1, Int((Float(spp).squareRoot()).rounded(.down)))
            return StratifiedSampler(xSamples: side,
                                     ySamples: max(1, spp / side),
                                     seed: defaultSeed)
        case .independent?:
            return IndependentSampler(samplesPerPixel: spp, seed: defaultSeed)
        default:
            return samplerLike(sceneSampler,
                               samplesPerPixel: spp,
                               fullResolution: fullResolution,
                               preserveStratifiedShape: preserveSceneStratifiedShape,
                               defaultSeed: defaultSeed)
        }
    }
}

private extension RenderSetupWarning {
    var completionWarningKind: RenderCompletionReport.Warning.Kind {
        switch kind {
        case .cameraApproximation:
            return .camera
        case .filmOutputFallback:
            return .film
        case .samplerApproximation:
            return .sampler
        }
    }
}

enum RenderOutputWriter {
    enum OutputError: LocalizedError {
        case missingFilm(String)
        case missingImage(String)
        case encodingFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingFilm(let format):
                return "\(format) export requires a completed render film."
            case .missingImage(let format):
                return "No render image is available for \(format) export."
            case .encodingFailed(let format):
                return "Failed to encode \(format) render output."
            }
        }
    }

    static var defaultOutputURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rayloom-output.png")
    }

    static func writeRenderOutput(to url: URL,
                                  film: Film?,
                                  fallbackImage: CGImage? = nil,
                                  exposure: Float,
                                  useACES: Bool,
                                  defaultFormat: String = "png") throws {
        let format = resolvedFormat(for: url, defaultFormat: defaultFormat)
        switch format {
        case "exr":
            guard let film else { throw OutputError.missingFilm("EXR") }
            try writeEXR(film: film, to: url)
        case "hdr":
            guard let film else { throw OutputError.missingFilm("Radiance HDR") }
            guard let data = film.makeRadianceHDR(exposure: exposure) else {
                throw OutputError.encodingFailed("Radiance HDR")
            }
            try data.write(to: url)
        case "tif", "tiff":
            let image = film?.makeImage(exposure: exposure, useACES: useACES) ?? fallbackImage
            guard let image else { throw OutputError.missingImage("TIFF") }
            try writeBitmap(image: image, to: url, type: .tiff, formatName: "TIFF")
        default:
            let image = film?.makeImage(exposure: exposure, useACES: useACES) ?? fallbackImage
            guard let image else { throw OutputError.missingImage("PNG") }
            try writeBitmap(image: image, to: url, type: .png, formatName: "PNG")
        }
    }

    static func resolvedFormat(for url: URL, defaultFormat: String = "png") -> String {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ext.isEmpty ? defaultFormat.lowercased() : ext
    }

    private static func writeEXR(film: Film, to url: URL) throws {
        guard let hdrImage = film.makeHDRImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                "com.ilm.openexr-image" as CFString,
                                                                1,
                                                                nil) else {
            throw OutputError.encodingFailed("EXR")
        }
        CGImageDestinationAddImage(destination, hdrImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw OutputError.encodingFailed("EXR")
        }
    }

    private static func writeBitmap(image: CGImage,
                                    to url: URL,
                                    type: NSBitmapImageRep.FileType,
                                    formatName: String) throws {
        let representation = NSBitmapImageRep(cgImage: image)
        guard let data = representation.representation(using: type, properties: [:]) else {
            throw OutputError.encodingFailed(formatName)
        }
        try data.write(to: url)
    }
}
