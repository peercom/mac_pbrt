import SwiftUI
import UniformTypeIdentifiers
import AppKit
import simd

extension ContentView {
    func startRender() {
        if !isGPUCompatible {
            currentStep = incompatibleGPUMessage
            return
        }
        if loadedSceneURL != nil && !hasSceneAssetAccess {
            currentStep = "Grant folder access for scene assets before rendering."
            return
        }

        let cancellationToken = beginRenderSession()
        let integratorOverride = self.integratorOverride
        renderIntegratorDisplayName = selectedIntegratorDisplayName

        let currentResolution = effectiveResolution
        let currentWidth = currentResolution.x
        let currentHeight = currentResolution.y
        let currentSamples = effectiveSamples
        let currentResolutionOverrideActive = resolutionOverrideActive
        let shouldOverrideMaxDepth = maxDepthOverrideActive
        let maxDepthSetting = maxBounceDepth
        let currentDenoiserEnabled = denoiserEnabled
        let currentExposure = previewExposureValue(exposure)
        let currentUseACES = useACESToneMap
        let customSceneURL = loadedSceneURL
        let cached = cachedParse
        let editedCamera = cameraEdited ? cameraState.map { SendableCameraBox(camera: $0.reconstructCamera()) } : nil

        Task.detached(priority: .userInitiated) { @Sendable in
            let samplesPerPixel = currentSamples
            let preparationRequest = RenderScenePreparationRequest(
                requestedResolution: (x: currentWidth, y: currentHeight),
                usesResolutionOverride: currentResolutionOverrideActive,
                sceneURL: customSceneURL,
                cachedParse: cached,
                editedCamera: editedCamera
            )

            let preparedScene: PreparedRenderScene
            do {
                preparedScene = try await RenderScenePreparation.prepare(
                    request: preparationRequest,
                    status: { message in self.currentStep = message }
                )
                await MainActor.run {
                    self.latestImportReport = preparedScene.importReport
                    self.latestImportSummary = preparedScene.importSummary
                }
            } catch {
                await MainActor.run {
                    self.finishRender(failure: .parseFailure(error))
                }
                return
            }

            if cancellationToken.isCancelled() {
                await MainActor.run {
                    self.finishRender(failure: .cancelled)
                }
                return
            }

            let scene = preparedScene.scene
            let camera = preparedScene.camera
            let res = preparedScene.resolution
            let stats = buildSceneStats(scene: scene, sceneName: customSceneURL?.lastPathComponent ?? "Demo Scene")
            if stats.meshCount == 0 && stats.triangleCount == 0 {
                await MainActor.run {
                    self.sceneStats = stats
                    self.finishRender(failure: .noGeometry)
                }
                return
            }
            let sceneMaxDepth = scene.maxDepth
            let resolvedRes = res
            let diagnosticsLogger = DiagnosticsLogger()
            diagnosticsLogger.log("[Render] scene=\(customSceneURL?.path ?? "built-in") meshes=\(stats.meshCount) triangles=\(stats.triangleCount) lights=\(stats.lightCount) resolution=\(resolvedRes.x)x\(resolvedRes.y) samples=\(samplesPerPixel)")
            await MainActor.run {
                self.sceneStats = stats
                self.activeSceneName = stats.sceneName
                self.activeResolution = resolvedRes
                self.activeSamples = samplesPerPixel
                self.activeMaxDepth = shouldOverrideMaxDepth ? max(maxDepthSetting, 1) : sceneMaxDepth
                self.estimatedRendererMemoryBytes = estimateRendererMemoryBytes(resolution: resolvedRes)
                self.appFootprintBytes = currentProcessFootprintBytes()
                self.currentStep = "Building acceleration structures..."
            }

            let samplerOverride = UserDefaults.standard.string(forKey: "samplerOverride") ?? "scene"
            let preparedIntegrator: PreparedRenderIntegrator
            do {
                preparedIntegrator = try RenderIntegratorSetup.prepare(
                    request: RenderIntegratorSetupRequest(
                        scene: scene,
                        camera: camera,
                        resolution: resolvedRes,
                        samplesPerPixel: samplesPerPixel,
                        samplerOverrideName: samplerOverride,
                        integratorOverrideName: integratorOverride,
                        maxDepthOverride: shouldOverrideMaxDepth ? maxDepthSetting : nil,
                        denoiserEnabled: currentDenoiserEnabled,
                        diagnosticsLogger: diagnosticsLogger
                    )
                )
            } catch {
                await MainActor.run {
                    self.finishRender(failure: .gpuSetupFailure(error, messageProvider: Self.gpuSetupMessage))
                }
                return
            }

            let resolvedSetup = preparedIntegrator.setup
            let film = preparedIntegrator.film
            let integrator = preparedIntegrator.integrator
            let effectiveIntegratorName = preparedIntegrator.effectiveIntegratorName
            let integratorDisplayName = resolvedSetup.integratorConfiguration.displayName

            await MainActor.run {
                self.currentFilm = film
                self.renderIntegratorDisplayName = integratorDisplayName
                self.currentStep = "Tracing rays..."
            }

            let resX = res.x
            let resY = res.y

            let executionResult = RenderExecution.execute(
                request: RenderExecutionRequest(
                    scene: scene,
                    integrator: integrator,
                    film: film,
                    exposure: currentExposure,
                    useACES: currentUseACES,
                    cancellationToken: cancellationToken,
                    setupWarnings: resolvedSetup.setupWarnings
                ),
                progressHandler: { progress, previewImage in
                    self.updateRenderProgress(progress,
                                              previewImage: previewImage,
                                              resolution: (x: resX, y: resY))
                }
            )
            let completionReport = executionResult.completionReport
            if let failureMessage = completionReport.failureMessage {
                await MainActor.run {
                    self.finishRender(failure: .renderFailure(failureMessage))
                }
                return
            }

            if executionResult.wasCancelled {
                await MainActor.run {
                    self.finishRender(failure: .cancelled)
                }
                return
            }

            let outPath = UserDefaults.standard.string(forKey: "cli_out")
                ?? RenderOutputWriter.defaultOutputURL.path
            let finalImage = RenderFinalization.finish(
                request: RenderFinalizationRequest(
                    film: film,
                    resolution: (x: resX, y: resY),
                    samplesPerPixel: samplesPerPixel,
                    integratorName: effectiveIntegratorName,
                    exposure: currentExposure,
                    useACES: currentUseACES,
                    outputURL: URL(fileURLWithPath: outPath),
                    diagnosticsLogger: diagnosticsLogger
                )
            )
            await MainActor.run {
                self.finishRender(image: finalImage,
                                  resolution: (x: resX, y: resY),
                                  report: completionReport)
                if UserDefaults.standard.string(forKey: "cli_file") != nil {
                    exit(0)
                }
            }
        }
    }

