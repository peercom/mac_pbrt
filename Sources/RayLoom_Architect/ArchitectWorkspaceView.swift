import RayLoom_ArchitectKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ArchitectWorkspaceView: View {
    @Binding var document: ArchitecturalProjectDocument
    @State private var inspectorTab: ArchitectInspectorTab = .daylight

    private let solarEngine = SolarEngine()
    private let skyEngine = PhysicalSkyEngine()
    private let sunStudyPlanner = SunStudyPlanner()
    private let renderQueueBuilder = ArchitecturalRenderQueueBuilder()
    private let analysisEvaluator = AnalysisProbeEvaluator()
    private let rendererBridge = ArchitecturalRendererBridge()

    private var project: Binding<ArchitecturalProject> {
        Binding(
            get: { document.package.project },
            set: {
                document.package.project = $0
                document.package.project.modifiedAt = Date()
            }
        )
    }

    private var workspaceMode: Binding<ArchitecturalWorkspaceMode> {
        Binding(
            get: { document.package.workspaceMode },
            set: { document.package.workspaceMode = $0 }
        )
    }

    private var selectedPresetID: Binding<UUID?> {
        Binding(
            get: { document.package.selectedRenderPresetID },
            set: { document.package.selectedRenderPresetID = $0 }
        )
    }

    private var selectedCameraID: Binding<UUID?> {
        Binding(
            get: { document.package.selectedCameraID },
            set: { document.package.selectedCameraID = $0 }
        )
    }

    private var studyDate: Binding<Date> {
        Binding(
            get: { document.package.activeStudyDate },
            set: { document.package.activeStudyDate = $0 }
        )
    }

    private var skySettings: Binding<PhysicalSkySettings> {
        Binding(
            get: { document.package.skySettings },
            set: { document.package.skySettings = $0 }
        )
    }

    private var sunStudy: Binding<SunStudyConfiguration> {
        Binding(
            get: { document.package.sunStudy },
            set: { document.package.sunStudy = $0 }
        )
    }

    private var renderQueue: Binding<ArchitecturalRenderQueue> {
        Binding(
            get: { document.package.renderQueue },
            set: { document.package.renderQueue = $0 }
        )
    }

    private var materialLibrary: Binding<ArchitecturalMaterialLibrary> {
        Binding(
            get: { document.package.materialLibrary },
            set: { document.package.materialLibrary = $0 }
        )
    }

    private var materialAssignments: Binding<ArchitecturalMaterialAssignmentSet> {
        Binding(
            get: { document.package.materialAssignments },
            set: { document.package.materialAssignments = $0 }
        )
    }

    private var selectedMaterialID: Binding<UUID?> {
        Binding(
            get: { document.package.selectedMaterialID },
            set: { document.package.selectedMaterialID = $0 }
        )
    }

    private var lightingPlan: Binding<ArchitecturalLightingPlan> {
        Binding(
            get: { document.package.lightingPlan },
            set: { document.package.lightingPlan = $0 }
        )
    }

    private var selectedFixtureID: Binding<UUID?> {
        Binding(
            get: { document.package.selectedFixtureID },
            set: { document.package.selectedFixtureID = $0 }
        )
    }

    private var analysisProbeSet: Binding<AnalysisProbeSet> {
        Binding(
            get: { document.package.analysisProbeSet },
            set: { document.package.analysisProbeSet = $0 }
        )
    }

    private var selectedAnalysisProbeID: Binding<UUID?> {
        Binding(
            get: { document.package.selectedAnalysisProbeID },
            set: { document.package.selectedAnalysisProbeID = $0 }
        )
    }

    private var siteCompositing: Binding<SiteCompositingContext> {
        Binding(
            get: { document.package.siteCompositing },
            set: { document.package.siteCompositing = $0 }
        )
    }

    private var importCleanupPolicy: Binding<CADBIMImportCleanupPolicy> {
        Binding(
            get: { document.package.importCleanupPolicy },
            set: { document.package.importCleanupPolicy = $0 }
        )
    }

    private var importedScene: Binding<ImportedArchitecturalScene?> {
        Binding(
            get: { document.package.importedScene },
            set: { document.package.importedScene = $0 }
        )
    }

    private var importedScenes: Binding<[ImportedArchitecturalScene]> {
        Binding(
            get: { document.package.importedScenes },
            set: { document.package.importedScenes = $0 }
        )
    }

    private var weatherFile: Binding<ArchitecturalWeatherFile?> {
        Binding(
            get: { document.package.weatherFile },
            set: { document.package.weatherFile = $0 }
        )
    }

    var solarPosition: SolarPosition {
        solarEngine.position(for: SolarStudyInput(location: project.wrappedValue.location,
                                                 orientation: project.wrappedValue.orientation,
                                                 date: studyDate.wrappedValue))
    }

    var environment: EnvironmentLightingDescriptor {
        skyEngine.environment(for: solarPosition,
                              settings: skySettings.wrappedValue,
                              weatherRecord: weatherFile.wrappedValue?.record(for: studyDate.wrappedValue))
    }

    var studySamples: [SunStudySample] {
        sunStudyPlanner.samples(for: project.wrappedValue,
                                baseDate: studyDate.wrappedValue,
                                configuration: sunStudy.wrappedValue,
                                skySettings: skySettings.wrappedValue,
                                weatherFile: weatherFile.wrappedValue)
    }

    private var selectedPreset: ArchitecturalRenderPreset {
        project.wrappedValue.renderPresets.first { $0.id == selectedPresetID.wrappedValue }
        ?? project.wrappedValue.renderPresets.first
        ?? ArchitecturalRenderPreset.defaults[0]
    }

    private var rendererIntent: ArchitecturalRendererSceneIntent {
        rendererBridge.sceneIntent(project: project.wrappedValue,
                                   selectedCameraID: selectedCameraID.wrappedValue,
                                   importedScene: importedScene.wrappedValue,
                                   environment: environment,
                                   preset: selectedPreset,
                                   materialLibrary: materialLibrary.wrappedValue,
                                   materialAssignments: document.package.materialAssignments,
                                   lightingPlan: lightingPlan.wrappedValue)
    }

    private func enqueueContactSheet() {
        let job = renderQueueBuilder.contactSheetJob(project: project.wrappedValue,
                                                     preset: selectedPreset,
                                                     samples: studySamples,
                                                     baseRenderIntent: rendererIntent)
        renderQueue.wrappedValue.enqueue(job)
    }

    private func enqueueSingleFrameRender() {
        let job = renderQueueBuilder.singleFrameJob(project: project.wrappedValue,
                                                    preset: selectedPreset,
                                                    date: studyDate.wrappedValue,
                                                    solarPosition: solarPosition,
                                                    environment: environment,
                                                    renderIntent: rendererIntent)
        renderQueue.wrappedValue.enqueue(job)
        workspaceMode.wrappedValue = .presentationRendering
        inspectorTab = .render
    }

    private func exportActiveReport() {
        if inspectorTab == .render {
            exportRenderPresetScheduleReport()
        } else if inspectorTab == .site {
            exportSiteCompositingScheduleReport()
        } else if inspectorTab == .camera {
            exportCameraScheduleReport()
        } else if inspectorTab == .materials {
            exportMaterialScheduleReport()
        } else if inspectorTab == .lighting {
            exportLightingScheduleReport()
        } else if inspectorTab == .weather {
            exportWeatherSummaryReport()
        } else if workspaceMode.wrappedValue == .lightingAnalysis {
            exportAnalysisReport()
        } else {
            exportSunStudyReport()
        }
    }

    private func exportHBJSONInterchange() {
        let document = ArchitecturalHBJSONInterchangeExporter().document(
            project: project.wrappedValue,
            importedScene: importedScene.wrappedValue,
            materialLibrary: materialLibrary.wrappedValue,
            materialAssignments: materialAssignments.wrappedValue,
            analysisProbeSet: analysisProbeSet.wrappedValue,
            weatherFile: weatherFile.wrappedValue
        )
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "json") ?? .json]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) HBJSON Interchange.json"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            try document.encodedData().write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportWeatherSummaryReport() {
        guard let weatherFile = weatherFile.wrappedValue else { return }
        let report = WeatherSummaryReportGenerator().report(project: project.wrappedValue,
                                                            weatherFile: weatherFile)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Weather Summary.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportSiteCompositingScheduleReport() {
        let report = SiteCompositingScheduleReportGenerator().report(project: project.wrappedValue,
                                                                     siteCompositing: siteCompositing.wrappedValue)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Site Compositing.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportRenderPresetScheduleReport() {
        let report = RenderPresetScheduleReportGenerator().report(project: project.wrappedValue)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Render Presets.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportCameraScheduleReport() {
        let report = CameraScheduleReportGenerator().report(project: project.wrappedValue)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Camera Schedule.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportSunStudyReport() {
        let report = SunStudyReportGenerator().report(project: project.wrappedValue,
                                                      configuration: sunStudy.wrappedValue,
                                                      skySettings: skySettings.wrappedValue,
                                                      samples: studySamples)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Sun Study.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportMaterialScheduleReport() {
        let report = MaterialScheduleReportGenerator().report(project: project.wrappedValue,
                                                              materialLibrary: materialLibrary.wrappedValue,
                                                              materialAssignments: materialAssignments.wrappedValue,
                                                              importedScene: document.package.importedScene)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Material Schedule.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportLightingScheduleReport() {
        let report = LightingScheduleReportGenerator().report(project: project.wrappedValue,
                                                              lightingPlan: lightingPlan.wrappedValue)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Lighting Schedule.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportAnalysisReport() {
        let readings = analysisEvaluator.readings(for: analysisProbeSet.wrappedValue,
                                                  environment: environment,
                                                  lightingPlan: lightingPlan.wrappedValue)
        let report = AnalysisProbeReportGenerator().report(project: project.wrappedValue,
                                                           probeSet: analysisProbeSet.wrappedValue,
                                                           readings: readings,
                                                           environment: environment)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .text,
                                     UTType(filenameExtension: "csv") ?? .commaSeparatedText]
        panel.nameFieldStringValue = "\(project.wrappedValue.name) Lighting Analysis.md"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let text = url.pathExtension.lowercased() == "csv" ? report.csv() : report.markdown()
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func importCADBIMScene() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["obj", "gltf", "glb", "usd", "usda", "usdc", "usdz", "fbx", "blend"].compactMap {
            UTType(filenameExtension: $0)
        }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Import a CAD/BIM scene for cleanup analysis"

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let scene = try ArchitecturalSceneImportService().importScene(at: url, policy: importCleanupPolicy.wrappedValue)
            importedScene.wrappedValue = scene
            importedScenes.wrappedValue = updatedImportHistory(importedScenes.wrappedValue, adding: scene)
            workspaceMode.wrappedValue = .modelingReview
            inspectorTab = .imports
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func importWeatherFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "epw") ?? .text]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Import an EPW weather file for daylight analysis context"

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            weatherFile.wrappedValue = try EPWWeatherParser().parse(url: url)
            inspectorTab = .weather
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func applyWeatherStationLocation() {
        guard let station = weatherFile.wrappedValue?.station else { return }
        project.wrappedValue.location = station.geoLocation
    }

    private func reimportCADBIMScene() {
        guard let activeScene = importedScene.wrappedValue,
              let sourcePath = activeScene.sourcePath,
              !sourcePath.isEmpty else {
            return
        }

        let url = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let alert = NSAlert()
            alert.messageText = "Source file is missing"
            alert.informativeText = "RayLoom Architect could not find \(activeScene.sourceName) at its recorded location."
            alert.runModal()
            return
        }

        do {
            let scene = try ArchitecturalSceneImportService().importScene(at: url, policy: importCleanupPolicy.wrappedValue)
            importedScene.wrappedValue = scene
            importedScenes.wrappedValue = updatedImportHistory(importedScenes.wrappedValue, adding: scene)
            workspaceMode.wrappedValue = .modelingReview
            inspectorTab = .imports
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func updatedImportHistory(_ history: [ImportedArchitecturalScene],
                                      adding scene: ImportedArchitecturalScene) -> [ImportedArchitecturalScene] {
        var updated = history.filter { existing in
            existing.sourcePath != scene.sourcePath || existing.sourcePath == nil
        }
        updated.insert(scene, at: 0)
        return Array(updated.prefix(20))
    }

    var body: some View {
        NavigationSplitView {
            ProjectSidebar(project: project.wrappedValue,
                           importedScene: importedScene.wrappedValue,
                           workspaceMode: workspaceMode)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        } detail: {
            VStack(spacing: 0) {
                ArchitectToolbar(queuedFrameCount: renderQueue.wrappedValue.queuedFrameCount,
                                 canRenderFrame: rendererIntent.isRenderable,
                                 importScene: importCADBIMScene,
                                 enqueueContactSheet: enqueueContactSheet,
                                 exportActiveReport: exportActiveReport,
                                 renderFrame: enqueueSingleFrameRender)
                HSplitView {
                    PreviewPane(project: project.wrappedValue,
                                workspaceMode: workspaceMode.wrappedValue,
                                importedScene: importedScene.wrappedValue,
                                rendererIntent: rendererIntent,
                                solarPosition: solarPosition,
                                environment: environment,
                                lightingPlan: lightingPlan.wrappedValue,
                                selectedFixtureID: selectedFixtureID.wrappedValue,
                                analysisProbeSet: analysisProbeSet.wrappedValue,
                                selectedAnalysisProbeID: selectedAnalysisProbeID.wrappedValue,
                                analysisReadings: analysisEvaluator.readings(for: analysisProbeSet.wrappedValue,
                                                                            environment: environment,
                                                                            lightingPlan: lightingPlan.wrappedValue))
                        .frame(minWidth: 640, maxWidth: .infinity, maxHeight: .infinity)
                    InspectorPane(project: project,
                                  inspectorTab: $inspectorTab,
                                  studyDate: studyDate,
                                  selectedPresetID: selectedPresetID,
                                  selectedCameraID: selectedCameraID,
                                  skySettings: skySettings,
                                  sunStudy: sunStudy,
                                  materialLibrary: materialLibrary,
                                  materialAssignments: materialAssignments,
                                  selectedMaterialID: selectedMaterialID,
                                  lightingPlan: lightingPlan,
                                  selectedFixtureID: selectedFixtureID,
                                  analysisProbeSet: analysisProbeSet,
                                  selectedAnalysisProbeID: selectedAnalysisProbeID,
                                  analysisReadings: analysisEvaluator.readings(for: analysisProbeSet.wrappedValue,
                                                                               environment: environment,
                                                                               lightingPlan: lightingPlan.wrappedValue),
                                  siteCompositing: siteCompositing,
                                  importCleanupPolicy: importCleanupPolicy,
                                  importedScene: importedScene,
                                  importedScenes: importedScenes,
                                  weatherFile: weatherFile,
                                  importWeatherFile: importWeatherFile,
                                  applyWeatherStationLocation: applyWeatherStationLocation,
                                  reimportScene: reimportCADBIMScene,
                                  solarPosition: solarPosition)
                        .frame(minWidth: 280, idealWidth: 320, maxWidth: 360)
                }
                StudyStrip(project: project.wrappedValue,
                           solarPosition: solarPosition,
                           environment: environment,
                           studySamples: studySamples,
                           renderQueue: renderQueue.wrappedValue,
                           activeStudyDate: studyDate)
                    .frame(height: 96)
            }
        }
        .frame(minWidth: 1180, minHeight: 760)
        .onChange(of: document.package.workspaceMode) { _, mode in
            inspectorTab = ArchitectInspectorTab.defaultTab(for: mode)
        }
        .focusedValue(\.architectImportSceneAction, importCADBIMScene)
        .focusedValue(\.architectRenderFrameAction, enqueueSingleFrameRender)
        .focusedValue(\.architectImportWeatherAction, importWeatherFile)
        .focusedValue(\.architectExportHBJSONAction, exportHBJSONInterchange)
    }
}

