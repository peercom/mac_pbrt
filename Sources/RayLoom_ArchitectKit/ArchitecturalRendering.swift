import Foundation

public enum ArchitecturalWorkspaceMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case modelingReview = "Modeling Review"
    case materialAssignment = "Material Assignment"
    case daylightStudy = "Daylight Study"
    case lightingAnalysis = "Lighting Analysis"
    case presentationRendering = "Presentation Rendering"
    case siteCompositing = "Site Compositing"

    public var id: String { rawValue }
}

public enum ArchitecturalAnalysisMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case beauty = "Beauty"
    case clay = "Clay"
    case whiteModel = "White Model"
    case albedo = "Albedo"
    case normal = "Normal"
    case depth = "Depth"
    case shadowMask = "Shadow Mask"
    case falseColorIlluminance = "False-Color Illuminance"
    case luminance = "Luminance"
    case daylightFactor = "Daylight Factor"
    case sunlightHours = "Sunlight Hours"
    case shadowAccumulation = "Shadow Accumulation"

    public var id: String { rawValue }
}

public struct ArchitecturalRenderPreset: Codable, Equatable, Identifiable, Sendable {
    public enum Quality: String, Codable, CaseIterable, Sendable {
        case preview
        case draft
        case study
        case presentation
        case analysis
    }

    public enum OutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
        case exr = "EXR"
        case tiff = "TIFF"
        case png = "PNG"
        case jpeg = "JPEG"
        case pdf = "PDF"

        public var id: String { rawValue }
    }

    public enum ToneMapping: String, Codable, CaseIterable, Identifiable, Sendable {
        case linear = "Linear"
        case filmic = "Filmic"
        case architectural = "Architectural"
        case displayReferred = "Display Referred"

        public var id: String { rawValue }
    }

    public var id: UUID
    public var name: String
    public var quality: Quality
    public var analysisMode: ArchitecturalAnalysisMode
    public var samplesPerPixel: Int
    public var maxDepth: Int
    public var denoisingEnabled: Bool
    public var glassQuality: Double
    public var exposureEV: Double
    public var outputFormat: OutputFormat
    public var toneMapping: ToneMapping
    public var causticsEnabled: Bool
    public var transparentBackground: Bool

    public init(id: UUID = UUID(),
                name: String,
                quality: Quality,
                analysisMode: ArchitecturalAnalysisMode = .beauty,
                samplesPerPixel: Int,
                maxDepth: Int,
                denoisingEnabled: Bool,
                glassQuality: Double = 1,
                exposureEV: Double = 0,
                outputFormat: OutputFormat = .exr,
                toneMapping: ToneMapping = .architectural,
                causticsEnabled: Bool = false,
                transparentBackground: Bool = false) {
        self.id = id
        self.name = name
        self.quality = quality
        self.analysisMode = analysisMode
        self.samplesPerPixel = max(1, samplesPerPixel)
        self.maxDepth = max(1, maxDepth)
        self.denoisingEnabled = denoisingEnabled
        self.glassQuality = max(0, min(1, glassQuality))
        self.exposureEV = exposureEV
        self.outputFormat = outputFormat
        self.toneMapping = toneMapping
        self.causticsEnabled = causticsEnabled
        self.transparentBackground = transparentBackground
    }

    public static let defaults: [ArchitecturalRenderPreset] = [
        ArchitecturalRenderPreset(name: "Fast Preview", quality: .preview, samplesPerPixel: 16, maxDepth: 4, denoisingEnabled: true, outputFormat: .png, toneMapping: .displayReferred),
        ArchitecturalRenderPreset(name: "Daylight Study", quality: .study, analysisMode: .falseColorIlluminance, samplesPerPixel: 64, maxDepth: 6, denoisingEnabled: false, outputFormat: .png, toneMapping: .linear),
        ArchitecturalRenderPreset(name: "Interior Draft", quality: .draft, samplesPerPixel: 96, maxDepth: 8, denoisingEnabled: true, glassQuality: 0.8, outputFormat: .png),
        ArchitecturalRenderPreset(name: "Presentation Exterior", quality: .presentation, samplesPerPixel: 512, maxDepth: 10, denoisingEnabled: true, glassQuality: 1.0, outputFormat: .tiff, causticsEnabled: true),
        ArchitecturalRenderPreset(name: "White Model", quality: .analysis, analysisMode: .whiteModel, samplesPerPixel: 48, maxDepth: 5, denoisingEnabled: true, outputFormat: .png, toneMapping: .displayReferred)
    ]

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case quality
        case analysisMode
        case samplesPerPixel
        case maxDepth
        case denoisingEnabled
        case glassQuality
        case exposureEV
        case outputFormat
        case toneMapping
        case causticsEnabled
        case transparentBackground
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            quality: try container.decode(Quality.self, forKey: .quality),
            analysisMode: try container.decodeIfPresent(ArchitecturalAnalysisMode.self, forKey: .analysisMode) ?? .beauty,
            samplesPerPixel: try container.decode(Int.self, forKey: .samplesPerPixel),
            maxDepth: try container.decode(Int.self, forKey: .maxDepth),
            denoisingEnabled: try container.decode(Bool.self, forKey: .denoisingEnabled),
            glassQuality: try container.decodeIfPresent(Double.self, forKey: .glassQuality) ?? 1,
            exposureEV: try container.decodeIfPresent(Double.self, forKey: .exposureEV) ?? 0,
            outputFormat: try container.decodeIfPresent(OutputFormat.self, forKey: .outputFormat) ?? .exr,
            toneMapping: try container.decodeIfPresent(ToneMapping.self, forKey: .toneMapping) ?? .architectural,
            causticsEnabled: try container.decodeIfPresent(Bool.self, forKey: .causticsEnabled) ?? false,
            transparentBackground: try container.decodeIfPresent(Bool.self, forKey: .transparentBackground) ?? false
        )
    }
}

