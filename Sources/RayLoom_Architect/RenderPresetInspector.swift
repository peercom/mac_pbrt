import RayLoom_ArchitectKit
import SwiftUI

struct RenderPresetInspector: View {
    @Binding var project: ArchitecturalProject
    @Binding var selectedPresetID: UUID?

    private var selectedIndex: Int? {
        guard let selectedPresetID else { return nil }
        return project.renderPresets.firstIndex { $0.id == selectedPresetID }
    }

    var body: some View {
        Section("Render Preset") {
            Picker("Preset", selection: $selectedPresetID) {
                ForEach(project.renderPresets) { preset in
                    Text(preset.name).tag(Optional(preset.id))
                }
            }
            HStack {
                Button {
                    selectedPresetID = project.addRenderPreset(named: nextPresetName())
                } label: {
                    Label("Add Preset", systemImage: "plus")
                }
                Button {
                    if let selectedPresetID {
                        self.selectedPresetID = project.removeRenderPreset(id: selectedPresetID)
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(project.renderPresets.count <= 1 || selectedPresetID == nil)
            }

            if let selectedIndex {
                TextField("Name", text: $project.renderPresets[selectedIndex].name)
                Picker("Quality", selection: $project.renderPresets[selectedIndex].quality) {
                    ForEach(ArchitecturalRenderPreset.Quality.allCases, id: \.self) { quality in
                        Text(quality.rawValue.capitalized).tag(quality)
                    }
                }
                Picker("Mode", selection: $project.renderPresets[selectedIndex].analysisMode) {
                    ForEach(ArchitecturalAnalysisMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                TextField("Samples", value: $project.renderPresets[selectedIndex].samplesPerPixel, format: .number)
                TextField("Depth", value: $project.renderPresets[selectedIndex].maxDepth, format: .number)
                Toggle("Denoising", isOn: $project.renderPresets[selectedIndex].denoisingEnabled)
                Toggle("Caustics", isOn: $project.renderPresets[selectedIndex].causticsEnabled)
            }
        }

        if let selectedIndex {
            Section("Output") {
                Picker("Format", selection: $project.renderPresets[selectedIndex].outputFormat) {
                    ForEach(ArchitecturalRenderPreset.OutputFormat.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                Picker("Tone Mapping", selection: $project.renderPresets[selectedIndex].toneMapping) {
                    ForEach(ArchitecturalRenderPreset.ToneMapping.allCases) { mapping in
                        Text(mapping.rawValue).tag(mapping)
                    }
                }
                TextField("Exposure", value: $project.renderPresets[selectedIndex].exposureEV, format: .number.precision(.fractionLength(2)))
                Slider(value: $project.renderPresets[selectedIndex].glassQuality, in: 0...1) {
                    Text("Glass Quality")
                }
                LabeledContent("Glass Quality", value: String(format: "%.0f%%", project.renderPresets[selectedIndex].glassQuality * 100))
                Toggle("Transparent", isOn: $project.renderPresets[selectedIndex].transparentBackground)
            }
        }
    }

    private func nextPresetName() -> String {
        "Render Preset \(project.renderPresets.count + 1)"
    }
}

