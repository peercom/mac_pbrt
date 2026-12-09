import Foundation

/// GPU-backed bidirectional transport path for requested `Integrator "bdpt"`.
///
/// This path intentionally reuses the Metal camera-visible-point and light/photon
/// traversal infrastructure that SPPM already shares with `WavefrontIntegrator`.
/// It gives BDPT scenes a GPU execution path with camera/light subpath work,
/// volumetric visible points, medium boundary tracking, and light-path
/// connections on the GPU while the exact PBRT endpoint/PDF MIS audit continues.
public final class GPUBDPTIntegrator: Integrator {
    private let gpuIntegrator: SPPMIntegrator
    private let diagnostics: DiagnosticsLogger
    public var lastRenderFailure: SPPMIntegrator.RenderFailure? {
        gpuIntegrator.lastRenderFailure
    }

    public var textureUploadIssues: [WavefrontIntegrator.TextureUploadIssue] {
        gpuIntegrator.textureUploadIssues
    }

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                maxDepth: Int,
                sensorSettings: FilmSensorSettings = FilmSensorSettings(),
                sceneSPPMSettings: SPPMSettings = SPPMSettings(),
                diagnosticsOptions: RendererDiagnosticsOptions = .fromEnvironment()) throws {
        self.diagnostics = DiagnosticsLogger(options: diagnosticsOptions)
        let photonsPerIteration = sceneSPPMSettings.photonsPerIteration > 0
            ? sceneSPPMSettings.photonsPerIteration
            : max(1, film.fullResolution.x * film.fullResolution.y * 4)
        let bdptSettings = SPPMSettings(photonsPerIteration: photonsPerIteration,
                                        initialRadius: sceneSPPMSettings.initialRadius,
                                        alpha: 1.0,
                                        seed: sceneSPPMSettings.seed)
        self.gpuIntegrator = try SPPMIntegrator(camera: camera,
                                                sampler: sampler,
                                                film: film,
                                                maxDepth: maxDepth,
                                                sensorSettings: sensorSettings,
                                                sppmSettings: bdptSettings,
                                                bdptMode: true,
                                                diagnosticsOptions: diagnosticsOptions)
    }

    public func render(scene: PBRTScene,
                       progress: ((Double) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) {
        diagnostics.log("[GPU BDPT] Rendering requested bdpt on the Metal bidirectional path.")
        gpuIntegrator.render(scene: scene, progress: progress, shouldCancel: shouldCancel)
    }
}
