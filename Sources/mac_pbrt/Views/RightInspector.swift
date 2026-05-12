import SwiftUI

enum InspectorTab: String, CaseIterable {
    case render = "Render"
    case image = "Image"
    case camera = "Camera"
    case object = "Object"
    case material = "Material"

    var symbolName: String {
        switch self {
        case .render: return "slider.horizontal.3"
        case .image: return "rectangle.and.pencil.and.ellipsis"
        case .camera: return "camera"
        case .object: return "cube"
        case .material: return "paintpalette"
        }
    }
}

struct RightInspector: View {
    @Binding var selectedTab: InspectorTab
    let sceneGraph: SceneGraphSnapshot?
    let hasScene: Bool
    let isSceneGraphLoading: Bool
    let selectedNodeID: String?
    let namedMaterials: [String: Material]?

    // Node inspector callbacks
    let onColorChange: (Material, String, Float, Float, Float) -> Void
    let cameraState: EditableCameraState?
    let onCameraChange: () -> Void
    let lightStates: [EditableLightState]?
    let onLightChange: () -> Void
    let fileDefaults: SceneFileDefaults
    @Binding var resolutionOverrideActive: Bool
    @Binding var samplesOverrideActive: Bool
    @Binding var maxDepthOverrideActive: Bool

    // Render settings
    @Binding var samples: Int
    @Binding var maxDepth: Int
    @Binding var denoiserEnabled: Bool
    let isActive: Bool

    // Camera settings
    @Binding var exposure: Double
    @Binding var useACES: Bool

    // Image settings
    @Binding var width: Int
    @Binding var height: Int

    var body: some View {
        VStack(spacing: 0) {
            // Tab bar
            HStack(spacing: 0) {
                ForEach(InspectorTab.allCases, id: \.self) { tab in
                    PanelTabButton(title: tab.rawValue,
                                   systemImage: tab.symbolName,
                                   value: tab,
                                   selection: $selectedTab)
                }
            }
            .background(RayLoomColors.panelBackground)

            RayLoomColors.divider.frame(height: 1)

            // Tab content
            ScrollView {
                Group {
                    switch selectedTab {
                    case .object:
                        objectTabContent
                    case .material:
                        materialTabContent
                    case .render:
                        renderTabContent
                    case .camera:
                        cameraTabContent
                    case .image:
                        imageTabContent
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: .infinity)
        }
        .background(RayLoomColors.panelBackground.opacity(0.5))
    }

    // MARK: - Object Tab

    @ViewBuilder
    private var objectTabContent: some View {
        if let snapshot = sceneGraph,
           let nodeID = selectedNodeID,
           let node = snapshot.root.find(id: nodeID) {
            NodeInspectorView(
                node: node,
                namedMaterials: namedMaterials,
                onColorChange: onColorChange,
                cameraState: cameraState,
                onCameraChange: onCameraChange,
                lightStates: lightStates,
                onLightChange: onLightChange
            )
        } else if sceneGraph != nil {
            ContentUnavailableView(
                "No Selection",
                systemImage: "sidebar.right",
                description: Text("Select an item in the scene tree.")
            )
        } else if isSceneGraphLoading {
            VStack(spacing: 12) {
                ProgressView()
                ContentUnavailableView(
                    "Loading Inspector",
                    systemImage: "sidebar.right",
                    description: Text("Building scene graph details.")
                )
            }
        } else if hasScene {
            ContentUnavailableView(
                "Scene Graph Deferred",
                systemImage: "cube.transparent",
                description: Text("Open Object or Material when you need deep inspection.")
            )
        } else {
            ContentUnavailableView(
                "No Scene",
                systemImage: "cube.transparent",
                description: Text("Import a scene to inspect.")
            )
        }
    }

    // MARK: - Material Tab

    @ViewBuilder
    private var materialTabContent: some View {
        if let snapshot = sceneGraph,
           let nodeID = selectedNodeID,
           let node = snapshot.root.find(id: nodeID),
           node.symbolName == "paintpalette" || node.symbolName == "cube" {
            // Show material properties from the node inspector
            NodeInspectorView(
                node: node,
                namedMaterials: namedMaterials,
                onColorChange: onColorChange,
                cameraState: nil,
                onCameraChange: {},
                lightStates: nil,
                onLightChange: {}
            )
        } else {
            if isSceneGraphLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    ContentUnavailableView(
                        "Loading Materials",
                        systemImage: "paintpalette",
                        description: Text("Building scene graph details.")
                    )
                }
            } else if hasScene && sceneGraph == nil {
                ContentUnavailableView(
                    "Scene Graph Deferred",
                    systemImage: "paintpalette",
                    description: Text("Open this tab when you need material inspection.")
                )
            } else {
                ContentUnavailableView(
                    "No Material Selected",
                    systemImage: "paintpalette",
                    description: Text("Select a material or object to inspect its material.")
                )
            }
        }
    }

    // MARK: - Render Tab

    private var renderTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            InspectorSectionHeader(title: "Scene Defaults")
            sourceRow("Integrator", value: fileDefaults.integratorName ?? "Path", isOverride: false)
            sourceRow("Sampler", value: fileDefaults.samplerName ?? "Scene default", isOverride: false)
            if let maxDepth = fileDefaults.maxDepth {
                sourceRow("Max Depth", value: "\(maxDepth)", isOverride: false)
            }

