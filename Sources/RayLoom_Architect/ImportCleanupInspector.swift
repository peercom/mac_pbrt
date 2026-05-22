import RayLoom_ArchitectKit
import SwiftUI

struct ImportCleanupInspector: View {
    @Binding var policy: CADBIMImportCleanupPolicy
    @Binding var importedScene: ImportedArchitecturalScene?
    let importedScenes: [ImportedArchitecturalScene]
    let materialLibrary: ArchitecturalMaterialLibrary
    @Binding var materialAssignments: ArchitecturalMaterialAssignmentSet
    let reimportScene: () -> Void

    var body: some View {
        if let importedScene {
            Section("Last Import") {
                LabeledContent("Source", value: importedScene.sourceName)
                LabeledContent("Format", value: importedScene.summary.format.rawValue)
                LabeledContent("Status", value: importedScene.status.rawValue.capitalized)
                LabeledContent {
                    Text(importedScene.summary.geometryFidelity.rawValue)
                        .foregroundStyle(geometryFidelityColor(importedScene.summary.geometryFidelity))
                } label: {
                    Text("Geometry")
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(sourceStateDisplay(importedScene))
                            .foregroundStyle(sourceStateColor(importedScene))
                        Button("Reimport") {
                            reimportScene()
                        }
                        .controlSize(.small)
                        .disabled(!canReimport(importedScene))
                    }
                } label: {
                    Text("Source State")
                }
                if let metadata = importedScene.sourceMetadata {
                    LabeledContent("File", value: fileSizeDisplay(metadata.fileSizeBytes))
                    if let date = metadata.contentModificationDate {
                        LabeledContent("Modified", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                LabeledContent("Meshes", value: "\(importedScene.summary.meshCount)")
                LabeledContent("Triangles", value: "\(importedScene.summary.triangleCount)")
                LabeledContent("Materials", value: "\(importedScene.summary.materialCount)")
                LabeledContent("Lights", value: "\(importedScene.summary.lightCount)")
                if assignmentCoverage(for: importedScene).sourceCount > 0 {
                    LabeledContent("Coverage", value: assignmentCoverageLine(for: importedScene))
                    LabeledContent("Triangles Mapped", value: triangleCoverageLine(for: importedScene))
                }
                if assignmentIssueCount(for: importedScene) > 0 {
                    LabeledContent {
                        Text("\(assignmentIssueCount(for: importedScene)) needs review")
                            .foregroundStyle(.orange)
                    } label: {
                        Text("Assignment Issues")
                    }
                }
                if let bounds = importedScene.summary.bounds {
                    LabeledContent("Size", value: boundsDisplay(bounds))
                }
            }

            Section("Import Plan") {
                LabeledContent("Unit", value: importedScene.cleanupPlan.normalizedUnit.rawValue.capitalized)
                LabeledContent("Actions", value: "\(importedScene.cleanupPlan.actions.count)")
                LabeledContent("Material Merge", value: "\(importedScene.cleanupPlan.estimatedMaterialReduction)")
                LabeledContent("Instances", value: "\(importedScene.cleanupPlan.estimatedInstanceCount)")
                if !importedScene.warnings.isEmpty {
                    ForEach(importedScene.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if assignmentIssueCount(for: importedScene) > 0 {
                Section("Assignment Issues") {
                    ForEach(assignmentIssueLines(for: importedScene), id: \.self) { issue in
                        Text(issue)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Button {
                        materialAssignments.pruneInvalidAssignments(materialLibrary: materialLibrary,
                                                                    importedScene: importedScene)
                    } label: {
                        Label("Clear Invalid Assignments", systemImage: "trash")
                    }
                    .controlSize(.small)
                }
            }

            if !importedScene.summary.objectPreviews.isEmpty {
                ImportedObjectPreviewSection(objects: importedScene.summary.objectPreviews,
                                             materialLibrary: materialLibrary,
                                             materialAssignments: materialAssignments)
            }

            if !importedScene.summary.materialPreviews.isEmpty {
                ImportedMaterialPreviewSection(materials: importedScene.summary.materialPreviews,
                                               materialLibrary: materialLibrary,
                                               materialAssignments: materialAssignments)
            }

            if !importedScene.summary.lightPreviews.isEmpty {
                Section("Lights") {
                    ForEach(Array(importedScene.summary.lightPreviews.prefix(6))) { light in
                        HStack(spacing: 8) {
                            Image(systemName: lightIcon(light.type))
                                .foregroundStyle(color(light.color))
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(light.name)
                                    .lineLimit(1)
                                Text(lightLine(light))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            if !importedScene.summary.assetReferences.isEmpty {
                Section("Assets") {
                    ForEach(Array(importedScene.summary.assetReferences.prefix(8))) { asset in
                        HStack(spacing: 8) {
                            Image(systemName: assetIcon(asset.kind))
                                .foregroundStyle(assetColor(asset))
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(asset.path)
                                    .lineLimit(1)
                                Text(assetLine(asset))
                                    .font(.caption)
                                    .foregroundStyle(assetColor(asset))
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        } else {
            Section("Last Import") {
                Text("No CAD/BIM scene imported yet.")
                    .foregroundStyle(.secondary)
            }
        }

        if !importedScenes.isEmpty {
            Section("Recent Imports") {
                ForEach(Array(importedScenes.prefix(8))) { scene in
                    Button {
                        importedScene = scene
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(scene.sourceName)
                                    .lineLimit(1)
                                Text(importSummaryLine(scene.summary))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let metadata = scene.sourceMetadata {
                                    Text(fileSizeDisplay(metadata.fileSizeBytes))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            Text(sourceStateDisplay(scene))
                                .font(.caption)
                                .foregroundStyle(sourceStateColor(scene))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        Section("Imports") {
            Picker("Units", selection: $policy.preferredUnit) {
                ForEach(ArchitecturalUnit.allCases) { unit in
                    Text(unit.rawValue.capitalized).tag(unit)
                }
            }
            Slider(value: $policy.mergeMaterialNameSimilarity, in: 0.5...1) {
                Text("Material Merge")
            }
            LabeledContent("Material Merge", value: String(format: "%.0f%%", policy.mergeMaterialNameSimilarity * 100))
            TextField("Instance Tolerance", value: $policy.instanceGeometryToleranceMeters, format: .number.precision(.fractionLength(4)))
        }

        Section("Cleanup") {
            ForEach(ImportCleanupAction.allCases) { action in
                Toggle(action.rawValue, isOn: binding(for: action))
            }
        }
    }

    private func binding(for action: ImportCleanupAction) -> Binding<Bool> {
        Binding(
            get: { policy.contains(action) },
            set: { policy.set(action, enabled: $0) }
        )
    }

    private func boundsDisplay(_ bounds: CADBIMImportBounds) -> String {
        String(format: "%.2f x %.2f x %.2f", bounds.width, bounds.height, bounds.depth)
    }

    private func importSummaryLine(_ summary: CADBIMImportSummary) -> String {
        "\(summary.format.rawValue) | \(summary.meshCount) meshes | \(summary.triangleCount) triangles"
    }

    private func objectPreviewRows(_ scene: ImportedArchitecturalScene) -> [CADBIMImportedObject] {
        scene.summary.objectPreviews.prefix(12).map { $0 }
    }

    private func materialPreviewRows(_ scene: ImportedArchitecturalScene) -> [CADBIMImportedMaterial] {
        scene.summary.materialPreviews.prefix(6).map { $0 }
    }

    private func assignmentCoverage(for scene: ImportedArchitecturalScene) -> MaterialAssignmentCoverageSummary {
        MaterialScheduleReportGenerator().coverageSummary(importedScene: scene,
                                                          materialLibrary: materialLibrary,
                                                          materialAssignments: materialAssignments)
    }

    private func assignmentCoverageLine(for scene: ImportedArchitecturalScene) -> String {
        let coverage = assignmentCoverage(for: scene)
        return "\(coverage.mappedSourceCount)/\(coverage.sourceCount) sources (\(formatPercent(coverage.coverageFraction)))"
    }

    private func triangleCoverageLine(for scene: ImportedArchitecturalScene) -> String {
        let coverage = assignmentCoverage(for: scene)
        guard coverage.triangleSourceCount > 0 else {
            return "No object triangles"
        }
        return "\(coverage.mappedTriangleSourceCount)/\(coverage.triangleSourceCount) (\(formatPercent(coverage.triangleCoverageFraction)))"
    }

    private func formatPercent(_ fraction: Double) -> String {
        String(format: "%.0f%%", fraction * 100)
    }

    private func assignmentIssueCount(for scene: ImportedArchitecturalScene) -> Int {
        materialAssignments.validationIssues(materialLibrary: materialLibrary,
                                             importedScene: scene).count
    }

    private func assignmentIssueLines(for scene: ImportedArchitecturalScene) -> [String] {
        materialAssignments.validationIssues(materialLibrary: materialLibrary,
                                             importedScene: scene)
            .prefix(6)
            .map { issue in
                let targetName = materialLibrary.materials.first { $0.id == issue.assignment.materialID }?.name ?? "missing material"
                switch issue.issue {
                case .missingMaterial:
                    return "\(issue.assignment.sourceName) targets \(targetName)"
                case .missingSource:
                    return "\(issue.assignment.sourceName) is not in this import"
                }
            }
    }

    private func materialAssignmentLine(_ material: CADBIMImportedMaterial) -> String? {
        guard let materialID = materialAssignments.materialID(forImportedMaterialName: material.name),
              let target = materialLibrary.materials.first(where: { $0.id == materialID }) else {
            return nil
        }
        return "Assigned to \(target.name)"
    }

    private func objectAssignmentLine(_ object: CADBIMImportedObject) -> String? {
        guard let materialID = materialAssignments.materialID(forImportedObjectName: object.name),
              let target = materialLibrary.materials.first(where: { $0.id == materialID }) else {
            return nil
        }
        return "Assigned to \(target.name)"
    }

    private func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func fileSizeDisplay(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func color(_ color: CADBIMLinearColor) -> Color {
        Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }

    private func materialLine(_ material: CADBIMImportedMaterial) -> String {
        var parts: [String] = []
        if let roughness = material.roughness {
            parts.append(String(format: "R %.2f", roughness))
        }
        if let metallic = material.metallic {
            parts.append(String(format: "M %.2f", metallic))
        }
        if let opacity = material.opacity, opacity < 1 {
            parts.append(String(format: "A %.2f", opacity))
        }
        if !material.textureReferences.isEmpty {
            parts.append("\(material.textureReferences.count) tex")
        }
        return parts.isEmpty ? "Basic material" : parts.joined(separator: " | ")
    }

    private func objectIcon(_ object: CADBIMImportedObject) -> String {
        switch object.kind {
        case .object:
            return "cube"
        case .group:
            return "square.stack.3d.up"
        case .node:
            return "circle.grid.cross"
        case .mesh:
            return "shippingbox"
        case .light:
            return "lightbulb"
        }
    }

    private func objectLine(_ object: CADBIMImportedObject) -> String {
        var parts = [object.kind.rawValue.capitalized]
        if object.triangleCount > 0 {
            parts.append("\(object.triangleCount) tris")
        }
        if let materialName = object.materialName {
            parts.append(materialName)
        }
        if !object.visible {
            parts.append("Hidden")
        }
        return parts.joined(separator: " | ")
    }

    private func lightIcon(_ type: CADBIMImportedLightType) -> String {
        switch type {
        case .point:
            return "lightbulb"
        case .spot:
            return "flashlight.on.fill"
        case .directional:
            return "sun.max"
        case .unknown:
            return "questionmark.circle"
        }
    }

    private func lightLine(_ light: CADBIMImportedLight) -> String {
        var parts = [light.type.rawValue.capitalized]
        if let intensity = light.intensity {
            parts.append(String(format: "%.0f cd/lx", intensity))
        }
        if let range = light.range {
            parts.append(String(format: "%.1fm", range))
        }
        if let outer = light.outerConeAngle {
            parts.append(String(format: "%.0f deg cone", outer * 180 / .pi))
        }
        return parts.joined(separator: " | ")
    }

    private func assetIcon(_ kind: CADBIMImportAssetKind) -> String {
        switch kind {
        case .texture, .image:
            return "photo"
        case .buffer:
            return "cube"
        case .materialLibrary:
            return "doc.text"
        case .embedded:
            return "shippingbox"
        case .unknown:
            return "questionmark.circle"
        }
    }

    private func assetColor(_ asset: CADBIMImportAssetReference) -> Color {
        switch asset.exists {
        case .some(true):
            return .secondary
        case .some(false):
            return .orange
        case .none:
            return .secondary
        }
    }

    private func assetLine(_ asset: CADBIMImportAssetReference) -> String {
        let state: String
        switch asset.exists {
        case .some(true):
            state = "Found"
        case .some(false):
            state = "Missing"
        case .none:
            state = "Unchecked"
        }
        return "\(asset.kind.rawValue.capitalized) | \(state)"
    }

    private func sourceStateDisplay(_ scene: ImportedArchitecturalScene) -> String {
        switch ArchitecturalSceneImportService().sourceState(for: scene) {
        case .current:
            return "Current"
        case .modified:
            return "Modified"
        case .missing:
            return "Missing"
        case .unknown:
            return "Unknown"
        }
    }

    private func sourceStateColor(_ scene: ImportedArchitecturalScene) -> Color {
        switch ArchitecturalSceneImportService().sourceState(for: scene) {
        case .current:
            return .secondary
        case .modified:
            return .orange
        case .missing:
            return .red
        case .unknown:
            return .secondary
        }
    }

    private func geometryFidelityColor(_ fidelity: CADBIMImportGeometryFidelity) -> Color {
        switch fidelity {
        case .exactPreview:
            return Color(red: 0.28, green: 0.62, blue: 0.42)
        case .partialPreview:
            return Color(red: 0.78, green: 0.56, blue: 0.20)
        case .proxyPreview:
            return Color(red: 0.86, green: 0.58, blue: 0.22)
        case .metadataOnly:
            return .secondary
        }
    }

    private func canReimport(_ scene: ImportedArchitecturalScene) -> Bool {
        switch ArchitecturalSceneImportService().sourceState(for: scene) {
        case .current, .modified:
            return true
        case .missing, .unknown:
            return false
        }
    }
}

struct ImportedObjectPreviewSection: View {
    let objects: [CADBIMImportedObject]
    let materialLibrary: ArchitecturalMaterialLibrary
    let materialAssignments: ArchitecturalMaterialAssignmentSet

    var body: some View {
        Section("Objects") {
            ForEach<[CADBIMImportedObject], String, ImportedObjectPreviewRow>(
                objects.prefix(12).map { $0 },
                id: \.id
            ) { object in
                ImportedObjectPreviewRow(object: object,
                                         assignmentLine: objectAssignmentLine(object))
            }
        }
    }

    private func objectAssignmentLine(_ object: CADBIMImportedObject) -> String? {
        guard let materialID = materialAssignments.materialID(forImportedObjectName: object.name),
              let target = materialLibrary.materials.first(where: { $0.id == materialID }) else {
            return nil
        }
        return "Assigned to \(target.name)"
    }

}

struct ImportedObjectPreviewRow: View {
    let object: CADBIMImportedObject
    let assignmentLine: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: objectIcon(object))
                .foregroundStyle(object.visible ? Color.secondary : Color.orange)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(object.name)
                    .lineLimit(1)
                Text(objectLine(object))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let assignmentLine {
                    Text(assignmentLine)
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
            }
        }
    }

    private func objectIcon(_ object: CADBIMImportedObject) -> String {
        switch object.kind {
        case .object:
            return "cube"
        case .group:
            return "square.stack.3d.up"
        case .node:
            return "circle.grid.cross"
        case .mesh:
            return "shippingbox"
        case .light:
            return "lightbulb"
        }
    }

    private func objectLine(_ object: CADBIMImportedObject) -> String {
        var parts = [object.kind.rawValue.capitalized]
        if object.triangleCount > 0 {
            parts.append("\(object.triangleCount) tris")
        }
        if let materialName = object.materialName {
            parts.append(materialName)
        }
        if !object.visible {
            parts.append("Hidden")
        }
        return parts.joined(separator: " | ")
    }
}

struct ImportedMaterialPreviewSection: View {
    let materials: [CADBIMImportedMaterial]
    let materialLibrary: ArchitecturalMaterialLibrary
    let materialAssignments: ArchitecturalMaterialAssignmentSet

    var body: some View {
        Section("Materials") {
            ForEach<[CADBIMImportedMaterial], String, ImportedMaterialPreviewRow>(
                materials.prefix(6).map { $0 },
                id: \.id
            ) { material in
                ImportedMaterialPreviewRow(material: material,
                                           assignmentLine: materialAssignmentLine(material))
            }
        }
    }

    private func materialAssignmentLine(_ material: CADBIMImportedMaterial) -> String? {
        guard let materialID = materialAssignments.materialID(forImportedMaterialName: material.name),
              let target = materialLibrary.materials.first(where: { $0.id == materialID }) else {
            return nil
        }
        return "Assigned to \(target.name)"
    }

}

struct ImportedMaterialPreviewRow: View {
    let material: CADBIMImportedMaterial
    let assignmentLine: String?

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color(material.baseColor))
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(material.name)
                    .lineLimit(1)
                Text(materialLine(material))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let assignmentLine {
                    Text(assignmentLine)
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
            }
        }
    }

    private func color(_ color: CADBIMLinearColor) -> Color {
        Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }

    private func materialLine(_ material: CADBIMImportedMaterial) -> String {
        var parts: [String] = []
        if let roughness = material.roughness {
            parts.append(String(format: "R %.2f", roughness))
        }
        if let metallic = material.metallic {
            parts.append(String(format: "M %.2f", metallic))
        }
        if let opacity = material.opacity, opacity < 1 {
            parts.append(String(format: "A %.2f", opacity))
        }
        if !material.textureReferences.isEmpty {
            parts.append("\(material.textureReferences.count) tex")
        }
        return parts.isEmpty ? "Basic material" : parts.joined(separator: " | ")
    }
}
