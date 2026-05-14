import RayLoom_ArchitectKit
import SwiftUI

struct LightingPlanInspector: View {
    @Binding var lightingPlan: ArchitecturalLightingPlan
    @Binding var selectedFixtureID: UUID?

    private var selectedIndex: Int? {
        guard let selectedFixtureID else { return nil }
        return lightingPlan.fixtures.firstIndex { $0.id == selectedFixtureID }
    }

    var body: some View {
        Section("Lighting") {
            Picker("Fixture", selection: $selectedFixtureID) {
                ForEach(lightingPlan.fixtures) { fixture in
                    Text(fixture.name).tag(Optional(fixture.id))
                }
            }
            Picker("Isolate", selection: isolatedGroupBinding) {
                Text("None").tag(Optional<ArchitecturalLightingGroup>.none)
                ForEach(ArchitecturalLightingGroup.allCases) { group in
                    Text(group.rawValue).tag(Optional(group))
                }
            }
            LabeledContent("Active Output", value: String(format: "%.0f lm", lightingPlan.totalEffectiveLumens))
            HStack {
                Button {
                    selectedFixtureID = lightingPlan.addFixture(named: nextFixtureName())
                } label: {
                    Label("Add Fixture", systemImage: "plus")
                }
                Button {
                    if let selectedFixtureID {
                        self.selectedFixtureID = lightingPlan.removeFixture(id: selectedFixtureID)
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(lightingPlan.fixtures.count <= 1 || selectedFixtureID == nil)
            }

            if let selectedIndex {
                TextField("Name", text: $lightingPlan.fixtures[selectedIndex].name)
                Picker("Type", selection: $lightingPlan.fixtures[selectedIndex].type) {
                    ForEach(ArchitecturalLightType.allCases) { type in
                        Text(type.rawValue.capitalized).tag(type)
                    }
                }
                Picker("Group", selection: $lightingPlan.fixtures[selectedIndex].group) {
                    ForEach(ArchitecturalLightingGroup.allCases) { group in
                        Text(group.rawValue).tag(group)
                    }
                }
                Picker("Units", selection: $lightingPlan.fixtures[selectedIndex].intensityUnit) {
                    ForEach(ArchitecturalLightIntensityUnit.allCases) { unit in
                        Text(unit.rawValue.capitalized).tag(unit)
                    }
                }
                TextField("Intensity", value: $lightingPlan.fixtures[selectedIndex].intensityValue, format: .number.precision(.fractionLength(1)))
                Slider(value: $lightingPlan.fixtures[selectedIndex].dimming, in: 0...1) {
                    Text("Dimming")
                }
                LabeledContent("Dimming", value: String(format: "%.0f%%", lightingPlan.fixtures[selectedIndex].dimming * 100))
                TextField("Kelvin", value: $lightingPlan.fixtures[selectedIndex].kelvin, format: .number.precision(.fractionLength(0)))
                Toggle("Isolated", isOn: $lightingPlan.fixtures[selectedIndex].isolated)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Range")
                            .foregroundStyle(.secondary)
                        TextField("Meters", value: $lightingPlan.fixtures[selectedIndex].rangeMeters, format: .number.precision(.fractionLength(2)))
                        Text("m")
                            .foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Beam")
                            .foregroundStyle(.secondary)
                        TextField("Degrees", value: $lightingPlan.fixtures[selectedIndex].beamAngleDegrees, format: .number.precision(.fractionLength(1)))
                        Text("deg")
                            .foregroundStyle(.secondary)
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Position")
                            .foregroundStyle(.secondary)
                        TextField("X", value: vectorBinding(index: selectedIndex, keyPath: \.positionMeters, component: .x), format: .number.precision(.fractionLength(2)))
                        TextField("Y", value: vectorBinding(index: selectedIndex, keyPath: \.positionMeters, component: .y), format: .number.precision(.fractionLength(2)))
                        TextField("Z", value: vectorBinding(index: selectedIndex, keyPath: \.positionMeters, component: .z), format: .number.precision(.fractionLength(2)))
                    }
                    GridRow {
                        Text("Direction")
                            .foregroundStyle(.secondary)
                        TextField("X", value: vectorBinding(index: selectedIndex, keyPath: \.direction, component: .x), format: .number.precision(.fractionLength(2)))
                        TextField("Y", value: vectorBinding(index: selectedIndex, keyPath: \.direction, component: .y), format: .number.precision(.fractionLength(2)))
                        TextField("Z", value: vectorBinding(index: selectedIndex, keyPath: \.direction, component: .z), format: .number.precision(.fractionLength(2)))
                    }
                }
                HStack {
                    Button {
                        normalizeDirection(index: selectedIndex)
                    } label: {
                        Label("Normalize", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                    }
                    Button {
                        resetFixtureOptics(index: selectedIndex)
                    } label: {
                        Label("Defaults", systemImage: "arrow.counterclockwise")
                    }
                }

                if lightingPlan.fixtures[selectedIndex].type == .iesFixture {
                    TextField("IES Profile", text: iesDisplayNameBinding(index: selectedIndex))
                    TextField("Manufacturer", text: iesManufacturerBinding(index: selectedIndex))
                }
            }
        }
    }

    private var isolatedGroupBinding: Binding<ArchitecturalLightingGroup?> {
        Binding(
            get: { lightingPlan.isolatedGroup },
            set: { lightingPlan.isolatedGroup = $0 }
        )
    }

    private func nextFixtureName() -> String {
        "Lighting Fixture \(lightingPlan.fixtures.count + 1)"
    }

    private enum VectorComponent {
        case x
        case y
        case z
    }

    private func vectorBinding(index: Int,
                               keyPath: WritableKeyPath<ArchitecturalLightFixture, SIMD3<Double>>,
                               component: VectorComponent) -> Binding<Double> {
        Binding(
            get: {
                guard lightingPlan.fixtures.indices.contains(index) else { return 0 }
                let vector = lightingPlan.fixtures[index][keyPath: keyPath]
                switch component {
                case .x:
                    return vector.x
                case .y:
                    return vector.y
                case .z:
                    return vector.z
                }
            },
            set: { value in
                guard lightingPlan.fixtures.indices.contains(index) else { return }
                switch component {
                case .x:
                    lightingPlan.fixtures[index][keyPath: keyPath].x = value
                case .y:
                    lightingPlan.fixtures[index][keyPath: keyPath].y = value
                case .z:
                    lightingPlan.fixtures[index][keyPath: keyPath].z = value
                }
            }
        )
    }

    private func normalizeDirection(index: Int) {
        guard lightingPlan.fixtures.indices.contains(index) else { return }
        lightingPlan.fixtures[index].direction = lightingPlan.fixtures[index].normalizedDirection
    }

    private func resetFixtureOptics(index: Int) {
        guard lightingPlan.fixtures.indices.contains(index) else { return }
        let type = lightingPlan.fixtures[index].type
        lightingPlan.fixtures[index].rangeMeters = ArchitecturalLightFixture.defaultRange(for: type)
        lightingPlan.fixtures[index].beamAngleDegrees = ArchitecturalLightFixture.defaultBeamAngle(for: type)
        if lightingPlan.fixtures[index].positionMeters == SIMD3<Double>(0, 2.7, 0) {
            lightingPlan.fixtures[index].positionMeters = ArchitecturalLightFixture.defaultPosition(for: type)
        }
    }

    private func iesDisplayNameBinding(index: Int) -> Binding<String> {
        Binding(
            get: { lightingPlan.fixtures[index].iesProfile?.displayName ?? "" },
            set: {
                if lightingPlan.fixtures[index].iesProfile == nil {
                    lightingPlan.fixtures[index].iesProfile = IESProfileReference()
                }
                lightingPlan.fixtures[index].iesProfile?.displayName = $0
            }
        )
    }

    private func iesManufacturerBinding(index: Int) -> Binding<String> {
        Binding(
            get: { lightingPlan.fixtures[index].iesProfile?.manufacturer ?? "" },
            set: {
                if lightingPlan.fixtures[index].iesProfile == nil {
                    lightingPlan.fixtures[index].iesProfile = IESProfileReference()
                }
                lightingPlan.fixtures[index].iesProfile?.manufacturer = $0.isEmpty ? nil : $0
            }
        )
    }
}

