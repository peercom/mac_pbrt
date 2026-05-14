import RayLoom_ArchitectKit
import SwiftUI

struct AnalysisProbeInspector: View {
    @Binding var probeSet: AnalysisProbeSet
    @Binding var selectedProbeID: UUID?
    let readings: [AnalysisProbeReading]
    @State private var selectedGridID: UUID?

    private var selectedIndex: Int? {
        guard let selectedProbeID else { return nil }
        return probeSet.probes.firstIndex { $0.id == selectedProbeID }
    }

    private var selectedGridIndex: Int? {
        if let selectedGridID,
           let index = probeSet.sensorGrids.firstIndex(where: { $0.id == selectedGridID }) {
            return index
        }
        return probeSet.sensorGrids.indices.first
    }

    private var selectedReading: AnalysisProbeReading? {
        guard let selectedProbeID else { return nil }
        return readings.first { $0.probeID == selectedProbeID }
    }

    var body: some View {
        Section("Analysis") {
            Picker("Metric", selection: $probeSet.activeMetric) {
                ForEach(ArchitecturalAnalysisMetric.allCases) { metric in
                    Text(metric.rawValue).tag(metric)
                }
            }
            Picker("Probe", selection: $selectedProbeID) {
                ForEach(probeSet.probes) { probe in
                    Text(probe.name).tag(Optional(probe.id))
                }
            }
            HStack {
                Button {
                    selectedProbeID = probeSet.addProbe(named: nextProbeName())
                } label: {
                    Label("Add Probe", systemImage: "plus")
                }
                Button {
                    if let selectedProbeID {
                        self.selectedProbeID = probeSet.removeProbe(id: selectedProbeID)
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(probeSet.probes.count <= 1 || selectedProbeID == nil)
            }

            if let selectedIndex {
                TextField("Name", text: $probeSet.probes[selectedIndex].name)
                TextField("Target Lux", value: $probeSet.probes[selectedIndex].targetIlluminanceLux, format: .number.precision(.fractionLength(0)))
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Position")
                            .foregroundStyle(.secondary)
                        TextField("X", value: vectorBinding(index: selectedIndex, keyPath: \.positionMeters, component: .x), format: .number.precision(.fractionLength(2)))
                        TextField("Y", value: vectorBinding(index: selectedIndex, keyPath: \.positionMeters, component: .y), format: .number.precision(.fractionLength(2)))
                        TextField("Z", value: vectorBinding(index: selectedIndex, keyPath: \.positionMeters, component: .z), format: .number.precision(.fractionLength(2)))
                    }
                    GridRow {
                        Text("Normal")
                            .foregroundStyle(.secondary)
                        TextField("NX", value: vectorBinding(index: selectedIndex, keyPath: \.normal, component: .x), format: .number.precision(.fractionLength(2)))
                        TextField("NY", value: vectorBinding(index: selectedIndex, keyPath: \.normal, component: .y), format: .number.precision(.fractionLength(2)))
                        TextField("NZ", value: vectorBinding(index: selectedIndex, keyPath: \.normal, component: .z), format: .number.precision(.fractionLength(2)))
                    }
                }
            }

            if let selectedReading {
                LabeledContent("Illuminance", value: String(format: "%.0f lux", selectedReading.totalIlluminanceLux))
                LabeledContent("Direct", value: String(format: "%.0f lux", selectedReading.directIlluminanceLux))
                LabeledContent("Sky", value: String(format: "%.0f lux", selectedReading.skyIlluminanceLux))
                LabeledContent("Fixtures", value: String(format: "%.0f lux", selectedReading.fixtureIlluminanceLux))
                LabeledContent("Luminance", value: String(format: "%.0f cd/m2", selectedReading.estimatedLuminanceCandelaPerSquareMeter))
                LabeledContent("Daylight Factor", value: String(format: "%.1f%%", selectedReading.daylightFactorPercent))
                LabeledContent("Sunlight Hours", value: String(format: "%.1f h", min(12, max(0, selectedReading.targetRatio * 3))))
                LabeledContent("Target", value: String(format: "%.1fx", selectedReading.targetRatio))
            }
        }

        Section("Sensor Grid") {
            HStack {
                Button {
                    let gridID = probeSet.addSensorGrid(named: nextGridName())
                    selectedGridID = gridID
                    selectedProbeID = probeSet.probes.first { $0.tags.contains(gridID.uuidString) }?.id
                } label: {
                    Label("Add Grid", systemImage: "square.grid.3x3")
                }
                Button {
                    if let gridID = selectedGridID ?? probeSet.sensorGrids.first?.id {
                        selectedGridID = probeSet.removeSensorGrid(id: gridID)
                        selectedProbeID = probeSet.probes.first?.id
                    }
                } label: {
                    Label("Remove", systemImage: "minus")
                }
                .disabled(probeSet.sensorGrids.isEmpty)
            }

            if !probeSet.sensorGrids.isEmpty {
                Picker("Grid", selection: gridSelection) {
                    ForEach(probeSet.sensorGrids) { grid in
                        Text(grid.name).tag(Optional(grid.id))
                    }
                }
            }

            if let selectedGridIndex {
                TextField("Name", text: $probeSet.sensorGrids[selectedGridIndex].name)
                Stepper("Columns: \(probeSet.sensorGrids[selectedGridIndex].columns)", value: $probeSet.sensorGrids[selectedGridIndex].columns, in: 1...64)
                Stepper("Rows: \(probeSet.sensorGrids[selectedGridIndex].rows)", value: $probeSet.sensorGrids[selectedGridIndex].rows, in: 1...64)
                TextField("Spacing", value: $probeSet.sensorGrids[selectedGridIndex].spacingMeters, format: .number.precision(.fractionLength(2)))
                TextField("Target Lux", value: $probeSet.sensorGrids[selectedGridIndex].targetIlluminanceLux, format: .number.precision(.fractionLength(0)))
                LabeledContent("Probes", value: "\(probeSet.sensorGrids[selectedGridIndex].probeCount)")
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Origin")
                            .foregroundStyle(.secondary)
                        TextField("X", value: gridVectorBinding(index: selectedGridIndex, keyPath: \.originMeters, component: .x), format: .number.precision(.fractionLength(2)))
                        TextField("Y", value: gridVectorBinding(index: selectedGridIndex, keyPath: \.originMeters, component: .y), format: .number.precision(.fractionLength(2)))
                        TextField("Z", value: gridVectorBinding(index: selectedGridIndex, keyPath: \.originMeters, component: .z), format: .number.precision(.fractionLength(2)))
                    }
                }
                Button {
                    let gridID = probeSet.sensorGrids[selectedGridIndex].id
                    probeSet.regenerateSensorGridProbes(gridID: gridID)
                    selectedGridID = gridID
                    selectedProbeID = probeSet.probes.first { $0.tags.contains(gridID.uuidString) }?.id
                } label: {
                    Label("Regenerate Probes", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("Apply grid edits by regenerating its analysis probe points")
            } else {
                Text("Add a grid to create regular workplane probe points.")
                    .foregroundStyle(.secondary)
            }
        }

        if !readings.isEmpty {
            Section("Analysis Summary") {
                LabeledContent("Targets", value: "\(summary.passingProbeCount) / \(summary.probeCount)")
                LabeledContent("Average", value: String(format: "%.0f lux", summary.averageIlluminanceLux))
                LabeledContent("Min / Max", value: String(format: "%.0f / %.0f lux", summary.minimumIlluminanceLux, summary.maximumIlluminanceLux))
                LabeledContent("Fixture Share", value: String(format: "%.0f%%", summary.fixtureShare * 100))
            }
        }
    }

