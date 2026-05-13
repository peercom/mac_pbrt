import SwiftUI
import UniformTypeIdentifiers
import simd
import Darwin.Mach
import SceneKit

extension Notification.Name {
    static let loadSceneNotification = Notification.Name("LoadSceneNotification")
    static let importGltfNotification = Notification.Name("ImportGltfNotification")
    static let importBlenderNotification = Notification.Name("ImportBlenderNotification")
    static let saveImageNotification = Notification.Name("SaveImageNotification")
    static let showSceneGraphNotification = Notification.Name("ShowSceneGraphNotification")
    static let exportLoomNotification = Notification.Name("ExportLoomNotification")
    static let showSceneStatsNotification = Notification.Name("ShowSceneStatsNotification")
}

private let incompatibleGPUMessage = "A compatible GPU is required to render scenes."
private let blenderDefaultDisplayExposure = 0.05
private let blenderDefaultDisplayUsesACES = true

struct SceneStats: Sendable {
    let sceneName: String
    let objectCount: Int
    let meshCount: Int
    let instanceCount: Int
    let triangleCount: Int
    let vertexCount: Int
    let lightCount: Int
    let environmentLightCount: Int
    let areaLightCount: Int
    let namedMediumCount: Int
    let worldSize: (x: Float, y: Float, z: Float)
    let estimatedGeometryBytes: UInt64
}

private struct PrimitiveStats: Sendable {
    var objectCount: Int = 0
    var meshCount: Int = 0
    var instanceCount: Int = 0
    var triangleCount: Int = 0
    var vertexCount: Int = 0
    var areaLightCount: Int = 0
    var estimatedGeometryBytes: UInt64 = 0
}

private struct CachedParseResult: @unchecked Sendable {
    let scene: PBRTScene
    let camera: Camera
    let resolution: (x: Int, y: Int)
    let importReport: ImportReport?
    let importSummary: GltfImportSummary?
}

private struct SendableCameraBox: @unchecked Sendable {
    let camera: Camera
}

private struct SendableSceneBox: @unchecked Sendable {
    let scene: PBRTScene
}

struct ContentView: View {
    // MARK: - Render State
    @State private var isRendering = false
    @State private var isLoadingScene = false
    @State private var loadingMessage: String = ""
    @State private var loadingTask: Task<Void, Never>?
    @State private var previewBuildTask: Task<Void, Never>?
    @State private var sceneGraphBuildTask: Task<Void, Never>?
    @State private var progress: Double = 0.0
    @State private var currentStep: String = "Idle"
    @State private var renderedImage: NSImage?
    @State private var currentFilm: Film?

    @State private var showAbout = false
    @State private var loadedSceneURL: URL?
    @State private var sceneStats: SceneStats?
    @State private var latestImportReport: ImportReport?
    @State private var latestImportSummary: GltfImportSummary?
    @State private var sceneGraphSnapshot: SceneGraphSnapshot?
    @State private var selectedNodeID: String?
    @State private var showSceneStats = false
    @State private var isPreviewLoading = false
    @State private var isSceneGraphLoading = false

    // Runtime state
    @State private var activeSceneName: String = "RayLoom"
    @State private var activeResolution: (x: Int, y: Int) = (400, 300)
    @State private var activeSamples: Int = 16
    @State private var activeMaxDepth: Int = 5
    @State private var activeIntegratorName: String = "Path"
    @State private var renderStartTime: Date?
    @State private var appResidentMemoryBytes: UInt64 = 0
    @State private var estimatedRendererMemoryBytes: UInt64 = 0
    @State private var renderCancellation: RenderCancellationToken?
    @State private var isGPUCompatible: Bool = true
    @State private var gpuCompatibilityMessage: String?
    @State private var hasSceneAssetAccess: Bool = true
    @State private var sceneAccessMessage: String?
    @State private var cachedParse: CachedParseResult?
    @State private var previewScene: SCNScene?
    @State private var previewCameraNode: SCNNode?
    @State private var showPreview: Bool = true
    @State private var previewSceneBounds: (min: simd_float3, max: simd_float3)?
    @State private var frameAllTrigger: UUID?
    @State private var cameraState: EditableCameraState?
    @State private var cameraEdited: Bool = false
    @State private var lightStates: [EditableLightState]?
    @State private var editManager = SceneEditManager()
    @StateObject private var securityAccess = SecurityScopedAccessController()
    @State private var derivedContentVersion: Int = 0

    // Sidebar & Inspector tabs
    @State private var sidebarTab: SidebarTab = .scene
    @State private var inspectorTab: InspectorTab = .object
    @State private var showSidebar: Bool = true
    @State private var showInspector: Bool = true
    @State private var fileDefaults = SceneFileDefaults()
    @State private var resolutionOverrideActive = false
    @State private var samplesOverrideActive = false
    @State private var maxDepthOverrideActive = false

