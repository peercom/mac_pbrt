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

let incompatibleGPUMessage = "A compatible GPU is required to render scenes."
let blenderDefaultDisplayExposure = 0.05
let blenderDefaultDisplayUsesACES = true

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

struct PrimitiveStats: Sendable {
    var objectCount: Int = 0
    var meshCount: Int = 0
    var instanceCount: Int = 0
    var triangleCount: Int = 0
    var vertexCount: Int = 0
    var areaLightCount: Int = 0
    var estimatedGeometryBytes: UInt64 = 0
}

struct CachedParseResult: @unchecked Sendable {
    let scene: PBRTScene
    let camera: Camera
    let resolution: (x: Int, y: Int)
    let importReport: ImportReport?
    let importSummary: GltfImportSummary?
}

struct SendableCameraBox: @unchecked Sendable {
    let camera: Camera
}

struct SendableSceneBox: @unchecked Sendable {
    let scene: PBRTScene
}

struct ContentView: View {
    // MARK: - Render State
    @State var isLoadingScene = false
    @State var loadingMessage: String = ""
    @State var loadingTask: Task<Void, Never>?
    @State var previewBuildTask: Task<Void, Never>?
    @State var sceneGraphBuildTask: Task<Void, Never>?
    @StateObject var renderSession = RenderSessionController()
    @State var currentStep: String = "Idle"
    @State var renderedImage: NSImage?
    @State var currentFilm: Film?

    @State var showAbout = false
    @State var loadedSceneURL: URL?
    @State var sceneStats: SceneStats?
    @State var latestImportReport: ImportReport?
    @State var latestImportSummary: GltfImportSummary?
    @State var sceneGraphSnapshot: SceneGraphSnapshot?
    @State var selectedNodeID: String?
    @State var showSceneStats = false
    @State var isPreviewLoading = false
    @State var isSceneGraphLoading = false

    // Runtime state
    @State var activeSceneName: String = "RayLoom"
    @State var activeResolution: (x: Int, y: Int) = (400, 300)
    @State var activeSamples: Int = 16
    @State var activeMaxDepth: Int = 5
    @State var renderIntegratorDisplayName: String?
    @State var appFootprintBytes: UInt64 = 0
    @State var estimatedRendererMemoryBytes: UInt64 = 0
    @State var isGPUCompatible: Bool = true
    @State var gpuCompatibilityMessage: String?
    @State var hasSceneAssetAccess: Bool = true
    @State var sceneAccessMessage: String?
    @State var cachedParse: CachedParseResult?
    @State var previewScene: SCNScene?
    @State var previewCameraNode: SCNNode?
    @State var showPreview: Bool = true
    @State var previewSceneBounds: (min: simd_float3, max: simd_float3)?
    @State var frameAllTrigger: UUID?
    @State var cameraState: EditableCameraState?
    @State var cameraEdited: Bool = false
    @State var lightStates: [EditableLightState]?
    @State var editManager = SceneEditManager()
    @StateObject var securityAccess = SecurityScopedAccessController()
    @State var derivedContentVersion: Int = 0

    // Sidebar & Inspector tabs
    @State var sidebarTab: SidebarTab = .scene
    @State var inspectorTab: InspectorTab = .object
    @State var showSidebar: Bool = true
    @State var showInspector: Bool = true
    @State var fileDefaults = SceneFileDefaults()
    @State var resolutionOverrideActive = false
    @State var samplesOverrideActive = false
    @State var maxDepthOverrideActive = false

    // Persisted settings
    @AppStorage("integratorOverride") var integratorOverride = "scene"
    @AppStorage("pixelSamples") var samples: Int = 16
    @AppStorage("renderWidth") var width: Int = 400
    @AppStorage("renderHeight") var height: Int = 300
    @AppStorage("exposure") var exposure: Double = 1.0
    @AppStorage("useACESToneMap") var useACESToneMap: Bool = false
    @AppStorage("exposureMigrationV3Complete") var exposureMigrationV3Complete: Bool = false
    @AppStorage("pbrtPreviewToneMappingMigrationComplete") var pbrtPreviewToneMappingMigrationComplete: Bool = false
    @State var denoiserEnabled = false
    @AppStorage("maxDepth") var maxBounceDepth: Int = 5

    // MARK: - Computed

    var selectedIntegratorDisplayName: String {
        RenderConfigurationResolver.resolveIntegratorName(sceneName: cachedParse?.scene.integratorName ?? "",
                                                           overrideName: integratorOverride).displayName
    }

    var renderState: RenderState {
        if isLoadingScene { return .loading }
        if renderSession.isRendering { return .rendering(progress: renderSession.progress) }
        if renderSession.progress >= 1.0 && renderedImage != nil { return .finished }
        return .idle
    }

    var isActive: Bool {
        renderSession.isRendering || isLoadingScene
    }

    var shouldLoadSceneGraph: Bool {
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

    var effectiveResolution: (x: Int, y: Int) {
        if !resolutionOverrideActive, let resolution = fileDefaults.resolution {
            return resolution
        }
        return (max(1, width), max(1, height))
    }

    var effectiveSamples: Int {
        if !samplesOverrideActive, let fileSamples = fileDefaults.samples {
            return max(1, fileSamples)
        }
        return max(1, samples)
    }

    var resolutionSummaryText: String {
        "\(effectiveResolution.x)\u{00D7}\(effectiveResolution.y)"
    }

    var samplesSummaryText: String {
        "\(effectiveSamples)"
    }

    var widthBinding: Binding<Int> {
        Binding(
            get: { width },
            set: {
                resolutionOverrideActive = true
                width = max(1, $0)
            }
        )
    }

    var heightBinding: Binding<Int> {
        Binding(
            get: { height },
            set: {
                resolutionOverrideActive = true
                height = max(1, $0)
            }
        )
    }

    var samplesBinding: Binding<Int> {
        Binding(
            get: { samples },
            set: {
                samplesOverrideActive = true
                samples = max(1, $0)
            }
        )
    }

    var maxDepthBinding: Binding<Int> {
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
        let activeIntegratorName = renderIntegratorDisplayName ?? selectedIntegratorDisplayName
        VStack(spacing: 0) {
            // Top toolbar
            RayLoomToolbar(
                renderState: renderState,
                hasScene: loadedSceneURL != nil,
                canSaveImage: currentFilm != nil || renderedImage != nil,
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
                onStopRender: { requestRenderCancellation() }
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
                    completedSamples: Int(renderSession.progress * Double(activeSamples)),
                    totalSamples: activeSamples,
                    renderStartTime: renderSession.startTime,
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
                completedSamples: Int(renderSession.progress * Double(activeSamples)),
                totalSamples: activeSamples,
                renderStartTime: renderSession.startTime,
                resolution: activeResolution,
                warnings: renderSession.warnings,
                memoryBytes: appFootprintBytes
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
                progress: renderSession.progress,
                currentStep: currentStep,
                isRendering: renderSession.isRendering,
                renderStartTime: renderSession.startTime,
                latestImportReport: latestImportReport,
                latestImportSummary: latestImportSummary,
                estimatedRendererMemoryBytes: estimatedRendererMemoryBytes,
                appFootprintBytes: appFootprintBytes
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

    func applyExposureMigrationIfNeeded() {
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

}
