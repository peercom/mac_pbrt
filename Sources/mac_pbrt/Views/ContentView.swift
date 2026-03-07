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

struct ContentView: View {
    @State private var isRendering = false
    @State private var isLoadingScene = false
    @State private var loadingMessage: String = ""
    @State private var loadingTask: Task<Void, Never>?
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
    @State private var showInspector = false
    @State private var showSceneStats = false

    // Runtime state (effective renderer state, not just form inputs)
    @State private var activeSceneName: String = "Demo Scene"
    @State private var activeEngine: String = "GPU (Metal)"
    @State private var activeResolution: (x: Int, y: Int) = (400, 300)
    @State private var activeSamples: Int = 16
    @State private var activeMaxDepth: Int = 5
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
    @State private var lightStates: [EditableLightState]?
    @State private var editManager = SceneEditManager()
    @StateObject private var securityAccess = SecurityScopedAccessController()

    @AppStorage("pixelSamples") private var samples: Int = 16
    @AppStorage("renderWidth") private var width: Int = 400
    @AppStorage("renderHeight") private var height: Int = 300
    @AppStorage("exposure") private var exposure: Double = 1.0
    @AppStorage("useACESToneMap") private var useACESToneMap: Bool = false
    @AppStorage("exposureMigrationV3Complete") private var exposureMigrationV3Complete: Bool = false
    @AppStorage("renderEngine") private var renderEngine = "GPU"
    @State private var denoiserEnabled = false
    @AppStorage("maxDepth") private var maxBounceDepth: Int = 5

    var body: some View {
        NavigationSplitView {
            sidebarView
        } detail: {
            ZStack {
                LinearGradient(colors: [.black, Color(white: 0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()

                VStack(spacing: 16) {
                    renderAreaView
                        .frame(maxHeight: .infinity)
                    controlsView
                }
                .padding()
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill((isRendering || isLoadingScene) ? Color.green : Color.gray)
                            .frame(width: 8, height: 8)
                            .blur(radius: (isRendering || isLoadingScene) ? 3 : 0)
                        Text(activeSceneName)
                            .font(.headline)
                    }
                }
                ToolbarItem(placement: .automatic) {
                    Button(action: { showAbout.toggle() }) {
                        Image(systemName: "info.circle")
                    }
                    .help("About RayLoom")
                }
                ToolbarItem(placement: .automatic) {
                    Button(action: { showInspector.toggle() }) {
                        Image(systemName: "sidebar.trailing")
                    }
                    .help("Toggle Inspector")
                }
            }
            .inspector(isPresented: $showInspector) {
                inspectorContent
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
            }
        }
        .preferredColorScheme(.dark)
        .background { UndoManagerInjector(undoManager: editManager.undoManager) }
        .onChange(of: selectedNodeID) { editManager.flushPending() }
        .sheet(isPresented: $showAbout) {
            AboutView()
        }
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
            showInspector.toggle()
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
                activeEngine: activeEngine,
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

    // MARK: - Sidebar

    private var sidebarView: some View {
        Group {
            if let snapshot = sceneGraphSnapshot {
                List(selection: $selectedNodeID) {
                    OutlineGroup([snapshot.root], children: \.childNodes) { node in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(node.title)
                                if !node.subtitle.isEmpty {
                                    Text(node.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: node.symbolName)
                                .foregroundStyle(iconColor(for: node.symbolName))
                        }
                        .tag(node.id)
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Scene Loaded",
                    systemImage: "cube.transparent",
                    description: Text("Open a PBRT scene to browse its hierarchy.")
                )
            }
        }
        .navigationTitle("Scene")
        .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 400)
    }

    // MARK: - Inspector

    @ViewBuilder
    private var inspectorContent: some View {
        if let snapshot = sceneGraphSnapshot,
           let nodeID = selectedNodeID,
           let node = snapshot.root.find(id: nodeID) {
            NodeInspectorView(
                node: node,
                namedMaterials: cachedParse?.scene.namedMaterials,
                onColorChange: { material, key, r, g, b in
                    handleMaterialColorChange(material: material, key: key, r: r, g: g, b: b)
                },
                cameraState: cameraState,
                onCameraChange: { handleCameraChange() },
                lightStates: lightStates,
                onLightChange: { handleLightChange() }
            )
        } else if sceneGraphSnapshot != nil {
            ContentUnavailableView(
                "No Selection",
                systemImage: "sidebar.right",
                description: Text("Select an item in the scene hierarchy.")
            )
        } else {
            ContentUnavailableView(
                "No Scene Loaded",
                systemImage: "cube.transparent",
                description: Text("Load a scene to inspect its properties.")
            )
        }
    }

    // MARK: - Lifecycle

    private func applyExposureMigrationIfNeeded() {
        guard !exposureMigrationV3Complete else { return }
        // Migrate from v2 (exponential tonemap with 1/106.856895 default)
        // to v3 (Reinhard tonemap with maxLuminance=1.0 default).
        exposure = 1.0
        exposureMigrationV3Complete = true
    }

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
            cachedParse = nil
            cameraState = nil
            lightStates = nil
            renderedImage = nil
            previewScene = nil
            previewCameraNode = nil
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
        var types: [UTType] = []
        if let gltf = UTType(filenameExtension: "gltf") { types.append(gltf) }
        if let glb = UTType(filenameExtension: "glb") { types.append(glb) }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types

        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.lowercased()
            guard ext == "gltf" || ext == "glb" else {
                currentStep = "Selected file is not a glTF 2.0 file."
                return
            }

            let hasAccess = ensureSceneAssetAccess(for: url)
            loadedSceneURL = url
            hasSceneAssetAccess = hasAccess
            sceneAccessMessage = hasAccess ? nil : "Grant folder access for scene assets to load referenced meshes and textures."
            cachedParse = nil
            cameraState = nil
            lightStates = nil
            renderedImage = nil
            previewScene = nil
            previewCameraNode = nil
            latestImportReport = nil
            latestImportSummary = nil
            selectedNodeID = nil
            progress = 0.0
            currentStep = hasAccess
                ? "Imported \(url.lastPathComponent), parsing scene..."
                : "Imported \(url.lastPathComponent). Additional folder access is required."
            activeSceneName = url.lastPathComponent
            if hasAccess {
                isLoadingScene = true
                loadingMessage = "Parsing \(url.lastPathComponent)..."
                analyzeSceneForStats(url: url)
            }
        }
    }