public extension ArchitecturalProject {
    @discardableResult
    mutating func addRenderPreset(named name: String = "Render Preset",
                                  quality: ArchitecturalRenderPreset.Quality = .draft,
                                  analysisMode: ArchitecturalAnalysisMode = .beauty,
                                  samplesPerPixel: Int = 96,
                                  maxDepth: Int = 6,
                                  denoisingEnabled: Bool = true) -> UUID {
        let preset = ArchitecturalRenderPreset(name: name,
                                               quality: quality,
                                               analysisMode: analysisMode,
                                               samplesPerPixel: samplesPerPixel,
                                               maxDepth: maxDepth,
                                               denoisingEnabled: denoisingEnabled)
        renderPresets.append(preset)
        modifiedAt = Date()
        return preset.id
    }

    mutating func removeRenderPreset(id: UUID) -> UUID? {
        guard renderPresets.count > 1,
              let index = renderPresets.firstIndex(where: { $0.id == id }) else {
            return renderPresets.first?.id
        }
        renderPresets.remove(at: index)
        modifiedAt = Date()
        if renderPresets.indices.contains(index) {
            return renderPresets[index].id
        }
        return renderPresets.last?.id
    }
}

public struct RenderPresetScheduleReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var generatedAt: Date
    public var rows: [RenderPresetScheduleReportRow]

    public init(projectName: String,
                clientName: String,
                generatedAt: Date,
                rows: [RenderPresetScheduleReportRow]) {
        self.projectName = projectName
        self.clientName = clientName
        self.generatedAt = generatedAt
        self.rows = rows
    }

    public func markdown() -> String {
        var lines: [String] = [
            "# \(projectName) Render Preset Schedule",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Presets: \(rows.count)",
            "",
            "## Presets",
            "",
            "| Preset | Quality | Mode | Samples | Depth | Denoise | Glass | Exposure EV | Format | Tone Mapping | Caustics | Transparent |",
            "| --- | --- | --- | ---: | ---: | --- | ---: | ---: | --- | --- | --- | --- |"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.name,
                row.quality.rawValue,
                row.analysisMode.rawValue,
                "\(row.samplesPerPixel)",
                "\(row.maxDepth)",
                row.denoisingEnabled ? "Yes" : "No",
                format(row.glassQuality, precision: 2),
                format(row.exposureEV, precision: 2),
                row.outputFormat.rawValue,
                row.toneMapping.rawValue,
                row.causticsEnabled ? "Yes" : "No",
                row.transparentBackground ? "Yes" : "No"
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "preset,quality,analysis_mode,samples,max_depth,denoising,glass_quality,exposure_ev,output_format,tone_mapping,caustics,transparent_background"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.name,
                row.quality.rawValue,
                row.analysisMode.rawValue,
                "\(row.samplesPerPixel)",
                "\(row.maxDepth)",
                row.denoisingEnabled ? "true" : "false",
                format(row.glassQuality, precision: 4),
                format(row.exposureEV, precision: 4),
                row.outputFormat.rawValue,
                row.toneMapping.rawValue,
                row.causticsEnabled ? "true" : "false",
                row.transparentBackground ? "true" : "false"
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct RenderPresetScheduleReportRow: Codable, Equatable, Sendable {
    public var presetID: UUID
    public var name: String
    public var quality: ArchitecturalRenderPreset.Quality
    public var analysisMode: ArchitecturalAnalysisMode
    public var samplesPerPixel: Int
    public var maxDepth: Int
    public var denoisingEnabled: Bool
    public var glassQuality: Double
    public var exposureEV: Double
    public var outputFormat: ArchitecturalRenderPreset.OutputFormat
    public var toneMapping: ArchitecturalRenderPreset.ToneMapping
    public var causticsEnabled: Bool
    public var transparentBackground: Bool

    public init(preset: ArchitecturalRenderPreset) {
        self.presetID = preset.id
        self.name = preset.name
        self.quality = preset.quality
        self.analysisMode = preset.analysisMode
        self.samplesPerPixel = preset.samplesPerPixel
        self.maxDepth = preset.maxDepth
        self.denoisingEnabled = preset.denoisingEnabled
        self.glassQuality = preset.glassQuality
        self.exposureEV = preset.exposureEV
        self.outputFormat = preset.outputFormat
        self.toneMapping = preset.toneMapping
        self.causticsEnabled = preset.causticsEnabled
        self.transparentBackground = preset.transparentBackground
    }
}

public struct RenderPresetScheduleReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       generatedAt: Date = Date()) -> RenderPresetScheduleReport {
        RenderPresetScheduleReport(
            projectName: project.name,
            clientName: project.clientName,
            generatedAt: generatedAt,
            rows: project.renderPresets.map(RenderPresetScheduleReportRow.init)
        )
    }
}

