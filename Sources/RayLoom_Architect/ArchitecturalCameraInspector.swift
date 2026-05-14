import RayLoom_ArchitectKit
import SwiftUI

struct ArchitecturalCameraInspector: View {
    @Binding var project: ArchitecturalProject
    @Binding var selectedCameraID: UUID?
    private let factory = ArchitecturalCameraFactory()

    private var selectedIndex: Int? {
        guard let selectedCameraID else { return nil }
        return project.cameras.firstIndex { $0.id == selectedCameraID }
    }

    var body: some View {
        Section("Camera") {
            Picker("Camera", selection: $selectedCameraID) {
                ForEach(project.cameras) { camera in
                    Text(camera.name).tag(Optional(camera.id))
                }
            }
            HStack {
                Button {
                    selectedCameraID = project.addCamera(named: nextCameraName())
                } label: {
                    Label("Add Camera", systemImage: "plus")
                }
                Button {
                    if let selectedCameraID {
                        self.selectedCameraID = project.removeCamera(id: selectedCameraID)
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(project.cameras.count <= 1 || selectedCameraID == nil)
            }

            if let selectedIndex {
                TextField("Name", text: $project.cameras[selectedIndex].name)
                Picker("Projection", selection: $project.cameras[selectedIndex].projection) {
                    ForEach(ArchitecturalCameraDescriptor.Projection.allCases, id: \.self) { projection in
                        Text(projection.displayName).tag(projection)
                    }
                }
                TextField("Focal Length", value: $project.cameras[selectedIndex].focalLengthMillimeters, format: .number.precision(.fractionLength(1)))
                Slider(value: $project.cameras[selectedIndex].verticalShift, in: -1...1) {
                    Text("Vertical Shift")
                }
                LabeledContent("Vertical Shift", value: String(format: "%.2f", project.cameras[selectedIndex].verticalShift))
                Slider(value: $project.cameras[selectedIndex].horizontalShift, in: -1...1) {
                    Text("Horizontal Shift")
                }
                LabeledContent("Horizontal Shift", value: String(format: "%.2f", project.cameras[selectedIndex].horizontalShift))
                let settings = project.cameras[selectedIndex].bridgeSettings
                LabeledContent("Vertical Correction", value: settings.verticalCorrectionEnabled ? "On" : "Off")
                LabeledContent("Viewport Mode", value: settings.orthographicLike ? "Parallel" : "Perspective")
            }
        }

        Section("Presets") {
            ForEach(ArchitecturalCameraPreset.allCases) { preset in
                Button(preset.rawValue) {
                    let camera = factory.camera(for: preset)
                    project.cameras.append(camera)
                    selectedCameraID = camera.id
                }
            }
        }
    }

    private func nextCameraName() -> String {
        "Architectural Camera \(project.cameras.count + 1)"
    }
}

