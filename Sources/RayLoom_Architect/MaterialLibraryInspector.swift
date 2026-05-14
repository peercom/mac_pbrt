import RayLoom_ArchitectKit
import SwiftUI

struct MaterialLibraryInspector: View {
    @Binding var materialLibrary: ArchitecturalMaterialLibrary
    @Binding var materialAssignments: ArchitecturalMaterialAssignmentSet
    @Binding var selectedMaterialID: UUID?
    @Binding var importedScene: ImportedArchitecturalScene?

    private var selectedIndex: Int? {
        guard let selectedMaterialID else { return nil }
        return materialLibrary.materials.firstIndex { $0.id == selectedMaterialID }
    }

    private var importedMaterialNames: [String] {
        guard let importedScene else { return [] }
        return importedScene.summary.materialPreviews.map(\.name).uniquedSorted()
    }

    private var importedObjectNames: [String] {
        guard let importedScene else { return [] }
        return importedScene.summary.objectPreviews
            .filter { $0.triangleCount > 0 }
            .map(\.name)
            .uniquedSorted()
    }

    var body: some View {
        Section("Materials") {
            Picker("Material", selection: $selectedMaterialID) {
                ForEach(materialLibrary.materials) { material in
                    Text(material.name).tag(Optional(material.id))
                }
            }
            HStack {
                Button {
                    selectedMaterialID = materialLibrary.addMaterial(named: nextMaterialName())
                } label: {
                    Label("Add Material", systemImage: "plus")
                }
                Button {
                    if let selectedMaterialID {
                        self.selectedMaterialID = materialLibrary.removeMaterial(id: selectedMaterialID)
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(materialLibrary.materials.count <= 1 || selectedMaterialID == nil)
            }

            if let selectedIndex {
                let material = materialLibrary.materials[selectedIndex]
                Picker("Category", selection: $materialLibrary.materials[selectedIndex].category) {
                    ForEach(ArchitecturalMaterialCategory.allCases) { category in
                        Text(category.rawValue.capitalized).tag(category)
                    }
                }
                TextField("Name", text: $materialLibrary.materials[selectedIndex].name)
                TextField("Manufacturer", text: manufacturerBinding(index: selectedIndex))
                TextField("Width", value: $materialLibrary.materials[selectedIndex].realWorldWidthMeters, format: .number.precision(.fractionLength(3)))
                TextField("Height", value: $materialLibrary.materials[selectedIndex].realWorldHeightMeters, format: .number.precision(.fractionLength(3)))
                TextField("Rotation", value: $materialLibrary.materials[selectedIndex].textureRotationDegrees, format: .number.precision(.fractionLength(1)))
                Toggle("Favorite", isOn: $materialLibrary.materials[selectedIndex].favorite)
                Toggle("Recently Used", isOn: $materialLibrary.materials[selectedIndex].recentlyUsed)

                if material.category == .glass {
                    GlassMaterialControls(material: $materialLibrary.materials[selectedIndex])
                }
            }
        }
        Section("Assignments") {
            if importedScene == nil {
                LabeledContent("Imported Scene", value: "None")
            } else {
                DisclosureGroup("Imported Materials") {
                    if importedMaterialNames.isEmpty {
                        LabeledContent("Materials", value: "None")
                    } else {
                        ForEach(importedMaterialNames, id: \.self) { sourceName in
                            Picker(sourceName, selection: importedMaterialBinding(sourceName)) {
                                Text("Unassigned").tag(Optional<UUID>.none)
                                ForEach(materialLibrary.materials) { material in
                                    Text(material.name).tag(Optional(material.id))
                                }
                            }
                        }
                    }
                }
                DisclosureGroup("Imported Objects") {
                    if importedObjectNames.isEmpty {
                        LabeledContent("Objects", value: "None")
                    } else {
                        ForEach(importedObjectNames, id: \.self) { sourceName in
                            Picker(sourceName, selection: importedObjectBinding(sourceName)) {
                                Text("Unassigned").tag(Optional<UUID>.none)
                                ForEach(materialLibrary.materials) { material in
                                    Text(material.name).tag(Optional(material.id))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func manufacturerBinding(index: Int) -> Binding<String> {
        Binding(
            get: { materialLibrary.materials[index].manufacturerTag ?? "" },
            set: { materialLibrary.materials[index].manufacturerTag = $0.isEmpty ? nil : $0 }
        )
    }

    private func nextMaterialName() -> String {
        "Architectural Material \(materialLibrary.materials.count + 1)"
    }

    private func importedMaterialBinding(_ sourceName: String) -> Binding<UUID?> {
        Binding(
            get: { materialAssignments.materialID(forImportedMaterialName: sourceName) },
            set: { materialID in
                if let materialID {
                    materialAssignments.assignImportedMaterial(named: sourceName, to: materialID)
                } else {
                    materialAssignments.clearImportedMaterial(named: sourceName)
                }
            }
        )
    }

    private func importedObjectBinding(_ sourceName: String) -> Binding<UUID?> {
        Binding(
            get: { materialAssignments.materialID(forImportedObjectName: sourceName) },
            set: { materialID in
                if let materialID {
                    materialAssignments.assignImportedObject(named: sourceName, to: materialID)
                } else {
                    materialAssignments.clearImportedObject(named: sourceName)
                }
            }
        )
    }
}

private extension Array where Element == String {
    func uniquedSorted() -> [String] {
        Array(Set(self.filter { !$0.isEmpty })).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }
}

struct GlassMaterialControls: View {
    @Binding var material: ArchitecturalMaterialDescriptor

    private var glassPreset: Binding<ArchitecturalGlassPreset> {
        Binding(
            get: { material.glass?.preset ?? .lowIron },
            set: { material.glass = ArchitecturalGlassProperties.preset($0) }
        )
    }

    var body: some View {
        Picker("Glass", selection: glassPreset) {
            ForEach(ArchitecturalGlassPreset.allCases.filter { $0 != .none }) { preset in
                Text(preset.rawValue.capitalized).tag(preset)
            }
        }
        if let glass = material.glass {
            LabeledContent("IOR", value: String(format: "%.2f", glass.ior))
            LabeledContent("Transmission", value: String(format: "%.2f", glass.transmission))
            LabeledContent("Roughness", value: String(format: "%.2f", glass.roughness))
            LabeledContent("Thickness", value: String(format: "%.3f m", glass.thicknessMeters))
        }
    }
}