public protocol RenderSceneProvider: AnyObject {
    associatedtype SceneHandle
    func makeRenderScene(for project: ArchitecturalProject) throws -> SceneHandle
}

public protocol EnvironmentLightingProvider: AnyObject {
    associatedtype EnvironmentHandle
    func makeEnvironment(for project: ArchitecturalProject, date: Date) throws -> EnvironmentHandle
}

public protocol AnalysisOverlayRenderer: AnyObject {
    associatedtype OverlayHandle
    func makeOverlay(mode: ArchitecturalAnalysisMode, project: ArchitecturalProject) throws -> OverlayHandle
}

public struct ArchitecturalRendererCameraIntent: Codable, Equatable, Sendable {
    public var cameraID: UUID
    public var name: String
    public var projection: ArchitecturalCameraDescriptor.Projection
    public var focalLengthMillimeters: Double
    public var horizontalShift: Double
    public var verticalShift: Double
    public var verticalCorrectionEnabled: Bool
    public var orthographicLike: Bool

    public init(cameraID: UUID,
                name: String,
                projection: ArchitecturalCameraDescriptor.Projection,
                focalLengthMillimeters: Double,
                horizontalShift: Double,
                verticalShift: Double,
                verticalCorrectionEnabled: Bool,
                orthographicLike: Bool) {
        self.cameraID = cameraID
        self.name = name
        self.projection = projection
        self.focalLengthMillimeters = focalLengthMillimeters
        self.horizontalShift = horizontalShift
        self.verticalShift = verticalShift
        self.verticalCorrectionEnabled = verticalCorrectionEnabled
        self.orthographicLike = orthographicLike
    }
}

public struct ArchitecturalRendererEnvironmentIntent: Codable, Equatable, Sendable {
    public var mode: ArchitecturalSkyMode
    public var sunDirection: SIMD3<Double>?
    public var sunIlluminanceLux: Double?
    public var sunColorTemperatureKelvin: Double?
    public var skyLuminanceCandelaPerSquareMeter: Double
    public var groundAlbedo: Double
    public var exposureEV: Double

    public init(mode: ArchitecturalSkyMode,
                sunDirection: SIMD3<Double>?,
                sunIlluminanceLux: Double?,
                sunColorTemperatureKelvin: Double?,
                skyLuminanceCandelaPerSquareMeter: Double,
                groundAlbedo: Double,
                exposureEV: Double) {
        self.mode = mode
        self.sunDirection = sunDirection
        self.sunIlluminanceLux = sunIlluminanceLux
        self.sunColorTemperatureKelvin = sunColorTemperatureKelvin
        self.skyLuminanceCandelaPerSquareMeter = skyLuminanceCandelaPerSquareMeter
        self.groundAlbedo = groundAlbedo
        self.exposureEV = exposureEV
    }
}

