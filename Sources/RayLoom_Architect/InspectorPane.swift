import RayLoom_ArchitectKit
import SwiftUI

struct InspectorPane: View {
    @Binding var project: ArchitecturalProject
    @Binding var inspectorTab: ArchitectInspectorTab
    @Binding var studyDate: Date
    @Binding var selectedPresetID: UUID?
    @Binding var selectedCameraID: UUID?
    @Binding var skySettings: PhysicalSkySettings
    @Binding var sunStudy: SunStudyConfiguration
    @Binding var materialLibrary: ArchitecturalMaterialLibrary
    @Binding var materialAssignments: ArchitecturalMaterialAssignmentSet
    @Binding var selectedMaterialID: UUID?
    @Binding var lightingPlan: ArchitecturalLightingPlan
    @Binding var selectedFixtureID: UUID?
    @Binding var analysisProbeSet: AnalysisProbeSet
    @Binding var selectedAnalysisProbeID: UUID?
    let analysisReadings: [AnalysisProbeReading]
    @Binding var siteCompositing: SiteCompositingContext
    @Binding var importCleanupPolicy: CADBIMImportCleanupPolicy
    @Binding var importedScene: ImportedArchitecturalScene?
    @Binding var importedScenes: [ImportedArchitecturalScene]
    @Binding var weatherFile: ArchitecturalWeatherFile?
    let importWeatherFile: () -> Void
    let applyWeatherStationLocation: () -> Void
    let reimportScene: () -> Void
    let solarPosition: SolarPosition

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $inspectorTab) {
                ForEach(ArchitectInspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 12)
            .padding(.top, 12)

            Form {
                inspectorContent
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch inspectorTab {
        case .project:
            Section("Project") {
                TextField("Name", text: $project.name)
                Picker("Units", selection: $project.units) {
                    ForEach(ArchitecturalUnit.allCases) { unit in
                        Text(unit.rawValue.capitalized).tag(unit)
                    }
                }
            }
            Section("Location") {
                TextField("Latitude", value: $project.location.latitude, format: .number.precision(.fractionLength(4)))
                TextField("Longitude", value: $project.location.longitude, format: .number.precision(.fractionLength(4)))
                TextField("Elevation", value: $project.location.elevationMeters, format: .number.precision(.fractionLength(1)))
                TextField("Time Zone", text: $project.location.timeZoneIdentifier)
            }
        case .imports:
            ImportCleanupInspector(policy: $importCleanupPolicy,
                                    importedScene: $importedScene,
                                    importedScenes: importedScenes,
                                    materialLibrary: materialLibrary,
                                    materialAssignments: $materialAssignments,
                                    reimportScene: reimportScene)
        case .camera:
            ArchitecturalCameraInspector(project: $project, selectedCameraID: $selectedCameraID)
        case .daylight:
            Section("Sun Study") {
                DatePicker("Date and Time", selection: $studyDate)
                Picker("Preset", selection: $sunStudy.preset) {
                    ForEach(SunStudyPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                Stepper("Start Hour: \(sunStudy.startHour)", value: $sunStudy.startHour, in: 0...23)
                Stepper("End Hour: \(sunStudy.endHour)", value: $sunStudy.endHour, in: sunStudy.startHour...23)
                Stepper("Step: \(sunStudy.hourStep)h", value: $sunStudy.hourStep, in: 1...12)
                LabeledContent("Altitude", value: String(format: "%.2f deg", solarPosition.altitudeDegrees))
                LabeledContent("Azimuth", value: String(format: "%.2f deg", solarPosition.azimuthDegrees))
                LabeledContent("Project Azimuth", value: String(format: "%.2f deg", solarPosition.projectAzimuthDegrees))
            }
            Section("Sky") {
                Picker("Mode", selection: $skySettings.mode) {
                    ForEach(ArchitecturalSkyMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Slider(value: $skySettings.turbidity, in: 1...10) {
                    Text("Turbidity")
                } minimumValueLabel: {
                    Text("1")
                } maximumValueLabel: {
                    Text("10")
                }
                LabeledContent("Turbidity", value: String(format: "%.1f", skySettings.turbidity))
                Slider(value: $skySettings.atmosphericHaze, in: 0...1) {
                    Text("Haze")
                }
                LabeledContent("Haze", value: String(format: "%.2f", skySettings.atmosphericHaze))
                Slider(value: $skySettings.groundAlbedo, in: 0...1) {
                    Text("Ground Albedo")
                }
                LabeledContent("Ground Albedo", value: String(format: "%.2f", skySettings.groundAlbedo))
            }
        case .materials:
            MaterialLibraryInspector(materialLibrary: $materialLibrary,
                                     materialAssignments: $materialAssignments,
                                     selectedMaterialID: $selectedMaterialID,
                                     importedScene: $importedScene)
        case .lighting:
            LightingPlanInspector(lightingPlan: $lightingPlan, selectedFixtureID: $selectedFixtureID)
        case .analysis:
            AnalysisProbeInspector(probeSet: $analysisProbeSet,
                                   selectedProbeID: $selectedAnalysisProbeID,
                                   readings: analysisReadings)
        case .weather:
            WeatherInspector(project: $project,
                             weatherFile: $weatherFile,
                             studyDate: $studyDate,
                             importWeatherFile: importWeatherFile,
                             applyWeatherStationLocation: applyWeatherStationLocation)
        case .site:
            SiteCompositingInspector(siteCompositing: $siteCompositing)
        case .render:
            RenderPresetInspector(project: $project, selectedPresetID: $selectedPresetID)
        }
    }
}

