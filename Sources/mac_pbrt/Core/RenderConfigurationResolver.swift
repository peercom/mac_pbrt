import Foundation
import AppKit
import ImageIO
import simd

struct ResolvedIntegratorConfiguration: Equatable {
    let sceneName: String
    let mappedName: String
    let effectiveName: String
    let wasMapped: Bool
}

struct RenderSetupWarning: Equatable {
    enum Kind: String, Equatable {
        case cameraApproximation
    }

    let kind: Kind
    let message: String

    var logMessage: String {
        switch kind {
        case .cameraApproximation:
            return "[Camera Warning] \(message)"
        }
    }
}

struct RenderCompletionReport: Equatable {
    let failureMessage: String?
    let warningMessages: [String]

    var hasFailure: Bool {
        failureMessage != nil
    }

    var finishedStatusMessage: String {
        warningMessages.isEmpty
            ? "Finished"
            : "Finished with \(warningMessages.count) warning\(warningMessages.count == 1 ? "" : "s")"
    }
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

        let normalizedOverride = overrideName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let effectiveName = (normalizedOverride == nil || normalizedOverride == "" || normalizedOverride == "scene")
            ? mappedName
            : normalizedOverride!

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

    static func setupWarnings(camera: Camera,
                              integratorName: String) -> [RenderSetupWarning] {
        guard let realisticCamera = camera as? RealisticCamera,
              usesGPUCameraApproximation(integratorName: integratorName) else {
            return []
        }
        return [RenderSetupWarning(kind: .cameraApproximation,
                                   message: realisticCamera.gpuApproximationWarning)]
    }

    static func textureUploadWarningMessages(from integrator: Integrator) -> [String] {
        if let wavefront = integrator as? WavefrontIntegrator {
            return wavefront.textureUploadIssues.map(\.localizedDescription)
        }
        if let sppm = integrator as? SPPMIntegrator {
            return sppm.textureUploadIssues.map(\.localizedDescription)
        }
        return []
    }

    static func completionReport(for integrator: Integrator,
                                 setupWarnings: [RenderSetupWarning] = []) -> RenderCompletionReport {
        let failureMessage: String?
        if let failure = (integrator as? WavefrontIntegrator)?.lastRenderSetupFailure {
            failureMessage = "Render failed: \(failure.localizedDescription)"
        } else if let failure = (integrator as? SPPMIntegrator)?.lastRenderFailure {
            failureMessage = "Render failed: \(failure.localizedDescription)"
        } else {
            failureMessage = nil
        }

        return RenderCompletionReport(failureMessage: failureMessage,
                                      warningMessages: setupWarnings.map(\.message) + textureUploadWarningMessages(from: integrator))
    }

    static func integratorDisplayName(for integratorName: String) -> String? {
        switch integratorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bdpt":
            return "GPU BDPT"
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
                               functionDefaultOutputFilename: String? = nil) throws -> Integrator {
        switch effectiveIntegratorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bdpt":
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
                                           diagnosticsOptions: diagnosticsOptions)
        }
    }

    static func makeSampler(sceneSampler: Sampler?,
                            samplesPerPixel: Int,
                            fullResolution: (x: Int, y: Int),
                            samplerOverrideName: String? = nil,
                            preserveSceneStratifiedShape: Bool,
                            defaultSeed: Int) -> Sampler {
        let spp = max(1, samplesPerPixel)
        let overrideName = samplerOverrideName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch overrideName {
        case "halton":
            return HaltonSampler(samplesPerPixel: spp,
                                 fullResolution: simd_int2(Int32(fullResolution.x), Int32(fullResolution.y)))
        case "sobol":
            return SobolSampler(samplesPerPixel: spp, fullResolution: fullResolution)
        case "stratified":
            let side = max(1, Int((Float(spp).squareRoot()).rounded(.down)))
            return StratifiedSampler(xSamples: side,
                                     ySamples: max(1, spp / side),
                                     seed: defaultSeed)
        case "independent":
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