public struct ArchitecturalRendererImportIntent: Codable, Equatable, Sendable {
    public var sourceName: String
    public var sourcePath: String?
    public var format: ArchitecturalImportFormat
    public var geometryFidelity: CADBIMImportGeometryFidelity
    public var meshCount: Int
    public var triangleCount: Int
    public var materialCount: Int
    public var lightCount: Int
    public var bounds: CADBIMImportBounds?
    public var objects: [CADBIMImportedObject]
    public var previewMeshes: [CADBIMPreviewMesh]
    public var materialPreviews: [CADBIMImportedMaterial]
    public var lightPreviews: [CADBIMImportedLight]
    public var assetReferences: [CADBIMImportAssetReference]

    public init(sourceName: String,
                sourcePath: String?,
                format: ArchitecturalImportFormat,
                geometryFidelity: CADBIMImportGeometryFidelity,
                meshCount: Int,
                triangleCount: Int,
                materialCount: Int,
                lightCount: Int,
                bounds: CADBIMImportBounds?,
                objects: [CADBIMImportedObject],
                previewMeshes: [CADBIMPreviewMesh],
                materialPreviews: [CADBIMImportedMaterial],
                lightPreviews: [CADBIMImportedLight],
                assetReferences: [CADBIMImportAssetReference]) {
        self.sourceName = sourceName
        self.sourcePath = sourcePath
        self.format = format
        self.geometryFidelity = geometryFidelity
        self.meshCount = max(0, meshCount)
        self.triangleCount = max(0, triangleCount)
        self.materialCount = max(0, materialCount)
        self.lightCount = max(0, lightCount)
        self.bounds = bounds
        self.objects = objects
        self.previewMeshes = previewMeshes
        self.materialPreviews = materialPreviews
        self.lightPreviews = lightPreviews
        self.assetReferences = assetReferences
    }
}

public struct ArchitecturalRendererPresetIntent: Codable, Equatable, Sendable {
    public var presetID: UUID
    public var name: String
    public var quality: ArchitecturalRenderPreset.Quality
    public var analysisMode: ArchitecturalAnalysisMode
    public var samplesPerPixel: Int
    public var maxDepth: Int
    public var denoisingEnabled: Bool
    public var glassQuality: Double
    public var exposureEV: Double
    public var outputFormat: ArchitecturalRenderPreset.OutputFormat
    public var toneMapping: ArchitecturalRenderPreset.ToneMapping
    public var causticsEnabled: Bool
    public var transparentBackground: Bool

    public init(presetID: UUID,
                name: String,
                quality: ArchitecturalRenderPreset.Quality,
                analysisMode: ArchitecturalAnalysisMode,
                samplesPerPixel: Int,
                maxDepth: Int,
                denoisingEnabled: Bool,
                glassQuality: Double,
                exposureEV: Double,
                outputFormat: ArchitecturalRenderPreset.OutputFormat,
                toneMapping: ArchitecturalRenderPreset.ToneMapping,
                causticsEnabled: Bool,
                transparentBackground: Bool) {
        self.presetID = presetID
        self.name = name
        self.quality = quality
        self.analysisMode = analysisMode
        self.samplesPerPixel = max(1, samplesPerPixel)
        self.maxDepth = max(1, maxDepth)
        self.denoisingEnabled = denoisingEnabled
        self.glassQuality = max(0, min(1, glassQuality))
        self.exposureEV = exposureEV
        self.outputFormat = outputFormat
        self.toneMapping = toneMapping
        self.causticsEnabled = causticsEnabled
        self.transparentBackground = transparentBackground
    }
}