    private func openBlenderFile() {
        guard !isLoadingScene && !isRendering else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let blendType = UTType(filenameExtension: "blend") { panel.allowedContentTypes = [blendType] } else { panel.allowedContentTypes = [.data] }

        if panel.runModal() == .OK, let url = panel.url {
            let hasAccess = ensureSceneAssetAccess(for: url)
            loadedSceneURL = url
            hasSceneAssetAccess = hasAccess
            sceneAccessMessage = hasAccess ? nil : "Grant folder access for scene assets to load referenced meshes and textures."
            cachedParse = nil
            cameraState = nil
            lightStates = nil
            renderedImage = nil
            previewScene = nil
            previewCameraNode = nil
            latestImportReport = nil
            latestImportSummary = nil
            selectedNodeID = nil
            progress = 0.0
            
            isLoadingScene = true
            loadingMessage = "Calling Blender for \(url.lastPathComponent)..."
            currentStep = "Exporting Blender scene..."
            activeSceneName = url.lastPathComponent
            
            loadingTask = Task.detached(priority: .userInitiated) {
                do {
                    let pbrtURL = try await BlenderImporter.shared.importScene(from: url) { message in
                        Task { @MainActor in
                            self.loadingMessage = message
                            self.currentStep = message
                        }
                    }
                    guard !Task.isCancelled else {
                        await MainActor.run {
                            self.isLoadingScene = false
                            self.loadingTask = nil
                        }
                        return
                    }
                    
                    await MainActor.run {
                        self.loadingMessage = "Parsing \(url.lastPathComponent) (PBRT output)..."
                        self.analyzeSceneForStats(url: pbrtURL)
                    }
                } catch {
                    await MainActor.run {
                        self.sceneStats = nil
                        self.sceneGraphSnapshot = nil
                        self.currentStep = "Blender import failed: \(error.localizedDescription)"
                        self.appResidentMemoryBytes = currentResidentMemoryBytes()
                        self.isLoadingScene = false
                        self.loadingTask = nil
                    }
                }
            }
        }
    }