    private enum VectorComponent {
        case x
        case y
        case z
    }

    private func nextProbeName() -> String {
        "Analysis Probe \(probeSet.probes.count + 1)"
    }

    private func nextGridName() -> String {
        "Sensor Grid \(probeSet.sensorGrids.count + 1)"
    }

    private var summary: AnalysisProbeSummary {
        AnalysisProbeSummary(readings: readings)
    }

    private var gridSelection: Binding<UUID?> {
        Binding(
            get: { selectedGridID ?? probeSet.sensorGrids.first?.id },
            set: { newValue in
                selectedGridID = newValue
                if let gridID = newValue,
                   let probeID = probeSet.probes.first(where: { $0.tags.contains(gridID.uuidString) })?.id {
                    selectedProbeID = probeID
                }
            }
        )
    }

    private func vectorBinding(index: Int,
                               keyPath: WritableKeyPath<AnalysisProbe, SIMD3<Double>>,
                               component: VectorComponent) -> Binding<Double> {
        Binding(
            get: {
                guard probeSet.probes.indices.contains(index) else { return 0 }
                let vector = probeSet.probes[index][keyPath: keyPath]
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
                guard probeSet.probes.indices.contains(index) else { return }
                switch component {
                case .x:
                    probeSet.probes[index][keyPath: keyPath].x = value
                case .y:
                    probeSet.probes[index][keyPath: keyPath].y = value
                case .z:
                    probeSet.probes[index][keyPath: keyPath].z = value
                }
            }
        )
    }

    private func gridVectorBinding(index: Int,
                                   keyPath: WritableKeyPath<AnalysisSensorGrid, SIMD3<Double>>,
                                   component: VectorComponent) -> Binding<Double> {
        Binding(
            get: {
                guard probeSet.sensorGrids.indices.contains(index) else { return 0 }
                let vector = probeSet.sensorGrids[index][keyPath: keyPath]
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
                guard probeSet.sensorGrids.indices.contains(index) else { return }
                switch component {
                case .x:
                    probeSet.sensorGrids[index][keyPath: keyPath].x = value
                case .y:
                    probeSet.sensorGrids[index][keyPath: keyPath].y = value
                case .z:
                    probeSet.sensorGrids[index][keyPath: keyPath].z = value
                }
            }
        )
    }
}