public struct ArchitecturalRendererLightIntent: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var type: ArchitecturalLightType
    public var group: ArchitecturalLightingGroup
    public var positionMeters: SIMD3<Double>
    public var direction: SIMD3<Double>
    public var rangeMeters: Double
    public var beamAngleDegrees: Double
    public var intensityValue: Double
    public var intensityUnit: ArchitecturalLightIntensityUnit
    public var effectiveLumens: Double
    public var colorTemperatureKelvin: Double
    public var color: CADBIMLinearColor
    public var dimming: Double
    public var iesProfileName: String?
    public var iesProfilePath: String?
    public var manufacturer: String?
    public var photometricProfile: IESPhotometricProfile?

    public init(id: UUID,
                name: String,
                type: ArchitecturalLightType,
                group: ArchitecturalLightingGroup,
                positionMeters: SIMD3<Double> = SIMD3<Double>(0, 2.7, 0),
                direction: SIMD3<Double> = SIMD3<Double>(0, -1, 0),
                rangeMeters: Double = 6,
                beamAngleDegrees: Double = 45,
                intensityValue: Double,
                intensityUnit: ArchitecturalLightIntensityUnit,
                effectiveLumens: Double,
                colorTemperatureKelvin: Double,
                color: CADBIMLinearColor,
                dimming: Double,
                iesProfileName: String? = nil,
                iesProfilePath: String? = nil,
                manufacturer: String? = nil,
                photometricProfile: IESPhotometricProfile? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.group = group
        self.positionMeters = positionMeters
        self.direction = ArchitecturalLightingVectorMath.normalized(direction, fallback: SIMD3<Double>(0, -1, 0))
        self.rangeMeters = max(0.25, min(250, rangeMeters))
        self.beamAngleDegrees = max(1, min(179, beamAngleDegrees))
        self.intensityValue = max(0, intensityValue)
        self.intensityUnit = intensityUnit
        self.effectiveLumens = max(0, effectiveLumens)
        self.colorTemperatureKelvin = max(1_000, min(20_000, colorTemperatureKelvin))
        self.color = color
        self.dimming = max(0, min(1, dimming))
        self.iesProfileName = iesProfileName
        self.iesProfilePath = iesProfilePath
        self.manufacturer = manufacturer
        self.photometricProfile = photometricProfile
    }
}

public struct ArchitecturalRendererSceneIntent: Codable, Equatable, Sendable {
    public var projectID: UUID
    public var projectName: String
    public var unitScaleToMeters: Double
    public var rendererNorthDegrees: Double
    public var camera: ArchitecturalRendererCameraIntent?
    public var environment: ArchitecturalRendererEnvironmentIntent
    public var importSource: ArchitecturalRendererImportIntent?
    public var lightingFixtures: [ArchitecturalRendererLightIntent]?
    public var renderPreset: ArchitecturalRendererPresetIntent

    public init(projectID: UUID,
                projectName: String,
                unitScaleToMeters: Double,
                rendererNorthDegrees: Double,
                camera: ArchitecturalRendererCameraIntent?,
                environment: ArchitecturalRendererEnvironmentIntent,
                importSource: ArchitecturalRendererImportIntent?,
                lightingFixtures: [ArchitecturalRendererLightIntent]? = nil,
                renderPreset: ArchitecturalRendererPresetIntent) {
        self.projectID = projectID
        self.projectName = projectName
        self.unitScaleToMeters = unitScaleToMeters
        self.rendererNorthDegrees = AngleMath.normalizedDegrees(rendererNorthDegrees)
        self.camera = camera
        self.environment = environment
        self.importSource = importSource
        self.lightingFixtures = lightingFixtures
        self.renderPreset = renderPreset
    }

    public var isRenderable: Bool {
        guard let importSource else {
            return false
        }
        return camera != nil
            && importSource.triangleCount > 0
            && importSource.geometryFidelity == .exactPreview
    }

    public func with(environment: EnvironmentLightingDescriptor,
                     preset: ArchitecturalRenderPreset) -> ArchitecturalRendererSceneIntent {
        ArchitecturalRendererSceneIntent(
            projectID: projectID,
            projectName: projectName,
            unitScaleToMeters: unitScaleToMeters,
            rendererNorthDegrees: rendererNorthDegrees,
            camera: camera,
            environment: ArchitecturalRendererBridge().environmentIntent(environment),
            importSource: importSource,
            lightingFixtures: lightingFixtures,
            renderPreset: ArchitecturalRendererBridge().presetIntent(preset)
        )
    }
}

public struct ArchitecturalRendererBridge: Sendable {
    public init() {}