    private func exportAsLoom() {
        guard !isLoadingScene && !isRendering else { return }
        guard let builder = lastParsedSceneBuilder, let state = lastParsedParserState else {
            currentStep = "No PBRT scene loaded to export. Load a .pbrt file first."
            return
        }

        let panel = NSSavePanel()
        let sceneName = loadedSceneURL?.deletingPathExtension().lastPathComponent ?? "scene"
        panel.nameFieldStringValue = "\(sceneName).loom"
        if let loomType = UTType(filenameExtension: "loom") {
            panel.allowedContentTypes = [loomType]
        } else {
            panel.allowedContentTypes = [.data]
        }
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            Task.detached(priority: .userInitiated) {
                do {
                    try writeLoomFile(builder: builder, state: state, to: url)
                    await MainActor.run {
                        self.currentStep = "Exported \(url.lastPathComponent)"
                    }
                } catch {
                    await MainActor.run {
                        self.currentStep = "Export failed: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func analyzeSceneForStats(url: URL) {
        let task = Task.detached(priority: .userInitiated) {
            do {
                let parsed = try parseScene(url: url, resolution: nil)
                guard !Task.isCancelled else {
                    await MainActor.run {
                        self.isLoadingScene = false
                        self.loadingTask = nil
                    }
                    return
                }
                let stats = buildSceneStats(scene: parsed.scene, sceneName: url.lastPathComponent)
                let graphSnapshot = buildSceneGraphSnapshot(scene: parsed.scene, camera: parsed.camera, sceneName: url.lastPathComponent)
                let cached = CachedParseResult(
                    scene: parsed.scene,
                    camera: parsed.camera,
                    resolution: parsed.resolution,
                    importReport: parsed.importReport,
                    importSummary: parsed.importSummary
                )
                let previewResult = buildPreviewScene(from: parsed.scene, camera: parsed.camera)
                let resX = parsed.resolution.x
                let resY = parsed.resolution.y
                let sceneSamples = parsed.sceneSamples
                let importReport = parsed.importReport
                let importSummary = parsed.importSummary
                let resolution = parsed.resolution
                let maxDepth = parsed.scene.maxDepth
                await MainActor.run {
                    self.cachedParse = cached
                    self.cameraState = EditableCameraState(from: cached.camera)
                    self.lightStates = cached.scene.lights.enumerated().map { idx, light in
                        EditableLightState(from: light, id: "lights.\(idx)")
                    }
                    self.width = resX
                    self.height = resY
                    if let spp = sceneSamples {
                        self.samples = spp
                    }
                    self.sceneStats = stats
                    self.latestImportReport = importReport
                    self.latestImportSummary = importSummary
                    self.sceneGraphSnapshot = graphSnapshot
                    self.activeResolution = resolution
                    self.activeSamples = self.samples
                    self.activeEngine = "GPU (Metal)"
                    self.activeMaxDepth = maxDepth
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
                    self.estimatedRendererMemoryBytes = estimateRendererMemoryBytes(
                        isGPU: true,
                        resolution: resolution
                    )
                    self.previewScene = previewResult.scene
                    self.previewCameraNode = previewResult.cameraNode
                    self.showPreview = true
                    self.selectedNodeID = "root"
                    self.showInspector = true
                    self.currentStep = "Scene ready"
                    self.isLoadingScene = false
                    self.loadingTask = nil
                }
            } catch {
                await MainActor.run {
                    self.sceneStats = nil
                    self.sceneGraphSnapshot = nil
                    self.currentStep = "Scene analysis failed: \(error.localizedDescription)"
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
                    self.isLoadingScene = false
                    self.loadingTask = nil
                }
            }
        }
        loadingTask = task
    }

    private func saveImageToFile() {
        guard let image = renderedImage,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print("No image to save")
            return
        }

        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            print("Failed to convert image to PNG data")
            return
        }
        guard let tiffData = bitmapRep.representation(using: .tiff, properties: [:]) else {
            print("Failed to convert image to TIFF data")
            return
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Render.png"
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true

        let formatView = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 30))
        let formatLabel = NSTextField(labelWithString: "Format:")
        formatLabel.isEditable = false
        formatLabel.isBordered = false
        formatLabel.drawsBackground = false
        formatLabel.frame = NSRect(x: 0, y: 5, width: 60, height: 20)
        let formatPopup = NSPopUpButton(frame: NSRect(x: 65, y: 4, width: 140, height: 24))
        formatPopup.addItems(withTitles: ["PNG Image", "OpenEXR Image", "Radiance HDR", "TIFF Image"])
        formatView.addSubview(formatLabel)
        formatView.addSubview(formatPopup)

        let accessoryWrapper = SavePanelDelegateWrapper(panel: panel)
        formatPopup.target = accessoryWrapper
        formatPopup.action = #selector(SavePanelDelegateWrapper.formatChanged(_:))

        panel.accessoryView = formatView

        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.lowercased()
            do {
                if ext == "exr" {
                    guard let film = currentFilm, let hdrCGImage = film.makeHDRImage() else {
                        print("Failed to generate HDR image")
                        return
                    }
                    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "com.ilm.openexr-image" as CFString, 1, nil) else {
                        print("Failed to create EXR destination")
                        return
                    }
                    CGImageDestinationAddImage(dest, hdrCGImage, nil)
                    if CGImageDestinationFinalize(dest) {
                        print("EXR saved successfully to \(url.path)")
                    } else {
                        print("Failed to finalize EXR")
                    }
                } else if ext == "hdr" {
                    guard let film = currentFilm, let hdrData = film.makeRadianceHDR(exposure: Float(exposure)) else {
                        print("Failed to generate Radiance HDR image")
                        return
                    }
                    try hdrData.write(to: url)
                    print("Radiance HDR saved successfully to \(url.path)")
                } else if ext == "tiff" || ext == "tif" {
                    try tiffData.write(to: url)
                    print("TIFF saved successfully to \(url.path)")
                } else {
                    try pngData.write(to: url)
                    print("Image saved successfully to \(url.path)")
                }
            } catch {
                print("Error saving image: \(error.localizedDescription)")
            }
        }
    }

    var renderAreaView: some View {
        previewPane
    }

    private var previewPane: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(.ultraThinMaterial)
                .overlay {
                    if showPreview, let scene = previewScene {
                        SceneKitPreviewView(
                            scene: scene,
                            pointOfView: previewCameraNode,
                            sceneBounds: previewSceneBounds,
                            initialEye: cameraState.map { simd_float3($0.eyeX, $0.eyeY, $0.eyeZ) },
                            initialLookAt: cameraState.map { simd_float3($0.lookAtX, $0.lookAtY, $0.lookAtZ) },
                            initialUp: cameraState.map { simd_float3($0.upX, $0.upY, $0.upZ) },
                            fov: cameraState?.fov,
                            onCameraChanged: handleInteractiveCameraSync,
                            frameAllTrigger: frameAllTrigger,
                            selectedNodeID: selectedNodeID
                        )
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(8)
                    } else if let image = renderedImage {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(8)
                    } else {
                        VStack(spacing: 8) {
                            Text("Ready to Render")
                                .foregroundStyle(.secondary)
                            if let url = loadedSceneURL {
                                Text(url.lastPathComponent)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .background {
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(.white.opacity(0.1), lineWidth: 1)
                }

            // Preview/Render toggle
            if previewScene != nil || renderedImage != nil {
                VStack {
                    HStack {
                        Spacer()
                        if showPreview && previewScene != nil {
                            Button {
                                frameAllTrigger = UUID()
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                            }
                            .buttonStyle(.bordered)
                            .help("Frame All (F)")
                        }
                        Picker("", selection: $showPreview) {
                            Text("Preview").tag(true)
                            Text("Render").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 160)
                        .padding(12)
                    }
                    Spacer()
                }
            }
        }
    }

    private enum ResolutionPreset: String, CaseIterable {
        case p720 = "720p"
        case p1080 = "1080p"
        case k2 = "2K"
        case k4 = "4K"
        case custom = "Custom"

        var size: (w: Int, h: Int)? {
            switch self {
            case .p720: return (1280, 720)
            case .p1080: return (1920, 1080)
            case .k2: return (2560, 1440)
            case .k4: return (3840, 2160)
            case .custom: return nil
            }
        }

        static func matching(w: Int, h: Int) -> ResolutionPreset {
            allCases.first { $0.size.map { $0.w == w && $0.h == h } ?? false } ?? .custom
        }
    }

    private func formatElapsed(_ interval: TimeInterval) -> String {
        let m = Int(interval) / 60, s = Int(interval) % 60
        return m > 0 ? String(format: "%dm %02ds", m, s) : String(format: "%ds", s)
    }

    var controlsView: some View {
        VStack(spacing: 8) {
            if let gpuCompatibilityMessage {
                Text(gpuCompatibilityMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let sceneAccessMessage {
                Text(sceneAccessMessage)
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Row 1: Settings
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Resolution")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Picker("", selection: Binding<ResolutionPreset>(
                            get: { ResolutionPreset.matching(w: width, h: height) },
                            set: { preset in
                                if let size = preset.size {
                                    width = size.w
                                    height = size.h
                                }
                            }
                        )) {
                            ForEach(ResolutionPreset.allCases, id: \.self) { preset in
                                Text(preset.rawValue).tag(preset)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 80)
                        .disabled(isRendering || isLoadingScene || loadedSceneURL == nil)

                        if ResolutionPreset.matching(w: width, h: height) == .custom {
                            TextField("W", value: $width, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 50, maxWidth: 65)
                                .disabled(isRendering || isLoadingScene || loadedSceneURL == nil)
                            Text("\u{00D7}")
                            TextField("H", value: $height, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 50, maxWidth: 65)
                                .disabled(isRendering || isLoadingScene || loadedSceneURL == nil)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Samples")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("", value: $samples, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 50, maxWidth: 65)
                            .disabled(isRendering || isLoadingScene || loadedSceneURL == nil)
                        Stepper("", value: $samples, in: 1...8192, step: 16)
                            .labelsHidden()
                            .disabled(isRendering || isLoadingScene || loadedSceneURL == nil)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Engine")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $renderEngine) {
                        Text("GPU").tag("GPU")
                        Text("CPU").tag("CPU")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 100)
                    .disabled(isRendering || isLoadingScene)
                }

                Toggle("Denoise", isOn: $denoiserEnabled)
                    .toggleStyle(.checkbox)
                    .disabled(isRendering || isLoadingScene || renderEngine != "GPU")
                    .help("Apply MetalFX temporal denoising during render")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Max Depth")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("", value: $maxBounceDepth, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 44)
                            .disabled(isRendering || isLoadingScene)
                        Stepper("", value: $maxBounceDepth, in: 1...100, step: 1)
                            .labelsHidden()
                            .disabled(isRendering || isLoadingScene)
                    }
                }

                Spacer()
            }

            // Row 2: Progress + Render button
            HStack(spacing: 16) {
                if isRendering {
                    VStack(alignment: .leading, spacing: 2) {
                        ProgressView(value: progress)
                            .tint(.blue)
                        HStack(spacing: 8) {
                            let completedSamples = Int(progress * Double(activeSamples))
                            Text("\(completedSamples) / \(activeSamples) spp")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let start = renderStartTime {
                                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                    Text(formatElapsed(context.date.timeIntervalSince(start)))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 240)
                } else {
                    Text(currentStep)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 240, alignment: .leading)
                }

                Spacer()

                Button(action: {
                    if isRendering {
                        renderCancellation?.cancel()
                        currentStep = "Cancelling..."
                    } else {
                        startRender()
                    }
                }) {
                    Label(isRendering ? "Stop" : "Render Scene", systemImage: isRendering ? "stop.fill" : "play.fill")
                        .font(.headline)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                }
                .buttonStyle(.borderedProminent)
                .tint(isRendering ? .red : .blue)
                .disabled(isLoadingScene || loadedSceneURL == nil || width < 1 || height < 1 || (!isGPUCompatible && renderEngine == "GPU") || (loadedSceneURL != nil && !hasSceneAssetAccess))
            }
        }
    }

    private func handleCameraChange() {
        guard let _ = cachedParse, let state = cameraState else { return }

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
        for (idx, state) in states.enumerated() {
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
        let camera = cameraState?.reconstructCamera() ?? cached.camera
        sceneGraphSnapshot = buildSceneGraphSnapshot(
            scene: cached.scene, camera: camera,
            sceneName: loadedSceneURL?.lastPathComponent ?? "Scene"
        )
        let preview = buildPreviewScene(from: cached.scene, camera: camera)
        previewScene = preview.scene
        previewCameraNode = preview.cameraNode

        // Compute scene bounds for interactive preview navigation
        let bounds = cached.scene.aggregate.bounds()
        previewSceneBounds = (min: simd_float3(bounds.pMin.x, bounds.pMin.y, bounds.pMin.z),
                              max: simd_float3(bounds.pMax.x, bounds.pMax.y, bounds.pMax.z))
    }

    func startRender() {
        if renderEngine == "GPU" && !isGPUCompatible {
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
        progress = 0
        renderStartTime = Date()

        let currentWidth = width
        let currentHeight = height
        let currentSamples = samples
        let isGPU = renderEngine == "GPU"
        let currentDenoiserEnabled = denoiserEnabled && isGPU
        let currentExposure = Float(exposure)
        let currentUseACES = useACESToneMap
        let customSceneURL = loadedSceneURL
        let cached = cachedParse
        let taskEditedCamera = cameraState?.reconstructCamera()

        Task.detached(priority: .userInitiated) { @Sendable in
            // Detached task keeps heavy parse/build/render work off the main actor.
            var scene: PBRTScene
            var camera: Camera
            var res = (x: currentWidth, y: currentHeight)
            let samplesPerPixel = currentSamples

            do {
                // Use cached parse result if available and resolution matches.
                // Re-parse only if user changed resolution (camera depends on it).
                if let cached, cached.resolution.x == currentWidth && cached.resolution.y == currentHeight {
                    scene = cached.scene
                    camera = taskEditedCamera ?? cached.camera
                    res = cached.resolution
                    await MainActor.run {
                        self.latestImportReport = cached.importReport
                        self.latestImportSummary = cached.importSummary
                        self.currentStep = "Building acceleration structures..."
                    }
                } else if let targetURL = customSceneURL {
                    await MainActor.run {
                        self.currentStep = "Parsing scene..."
                    }
                    let parsed = try parseScene(url: targetURL, resolution: res)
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
                    await MainActor.run {
                        self.currentStep = "Parsing scene..."
                    }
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
            let graphSnapshot = buildSceneGraphSnapshot(scene: scene, camera: camera, sceneName: customSceneURL?.lastPathComponent ?? "Demo Scene")
            let sceneMaxDepth = scene.maxDepth
            let resolvedRes = res

            await MainActor.run {
                self.sceneStats = stats
                self.sceneGraphSnapshot = graphSnapshot
                self.activeSceneName = stats.sceneName
                self.activeEngine = isGPU ? "GPU (Metal)" : "CPU"
                self.activeResolution = resolvedRes
                self.activeSamples = samplesPerPixel
                let overrideMaxDepthFlag = UserDefaults.standard.bool(forKey: "overrideMaxDepth")
                let maxDepthFromSettings = UserDefaults.standard.integer(forKey: "maxDepth")
                self.activeMaxDepth = overrideMaxDepthFlag ? max(maxDepthFromSettings, 1) : sceneMaxDepth
                self.estimatedRendererMemoryBytes = estimateRendererMemoryBytes(isGPU: isGPU, resolution: resolvedRes)
                self.appResidentMemoryBytes = currentResidentMemoryBytes()
                self.currentStep = "Building acceleration structures..."
            }

            let film = Film(resolution: resolvedRes,
                            diagonal: 1.0,
                            filename: "output.png",
                            filter: scene.pixelFilter,
                            outputColorSpaceName: scene.filmSensorSettings.outputColorSpaceName)
            // Sampler: override from settings, or preserve scene sampler type
            let samplerOverride = UserDefaults.standard.string(forKey: "samplerOverride") ?? "scene"
            let sampler: Sampler
            if samplerOverride == "halton" {
                sampler = HaltonSampler(samplesPerPixel: samplesPerPixel,
                                        fullResolution: simd_int2(Int32(res.x), Int32(res.y)))
            } else if samplerOverride == "independent" {
                sampler = IndependentSampler(samplesPerPixel: samplesPerPixel)
            } else if let sceneSampler = scene.sampler {
                if sceneSampler is HaltonSampler {
                    sampler = HaltonSampler(samplesPerPixel: samplesPerPixel,
                                            fullResolution: simd_int2(Int32(res.x), Int32(res.y)))
                } else {
                    sampler = IndependentSampler(samplesPerPixel: samplesPerPixel)
                }
            } else {
                sampler = IndependentSampler(samplesPerPixel: samplesPerPixel)
            }

            await MainActor.run {
                self.currentFilm = film
            }

            // Integrator + max depth overrides from Settings
            let integratorOverride = UserDefaults.standard.string(forKey: "integratorOverride") ?? "scene"
            let sceneIntegrator = scene.integratorName.lowercased()
            let bidirectionalIntegrators = ["bdpt", "mlt", "lightpath"]
            let mappedIntegrator = bidirectionalIntegrators.contains(sceneIntegrator) ? "sppm" : sceneIntegrator
            let effectiveIntegratorName = (integratorOverride == "scene") ? mappedIntegrator : integratorOverride
            if mappedIntegrator != sceneIntegrator {
                print("Mapping integrator '\(sceneIntegrator)' → 'sppm' (best available for caustic-heavy scenes)")
            }
            let shouldOverrideMaxDepth = UserDefaults.standard.bool(forKey: "overrideMaxDepth")
            let maxDepthSetting = UserDefaults.standard.integer(forKey: "maxDepth")
            let effectiveMaxDepth = shouldOverrideMaxDepth ? max(maxDepthSetting, 1) : scene.maxDepth

            let integrator: Integrator
            do {
                if isGPU && effectiveIntegratorName == "sppm" {
                    integrator = try SPPMIntegrator(camera: camera,
                                                     sampler: sampler,
                                                     film: film,
                                                     maxDepth: effectiveMaxDepth,
                                                     sensorSettings: scene.filmSensorSettings,
                                                     sppmSettings: scene.sppmSettings)
                } else if isGPU {
                    integrator = try WavefrontIntegrator(camera: camera,
                                                         sampler: sampler,
                                                         film: film,
                                                         maxDepth: effectiveMaxDepth,
                                                         sensorSettings: scene.filmSensorSettings)
                } else {
                    integrator = SamplerIntegrator(camera: camera, sampler: sampler, film: film, maxDepth: effectiveMaxDepth)
                }
            } catch {
                let message = Self.gpuSetupMessage(for: error)
                await MainActor.run {
                    self.isRendering = false
                    self.renderCancellation = nil
                    self.isGPUCompatible = false
                    self.gpuCompatibilityMessage = message
                    self.currentStep = message
                    self.activeEngine = "Unavailable"
                    self.appResidentMemoryBytes = currentResidentMemoryBytes()
                }
                return
            }

            if let wavefront = integrator as? WavefrontIntegrator {
                wavefront.denoiserEnabled = currentDenoiserEnabled
            }

            await MainActor.run {
                self.currentStep = "Tracing rays..."
            }

            var lastUpdateTime = Date()
            let resX = res.x
            let resY = res.y

            integrator.render(scene: scene, progress: { p in
                let now = Date()
                var previewImage: CGImage?

                // Throttle preview conversion; film->image is expensive relative to progress callbacks.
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
                activeEngine = "Unavailable"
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

    private func ensureSceneAssetAccess(for sceneURL: URL) -> Bool {
        let sceneGranted = securityAccess.grantAccess(to: sceneURL) || securityAccess.hasAccess(to: sceneURL)
        if !sceneGranted {
            return false
        }

        let sceneFolder = sceneURL.deletingLastPathComponent()
        if securityAccess.grantAccess(to: sceneFolder) || securityAccess.hasAccess(to: sceneFolder) {
            return true
        }

        // Ask once for folder-level access so relative meshes/textures load under App Sandbox.
        let folderPanel = NSOpenPanel()
        folderPanel.allowsMultipleSelection = false
        folderPanel.canChooseDirectories = true
        folderPanel.canChooseFiles = false
        folderPanel.directoryURL = sceneFolder
        folderPanel.prompt = "Grant Access"
        folderPanel.message = "Select the folder containing this scene's referenced assets."
        guard folderPanel.runModal() == .OK, let folderURL = folderPanel.url else {
            return false
        }
        return securityAccess.grantAccess(to: folderURL)
    }
}

private final class SecurityScopedAccessController: ObservableObject {
    private static let bookmarkStorageKey = "securityScopedBookmarks"
    private var activeScopes: [URL: Int] = [:]
    private var bookmarkDataByURL: [URL: Data] = [:]

    func restorePersistedAccess() {
        guard let bookmarkDataList = UserDefaults.standard.array(forKey: Self.bookmarkStorageKey) as? [Data] else {
            return
        }

        var restoredDataByURL: [URL: Data] = [:]
        for data in bookmarkDataList {
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                continue
            }
            let key = resolvedURL.standardizedFileURL
            guard key.startAccessingSecurityScopedResource() else {
                continue
            }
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
        if activeScopes[key] != nil {
            return true
        }
        for grantedURL in activeScopes.keys {
            if key.pathComponents.starts(with: grantedURL.pathComponents) {
                return true
            }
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
            for _ in 0..<count {
                url.stopAccessingSecurityScopedResource()
            }
        }
    }
}

/// Cached SceneBuilder + ParserState from the most recent PBRT parse, for .loom export.
nonisolated(unsafe) private var lastParsedSceneBuilder: SceneBuilder?
nonisolated(unsafe) private var lastParsedParserState: ParserState?

private func parseScene(url: URL, resolution: (x: Int, y: Int)?) throws -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int), sceneSamples: Int?, importReport: ImportReport?, importSummary: GltfImportSummary?) {
    let ext = url.pathExtension.lowercased()

    if ext == "loom" {
        let result = try readLoomFile(from: url)
        let sceneSamples = result.scene.sampler?.samplesPerPixel
        return (result.scene, result.camera, result.resolution, sceneSamples, nil, nil)
    }

    if ext == "gltf" || ext == "glb" {
        let targetRes = resolution ?? (x: 1280, y: 720)
        let importer = GltfImporter(url: url, targetResolution: targetRes)
        let result = try importer.load()
        for warning in result.report.warnings {
            print("[glTF Import Warning] \(warning.message)")
        }
        for error in result.report.errors {
            print("[glTF Import Error] \(error.message)")
        }
        if result.report.hasErrors {
            throw NSError(
                domain: "RayLoom.gltf.import",
                code: 2001,
                userInfo: [NSLocalizedDescriptionKey: "glTF import failed with \(result.report.errors.count) error(s)"]
            )
        }
        var effectiveResolution = targetRes
        if let perspective = result.camera as? PerspectiveCamera {
            effectiveResolution = perspective.fullResolution
        }
        let sceneSamples = result.pbrtScene.sampler?.samplesPerPixel
        return (result.pbrtScene, result.camera, effectiveResolution, sceneSamples, result.report, result.summary)
    }

    let lexer = try PBRTLexer(contentsOf: url)
    let parser = PBRTParser(lexer: lexer, overrideResolution: resolution)
    guard let parsed = parser.parse() else {
        throw NSError(domain: "PBRTSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "Could not parse PBRT scene"])
    }

    // Cache builder + state for .loom export
    lastParsedSceneBuilder = parser.builder
    lastParsedParserState = parser.builder.state

    var effectiveResolution = resolution ?? (x: 1280, y: 720)
    if let perspective = parsed.camera as? PerspectiveCamera {
        effectiveResolution = perspective.fullResolution
    }

    let sceneSamples = parsed.scene.sampler?.samplesPerPixel
    return (parsed.scene, parsed.camera, effectiveResolution, sceneSamples, nil, nil)
}

private func buildFallbackScene(resolution: (x: Int, y: Int)) -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int)) {
    let identity = Transform()
    let greyMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.5, 0.5, 0.5, 1.0])), sigma: ConstantTexture(value: 0.0))
    let redMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.8, 0.2, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
    let greenMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.2, 0.8, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
    let mirror = MirrorMaterial(kr: ConstantTexture(value: Spectrumf(values: [0.9, 0.9, 0.9, 1.0])))

    let floorTransform = Transform(Matrix4x4([
        [1, 0, 0, 0], [0, 1, 0, -101], [0, 0, 1, 0], [0, 0, 0, 1]
    ]))
    let floorSphere = Sphere(objectToWorld: floorTransform, worldToObject: floorTransform.inverse(), reverseOrientation: false, radius: 100.0, zMin: -100, zMax: 100, phiMax: 360)

    let mirrorSphere = Sphere(objectToWorld: identity, worldToObject: identity, reverseOrientation: false, radius: 1.0, zMin: -1, zMax: 1, phiMax: 360)

    let leftTransform = Transform(Matrix4x4([[1, 0, 0, -2.5], [0, 1, 0, -0.5], [0, 0, 1, 1], [0, 0, 0, 1]]))
    let rightTransform = Transform(Matrix4x4([[1, 0, 0, 2.5], [0, 1, 0, -0.5], [0, 0, 1, 1], [0, 0, 0, 1]]))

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

    let cameraToWorld = Transform(Matrix4x4([[1, 0, 0, 0], [0, 0.9659, -0.2588, 1.5], [0, 0.2588, 0.9659, -5], [0, 0, 0, 1]]))
    let screenWindow = Bounds3f(Point3f(-1, -0.75, 0), Point3f(1, 0.75, 0))

    let camera = PerspectiveCamera(
        cameraToWorld: cameraToWorld,
        screenWindow: screenWindow,
        shutterOpen: 0,
        shutterClose: 1,
        lensRadius: 0,
        focalDistance: 10,
        fov: 60,
        fullResolution: resolution
    )

    return (scene, camera, resolution)
}

private func buildSceneStats(scene: PBRTScene, sceneName: String) -> SceneStats {
    var primitiveStats = PrimitiveStats()
    collectPrimitiveStats(primitive: scene.aggregate, into: &primitiveStats)

    let bounds = scene.worldBound()
    let size = bounds.pMax - bounds.pMin

    return SceneStats(
        sceneName: sceneName,
        objectCount: primitiveStats.objectCount,
        meshCount: primitiveStats.meshCount,
        instanceCount: primitiveStats.instanceCount,
        triangleCount: primitiveStats.triangleCount,
        vertexCount: primitiveStats.vertexCount,
        lightCount: scene.lights.count,
        environmentLightCount: scene.infiniteLights.count,
        areaLightCount: primitiveStats.areaLightCount,
        namedMediumCount: scene.namedMedia.count,
        worldSize: (x: size.x, y: size.y, z: size.z),
        estimatedGeometryBytes: primitiveStats.estimatedGeometryBytes
    )
}

private func collectPrimitiveStats(primitive: Primitive, into stats: inout PrimitiveStats) {
    if let agg = primitive as? SimpleAggregate {
        for child in agg.primitives {
            collectPrimitiveStats(primitive: child, into: &stats)
        }
        return
    }

    if let bvh = primitive as? BVHAccel {
        for child in bvh.primitives {
            collectPrimitiveStats(primitive: child, into: &stats)
        }
        return
    }

    if let geo = primitive as? GeometricPrimitive {
        stats.objectCount += 1
        if geo.areaLight != nil {
            stats.areaLightCount += 1
        }
        if let tri = geo.shape as? Triangle {
            stats.triangleCount += 1
            stats.vertexCount += 3
            let bytes = UInt64(MemoryLayout<Point3f>.stride * tri.mesh.nVertices + MemoryLayout<Int>.stride * tri.mesh.vertexIndices.count)
            stats.estimatedGeometryBytes += bytes
        }
        return
    }

    if let mesh = primitive as? MeshPrimitive {
        stats.objectCount += 1
        stats.meshCount += 1
        if mesh.areaLightEmission != nil {
            stats.areaLightCount += 1
        }
        stats.triangleCount += mesh.mesh.nTriangles
        stats.vertexCount += mesh.mesh.nVertices

        var bytes = UInt64(MemoryLayout<Point3f>.stride * mesh.mesh.p.count)
        bytes += UInt64(MemoryLayout<Int>.stride * mesh.mesh.vertexIndices.count)
        if let normals = mesh.mesh.n {
            bytes += UInt64(MemoryLayout<Normal3f>.stride * normals.count)
        }
        if let uv = mesh.mesh.uv {
            bytes += UInt64(MemoryLayout<(u: Float, v: Float)>.stride * uv.count)
        }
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

private func estimateRendererMemoryBytes(isGPU: Bool, resolution: (x: Int, y: Int)) -> UInt64 {
    let nPixels = max(1, resolution.x * resolution.y)
    if isGPU {
        let shadowMultiplier = nPixels <= 1_000_000 ? 4 : 2
        let bytes =
            nPixels * MemoryLayout<GPU_Ray>.stride +
            nPixels * MemoryLayout<GPU_Intersection>.stride +
            nPixels * MemoryLayout<GPU_FilmPixel>.stride +
            nPixels * MemoryLayout<UInt32>.stride * 3 +
            (nPixels * shadowMultiplier) * MemoryLayout<GPU_ShadowRay>.stride +
            (nPixels * shadowMultiplier) * MemoryLayout<UInt32>.stride
        return UInt64(bytes)
    }

    // CPU rough estimate: RGB float accumulation + weight + output pixel buffer
    let bytes = nPixels * (MemoryLayout<simd_float3>.stride + MemoryLayout<Float>.stride + MemoryLayout<UInt32>.stride)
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

    guard result == KERN_SUCCESS else {
        return 0
    }
    return UInt64(info.resident_size)
}

@MainActor
class SavePanelDelegateWrapper: NSObject {
    weak var panel: NSSavePanel?
    init(panel: NSSavePanel) { self.panel = panel }

    @objc func formatChanged(_ sender: NSPopUpButton) {
        guard let panel = panel else { return }
        let selected = sender.indexOfSelectedItem
        switch selected {
        case 1:
            panel.allowedContentTypes = [UTType("com.ilm.openexr-image")!]
        case 2:
            panel.allowedContentTypes = [UTType(filenameExtension: "hdr") ?? .data]
        case 3:
            panel.allowedContentTypes = [.tiff]
        default:
            panel.allowedContentTypes = [.png]
        }

        let currentName = panel.nameFieldStringValue as NSString
        let base = currentName.deletingPathExtension

        if !base.isEmpty {
            let ext: String
            switch selected {
            case 1:  ext = ".exr"
            case 2:  ext = ".hdr"
            case 3:  ext = ".tiff"
            default: ext = ".png"
            }
            panel.nameFieldStringValue = base + ext
        }
    }
}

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

            Button("Dismiss") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .padding(.top)
        }
        .padding(40)
        .frame(width: 400, height: 350)
    }
}
