import RayLoom_ArchitectKit
import SwiftUI

struct PreviewPane: View {
    let project: ArchitecturalProject
    let workspaceMode: ArchitecturalWorkspaceMode
    let importedScene: ImportedArchitecturalScene?
    let rendererIntent: ArchitecturalRendererSceneIntent
    let solarPosition: SolarPosition
    let environment: EnvironmentLightingDescriptor
    let lightingPlan: ArchitecturalLightingPlan
    let selectedFixtureID: UUID?
    let analysisProbeSet: AnalysisProbeSet
    let selectedAnalysisProbeID: UUID?
    let analysisReadings: [AnalysisProbeReading]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ArchitectViewportBackdrop(importedScene: importedScene,
                                      workspaceMode: workspaceMode,
                                      solarPosition: solarPosition,
                                      environment: environment,
                                      lightingPlan: lightingPlan,
                                      selectedFixtureID: selectedFixtureID,
                                      analysisProbeSet: analysisProbeSet,
                                      selectedAnalysisProbeID: selectedAnalysisProbeID,
                                      analysisReadings: analysisReadings)
            VStack(alignment: .leading, spacing: 6) {
                Text("RayLoom Architect")
                    .font(.title2.weight(.semibold))
                Text(project.name)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
            SunBadge(solarPosition: solarPosition)
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            LightingPreviewBadge(lightingPlan: lightingPlan,
                                 importedScene: importedScene)
                .padding(.top, 108)
                .padding(.trailing, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            if workspaceMode == .lightingAnalysis {
                AnalysisPreviewBadge(probeSet: analysisProbeSet,
                                     readings: analysisReadings)
                    .padding(.top, 214)
                    .padding(.trailing, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if let importedScene {
                ImportedSceneBadge(scene: importedScene)
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            RendererReadinessBadge(intent: rendererIntent)
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