    public func sceneIntent(project: ArchitecturalProject,
                            selectedCameraID: UUID?,
                            importedScene: ImportedArchitecturalScene?,
                            environment: EnvironmentLightingDescriptor,
                            preset: ArchitecturalRenderPreset,
                            materialLibrary: ArchitecturalMaterialLibrary? = nil,
                            materialAssignments: ArchitecturalMaterialAssignmentSet = ArchitecturalMaterialAssignmentSet(),
                            lightingPlan: ArchitecturalLightingPlan? = nil) -> ArchitecturalRendererSceneIntent {
        ArchitecturalRendererSceneIntent(
            projectID: project.id,
            projectName: project.name,
            unitScaleToMeters: project.units.metersPerUnit,
            rendererNorthDegrees: project.orientation.rendererNorthDegrees,
            camera: cameraIntent(project: project, selectedCameraID: selectedCameraID),
            environment: environmentIntent(environment),
            importSource: importedScene.map { scene in
                importIntent(scene,
                             materialLibrary: materialLibrary,
                             materialAssignments: materialAssignments)
            },
            lightingFixtures: lightingPlan.map(lightingIntents),
            renderPreset: presetIntent(preset)
        )
    }

    public func cameraIntent(project: ArchitecturalProject,
                             selectedCameraID: UUID?) -> ArchitecturalRendererCameraIntent? {
        let camera = selectedCameraID.flatMap { id in
            project.cameras.first { $0.id == id }
        } ?? project.cameras.first
        guard let camera else {
            return nil
        }
        let settings = camera.bridgeSettings
        return ArchitecturalRendererCameraIntent(
            cameraID: camera.id,
            name: camera.name,
            projection: settings.projection,
            focalLengthMillimeters: settings.focalLengthMillimeters,
            horizontalShift: settings.horizontalShift,
            verticalShift: settings.verticalShift,
            verticalCorrectionEnabled: settings.verticalCorrectionEnabled,
            orthographicLike: settings.orthographicLike
        )
    }

    public func environmentIntent(_ environment: EnvironmentLightingDescriptor) -> ArchitecturalRendererEnvironmentIntent {
        ArchitecturalRendererEnvironmentIntent(
            mode: environment.mode,
            sunDirection: environment.sun?.direction,
            sunIlluminanceLux: environment.sun?.illuminanceLux,
            sunColorTemperatureKelvin: environment.sun?.colorTemperatureKelvin,
            skyLuminanceCandelaPerSquareMeter: environment.skyLuminanceCandelaPerSquareMeter,
            groundAlbedo: environment.groundAlbedo,
            exposureEV: environment.exposureEV
        )
    }

    public func importIntent(_ scene: ImportedArchitecturalScene,
                             materialLibrary: ArchitecturalMaterialLibrary? = nil,
                             materialAssignments: ArchitecturalMaterialAssignmentSet = ArchitecturalMaterialAssignmentSet()) -> ArchitecturalRendererImportIntent {
        let materialPreviews = materialPreviews(scene.summary.materialPreviews,
                                                objects: scene.summary.objectPreviews,
                                                materialLibrary: materialLibrary,
                                                materialAssignments: materialAssignments)
        let previewMeshes = previewMeshes(scene.summary.previewMeshes,
                                          materialLibrary: materialLibrary,
                                          materialAssignments: materialAssignments)
        let objects = objects(scene.summary.objectPreviews,
                              materialLibrary: materialLibrary,
                              materialAssignments: materialAssignments)
        return ArchitecturalRendererImportIntent(
            sourceName: scene.sourceName,
            sourcePath: scene.sourcePath,
            format: scene.summary.format,
            geometryFidelity: scene.summary.geometryFidelity,
            meshCount: scene.summary.meshCount,
            triangleCount: scene.summary.triangleCount,
            materialCount: scene.summary.materialCount,
            lightCount: scene.summary.lightCount,
            bounds: scene.summary.bounds,
            objects: objects,
            previewMeshes: previewMeshes,
            materialPreviews: materialPreviews,
            lightPreviews: scene.summary.lightPreviews,
            assetReferences: scene.summary.assetReferences
        )
    }

    public func materialPreviews(_ importedMaterials: [CADBIMImportedMaterial],
                                 enrichedBy materialLibrary: ArchitecturalMaterialLibrary?) -> [CADBIMImportedMaterial] {
        materialPreviews(importedMaterials,
                         objects: [],
                         materialLibrary: materialLibrary,
                         materialAssignments: ArchitecturalMaterialAssignmentSet())
    }