    // Persisted settings
    @AppStorage("pixelSamples") private var samples: Int = 16
    @AppStorage("renderWidth") private var width: Int = 400
    @AppStorage("renderHeight") private var height: Int = 300
    @AppStorage("exposure") private var exposure: Double = 1.0
    @AppStorage("useACESToneMap") private var useACESToneMap: Bool = false
    @AppStorage("exposureMigrationV3Complete") private var exposureMigrationV3Complete: Bool = false
    @AppStorage("pbrtPreviewToneMappingMigrationComplete") private var pbrtPreviewToneMappingMigrationComplete: Bool = false
    @State private var denoiserEnabled = false
    @AppStorage("maxDepth") private var maxBounceDepth: Int = 5

    // MARK: - Computed

    private var renderState: RenderState {
        if isLoadingScene { return .loading }
        if isRendering { return .rendering(progress: progress) }
        if progress >= 1.0 && renderedImage != nil { return .finished }
        return .idle
    }

    private var isActive: Bool {
        isRendering || isLoadingScene
    }

    private var shouldLoadSceneGraph: Bool {
        switch sidebarTab {
        case .scene, .cameras, .lights:
            return true
        case .assets:
            break
        }

        switch inspectorTab {
        case .object, .material:
            return true
        case .render, .camera, .image:
            return false
        }
    }

    private var effectiveResolution: (x: Int, y: Int) {
        if !resolutionOverrideActive, let resolution = fileDefaults.resolution {
            return resolution
        }
        return (max(1, width), max(1, height))
    }

    private var effectiveSamples: Int {
        if !samplesOverrideActive, let fileSamples = fileDefaults.samples {
            return max(1, fileSamples)
        }
        return max(1, samples)
    }

    private var resolutionSummaryText: String {
        "\(effectiveResolution.x)\u{00D7}\(effectiveResolution.y)"
    }

    private var samplesSummaryText: String {
        "\(effectiveSamples)"
    }

    private var widthBinding: Binding<Int> {
        Binding(
            get: { width },
            set: {
                resolutionOverrideActive = true
                width = max(1, $0)
            }
        )
    }

    private var heightBinding: Binding<Int> {
        Binding(
            get: { height },
            set: {
                resolutionOverrideActive = true
                height = max(1, $0)
            }
        )
    }

    private var samplesBinding: Binding<Int> {
        Binding(
            get: { samples },
            set: {
                samplesOverrideActive = true
                samples = max(1, $0)
            }
        )
    }

    private var maxDepthBinding: Binding<Int> {
        Binding(
            get: { maxBounceDepth },
            set: {
                maxDepthOverrideActive = true
                maxBounceDepth = max(1, $0)
            }
        )
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            // Top toolbar
            RayLoomToolbar(
                renderState: renderState,
                hasScene: loadedSceneURL != nil,
                isGPUCompatible: isGPUCompatible,
                hasSceneAccess: hasSceneAssetAccess,
                denoiserEnabled: $denoiserEnabled,
                useACES: $useACESToneMap,
                exposure: $exposure,
                showPreview: $showPreview,
                showSidebar: $showSidebar,
                showInspector: $showInspector,
                resolutionText: resolutionSummaryText,
                samplesText: samplesSummaryText,
                usesFileResolution: !resolutionOverrideActive && fileDefaults.resolution != nil,
                usesFileSamples: !samplesOverrideActive && fileDefaults.samples != nil,
                onImport: { openSceneFile() },
                onSave: { saveImageToFile() },
                onStartRender: { startRender() },
                onStopRender: {
                    renderCancellation?.cancel()
                    currentStep = "Cancelling..."
                }
            )

            RayLoomColors.divider.frame(height: 1)

            // Main content: 3-column layout
            HSplitView {
                // Left sidebar
                if showSidebar {
                    LeftSidebar(
                        selectedTab: $sidebarTab,
                        selectedNodeID: $selectedNodeID,
                        sceneGraph: sceneGraphSnapshot,
                        sceneStats: sceneStats,
                        hasScene: cachedParse != nil,
                        isSceneGraphLoading: isSceneGraphLoading
                    )
                    .frame(minWidth: 180, idealWidth: 230, maxWidth: 320)
                }

                // Center: Render preview
                RenderPreviewView(
                    renderedImage: renderedImage,
                    previewScene: previewScene,
                    previewCameraNode: previewCameraNode,
                    previewSceneBounds: previewSceneBounds,
                    isPreviewLoading: isPreviewLoading,
                    cameraState: cameraState,
                    selectedNodeID: selectedNodeID,
                    showPreview: showPreview,
                    renderState: renderState,
                    resolution: activeResolution,
                    completedSamples: Int(progress * Double(activeSamples)),
                    totalSamples: activeSamples,
                    renderStartTime: renderStartTime,
                    integratorName: activeIntegratorName,
                    cameraName: "Main",
                    onCameraChanged: handleInteractiveCameraSync,
                    frameAllTrigger: $frameAllTrigger
                )
                .frame(minWidth: 400)

                // Right inspector
                if showInspector {
                    RightInspector(
                        selectedTab: $inspectorTab,
                        sceneGraph: sceneGraphSnapshot,
                        hasScene: cachedParse != nil,
                        isSceneGraphLoading: isSceneGraphLoading,
                        selectedNodeID: selectedNodeID,
                        namedMaterials: cachedParse?.scene.namedMaterials,
                        onColorChange: { material, key, r, g, b in
                            handleMaterialColorChange(material: material, key: key, r: r, g: g, b: b)
                        },
                        cameraState: cameraState,
                        onCameraChange: { handleCameraChange() },
                        lightStates: lightStates,
                        onLightChange: { handleLightChange() },
                        fileDefaults: fileDefaults,
                        resolutionOverrideActive: $resolutionOverrideActive,
                        samplesOverrideActive: $samplesOverrideActive,
                        maxDepthOverrideActive: $maxDepthOverrideActive,
                        samples: samplesBinding,
                        maxDepth: maxDepthBinding,
                        denoiserEnabled: $denoiserEnabled,
                        isActive: isActive,
                        exposure: $exposure,
                        useACES: $useACESToneMap,
                        width: widthBinding,
                        height: heightBinding
                    )
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)
                }
            }

