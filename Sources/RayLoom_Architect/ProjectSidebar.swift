import RayLoom_ArchitectKit
import SwiftUI

struct ProjectSidebar: View {
    let project: ArchitecturalProject
    let importedScene: ImportedArchitecturalScene?
    @Binding var workspaceMode: ArchitecturalWorkspaceMode

    var body: some View {
        List(selection: workspaceSelection) {
            Section("Project") {
                Label(project.name, systemImage: "building.2")
                Label(project.location.timeZoneIdentifier, systemImage: "location")
                Label(project.units.rawValue.capitalized, systemImage: "ruler")
            }
            Section("Workspace") {
                ForEach(ArchitecturalWorkspaceMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: icon(for: mode))
                        .tag(mode)
                }
            }
            Section("Cameras") {
                ForEach(project.cameras) { camera in
                    Label(camera.name, systemImage: "camera")
                }
            }
            if let importedScene {
                Section("Imported Scene") {
                    Label(importedScene.sourceName, systemImage: "cube")
                    ForEach(importedScene.summary.objectPreviews.prefix(10), id: \.id) { object in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(object.name)
                                    .lineLimit(1)
                                Text(objectLine(object))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: objectIcon(object))
                                .foregroundStyle(object.visible ? Color.secondary : Color.orange)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var workspaceSelection: Binding<ArchitecturalWorkspaceMode?> {
        Binding(
            get: { workspaceMode },
            set: { newValue in
                if let newValue {
                    workspaceMode = newValue
                }
            }
        )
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

    private func icon(for mode: ArchitecturalWorkspaceMode) -> String {
        switch mode {
        case .modelingReview:
            return "cube"
        case .materialAssignment:
            return "swatchpalette"
        case .daylightStudy:
            return "sun.max"
        case .lightingAnalysis:
            return "lightbulb"
        case .presentationRendering:
            return "photo"
        case .siteCompositing:
            return "map"
        }
    }
}