            InspectorSectionHeader(title: "Sampling")
            sourceEditorRow("Pixel Samples", isOverride: samplesOverrideActive) {
                HStack(spacing: 4) {
                    TextField("", value: $samples, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 60)
                        .disabled(isActive)
                    Stepper("", value: $samples, in: 1...8192, step: 16)
                        .labelsHidden()
                        .disabled(isActive)
                }
            }
            if !samplesOverrideActive, let fileSamples = fileDefaults.samples {
                fileDefaultHint("Using \(fileSamples) samples from the scene file.")
            }

            sourceEditorRow("Max Depth", isOverride: maxDepthOverrideActive) {
                HStack(spacing: 4) {
                    TextField("", value: $maxDepth, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 44)
                        .disabled(isActive)
                    Stepper("", value: $maxDepth, in: 1...100)
                        .labelsHidden()
                        .disabled(isActive)
                }
            }
            Toggle("Override scene max depth", isOn: $maxDepthOverrideActive)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .disabled(isActive)

            InspectorSectionHeader(title: "Performance")
            PropertyRow("Denoise") {
                Toggle("", isOn: $denoiserEnabled)
                    .toggleStyle(.checkbox)
                    .disabled(isActive)
            }
        }
    }

    // MARK: - Camera Tab

    private var cameraTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let cam = cameraState {
                InspectorSectionHeader(title: "Camera")
                PropertyRow("FOV") {
                    Text(String(format: "%.1f\u{00B0}", cam.fov))
                        .foregroundStyle(RayLoomColors.textPrimary)
                }

                InspectorSectionHeader(title: "Position")
                PropertyRow("Eye X") {
                    Text(String(format: "%.2f", cam.eyeX))
                        .foregroundStyle(RayLoomColors.textPrimary)
                }
                PropertyRow("Eye Y") {
                    Text(String(format: "%.2f", cam.eyeY))
                        .foregroundStyle(RayLoomColors.textPrimary)
                }
                PropertyRow("Eye Z") {
                    Text(String(format: "%.2f", cam.eyeZ))
                        .foregroundStyle(RayLoomColors.textPrimary)
                }

                InspectorSectionHeader(title: "Display")
                PropertyRow("Exposure") {
                    HStack(spacing: 4) {
                        Slider(value: $exposure, in: 0.01...10.0)
                            .frame(width: 100)
                        TextField("", value: $exposure, format: .number.precision(.fractionLength(2)))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 50)
                    }
                }
                PropertyRow("ACES") {
                    Toggle("", isOn: $useACES)
                        .toggleStyle(.checkbox)
                }
            } else {
                ContentUnavailableView(
                    "No Camera",
                    systemImage: "camera",
                    description: Text("Load a scene to inspect camera settings.")
                )
            }
        }
    }

    // MARK: - Image Tab

    private var imageTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            InspectorSectionHeader(title: "Resolution")
            if let res = fileDefaults.resolution {
                sourceRow("File Size", value: "\(res.x) \u{00D7} \(res.y)", isOverride: false)
            }
            sourceEditorRow("Width", isOverride: resolutionOverrideActive) {
                TextField("", value: $width, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .disabled(isActive)
            }
            sourceEditorRow("Height", isOverride: resolutionOverrideActive) {
                TextField("", value: $height, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .disabled(isActive)
            }
            Toggle("Override scene resolution", isOn: $resolutionOverrideActive)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .disabled(isActive)

            InspectorSectionHeader(title: "Output")
            if let fileUsesACES = fileDefaults.displayUsesACES {
                sourceRow("File Tone Map", value: fileUsesACES ? "ACES Filmic" : "Linear Clamp", isOverride: useACES != fileUsesACES)
            }
            if let fileExposure = fileDefaults.displayExposure {
                sourceRow("File Exposure", value: String(format: "%.2f", fileExposure), isOverride: abs(exposure - fileExposure) > 0.0001)
            }
            PropertyRow("Tone Map") {
                Picker("", selection: $useACES) {
                    Text("Linear Clamp").tag(false)
                    Text("ACES Filmic").tag(true)
                }
                .pickerStyle(.menu)
                .frame(width: 120)
            }
            PropertyRow("Exposure") {
                HStack(spacing: 4) {
                    Slider(value: $exposure, in: 0.01...10.0)
                        .frame(width: 80)
                    Text(String(format: "%.2f", exposure))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(RayLoomColors.textPrimary)
                        .frame(width: 40)
                }
            }
        }
    }

    private func sourceRow(_ label: String, value: String, isOverride: Bool) -> some View {
        PropertyRow(label) {
            HStack(spacing: 6) {
                Text(value)
                    .foregroundStyle(isOverride ? RayLoomColors.appOverride : RayLoomColors.fileDefault)
                SourceBadge(isOverride: isOverride)
                Spacer(minLength: 0)
            }
        }
    }

    private func sourceEditorRow<Content: View>(_ label: String,
                                                isOverride: Bool,
                                                @ViewBuilder content: () -> Content) -> some View {
        PropertyRow(label) {
            HStack(spacing: 6) {
                content()
                SourceBadge(isOverride: isOverride)
                Spacer(minLength: 0)
            }
        }
    }

    private func fileDefaultHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(RayLoomColors.fileDefault)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 98)
    }
}