            RayLoomColors.divider.frame(height: 1)

            // Status bar
            StatusBar(
                renderState: renderState,
                integratorName: activeIntegratorName,
                completedSamples: Int(progress * Double(activeSamples)),
                totalSamples: activeSamples,
                renderStartTime: renderStartTime,
                resolution: activeResolution,
                memoryBytes: appResidentMemoryBytes
            )
        }
        .preferredColorScheme(.dark)
        .background(RayLoomColors.mainBackground)
        .background { UndoManagerInjector(undoManager: editManager.undoManager) }
        .onChange(of: selectedNodeID) { editManager.flushPending() }
        .onChange(of: showPreview) {
            updatePreviewDemand()
        }
        .onChange(of: sidebarTab) {
            updateSceneGraphDemand()
        }
        .onChange(of: inspectorTab) {
            updateSceneGraphDemand()
        }
        .sheet(isPresented: $showAbout) { AboutView() }
        .onReceive(NotificationCenter.default.publisher(for: .loadSceneNotification)) { _ in
            openSceneFile()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importGltfNotification)) { _ in
            openGltfFile()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importBlenderNotification)) { _ in
            openBlenderFile()
        }
        .onReceive(NotificationCenter.default.publisher(for: .saveImageNotification)) { _ in
            saveImageToFile()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSceneGraphNotification)) { _ in
            // Inspector is always visible in the new layout
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportLoomNotification)) { _ in
            exportAsLoom()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSceneStatsNotification)) { _ in
            showSceneStats = true
        }
        .sheet(isPresented: $showSceneStats) {
            SceneStatsDialogView(
                sceneStats: sceneStats,
                activeSceneName: activeSceneName,
                activeResolution: activeResolution,
                activeSamples: activeSamples,
                activeMaxDepth: activeMaxDepth,
                progress: progress,
                currentStep: currentStep,
                isRendering: isRendering,
                renderStartTime: renderStartTime,
                latestImportReport: latestImportReport,
                latestImportSummary: latestImportSummary,
                estimatedRendererMemoryBytes: estimatedRendererMemoryBytes,
                appResidentMemoryBytes: appResidentMemoryBytes
            )
        }
        .overlay {
            if isLoadingScene {
                ZStack {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .scaleEffect(1.5)
                            .tint(.white)
                        Text(loadingMessage)
                            .font(.headline)
                            .foregroundStyle(.white)
                        Button("Cancel") {
                            loadingTask?.cancel()
                            loadingTask = nil
                            isLoadingScene = false
                            currentStep = "Cancelled"
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }
                    .padding(32)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .task {
            applyExposureMigrationIfNeeded()
            securityAccess.restorePersistedAccess()
            await evaluateGPUCompatibility()
        }
    }

    // MARK: - Lifecycle

    private func applyExposureMigrationIfNeeded() {
        if !pbrtPreviewToneMappingMigrationComplete {
            // pbrt-v4 writes/displays linear RGB by default; ACES is an explicit imgtool option.
            useACESToneMap = false
            pbrtPreviewToneMappingMigrationComplete = true
        }
        if exposureMigrationV3Complete {
            if !exposure.isFinite || exposure < 0.01 {
                exposure = 1.0
            }
            return
        }
        exposure = 1.0
        exposureMigrationV3Complete = true
    }

    // MARK: - File Actions

    private func openSceneFile() {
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

    private func openGltfFile() {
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

    private func openBlenderFile() {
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

    private func analyzeSceneForStats(url: URL) {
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
                print("[Scene Load] source=\(sourceURL.path) parsed=\(parseURL.path) meshes=\(stats.meshCount) triangles=\(stats.triangleCount) lights=\(stats.lightCount)")
                let bounds = parsed.scene.aggregate.bounds()
                let sceneSamples = parsed.sceneSamples
                let parsedResolution = parsed.resolution
                let importReport = parsed.importReport
                let importSummary = parsed.importSummary
                let integratorName = parsed.scene.integratorName.isEmpty ? "Path" : parsed.scene.integratorName
                let samplerName = parsed.scene.sampler.map { String(describing: type(of: $0)) }
                let isBlenderImport = sourceURL.pathExtension.lowercased() == "blend"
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
                    self.loadedSceneURL = parseURL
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

    private func saveImageToFile() {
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

    private func exportAsLoom() {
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

    private func resetDerivedSceneArtifacts() {
        previewBuildTask?.cancel()
        previewBuildTask = nil
        sceneGraphBuildTask?.cancel()
        sceneGraphBuildTask = nil
        sceneGraphSnapshot = nil
        previewScene = nil
        previewCameraNode = nil
        previewSceneBounds = nil
        isPreviewLoading = false
        isSceneGraphLoading = false
    }

    private func updateSceneGraphDemand() {
        guard cachedParse != nil else {
            sceneGraphBuildTask?.cancel()
            sceneGraphBuildTask = nil
            sceneGraphSnapshot = nil
            isSceneGraphLoading = false
            return
        }
        guard shouldLoadSceneGraph else {
            sceneGraphBuildTask?.cancel()
            sceneGraphBuildTask = nil
            sceneGraphSnapshot = nil
            isSceneGraphLoading = false
            return
        }
        scheduleSceneGraphBuild(force: sceneGraphSnapshot == nil)
    }

    private func updatePreviewDemand() {
        guard cachedParse != nil else {
            previewBuildTask?.cancel()
            previewBuildTask = nil
            previewScene = nil
            previewCameraNode = nil
            isPreviewLoading = false
            return
        }
        guard showPreview else {
            previewBuildTask?.cancel()
            previewBuildTask = nil
            previewScene = nil
            previewCameraNode = nil
            isPreviewLoading = false
            return
        }
        schedulePreviewBuild(force: previewScene == nil)
    }

    private func scheduleSceneGraphBuild(force: Bool) {
        guard let cached = cachedParse else { return }
        if !force && sceneGraphSnapshot != nil { return }

        sceneGraphBuildTask?.cancel()
        isSceneGraphLoading = true

        let version = derivedContentVersion
        let sceneBox = SendableSceneBox(scene: cached.scene)
        let cameraBox = SendableCameraBox(camera: currentSceneCamera(from: cached))
        let sceneName = loadedSceneURL?.lastPathComponent ?? activeSceneName

        sceneGraphBuildTask = Task.detached(priority: .utility) { @Sendable in
            let snapshot = buildSceneGraphSnapshot(scene: sceneBox.scene, camera: cameraBox.camera, sceneName: sceneName)
            await MainActor.run {
                guard self.derivedContentVersion == version else { return }
                self.sceneGraphSnapshot = snapshot
                self.isSceneGraphLoading = false
                if self.selectedNodeID == nil {
                    self.selectedNodeID = snapshot.root.id
                }
            }
        }
    }

    private func currentSceneCamera(from cached: CachedParseResult) -> Camera {
        if cameraEdited, let cameraState {
            return cameraState.reconstructCamera()
        }
        return cached.camera
    }

    private func schedulePreviewBuild(force: Bool) {
        guard let cached = cachedParse else { return }
        if !force && previewScene != nil { return }

        previewBuildTask?.cancel()
        isPreviewLoading = true

        let version = derivedContentVersion
        let sceneBox = SendableSceneBox(scene: cached.scene)
        let cameraBox = SendableCameraBox(camera: currentSceneCamera(from: cached))

        previewBuildTask = Task.detached(priority: .utility) { @Sendable in
            let preview = buildPreviewScene(from: sceneBox.scene, camera: cameraBox.camera)
            await MainActor.run {
                guard self.derivedContentVersion == version else { return }
                self.previewScene = preview.scene
                self.previewCameraNode = preview.cameraNode
                self.isPreviewLoading = false
            }
        }
    }

    // MARK: - Edit Handlers

    private func handleCameraChange() {
        guard let _ = cachedParse, let state = cameraState else { return }
        cameraEdited = true
        let beforeSnap = state.snapshot()
        editManager.beginContinuousEdit(name: "Camera Edit") { [weak state] in
            guard let state else { return }
            state.restore(from: beforeSnap)
            self.refreshPreview()
        }
        refreshPreview()
        editManager.continuousEditChanged { [weak state] in
            guard let state else { return {} }
            let afterSnap = state.snapshot()
            return {
                state.restore(from: afterSnap)
                self.refreshPreview()
            }
        }
    }

    private func handleLightChange() {
        guard let _ = cachedParse, let states = lightStates else { return }
        let beforeSnaps = states.map { $0.snapshot() }
        editManager.beginContinuousEdit(name: "Light Edit") {
            guard let states = self.lightStates else { return }
            for (i, snap) in beforeSnaps.enumerated() where i < states.count {
                states[i].restore(from: snap)
            }
            self.applyLightsAndRefresh()
        }
        applyLightsAndRefresh()
        editManager.continuousEditChanged {
            guard let states = self.lightStates else { return {} }
            let afterSnaps = states.map { $0.snapshot() }
            return {
                guard let states = self.lightStates else { return }
                for (i, snap) in afterSnaps.enumerated() where i < states.count {
                    states[i].restore(from: snap)
                }
                self.applyLightsAndRefresh()
            }
        }
    }

    private func applyLightsAndRefresh() {
        guard let cached = cachedParse, let states = lightStates else { return }
        for state in states {
            guard let rawIndex = state.id.split(separator: ".").last,
                  let idx = Int(rawIndex) else { continue }
            guard cached.scene.lights.indices.contains(idx) else { continue }
            cached.scene.lights[idx] = state.reconstructLight()
        }
        refreshPreview()
    }

    private func handleMaterialColorChange(material: Material, key: String, r: Float, g: Float, b: Float) {
        let oldColor = getMaterialColor(material, propertyKey: key)
        _ = setMaterialColor(material, propertyKey: key, r: r, g: g, b: b)
        if let old = oldColor {
            editManager.beginContinuousEdit(name: "Material Color") {
                _ = setMaterialColor(material, propertyKey: key, r: old.r, g: old.g, b: old.b)
                self.refreshPreview()
            }
        }
        refreshPreview()
        editManager.continuousEditChanged {
            let afterColor = getMaterialColor(material, propertyKey: key)
            return {
                if let c = afterColor {
                    _ = setMaterialColor(material, propertyKey: key, r: c.r, g: c.g, b: c.b)
                }
                self.refreshPreview()
            }
        }
    }

    private func handleInteractiveCameraSync(eye: simd_float3, lookAt: simd_float3, up: simd_float3, fov: Float) {
        guard let state = cameraState else { return }
        cameraEdited = true
        let beforeSnap = state.snapshot()
        editManager.beginContinuousEdit(name: "Camera Move") { [weak state] in
            guard let state else { return }
            state.restore(from: beforeSnap)
            self.refreshPreview()
        }
        state.updateFromPreview(eye: eye, lookAt: lookAt, up: up, fov: fov)
        editManager.continuousEditChanged { [weak state] in
            guard let state else { return {} }
            let afterSnap = state.snapshot()
            return {
                state.restore(from: afterSnap)
                self.refreshPreview()
            }
        }
    }

    private func refreshPreview() {
        guard let cached = cachedParse else { return }
        derivedContentVersion += 1
        let bounds = cached.scene.aggregate.bounds()
        previewSceneBounds = (min: simd_float3(bounds.pMin.x, bounds.pMin.y, bounds.pMin.z),
                              max: simd_float3(bounds.pMax.x, bounds.pMax.y, bounds.pMax.z))
        schedulePreviewBuild(force: true)
        if shouldLoadSceneGraph {
            scheduleSceneGraphBuild(force: true)
        }
    }

    private func releasePreviewResourcesForRender() {
        previewBuildTask?.cancel()
        previewBuildTask = nil
        previewScene = nil
        previewCameraNode = nil
        isPreviewLoading = false
    }

    // MARK: - Render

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
                                                        sceneSPPMSettings: scene.sppmSettings)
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
                                                     sppmSettings: scene.sppmSettings)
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
            if diagnosticsLogger.debugArtifactsEnabled {
                try? diagnosticText.write(to: URL(fileURLWithPath: "/tmp/mac_pbrt_gui_render_stats.txt"),
                                          atomically: true,
                                          encoding: .utf8)
                if let hdrCGImage = film.makeHDRImage(),
                   let debugDest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "/tmp/mac_pbrt_gui_last.exr") as CFURL,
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

    private func evaluateGPUCompatibility() async {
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

    nonisolated private static func gpuSetupMessage(for error: Error) -> String {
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

    nonisolated private static func usesGPUCameraApproximation(integratorName: String) -> Bool {
        switch integratorName.lowercased() {
        case "simplepath", "randomwalk", "function", "ambientocclusion", "ao":
            return false
        default:
            return true
        }
    }

    // MARK: - Security Scoped Access

    private func ensureSceneAssetAccess(for sceneURL: URL) -> Bool {
        let sceneGranted = securityAccess.grantAccess(to: sceneURL) || securityAccess.hasAccess(to: sceneURL)
        if !sceneGranted { return false }
        let sceneFolder = sceneURL.deletingLastPathComponent()
        if securityAccess.grantAccess(to: sceneFolder) || securityAccess.hasAccess(to: sceneFolder) {
            return true
        }
        let folderPanel = NSOpenPanel()
        folderPanel.allowsMultipleSelection = false
        folderPanel.canChooseDirectories = true
        folderPanel.canChooseFiles = false
        folderPanel.directoryURL = sceneFolder
        folderPanel.prompt = "Grant Access"
        folderPanel.message = "Select the folder containing this scene's referenced assets."
        guard folderPanel.runModal() == .OK, let folderURL = folderPanel.url else { return false }
        return securityAccess.grantAccess(to: folderURL)
    }
}

// MARK: - Security Scoped Access Controller

private final class SecurityScopedAccessController: ObservableObject {
    private static let bookmarkStorageKey = "securityScopedBookmarks"
    private var activeScopes: [URL: Int] = [:]
    private var bookmarkDataByURL: [URL: Data] = [:]

    func restorePersistedAccess() {
        guard let bookmarkDataList = UserDefaults.standard.array(forKey: Self.bookmarkStorageKey) as? [Data] else { return }
        var restoredDataByURL: [URL: Data] = [:]
        for data in bookmarkDataList {
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: data, options: [.withSecurityScope],
                relativeTo: nil, bookmarkDataIsStale: &isStale
            ) else { continue }
            let key = resolvedURL.standardizedFileURL
            guard key.startAccessingSecurityScopedResource() else { continue }
            activeScopes[key] = 1
            if isStale, let refreshed = try? key.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                restoredDataByURL[key] = refreshed
            } else {
                restoredDataByURL[key] = data
            }
        }
        bookmarkDataByURL = restoredDataByURL
        persistBookmarks()
    }

    func hasAccess(to url: URL) -> Bool {
        let key = url.standardizedFileURL
        if activeScopes[key] != nil { return true }
        for grantedURL in activeScopes.keys {
            if key.pathComponents.starts(with: grantedURL.pathComponents) { return true }
        }
        return false
    }

    func grantAccess(to url: URL, persistBookmark: Bool = true) -> Bool {
        let key = url.standardizedFileURL
        if let count = activeScopes[key] {
            activeScopes[key] = count + 1
            return true
        }
        let granted = key.startAccessingSecurityScopedResource()
        if granted {
            activeScopes[key] = 1
            if persistBookmark,
               let bookmark = try? key.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                bookmarkDataByURL[key] = bookmark
                persistBookmarks()
            }
        }
        return granted
    }

    private func persistBookmarks() {
        UserDefaults.standard.set(Array(bookmarkDataByURL.values), forKey: Self.bookmarkStorageKey)
    }

    deinit {
        for (url, count) in activeScopes {
            for _ in 0..<count { url.stopAccessingSecurityScopedResource() }
        }
    }
}

// MARK: - Free Functions (Scene Parsing, Stats, etc.)

private func cameraFullResolution(_ camera: Camera) -> (x: Int, y: Int) {
    if let perspective = camera as? PerspectiveCamera { return perspective.fullResolution }
    if let orthographic = camera as? OrthographicCamera { return orthographic.fullResolution }
    if let spherical = camera as? SphericalCamera { return spherical.fullResolution }
    if let realistic = camera as? RealisticCamera { return realistic.fullResolution }
    return (x: 1280, y: 720)
}

private func previewExposureValue(_ exposure: Double) -> Float {
    guard exposure.isFinite, exposure >= 0.01 else { return 1.0 }
    return Float(exposure)
}

private func parseScene(url: URL, resolution: (x: Int, y: Int)?) throws -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int), sceneSamples: Int?, importReport: ImportReport?, importSummary: GltfImportSummary?) {
    let ext = url.pathExtension.lowercased()

    if ext == "blend" {
        throw NSError(domain: "RayLoom.blender.import", code: 3002,
                      userInfo: [NSLocalizedDescriptionKey: "Blender files must be converted to PBRT before parsing. Use Import Blender Scene so the headless exporter runs first."])
    }

    if ext == "loom" {
        let result = try readLoomFile(from: url)
        let sceneSamples = result.scene.sampler?.samplesPerPixel
        return (result.scene, result.camera, result.resolution, sceneSamples, nil, nil)
    }

    if ext == "gltf" || ext == "glb" {
        let targetRes = resolution ?? (x: 1280, y: 720)
        let importer = GltfImporter(url: url, targetResolution: targetRes)
        let result = try importer.load()
        for warning in result.report.warnings { print("[glTF Import Warning] \(warning.message)") }
        for error in result.report.errors { print("[glTF Import Error] \(error.message)") }
        if result.report.hasErrors {
            throw NSError(domain: "RayLoom.gltf.import", code: 2001,
                          userInfo: [NSLocalizedDescriptionKey: "glTF import failed with \(result.report.errors.count) error(s)"])
        }
        var effectiveResolution = targetRes
        if let perspective = result.camera as? PerspectiveCamera { effectiveResolution = perspective.fullResolution }
        let sceneSamples = result.pbrtScene.sampler?.samplesPerPixel
        return (result.pbrtScene, result.camera, effectiveResolution, sceneSamples, result.report, result.summary)
    }

    let lexer = try PBRTLexer(contentsOf: url)
    let parser = PBRTParser(lexer: lexer, overrideResolution: resolution)
    guard let parsed = parser.parse() else {
        throw NSError(domain: "PBRTSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "Could not parse PBRT scene"])
    }

    var effectiveResolution = resolution ?? (x: 1280, y: 720)
        if let perspective = parsed.camera as? PerspectiveCamera {
            effectiveResolution = perspective.fullResolution
        } else if let realistic = parsed.camera as? RealisticCamera {
            effectiveResolution = realistic.fullResolution
        }
    effectiveResolution = parsed.scene.filmCropWindow.croppedResolution(fullResolution: cameraFullResolution(parsed.camera))
    let sceneSamples = parsed.scene.sampler?.samplesPerPixel
    return (parsed.scene, parsed.camera, effectiveResolution, sceneSamples, nil, nil)
}

private func buildFallbackScene(resolution: (x: Int, y: Int)) -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int)) {
    let identity = Transform()
    let greyMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.5, 0.5, 0.5, 1.0])), sigma: ConstantTexture(value: 0.0))
    let redMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.8, 0.2, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
    let greenMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.2, 0.8, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
    let mirror = MirrorMaterial(kr: ConstantTexture(value: Spectrumf(values: [0.9, 0.9, 0.9, 1.0])))

    let floorTransform = Transform(Matrix4x4([[1,0,0,0],[0,1,0,-101],[0,0,1,0],[0,0,0,1]]))
    let floorSphere = Sphere(objectToWorld: floorTransform, worldToObject: floorTransform.inverse(), reverseOrientation: false, radius: 100.0, zMin: -100, zMax: 100, phiMax: 360)
    let mirrorSphere = Sphere(objectToWorld: identity, worldToObject: identity, reverseOrientation: false, radius: 1.0, zMin: -1, zMax: 1, phiMax: 360)
    let leftTransform = Transform(Matrix4x4([[1,0,0,-2.5],[0,1,0,-0.5],[0,0,1,1],[0,0,0,1]]))
    let rightTransform = Transform(Matrix4x4([[1,0,0,2.5],[0,1,0,-0.5],[0,0,1,1],[0,0,0,1]]))
    let leftSphere = Sphere(objectToWorld: leftTransform, worldToObject: leftTransform.inverse(), reverseOrientation: false, radius: 0.5, zMin: -0.5, zMax: 0.5, phiMax: 360)
    let rightSphere = Sphere(objectToWorld: rightTransform, worldToObject: rightTransform.inverse(), reverseOrientation: false, radius: 0.5, zMin: -0.5, zMax: 0.5, phiMax: 360)

    let primitives: [Primitive] = [
        GeometricPrimitive(shape: floorSphere, material: greyMatte),
        GeometricPrimitive(shape: mirrorSphere, material: mirror),
        GeometricPrimitive(shape: leftSphere, material: redMatte),
        GeometricPrimitive(shape: rightSphere, material: greenMatte)
    ]
    let aggregate = SimpleAggregate(primitives: primitives)
    let light1 = PointLight(pLight: Point3f(5, 10, -5), i: Spectrumf(values: [500, 500, 500, 1.0]))
    let light2 = PointLight(pLight: Point3f(-5, 5, -5), i: Spectrumf(values: [100, 100, 100, 1.0]))
    let scene = PBRTScene(aggregate: aggregate, lights: [light1, light2])
    let cameraToWorld = Transform(Matrix4x4([[1,0,0,0],[0,0.9659,-0.2588,1.5],[0,0.2588,0.9659,-5],[0,0,0,1]]))
    let screenWindow = Bounds3f(Point3f(-1, -0.75, 0), Point3f(1, 0.75, 0))
    let camera = PerspectiveCamera(cameraToWorld: cameraToWorld, screenWindow: screenWindow, shutterOpen: 0, shutterClose: 1, lensRadius: 0, focalDistance: 10, fov: 60, fullResolution: resolution)
    return (scene, camera, resolution)
}

