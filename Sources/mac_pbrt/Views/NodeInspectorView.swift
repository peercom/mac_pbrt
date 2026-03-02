import SwiftUI

struct NodeInspectorView: View {
    let node: SceneGraphNode
    var namedMaterials: [String: Material]?
    var onColorChange: ((Material, String, Float, Float, Float) -> Void)?
    var cameraState: EditableCameraState?
    var onCameraChange: (() -> Void)?
    var lightStates: [EditableLightState]?
    var onLightChange: (() -> Void)?

    @State private var editedColors: [String: Color] = [:]

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.title)
                            .font(.headline)
                        if !node.subtitle.isEmpty {
                            Text(node.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: node.symbolName)
                        .foregroundStyle(.secondary)
                }
            }

            if node.id == "camera", let state = cameraState {
                cameraInspectorSection(state)
            }

            if node.id.hasPrefix("lights."),
               let states = lightStates,
               let state = states.first(where: { $0.id == node.id }) {
                lightInspectorSection(state)
            }

            if !node.properties.isEmpty {
                Section("Properties") {
                    ForEach(node.properties) { property in
                        propertyRow(property)
                    }
                }
            }

            if !node.children.isEmpty {
                Section("Children (\(node.children.count))") {
                    ForEach(node.children) { child in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(child.title)
                                    .font(.caption)
                                if !child.subtitle.isEmpty {
                                    Text(child.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: child.symbolName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Camera Inspector

    @ViewBuilder
    private func cameraInspectorSection(_ state: EditableCameraState) -> some View {
        Section("Position") {
            floatEditor(label: "Eye X", value: Binding(
                get: { state.eyeX }, set: { state.eyeX = $0; onCameraChange?() }
            ), range: -1000...1000)
            floatEditor(label: "Eye Y", value: Binding(
                get: { state.eyeY }, set: { state.eyeY = $0; onCameraChange?() }
            ), range: -1000...1000)
            floatEditor(label: "Eye Z", value: Binding(
                get: { state.eyeZ }, set: { state.eyeZ = $0; onCameraChange?() }
            ), range: -1000...1000)
        }

        Section("Look At") {
            floatEditor(label: "Target X", value: Binding(
                get: { state.lookAtX }, set: { state.lookAtX = $0; onCameraChange?() }
            ), range: -1000...1000)
            floatEditor(label: "Target Y", value: Binding(
                get: { state.lookAtY }, set: { state.lookAtY = $0; onCameraChange?() }
            ), range: -1000...1000)
            floatEditor(label: "Target Z", value: Binding(
                get: { state.lookAtZ }, set: { state.lookAtZ = $0; onCameraChange?() }
            ), range: -1000...1000)
        }

        if state.cameraType == .perspective {
            Section("Projection") {
                floatEditor(label: "FOV", value: Binding(
                    get: { state.fov }, set: { state.fov = $0; onCameraChange?() }
                ), range: 1...170)
                floatEditor(label: "Lens Radius", value: Binding(
                    get: { state.lensRadius }, set: { state.lensRadius = $0; onCameraChange?() }
                ), range: 0...1)
                floatEditor(label: "Focal Dist", value: Binding(
                    get: { state.focalDistance }, set: { state.focalDistance = $0; onCameraChange?() }
                ), range: 0.01...1000)
            }
        }
    }

    // MARK: - Light Inspector

    @ViewBuilder
    private func lightInspectorSection(_ state: EditableLightState) -> some View {
        if state.hasPosition {
            Section("Position") {
                floatEditor(label: "X", value: Binding(
                    get: { state.positionX }, set: { state.positionX = $0; onLightChange?() }
                ), range: -1000...1000)
                floatEditor(label: "Y", value: Binding(
                    get: { state.positionY }, set: { state.positionY = $0; onLightChange?() }
                ), range: -1000...1000)
                floatEditor(label: "Z", value: Binding(
                    get: { state.positionZ }, set: { state.positionZ = $0; onLightChange?() }
                ), range: -1000...1000)
            }
        }

        if state.hasDirection {
            Section("Direction") {
                floatEditor(label: "X", value: Binding(
                    get: { state.directionX }, set: { state.directionX = $0; onLightChange?() }
                ), range: -1...1)
                floatEditor(label: "Y", value: Binding(
                    get: { state.directionY }, set: { state.directionY = $0; onLightChange?() }
                ), range: -1...1)
                floatEditor(label: "Z", value: Binding(
                    get: { state.directionZ }, set: { state.directionZ = $0; onLightChange?() }
                ), range: -1...1)
            }
        }

        Section("Color / Intensity") {
            floatEditor(label: "R", value: Binding(
                get: { state.colorR }, set: { state.colorR = $0; onLightChange?() }
            ), range: 0...100)
            floatEditor(label: "G", value: Binding(
                get: { state.colorG }, set: { state.colorG = $0; onLightChange?() }
            ), range: 0...100)
            floatEditor(label: "B", value: Binding(
                get: { state.colorB }, set: { state.colorB = $0; onLightChange?() }
            ), range: 0...100)
        }

        if state.hasConeAngles {
            Section("Spot Cone") {
                floatEditor(label: "Total Width", value: Binding(
                    get: { state.totalWidthDeg }, set: { state.totalWidthDeg = $0; onLightChange?() }
                ), range: 0...180)
                floatEditor(label: "Falloff Start", value: Binding(
                    get: { state.falloffStartDeg }, set: { state.falloffStartDeg = $0; onLightChange?() }
                ), range: 0...180)
            }
        }

        if state.hasFov {
            Section("Projection") {
                floatEditor(label: "FOV", value: Binding(
                    get: { state.fov }, set: { state.fov = $0; onLightChange?() }
                ), range: 1...170)
            }
        }
    }

    @ViewBuilder
    private func floatEditor(label: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField(label, value: value, format: .number.precision(.fractionLength(3)))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .frame(width: 80)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    // MARK: - Property Row

    @ViewBuilder
    private func propertyRow(_ property: SceneGraphProperty) -> some View {
        HStack(alignment: .top) {
            Text(property.key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)

            Spacer(minLength: 4)

            if property.isEditable {
                ColorPicker(
                    "",
                    selection: colorBinding(for: property),
                    supportsOpacity: false
                )
                .labelsHidden()
                .frame(width: 24, height: 16)
            } else if let swatch = property.swatchColor {
                RoundedRectangle(cornerRadius: 2)
                    .fill(swatch)
                    .frame(width: 12, height: 12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5)
                    )
            }

            Text(property.value)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func colorBinding(for property: SceneGraphProperty) -> Binding<Color> {
        Binding<Color>(
            get: {
                editedColors[property.id] ?? property.swatchColor ?? .gray
            },
            set: { newColor in
                editedColors[property.id] = newColor

                guard let matName = property.materialName,
                      let propKey = property.materialPropertyKey,
                      let material = namedMaterials?[matName] else { return }

                let nsColor = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor(newColor)
                let r = Float(nsColor.redComponent)
                let g = Float(nsColor.greenComponent)
                let b = Float(nsColor.blueComponent)
                onColorChange?(material, propKey, r, g, b)
            }
        )
    }
}