    @MainActor
    func requestRenderCancellation() {
        renderSession.requestCancellation()
        if renderSession.isRendering {
            currentStep = "Cancelling..."
        }
    }

    @MainActor
    private func beginRenderSession() -> RenderCancellationToken {
        let cancellationToken = renderSession.begin()
        showPreview = false
        releasePreviewResourcesForRender()
        renderedImage = nil
        currentFilm = nil
        appFootprintBytes = currentProcessFootprintBytes()
        return cancellationToken
    }

    @MainActor
    private func updateRenderProgress(_ newProgress: Double,
                                      previewImage: CGImage?,
                                      resolution: (x: Int, y: Int)) {
        renderSession.updateProgress(newProgress)
        appFootprintBytes = currentProcessFootprintBytes()
        if let cgImage = previewImage {
            renderedImage = NSImage(cgImage: cgImage,
                                    size: NSSize(width: resolution.x, height: resolution.y))
        }
    }

    @MainActor
    private func finishRender(status: String,
                              warnings: [RenderCompletionReport.Warning] = [],
                              progress finalProgress: Double? = nil) {
        renderSession.finish(warnings: warnings, progress: finalProgress)
        currentStep = status
        appFootprintBytes = currentProcessFootprintBytes()
    }

    @MainActor
    private func finishRender(failure: RenderTaskFailurePresentation) {
        finishRender(status: failure.status)
        if failure.marksGPUIncompatible {
            isGPUCompatible = false
            gpuCompatibilityMessage = failure.status
        }
    }

    @MainActor
    private func finishRender(image: CGImage?,
                              resolution: (x: Int, y: Int),
                              report: RenderCompletionReport) {
        if let image {
            renderedImage = NSImage(cgImage: image,
                                    size: NSSize(width: resolution.x, height: resolution.y))
        }
        finishRender(status: report.finishedStatusMessage,
                     warnings: report.warnings,
                     progress: 1.0)
    }

    // MARK: - GPU Compatibility

    func evaluateGPUCompatibility() async {
        do {
            try WavefrontIntegrator.preflightCompatibilityCheck()
            await MainActor.run {
                isGPUCompatible = true
                gpuCompatibilityMessage = nil
            }
        } catch {
            let message = Self.gpuSetupMessage(for: error)
            await MainActor.run {
                isGPUCompatible = false
                gpuCompatibilityMessage = message
                currentStep = message
            }
        }
    }

    nonisolated static func gpuSetupMessage(for error: Error) -> String {
        if let setupError = error as? WavefrontIntegrator.SetupError {
            switch setupError {
            case .metalContext(.unsupportedGPU):
                return incompatibleGPUMessage
            default:
                return "GPU setup failed: \(setupError.localizedDescription)"
            }
        }
        if let metalError = error as? MetalContext.Error {
            switch metalError {
            case .unsupportedGPU:
                return incompatibleGPUMessage
            default:
                return "GPU setup failed: \(metalError.localizedDescription)"
            }
        }
        return "GPU setup failed: \(error.localizedDescription)"
    }

}
