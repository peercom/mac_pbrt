import SwiftUI
import UniformTypeIdentifiers
import AppKit
import ImageIO
import simd

extension ContentView {
    func openSceneFile() {
        guard !isLoadingScene && !isRendering else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var sceneTypes: [UTType] = []
        if let pbrt = UTType(filenameExtension: "pbrt") { sceneTypes.append(pbrt) }
        if let loom = UTType(filenameExtension: "loom") { sceneTypes.append(loom) }
        panel.allowedContentTypes = sceneTypes.isEmpty ? [.data] : sceneTypes

        if panel.runModal() == .OK, let url = panel.url {
            let hasAccess = ensureSceneAssetAccess(for: url)
            loadedSceneURL = url
            hasSceneAssetAccess = hasAccess
            sceneAccessMessage = hasAccess ? nil : "Grant folder access for scene assets to load referenced meshes and textures."
            resetDerivedSceneArtifacts()
            cachedParse = nil
            cameraState = nil
            cameraEdited = false
            lightStates = nil
            fileDefaults = SceneFileDefaults()
            resolutionOverrideActive = false
            samplesOverrideActive = false
            maxDepthOverrideActive = false
            renderedImage = nil
            latestImportReport = nil
            latestImportSummary = nil
            selectedNodeID = nil
            progress = 0.0
            currentStep = hasAccess
                ? "Loaded \(url.lastPathComponent), parsing scene..."
                : "Loaded \(url.lastPathComponent). Additional folder access is required."
            activeSceneName = url.lastPathComponent
            if hasAccess {
                isLoadingScene = true
                loadingMessage = "Parsing \(url.lastPathComponent)..."
                analyzeSceneForStats(url: url)
            }
        }
    }

    func openGltfFile() {
        guard !isLoadingScene && !isRendering else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var gltfTypes: [UTType] = []
        if let gltf = UTType(filenameExtension: "gltf") { gltfTypes.append(gltf) }
        if let glb = UTType(filenameExtension: "glb") { gltfTypes.append(glb) }
        panel.allowedContentTypes = gltfTypes.isEmpty ? [.data] : gltfTypes

        if panel.runModal() == .OK, let url = panel.url {
            let hasAccess = ensureSceneAssetAccess(for: url)
            loadedSceneURL = url
            hasSceneAssetAccess = hasAccess
            sceneAccessMessage = hasAccess ? nil : "Grant folder access for scene assets."
            resetDerivedSceneArtifacts()
            cachedParse = nil
            cameraState = nil
            cameraEdited = false
            lightStates = nil
            fileDefaults = SceneFileDefaults()
            resolutionOverrideActive = false
            samplesOverrideActive = false
            maxDepthOverrideActive = false
            renderedImage = nil
            latestImportReport = nil
            latestImportSummary = nil
            selectedNodeID = nil
            progress = 0.0
            activeSceneName = url.lastPathComponent
            if hasAccess {
                isLoadingScene = true
                loadingMessage = "Importing \(url.lastPathComponent)..."
                analyzeSceneForStats(url: url)
            }
        }
    }

    func openBlenderFile() {
        guard !isLoadingScene && !isRendering else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let blend = UTType(filenameExtension: "blend") {
            panel.allowedContentTypes = [blend]
        } else {
            panel.allowedContentTypes = [.data]
        }

        if panel.runModal() == .OK, let url = panel.url {
            let hasAccess = ensureSceneAssetAccess(for: url)
            loadedSceneURL = url
            hasSceneAssetAccess = hasAccess
            sceneAccessMessage = hasAccess ? nil : "Grant folder access for scene assets."
            resetDerivedSceneArtifacts()
            cachedParse = nil
            cameraState = nil
            cameraEdited = false
            lightStates = nil
            fileDefaults = SceneFileDefaults()
            resolutionOverrideActive = false
            samplesOverrideActive = false
            maxDepthOverrideActive = false
            renderedImage = nil
            latestImportReport = nil
            latestImportSummary = nil
            selectedNodeID = nil
            progress = 0.0
            activeSceneName = url.lastPathComponent
            if hasAccess {
                isLoadingScene = true
                loadingMessage = "Converting \(url.lastPathComponent)..."
                analyzeSceneForStats(url: url)
            }
        }
    }

