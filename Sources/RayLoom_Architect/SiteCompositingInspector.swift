import RayLoom_ArchitectKit
import SwiftUI

struct SiteCompositingInspector: View {
    @Binding var siteCompositing: SiteCompositingContext

    private var selectedBackgroundID: Binding<UUID?> {
        Binding(
            get: { siteCompositing.selectedBackgroundID },
            set: { siteCompositing.selectedBackgroundID = $0 }
        )
    }

    private var selectedIndex: Int? {
        guard let selectedBackgroundID = siteCompositing.selectedBackgroundID else { return nil }
        return siteCompositing.backgrounds.firstIndex { $0.id == selectedBackgroundID }
    }

    var body: some View {
        Section("Site") {
            Picker("Background", selection: selectedBackgroundID) {
                ForEach(siteCompositing.backgrounds) { background in
                    Text(background.name).tag(Optional(background.id))
                }
            }
            HStack {
                Button {
                    siteCompositing.addBackground(named: nextBackgroundName())
                } label: {
                    Label("Add Background", systemImage: "plus")
                }
                Button {
                    if let selectedBackgroundID = siteCompositing.selectedBackgroundID {
                        _ = siteCompositing.removeBackground(id: selectedBackgroundID)
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(siteCompositing.backgrounds.count <= 1 || siteCompositing.selectedBackgroundID == nil)
            }

            if let selectedIndex {
                TextField("Name", text: $siteCompositing.backgrounds[selectedIndex].name)
                Picker("Type", selection: $siteCompositing.backgrounds[selectedIndex].kind) {
                    ForEach(SiteBackgroundKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                Picker("Projection", selection: $siteCompositing.backgrounds[selectedIndex].projection) {
                    ForEach(SiteBackgroundProjection.allCases) { projection in
                        Text(projection.rawValue).tag(projection)
                    }
                }
                TextField("Exposure", value: $siteCompositing.backgrounds[selectedIndex].exposureEV, format: .number.precision(.fractionLength(2)))
                TextField("Rotation", value: $siteCompositing.backgrounds[selectedIndex].rotationDegrees, format: .number.precision(.fractionLength(1)))
                Slider(value: $siteCompositing.backgrounds[selectedIndex].opacity, in: 0...1) {
                    Text("Opacity")
                }
                LabeledContent("Opacity", value: String(format: "%.0f%%", siteCompositing.backgrounds[selectedIndex].opacity * 100))
            }
        }

        Section("Camera Match") {
            Toggle("Enabled", isOn: $siteCompositing.cameraMatch.enabled)
            TextField("Focal Length", value: $siteCompositing.cameraMatch.estimatedFocalLengthMillimeters, format: .number.precision(.fractionLength(1)))
            Slider(value: $siteCompositing.cameraMatch.horizonOffset, in: -1...1) {
                Text("Horizon")
            }
            LabeledContent("Horizon", value: String(format: "%.2f", siteCompositing.cameraMatch.horizonOffset))
            Slider(value: $siteCompositing.cameraMatch.verticalCorrection, in: 0...1) {
                Text("Verticals")
            }
            LabeledContent("Verticals", value: String(format: "%.0f%%", siteCompositing.cameraMatch.verticalCorrection * 100))
        }

        Section("Shadow Catcher") {
            Toggle("Enabled", isOn: $siteCompositing.shadowCatcher.enabled)
            TextField("Plane Height", value: $siteCompositing.shadowCatcher.planeHeightMeters, format: .number.precision(.fractionLength(2)))
            Slider(value: $siteCompositing.shadowCatcher.opacity, in: 0...1) {
                Text("Opacity")
            }
            LabeledContent("Opacity", value: String(format: "%.0f%%", siteCompositing.shadowCatcher.opacity * 100))
        }
    }

    private func nextBackgroundName() -> String {
        "Site Background \(siteCompositing.backgrounds.count + 1)"
    }
}

