import SwiftUI
import UniformTypeIdentifiers
import AppKit
import ImageIO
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

        let cancellationToken = RenderCancellationToken()
        renderCancellation = cancellationToken
        isRendering = true
        showPreview = false
        releasePreviewResourcesForRender()
        renderedImage = nil
        currentFilm = nil
        renderWarnings = []
        progress = 0
        renderStartTime = Date()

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
        let taskEditedCamera: SendableCameraBox?
        if cameraEdited, let cameraState {
            taskEditedCamera = SendableCameraBox(camera: cameraState.reconstructCamera())
        } else {
            taskEditedCamera = nil
        }

        Task.detached(priority: .userInitiated) { @Sendable in
            var scene: PBRTScene
            var camera: Camera
            var res = (x: currentWidth, y: currentHeight)
            let samplesPerPixel = currentSamples

            do {
                if let cached, cached.resolution.x == currentWidth && cached.resolution.y == currentHeight {
                    scene = cached.scene
                    camera = taskEditedCamera?.camera ?? cached.camera
                    res = cached.resolution
                    let importReport = cached.importReport
                    let importSummary = cached.importSummary
                    await MainActor.run {
                        self.latestImportReport = importReport
                        self.latestImportSummary = importSummary
                        self.currentStep = "Building acceleration structures..."
                    }
                } else if let targetURL = customSceneURL {
                    await MainActor.run { self.currentStep = "Parsing scene..." }
                    let parseURL: URL
                    if targetURL.pathExtension.lowercased() == "blend" {
                        parseURL = try await BlenderImporter.shared.importScene(from: targetURL) { message in
                            Task { @MainActor in
                                self.currentStep = message
                            }
                        }
                    } else {
                        parseURL = targetURL
                    }
                    let parsed = try parseScene(url: parseURL, resolution: currentResolutionOverrideActive ? res : nil)
                    scene = parsed.scene
                    camera = parsed.camera
                    res = parsed.resolution
                    let importReport = parsed.importReport
                    let importSummary = parsed.importSummary
                    await MainActor.run {
                        self.latestImportReport = importReport
                        self.latestImportSummary = importSummary
                    }
                } else {
                    await MainActor.run { self.currentStep = "Parsing scene..." }
                    let fallback = buildFallbackScene(resolution: res)
                    scene = fallback.scene
                    camera = fallback.camera
                    res = fallback.resolution
                    await MainActor.run {
                        self.latestImportReport = nil
                        self.latestImportSummary = nil
                    }
                }
            } catch {
                await MainActor.run {
                    self.finishRender(status: "Scene parse failed: \(error.localizedDescription)")
                }
                return
            }

            if cancellationToken.isCancelled() {
                await MainActor.run {
                    self.finishRender(status: "Cancelled")
                }
                return
            }

            let stats = buildSceneStats(scene: scene, sceneName: customSceneURL?.lastPathComponent ?? "Demo Scene")
            if stats.meshCount == 0 && stats.triangleCount == 0 {
                await MainActor.run {
                    self.sceneStats = stats
                    self.finishRender(status: "Render aborted: parsed scene contains no geometry.")
                }
                return
            }
            let sceneMaxDepth = scene.maxDepth
            let resolvedRes = res
            let activeIntegratorName = scene.integratorName.isEmpty ? "Path" : scene.integratorName
            let diagnosticsLogger = DiagnosticsLogger()
            diagnosticsLogger.log("[Render] scene=\(customSceneURL?.path ?? "built-in") meshes=\(stats.meshCount) triangles=\(stats.triangleCount) lights=\(stats.lightCount) resolution=\(resolvedRes.x)x\(resolvedRes.y) samples=\(samplesPerPixel)")
            if let filmWarning = scene.filmSettings.rgbOutputFallbackWarning {
                diagnosticsLogger.log("[Film Warning] \(filmWarning)")
            }

            await MainActor.run {
                self.sceneStats = stats
                self.activeSceneName = stats.sceneName
                self.activeResolution = resolvedRes
                self.activeSamples = samplesPerPixel
                self.activeIntegratorName = activeIntegratorName
                self.activeMaxDepth = shouldOverrideMaxDepth ? max(maxDepthSetting, 1) : sceneMaxDepth
                self.estimatedRendererMemoryBytes = estimateRendererMemoryBytes(resolution: resolvedRes)
                self.appResidentMemoryBytes = currentResidentMemoryBytes()
                self.currentStep = "Building acceleration structures..."
            }

            let film = RenderConfigurationResolver.makeFilm(scene: scene,
                                                            camera: camera,
                                                            resolution: resolvedRes)
            let samplerOverride = UserDefaults.standard.string(forKey: "samplerOverride") ?? "scene"
            let fullCameraRes = RenderConfigurationResolver.cameraFullResolution(camera)
            let sampler = RenderConfigurationResolver.makeSampler(sceneSampler: scene.sampler,
                                                                  samplesPerPixel: samplesPerPixel,
                                                                  fullResolution: fullCameraRes,
                                                                  samplerOverrideName: samplerOverride,
                                                                  preserveSceneStratifiedShape: false,
                                                                  defaultSeed: scene.renderOptions.seed)

            await MainActor.run { self.currentFilm = film }

            let integratorOverride = UserDefaults.standard.string(forKey: "integratorOverride") ?? "scene"
            let resolvedIntegrator = RenderConfigurationResolver.resolveIntegratorName(sceneName: scene.integratorName,
                                                                                       overrideName: integratorOverride)
            let effectiveIntegratorName = resolvedIntegrator.effectiveName
            if resolvedIntegrator.wasMapped {
                diagnosticsLogger.log("Mapping integrator '\(resolvedIntegrator.sceneName)' -> '\(resolvedIntegrator.mappedName)' (closest available estimator)")
            }
            let effectiveMaxDepth = RenderConfigurationResolver.resolveMaxDepth(sceneMaxDepth: scene.maxDepth,
                                                                                overrideDepth: shouldOverrideMaxDepth ? maxDepthSetting : nil)
            let setupWarnings = RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                          integratorName: effectiveIntegratorName)
            for warning in setupWarnings {
                diagnosticsLogger.log(warning.logMessage)
            }

            let integrator: Integrator
            do {
                integrator = try RenderConfigurationResolver.makeIntegrator(effectiveIntegratorName: effectiveIntegratorName,
                                                                            scene: scene,
                                                                            camera: camera,
                                                                            sampler: sampler,
                                                                            film: film,
                                                                            maxDepth: effectiveMaxDepth,
                                                                            diagnosticsOptions: diagnosticsLogger.options)
            } catch {
                let message = Self.gpuSetupMessage(for: error)
                await MainActor.run {
                    self.finishRender(status: message)
                    self.isGPUCompatible = false
                    self.gpuCompatibilityMessage = message
                }
                return
            }

            if let wavefront = integrator as? WavefrontIntegrator {
                wavefront.denoiserEnabled = currentDenoiserEnabled
            }

            await MainActor.run { self.currentStep = "Tracing rays..." }

            var lastUpdateTime = Date()
            let resX = res.x
            let resY = res.y

            integrator.render(scene: scene, progress: { p in
                let now = Date()
                var previewImage: CGImage?
                if now.timeIntervalSince(lastUpdateTime) >= 0.5 || p >= 1.0 {
                    previewImage = film.makeImage(exposure: currentExposure, useACES: currentUseACES)
                    lastUpdateTime = now
                }
                Task { @MainActor in
                    self.progress = p
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
                    if let cgImage = previewImage {
                        self.renderedImage = NSImage(cgImage: cgImage, size: NSSize(width: resX, height: resY))
                    }
                }
            }, shouldCancel: {
                cancellationToken.isCancelled()
            })

            let completionReport = RenderConfigurationResolver.completionReport(for: integrator,
                                                                               setupWarnings: setupWarnings)
            if let failureMessage = completionReport.failureMessage {
                await MainActor.run {
                    self.finishRender(status: failureMessage)
                }
                return
            }

            if cancellationToken.isCancelled() {
                await MainActor.run {
                    self.finishRender(status: "Cancelled")
                }
                return
            }

            let summary = film.radianceSummary()
            let diagnosticText = """
            resolution=\(resX)x\(resY)
            samples=\(samplesPerPixel)
            integrator=\(effectiveIntegratorName)
            exposure=\(currentExposure)
            useACES=\(currentUseACES)
            min=\(summary.min.x),\(summary.min.y),\(summary.min.z)
            max=\(summary.max.x),\(summary.max.y),\(summary.max.z)
            avg=\(summary.avg.x),\(summary.avg.y),\(summary.avg.z)
            nonZeroPixels=\(summary.nonZeroPixels)
            weightedPixels=\(summary.weightedPixels)
            """
            if let statsURL = diagnosticsLogger.debugArtifactURL(named: "mac_pbrt_gui_render_stats.txt") {
                try? diagnosticText.write(to: statsURL,
                                          atomically: true,
                                          encoding: .utf8)
                if let hdrCGImage = film.makeHDRImage(),
                   let exrURL = diagnosticsLogger.debugArtifactURL(named: "mac_pbrt_gui_last.exr"),
                   let debugDest = CGImageDestinationCreateWithURL(exrURL as CFURL,
                                                                   "com.ilm.openexr-image" as CFString,
                                                                   1,
                                                                   nil) {
                    CGImageDestinationAddImage(debugDest, hdrCGImage, nil)
                    CGImageDestinationFinalize(debugDest)
                }
            }

            let outPath = UserDefaults.standard.string(forKey: "cli_out")
                ?? RenderOutputWriter.defaultOutputURL.path
            try? RenderOutputWriter.writeRenderOutput(to: URL(fileURLWithPath: outPath),
                                                      film: film,
                                                      exposure: currentExposure,
                                                      useACES: currentUseACES)

            let finalImage = film.makeImage(exposure: currentExposure, useACES: currentUseACES)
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
    private func finishRender(status: String,
                              warnings: [String] = [],
                              progress finalProgress: Double? = nil) {
        isRendering = false
        renderCancellation = nil
        currentStep = status
        renderWarnings = warnings
        if let finalProgress {
            progress = finalProgress
        }
        appResidentMemoryBytes = currentResidentMemoryBytes()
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
                     warnings: report.warningMessages,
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