private func buildSceneStats(scene: PBRTScene, sceneName: String) -> SceneStats {
    var primitiveStats = PrimitiveStats()
    collectPrimitiveStats(primitive: scene.aggregate, into: &primitiveStats)
    let bounds = scene.worldBound()
    let size = bounds.pMax - bounds.pMin
    let authoredLightCount = scene.lights.filter { !$0.isGeneratedTriangleAreaLight }.count
    return SceneStats(sceneName: sceneName, objectCount: primitiveStats.objectCount, meshCount: primitiveStats.meshCount,
                      instanceCount: primitiveStats.instanceCount, triangleCount: primitiveStats.triangleCount,
                      vertexCount: primitiveStats.vertexCount, lightCount: authoredLightCount,
                      environmentLightCount: scene.infiniteLights.count, areaLightCount: primitiveStats.areaLightCount,
                      namedMediumCount: scene.namedMedia.count,
                      worldSize: (x: size.x, y: size.y, z: size.z),
                      estimatedGeometryBytes: primitiveStats.estimatedGeometryBytes)
}

private func collectPrimitiveStats(primitive: Primitive, into stats: inout PrimitiveStats) {
    if let agg = primitive as? SimpleAggregate {
        for child in agg.primitives { collectPrimitiveStats(primitive: child, into: &stats) }
        return
    }
    if let bvh = primitive as? BVHAccel {
        for child in bvh.primitives { collectPrimitiveStats(primitive: child, into: &stats) }
        return
    }
    if let geo = primitive as? GeometricPrimitive {
        stats.objectCount += 1
        if geo.areaLight != nil { stats.areaLightCount += 1 }
        if let tri = geo.shape as? Triangle {
            stats.triangleCount += 1
            stats.vertexCount += 3
            stats.estimatedGeometryBytes += UInt64(MemoryLayout<Point3f>.stride * tri.mesh.nVertices + MemoryLayout<Int>.stride * tri.mesh.vertexIndices.count)
        }
        return
    }
    if let mesh = primitive as? MeshPrimitive {
        stats.objectCount += 1
        stats.meshCount += 1
        if mesh.areaLightEmission != nil { stats.areaLightCount += 1 }
        stats.triangleCount += mesh.mesh.nTriangles
        stats.vertexCount += mesh.mesh.nVertices
        var bytes = UInt64(MemoryLayout<Point3f>.stride * mesh.mesh.p.count)
        bytes += UInt64(MemoryLayout<Int>.stride * mesh.mesh.vertexIndices.count)
        if let normals = mesh.mesh.n { bytes += UInt64(MemoryLayout<Normal3f>.stride * normals.count) }
        if let uv = mesh.mesh.uv { bytes += UInt64(MemoryLayout<(u: Float, v: Float)>.stride * uv.count) }
        stats.estimatedGeometryBytes += bytes
        return
    }
    if let instance = primitive as? InstancePrimitive {
        stats.objectCount += 1
        stats.instanceCount += 1
        var prototypeStats = PrimitiveStats()
        collectPrimitiveStats(primitive: instance.prototype, into: &prototypeStats)
        stats.meshCount += prototypeStats.meshCount
        stats.triangleCount += prototypeStats.triangleCount
        stats.vertexCount += prototypeStats.vertexCount
        stats.areaLightCount += prototypeStats.areaLightCount
        stats.estimatedGeometryBytes += prototypeStats.estimatedGeometryBytes
        return
    }
    stats.objectCount += 1
}