    public func materialPreviews(_ importedMaterials: [CADBIMImportedMaterial],
                                 objects: [CADBIMImportedObject],
                                 materialLibrary: ArchitecturalMaterialLibrary?,
                                 materialAssignments: ArchitecturalMaterialAssignmentSet) -> [CADBIMImportedMaterial] {
        guard let materialLibrary else {
            return importedMaterials
        }
        let importedNames = Set(importedMaterials.map(\.name))
        let objectAssignmentMaterials = objects.compactMap { object -> CADBIMImportedMaterial? in
            guard let objectMaterialName = object.materialName,
                  let materialID = materialAssignments.materialID(forImportedObjectName: object.name),
                  let descriptor = materialLibrary.materials.first(where: { $0.id == materialID }) else {
                return nil
            }
            let base = importedMaterials.first { namesMatch($0.name, objectMaterialName) }
                ?? CADBIMImportedMaterial(name: objectMaterialName)
            return base.renamed(to: descriptor.name).withArchitecturalMaterialDescriptor(descriptor,
                                                                                        renameToDescriptor: true)
        }
        return importedMaterials.map { imported in
            guard let match = descriptor(for: imported.name,
                                         materialLibrary: materialLibrary,
                                         materialAssignments: materialAssignments) else {
                return imported
            }
            return imported.withArchitecturalMaterialDescriptor(match.descriptor,
                                                               renameToDescriptor: match.explicitAssignment)
        } + objectAssignmentMaterials.filter { !importedNames.contains($0.name) }
    }

    public func previewMeshes(_ meshes: [CADBIMPreviewMesh],
                              materialLibrary: ArchitecturalMaterialLibrary?,
                              materialAssignments: ArchitecturalMaterialAssignmentSet) -> [CADBIMPreviewMesh] {
        guard let materialLibrary else {
            return meshes
        }
        return meshes.map { mesh in
            let objectDescriptor = materialAssignments.materialID(forImportedObjectName: mesh.name)
                .flatMap { materialID in materialLibrary.materials.first { $0.id == materialID } }
            return CADBIMPreviewMesh(
                name: mesh.name,
                objectKind: mesh.objectKind,
                visible: mesh.visible,
                triangles: mesh.triangles.map { triangle in
                    let descriptor = objectDescriptor ?? triangle.materialName
                        .flatMap { sourceName in
                            materialAssignments.materialID(forImportedMaterialName: sourceName)
                        }
                        .flatMap { materialID in
                            materialLibrary.materials.first { $0.id == materialID }
                        }
                    return CADBIMPreviewTriangle(a: triangle.a,
                                                 b: triangle.b,
                                                 c: triangle.c,
                                                 materialName: descriptor?.name ?? triangle.materialName)
                }
            )
        }
    }

    public func objects(_ objects: [CADBIMImportedObject],
                        materialLibrary: ArchitecturalMaterialLibrary?,
                        materialAssignments: ArchitecturalMaterialAssignmentSet) -> [CADBIMImportedObject] {
        guard let materialLibrary else {
            return objects
        }
        return objects.map { object in
            let descriptor = materialAssignments.materialID(forImportedObjectName: object.name)
                .flatMap { materialID in materialLibrary.materials.first { $0.id == materialID } }
                ?? object.materialName
                .flatMap { sourceName in
                    materialAssignments.materialID(forImportedMaterialName: sourceName)
                }
                .flatMap { materialID in
                    materialLibrary.materials.first { $0.id == materialID }
                }
            return CADBIMImportedObject(name: object.name,
                                        kind: object.kind,
                                        visible: object.visible,
                                        triangleCount: object.triangleCount,
                                        materialName: descriptor?.name ?? object.materialName)
        }
    }

    private func descriptor(for importedMaterialName: String,
                            materialLibrary: ArchitecturalMaterialLibrary,
                            materialAssignments: ArchitecturalMaterialAssignmentSet) -> (descriptor: ArchitecturalMaterialDescriptor, explicitAssignment: Bool)? {
        if let materialID = materialAssignments.materialID(forImportedMaterialName: importedMaterialName),
           let descriptor = materialLibrary.materials.first(where: { $0.id == materialID }) {
            return (descriptor, true)
        }
        return materialLibrary.materials.first {
            namesMatch($0.name, importedMaterialName)
        }.map { ($0, false) }
    }

    private func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    public func presetIntent(_ preset: ArchitecturalRenderPreset) -> ArchitecturalRendererPresetIntent {
        ArchitecturalRendererPresetIntent(
            presetID: preset.id,
            name: preset.name,
            quality: preset.quality,
            analysisMode: preset.analysisMode,
            samplesPerPixel: preset.samplesPerPixel,
            maxDepth: preset.maxDepth,
            denoisingEnabled: preset.denoisingEnabled,
            glassQuality: preset.glassQuality,
            exposureEV: preset.exposureEV,
            outputFormat: preset.outputFormat,
            toneMapping: preset.toneMapping,
            causticsEnabled: preset.causticsEnabled,
            transparentBackground: preset.transparentBackground
        )
    }

