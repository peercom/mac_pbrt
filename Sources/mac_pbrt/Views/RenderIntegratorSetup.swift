import Foundation

struct RenderIntegratorSetupRequest {
    let scene: PBRTScene
    let camera: Camera
    let resolution: (x: Int, y: Int)
    let samplesPerPixel: Int
    let samplerOverrideName: String
    let integratorOverrideName: String
    let maxDepthOverride: Int?
    let denoiserEnabled: Bool
    let diagnosticsLogger: DiagnosticsLogger
}

struct PreparedRenderIntegrator {
    let setup: ResolvedRenderSetup
    let integrator: Integrator

    var film: Film {
        setup.film
    }

    var effectiveIntegratorName: String {
        setup.integratorConfiguration.effectiveName
    }
}

enum RenderIntegratorSetup {
    static func prepare(request: RenderIntegratorSetupRequest) throws -> PreparedRenderIntegrator {
        let setup = RenderConfigurationResolver.resolveSetup(
            scene: request.scene,
            camera: request.camera,
            resolution: request.resolution,
            samplesPerPixel: request.samplesPerPixel,
            samplerOverrideName: request.samplerOverrideName,
            preserveSceneStratifiedShape: false,
            integratorOverrideName: request.integratorOverrideName,
            maxDepthOverride: request.maxDepthOverride
        )

        if setup.integratorConfiguration.wasMapped {
            request.diagnosticsLogger.log("Mapping integrator '\(setup.integratorConfiguration.sceneName)' -> '\(setup.integratorConfiguration.mappedName)' (closest available estimator)")
        }
        for warning in setup.setupWarnings {
            request.diagnosticsLogger.log(warning.logMessage)
        }

        let integrator = try RenderConfigurationResolver.makeIntegrator(
            effectiveIntegratorName: setup.integratorConfiguration.effectiveName,
            scene: request.scene,
            camera: request.camera,
            sampler: setup.sampler,
            film: setup.film,
            maxDepth: setup.effectiveMaxDepth,
            diagnosticsOptions: request.diagnosticsLogger.options
        )

        if let wavefront = integrator as? WavefrontIntegrator {
            wavefront.denoiserEnabled = request.denoiserEnabled
        }

        return PreparedRenderIntegrator(setup: setup, integrator: integrator)
    }
}
