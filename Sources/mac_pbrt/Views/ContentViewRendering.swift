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
        let taskEditedCamera = (cameraEdited && cameraState != nil)
            ? SendableCameraBox(camera: cameraState!.reconstructCamera())
            : nil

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
                    self.isRendering = false
                    self.renderCancellation = nil
                    self.currentStep = "Scene parse failed: \(error.localizedDescription)"
                }
                return
            }

            if cancellationToken.isCancelled() {
                await MainActor.run {
                    self.isRendering = false
                    self.renderCancellation = nil
                    self.currentStep = "Cancelled"
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
                }
                return
            }

            let stats = buildSceneStats(scene: scene, sceneName: customSceneURL?.lastPathComponent ?? "Demo Scene")
            if stats.meshCount == 0 && stats.triangleCount == 0 {
                await MainActor.run {
                    self.isRendering = false
                    self.renderCancellation = nil
                    self.sceneStats = stats
                    self.currentStep = "Render aborted: parsed scene contains no geometry."
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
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

            let film = Film(resolution: resolvedRes,
                            diagonal: scene.filmSettings.diagonal,
                            filename: scene.filmSettings.filename,
                            filter: scene.pixelFilter,
                            outputColorSpaceName: scene.filmSensorSettings.outputColorSpaceName,
                            sampleBoundsMin: scene.filmCropWindow.sampleBoundsMin(fullResolution: cameraFullResolution(camera)))
            let samplerOverride = UserDefaults.standard.string(forKey: "samplerOverride") ?? "scene"
            let fullCameraRes = cameraFullResolution(camera)
            let sampler: Sampler
            if samplerOverride == "halton" {
                sampler = HaltonSampler(samplesPerPixel: samplesPerPixel,
                                        fullResolution: simd_int2(Int32(fullCameraRes.x), Int32(fullCameraRes.y)))
            } else if samplerOverride == "sobol" {
                sampler = SobolSampler(samplesPerPixel: samplesPerPixel, fullResolution: fullCameraRes)
            } else if samplerOverride == "stratified" {
                let side = max(1, Int((Float(samplesPerPixel).squareRoot()).rounded(.down)))
                sampler = StratifiedSampler(xSamples: side,
                                            ySamples: max(1, samplesPerPixel / side),
                                            seed: scene.renderOptions.seed)
            } else if samplerOverride == "independent" {
                sampler = IndependentSampler(samplesPerPixel: samplesPerPixel, seed: scene.renderOptions.seed)
            } else {
                sampler = samplerLike(scene.sampler,
                                      samplesPerPixel: samplesPerPixel,
                                      fullResolution: fullCameraRes,
                                      defaultSeed: scene.renderOptions.seed)
            }

            await MainActor.run { self.currentFilm = film }

            let integratorOverride = UserDefaults.standard.string(forKey: "integratorOverride") ?? "scene"
            let sceneIntegrator = scene.integratorName.lowercased()
            let mappedIntegrator: String
            switch sceneIntegrator {
            case "mlt":
                mappedIntegrator = "sppm"
            case "lightpath":
                mappedIntegrator = "bdpt"
            default:
                mappedIntegrator = sceneIntegrator
            }
            let effectiveIntegratorName = (integratorOverride == "scene") ? mappedIntegrator : integratorOverride
            if mappedIntegrator != sceneIntegrator {
                diagnosticsLogger.log("Mapping integrator '\(sceneIntegrator)' -> '\(mappedIntegrator)' (closest available estimator)")
            }
            let effectiveMaxDepth = shouldOverrideMaxDepth ? max(maxDepthSetting, 1) : scene.maxDepth

            let integrator: Integrator
            do {
                if let realisticCamera = camera as? RealisticCamera,
                   Self.usesGPUCameraApproximation(integratorName: effectiveIntegratorName) {
                    diagnosticsLogger.log("[Camera Warning] \(realisticCamera.gpuApproximationWarning)")
                }
                if effectiveIntegratorName == "bdpt" {
                    integrator = try GPUBDPTIntegrator(camera: camera,
                                                        sampler: sampler,
                                                        film: film,
                                                        maxDepth: effectiveMaxDepth,
                                                        sensorSettings: scene.filmSensorSettings,
                                                        sceneSPPMSettings: scene.sppmSettings,
                                                        diagnosticsOptions: diagnosticsLogger.options)
                } else if effectiveIntegratorName == "simplepath" {
                    integrator = SimplePathIntegrator(camera: camera,
                                                      sampler: sampler,
                                                      film: film,
                                                      maxDepth: effectiveMaxDepth,
                                                      sampleLights: scene.simplePathSettings.sampleLights,
                                                      sampleBSDF: scene.simplePathSettings.sampleBSDF)
                } else if effectiveIntegratorName == "randomwalk" {
                    integrator = RandomWalkIntegrator(camera: camera,
                                                      sampler: sampler,
                                                      film: film,
                                                      maxDepth: effectiveMaxDepth)
                } else if effectiveIntegratorName == "function" {
                    integrator = FunctionIntegrator(sampler: sampler,
                                                    film: film,
                                                    settings: scene.functionSettings)
                } else if effectiveIntegratorName == "ambientocclusion" || effectiveIntegratorName == "ao" {
                    integrator = AmbientOcclusionIntegrator(camera: camera,
                                                            sampler: sampler,
                                                            film: film,
                                                            cosSample: scene.aoSettings.cosSample,
                                                            maxDistance: scene.aoSettings.maxDistance)
                } else if effectiveIntegratorName == "sppm" {
                    integrator = try SPPMIntegrator(camera: camera, sampler: sampler, film: film,
                                                     maxDepth: effectiveMaxDepth,
                                                     sensorSettings: scene.filmSensorSettings,
                                                     sppmSettings: scene.sppmSettings,
                                                     diagnosticsOptions: diagnosticsLogger.options)
                } else {
                    integrator = try WavefrontIntegrator(camera: camera, sampler: sampler, film: film,
                                                         maxDepth: effectiveMaxDepth,
                                                         sensorSettings: scene.filmSensorSettings,
                                                         diagnosticsOptions: diagnosticsLogger.options)
                }
            } catch {
                let message = Self.gpuSetupMessage(for: error)
                await MainActor.run {
                    self.isRendering = false
                    self.renderCancellation = nil
                    self.isGPUCompatible = false
                    self.gpuCompatibilityMessage = message
                    self.currentStep = message
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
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

            if cancellationToken.isCancelled() {
                await MainActor.run {
                    self.isRendering = false
                    self.renderCancellation = nil
                    self.currentStep = "Cancelled"
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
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

            let outPath = UserDefaults.standard.string(forKey: "cli_out") ?? "/tmp/output.png"
            let outExt = URL(fileURLWithPath: outPath).pathExtension.lowercased()
            if outExt == "exr" {
                if let hdrCGImage = film.makeHDRImage() {
                    if let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, "com.ilm.openexr-image" as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, hdrCGImage, nil)
                        CGImageDestinationFinalize(dest)
                    }
                }
            } else if let cgImage = film.makeImage(exposure: currentExposure, useACES: currentUseACES) {
                let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
                if let pngData = bitmapRep.representation(using: .png, properties: [:]) {
                    try? pngData.write(to: URL(fileURLWithPath: outPath))
                }
            }

            let finalImage = film.makeImage(exposure: currentExposure, useACES: currentUseACES)
            await MainActor.run {
                if let cgImage = finalImage {
                    self.renderedImage = NSImage(cgImage: cgImage, size: NSSize(width: resX, height: resY))
                }
                self.isRendering = false
                self.renderCancellation = nil
                self.currentStep = "Finished"
                self.progress = 1.0
                self.appResidentMemoryBytes = currentResidentMemoryBytes()
                if UserDefaults.standard.string(forKey: "cli_file") != nil {
                    exit(0)
                }
            }
        }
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

    nonisolated static func usesGPUCameraApproximation(integratorName: String) -> Bool {
        switch integratorName.lowercased() {
        case "simplepath", "randomwalk", "function", "ambientocclusion", "ao":
            return false
        default:
            return true
        }
    }


}