    public func lightingIntents(_ lightingPlan: ArchitecturalLightingPlan) -> [ArchitecturalRendererLightIntent] {
        lightingPlan.activeFixtures
            .filter { $0.effectiveLumens > 0 }
            .map { fixture in
                ArchitecturalRendererLightIntent(
                    id: fixture.id,
                    name: fixture.name,
                    type: fixture.type,
                    group: fixture.group,
                    positionMeters: fixture.positionMeters,
                    direction: fixture.normalizedDirection,
                    rangeMeters: fixture.rangeMeters,
                    beamAngleDegrees: fixture.beamAngleDegrees,
                    intensityValue: fixture.intensityValue,
                    intensityUnit: fixture.intensityUnit,
                    effectiveLumens: fixture.effectiveLumens,
                    colorTemperatureKelvin: fixture.kelvin,
                    color: CADBIMLinearColor.approximateBlackBody(kelvin: fixture.kelvin),
                    dimming: fixture.dimming,
                    iesProfileName: fixture.iesProfile?.displayName,
                    iesProfilePath: fixture.iesProfile?.fileBookmark,
                    manufacturer: fixture.iesProfile?.manufacturer,
                    photometricProfile: iesPhotometricProfile(for: fixture.iesProfile)
                )
            }
    }

    private func iesPhotometricProfile(for reference: IESProfileReference?) -> IESPhotometricProfile? {
        guard let path = reference?.fileBookmark,
              !path.isEmpty,
              FileManager.default.fileExists(atPath: path),
              let text = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else {
            return nil
        }
        return try? IESPhotometricParser().parse(text, sourceName: URL(fileURLWithPath: path).lastPathComponent)
    }
}

private extension CADBIMLinearColor {
    static func approximateBlackBody(kelvin: Double) -> CADBIMLinearColor {
        let temperature = max(1_000, min(20_000, kelvin)) / 100
        let red: Double
        let green: Double
        let blue: Double

        if temperature <= 66 {
            red = 1
            green = clamp((99.4708025861 * log(temperature) - 161.1195681661) / 255)
        } else {
            red = clamp((329.698727446 * pow(temperature - 60, -0.1332047592)) / 255)
            green = clamp((288.1221695283 * pow(temperature - 60, -0.0755148492)) / 255)
        }

        if temperature >= 66 {
            blue = 1
        } else if temperature <= 19 {
            blue = 0
        } else {
            blue = clamp((138.5177312231 * log(temperature - 10) - 305.0447927307) / 255)
        }

        return CADBIMLinearColor(red: red, green: green, blue: blue)
    }

    static func clamp(_ value: Double) -> Double {
        max(0, min(1, value))
    }
}

private extension CADBIMImportedMaterial {
    func renamed(to name: String) -> CADBIMImportedMaterial {
        CADBIMImportedMaterial(
            name: name,
            baseColor: baseColor,
            roughness: roughness,
            metallic: metallic,
            opacity: opacity,
            textureReferences: textureReferences,
            realWorldWidthMeters: realWorldWidthMeters,
            realWorldHeightMeters: realWorldHeightMeters,
            textureRotationDegrees: textureRotationDegrees,
            ior: ior,
            transmission: transmission,
            absorption: absorption,
            thicknessMeters: thicknessMeters,
            shadowTransparency: shadowTransparency
        )
    }

    func withArchitecturalMaterialDescriptor(_ descriptor: ArchitecturalMaterialDescriptor,
                                             renameToDescriptor: Bool = false) -> CADBIMImportedMaterial {
        CADBIMImportedMaterial(
            name: renameToDescriptor ? descriptor.name : name,
            baseColor: baseColor,
            roughness: descriptor.glass?.roughness ?? roughness,
            metallic: metallic,
            opacity: opacity,
            textureReferences: textureReferences,
            realWorldWidthMeters: descriptor.realWorldWidthMeters,
            realWorldHeightMeters: descriptor.realWorldHeightMeters,
            textureRotationDegrees: descriptor.textureRotationDegrees,
            ior: descriptor.glass?.ior,
            transmission: descriptor.glass?.transmission,
            absorption: descriptor.glass?.absorption,
            thicknessMeters: descriptor.glass?.thicknessMeters,
            shadowTransparency: descriptor.glass?.shadowTransparency
        )
    }
}