private func estimateRendererMemoryBytes(resolution: (x: Int, y: Int)) -> UInt64 {
    let nPixels = max(1, resolution.x * resolution.y)
    let shadowMultiplier = nPixels <= 1_000_000 ? 4 : 2
    let bytes = nPixels * MemoryLayout<GPU_Ray>.stride +
        nPixels * MemoryLayout<GPU_Intersection>.stride +
        nPixels * MemoryLayout<GPU_FilmPixel>.stride +
        nPixels * MemoryLayout<UInt32>.stride * 3 +
        (nPixels * shadowMultiplier) * MemoryLayout<GPU_ShadowRay>.stride +
        (nPixels * shadowMultiplier) * MemoryLayout<UInt32>.stride
    return UInt64(bytes)
}

private func currentResidentMemoryBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let result: kern_return_t = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return UInt64(info.resident_size)
}

// MARK: - Save Panel Delegate

@MainActor
class SavePanelDelegateWrapper: NSObject {
    weak var panel: NSSavePanel?
    init(panel: NSSavePanel) { self.panel = panel }

    @objc func formatChanged(_ sender: NSPopUpButton) {
        guard let panel = panel else { return }
        let selected = sender.indexOfSelectedItem
        switch selected {
        case 1: panel.allowedContentTypes = [UTType("com.ilm.openexr-image")!]
        case 2: panel.allowedContentTypes = [UTType(filenameExtension: "hdr") ?? .data]
        case 3: panel.allowedContentTypes = [.tiff]
        default: panel.allowedContentTypes = [.png]
        }
        let currentName = panel.nameFieldStringValue as NSString
        let base = currentName.deletingPathExtension
        if !base.isEmpty {
            let ext: String
            switch selected {
            case 1: ext = ".exr"
            case 2: ext = ".hdr"
            case 3: ext = ".tiff"
            default: ext = ".png"
            }
            panel.nameFieldStringValue = base + ext
        }
    }
}

// MARK: - About View

struct AboutView: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(spacing: 20) {
            Text("About RayLoom")
                .font(.largeTitle)
                .bold()
            Text("This software is based on the foundational work described in:")
                .multilineTextAlignment(.center)
            Text("Physically Based Rendering: From Theory To Implementation")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("By Matt Pharr, Wenzel Jakob, and Greg Humphreys")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Divider()
            Text("A native macOS physically-based renderer with PBRT scene support.")
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Dismiss") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .padding(.top)
        }
        .padding(40)
        .frame(width: 400, height: 350)
    }
}
