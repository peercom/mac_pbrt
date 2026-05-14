import RayLoom_ArchitectKit
import SwiftUI

enum ArchitectInspectorTab: String, CaseIterable, Identifiable {
    case project = "Project"
    case imports = "Imports"
    case camera = "Camera"
    case daylight = "Daylight"
    case materials = "Materials"
    case lighting = "Lighting"
    case analysis = "Analysis"
    case weather = "Weather"
    case site = "Site"
    case render = "Render"

    var id: String { rawValue }

    static func defaultTab(for mode: ArchitecturalWorkspaceMode) -> ArchitectInspectorTab {
        switch mode {
        case .modelingReview:
            return .imports
        case .materialAssignment:
            return .materials
        case .daylightStudy:
            return .daylight
        case .lightingAnalysis:
            return .analysis
        case .presentationRendering:
            return .render
        case .siteCompositing:
            return .site
        }
    }
}
