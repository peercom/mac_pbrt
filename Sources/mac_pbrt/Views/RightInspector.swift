import SwiftUI

enum InspectorTab: String, CaseIterable {
    case object = "Object"
    case material = "Material"
    case render = "Render"
    case camera = "Camera"
    case image = "Image"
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
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(selectedTab == tab ? RayLoomColors.accentBlue : RayLoomColors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                selectedTab == tab ? RayLoomColors.accentBlue.opacity(0.1) : Color.clear
                            )
                    }
                    .buttonStyle(.plain)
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
            InspectorSectionHeader(title: "Integrator")
            PropertyRow("Sampler") {
                Text("Halton")
                    .foregroundStyle(RayLoomColors.textPrimary)
            }

            InspectorSectionHeader(title: "Sampling")
            PropertyRow("Pixel Samples") {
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
            PropertyRow("Max Depth") {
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
            PropertyRow("Width") {
                TextField("", value: $width, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .disabled(isActive)
            }
            PropertyRow("Height") {
                TextField("", value: $height, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .disabled(isActive)
            }

            InspectorSectionHeader(title: "Output")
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
}