    func analyzeSceneForStats(url: URL) {
        loadingTask = Task.detached(priority: .userInitiated) {
            do {
                let sourceURL = url
                var parseURL = url
                if url.pathExtension.lowercased() == "blend" {
                    parseURL = try await BlenderImporter.shared.importScene(from: url) { message in
                        Task { @MainActor in
                            self.loadingMessage = message
                            self.currentStep = message
                        }
                    }
                }

                let parsed = try parseScene(url: parseURL, resolution: nil)
                let stats = buildSceneStats(scene: parsed.scene, sceneName: sourceURL.lastPathComponent)
                if sourceURL.pathExtension.lowercased() == "blend", stats.triangleCount == 0 {
                    throw NSError(domain: "RayLoom.blender.import", code: 3001,
                                  userInfo: [NSLocalizedDescriptionKey: "Blender import produced no renderable geometry."])
                }
                DiagnosticsLogger().log(.debug, "[Scene Load] source=\(sourceURL.path) parsed=\(parseURL.path) meshes=\(stats.meshCount) triangles=\(stats.triangleCount) lights=\(stats.lightCount)")
                let bounds = parsed.scene.aggregate.bounds()
                let sceneSamples = parsed.sceneSamples
                let parsedResolution = parsed.resolution
                let importReport = parsed.importReport
                let importSummary = parsed.importSummary
                let integratorName = parsed.scene.integratorName.isEmpty ? "Path" : parsed.scene.integratorName
                let samplerName = parsed.scene.sampler.map { String(describing: type(of: $0)) }
                let isBlenderImport = sourceURL.pathExtension.lowercased() == "blend"
                let parsedSceneURL = parseURL
                let defaultDisplayExposure = isBlenderImport ? blenderDefaultDisplayExposure : nil
                let defaultDisplayUsesACES = isBlenderImport ? blenderDefaultDisplayUsesACES : nil
                let previewBounds = (
                    min: simd_float3(bounds.pMin.x, bounds.pMin.y, bounds.pMin.z),
                    max: simd_float3(bounds.pMax.x, bounds.pMax.y, bounds.pMax.z)
                )

                let editableCam = EditableCameraState(from: parsed.camera)
                let editableLights: [EditableLightState] = parsed.scene.lights.enumerated().compactMap { (idx, light) in
                    guard !light.isGeneratedTriangleAreaLight else { return nil }
                    return EditableLightState(from: light, id: "lights.\(idx)")
                }

                let cachedResult = CachedParseResult(
                    scene: parsed.scene,
                    camera: parsed.camera,
                    resolution: parsed.resolution,
                    importReport: parsed.importReport,
                    importSummary: parsed.importSummary
                )

                await MainActor.run {
                    self.derivedContentVersion += 1
                    self.loadedSceneURL = parsedSceneURL
                    self.sceneStats = stats
                    self.cachedParse = cachedResult
                    self.previewSceneBounds = previewBounds
                    self.activeSceneName = sourceURL.lastPathComponent
                    self.activeResolution = parsedResolution
                    self.width = parsedResolution.x
                    self.height = parsedResolution.y
                    self.fileDefaults = SceneFileDefaults(
                        resolution: parsedResolution,
                        samples: sceneSamples,
                        maxDepth: parsed.scene.maxDepth,
                        integratorName: integratorName,
                        samplerName: samplerName,
                        displayExposure: defaultDisplayExposure,
                        displayUsesACES: defaultDisplayUsesACES
                    )
                    if let defaultDisplayExposure {
                        self.exposure = defaultDisplayExposure
                    }
                    if let defaultDisplayUsesACES {
                        self.useACESToneMap = defaultDisplayUsesACES
                    }
                    self.resolutionOverrideActive = false
                    self.samplesOverrideActive = false
                    self.maxDepthOverrideActive = false
                    self.cameraState = editableCam
                    self.cameraEdited = false
                    self.lightStates = editableLights
                    self.sidebarTab = .scene
                    self.inspectorTab = .render
                    self.showPreview = true
                    self.latestImportReport = importReport
                    self.latestImportSummary = importSummary
                    if let ss = sceneSamples, ss > 0 {
                        self.samples = ss
                    }
                    self.activeIntegratorName = integratorName
                    self.isLoadingScene = false
                    if isBlenderImport {
                        self.currentStep = "Imported \(sourceURL.lastPathComponent): \(stats.meshCount) meshes, \(stats.triangleCount) triangles."
                    } else {
                        self.currentStep = "Scene loaded: \(stats.meshCount) meshes, \(stats.triangleCount) triangles."
                    }
                    self.updateSceneGraphDemand()
                    self.updatePreviewDemand()
                }
            } catch {
                await MainActor.run {
                    self.isLoadingScene = false
                    self.currentStep = "Import failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func saveImageToFile() {
        guard let film = currentFilm else { return }

        let delegateWrapper: SavePanelDelegateWrapper
        let panel = NSSavePanel()
        panel.title = "Save Render"
        panel.nameFieldStringValue = "render.png"
        panel.allowedContentTypes = [.png]
        delegateWrapper = SavePanelDelegateWrapper(panel: panel)

        let formatPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 24), pullsDown: false)
        formatPopup.addItems(withTitles: ["PNG", "EXR", "Radiance HDR", "TIFF"])
        formatPopup.target = delegateWrapper
        formatPopup.action = #selector(SavePanelDelegateWrapper.formatChanged(_:))
        panel.accessoryView = formatPopup

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ext = url.pathExtension.lowercased()
        let currentExposure = previewExposureValue(exposure)
        let currentUseACES = useACESToneMap

        switch ext {
        case "exr":
            if let hdrImage = film.makeHDRImage() {
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, "com.ilm.openexr-image" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, hdrImage, nil)
                    CGImageDestinationFinalize(dest)
                }
            }
        case "hdr":
            if let data = film.makeRadianceHDR(exposure: currentExposure) {
                try? data.write(to: url)
            }
        case "tiff":
            if let cgImage = film.makeImage(exposure: currentExposure, useACES: currentUseACES) {
                let rep = NSBitmapImageRep(cgImage: cgImage)
                if let data = rep.representation(using: .tiff, properties: [:]) {
                    try? data.write(to: url)
                }
            }
        default:
            if let cgImage = film.makeImage(exposure: currentExposure, useACES: currentUseACES) {
                let rep = NSBitmapImageRep(cgImage: cgImage)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: url)
                }
            }
        }
    }

    func exportAsLoom() {
        guard let sceneURL = loadedSceneURL else {
            currentStep = "No scene loaded to export."
            return
        }

        let ext = sceneURL.pathExtension.lowercased()
        guard ext == "pbrt" else {
            currentStep = "Loom export currently reparses PBRT scenes only."
            return
        }

        let panel = NSSavePanel()
        panel.title = "Export Loom File"
        panel.nameFieldStringValue = sceneURL.deletingPathExtension().lastPathComponent + ".loom"
        if let loomType = UTType(filenameExtension: "loom") {
            panel.allowedContentTypes = [loomType]
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            currentStep = "Reparsing scene for Loom export..."
            let lexer = try PBRTLexer(contentsOf: sceneURL)
            let parser = PBRTParser(lexer: lexer)
            guard parser.parse() != nil else {
                throw NSError(domain: "PBRTSwift", code: 1002, userInfo: [NSLocalizedDescriptionKey: "Could not reparse PBRT scene for Loom export"])
            }
            let builder = parser.builder
            let state = builder.state
            try writeLoomFile(builder: builder, state: state, to: url)
            currentStep = "Exported \(url.lastPathComponent)"
        } catch {
            currentStep = "Loom export failed: \(error.localizedDescription)"
        }
    }


}
