import Foundation

public struct ArchitecturalProjectPackage: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let projectFileName = "project.json"

    public var formatVersion: Int
    public var project: ArchitecturalProject
    public var workspaceMode: ArchitecturalWorkspaceMode
    public var selectedRenderPresetID: UUID?
    public var selectedCameraID: UUID?
    public var activeStudyDate: Date
    public var skySettings: PhysicalSkySettings
    public var sunStudy: SunStudyConfiguration
    public var renderQueue: ArchitecturalRenderQueue
    public var materialLibrary: ArchitecturalMaterialLibrary
    public var materialAssignments: ArchitecturalMaterialAssignmentSet
    public var selectedMaterialID: UUID?
    public var lightingPlan: ArchitecturalLightingPlan
    public var selectedFixtureID: UUID?
    public var analysisProbeSet: AnalysisProbeSet
    public var selectedAnalysisProbeID: UUID?
    public var siteCompositing: SiteCompositingContext
    public var importCleanupPolicy: CADBIMImportCleanupPolicy
    public var importedScene: ImportedArchitecturalScene?
    public var importedScenes: [ImportedArchitecturalScene]
    public var weatherFile: ArchitecturalWeatherFile?

    public init(formatVersion: Int = ArchitecturalProjectPackage.currentVersion,
                project: ArchitecturalProject = ArchitecturalProject(),
                workspaceMode: ArchitecturalWorkspaceMode = .daylightStudy,
                selectedRenderPresetID: UUID? = ArchitecturalRenderPreset.defaults.first?.id,
                selectedCameraID: UUID? = nil,
                activeStudyDate: Date = Date(),
                skySettings: PhysicalSkySettings = PhysicalSkySettings(),
                sunStudy: SunStudyConfiguration = SunStudyConfiguration(),
                renderQueue: ArchitecturalRenderQueue = ArchitecturalRenderQueue(),
                materialLibrary: ArchitecturalMaterialLibrary = ArchitecturalMaterialLibrary(),
                materialAssignments: ArchitecturalMaterialAssignmentSet = ArchitecturalMaterialAssignmentSet(),
                selectedMaterialID: UUID? = ArchitecturalMaterialLibrary.defaults.first?.id,
                lightingPlan: ArchitecturalLightingPlan = ArchitecturalLightingPlan(),
                selectedFixtureID: UUID? = ArchitecturalLightingPlan.defaults.first?.id,
                analysisProbeSet: AnalysisProbeSet = AnalysisProbeSet(),
                selectedAnalysisProbeID: UUID? = AnalysisProbeSet.defaults.first?.id,
                siteCompositing: SiteCompositingContext = SiteCompositingContext(),
                importCleanupPolicy: CADBIMImportCleanupPolicy = CADBIMImportCleanupPolicy(),
                importedScene: ImportedArchitecturalScene? = nil,
                importedScenes: [ImportedArchitecturalScene] = [],
                weatherFile: ArchitecturalWeatherFile? = nil) {
        self.formatVersion = formatVersion
        self.project = project
        self.workspaceMode = workspaceMode
        self.selectedRenderPresetID = selectedRenderPresetID
        self.selectedCameraID = selectedCameraID ?? project.cameras.first?.id
        self.activeStudyDate = activeStudyDate
        self.skySettings = skySettings
        self.sunStudy = sunStudy
        self.renderQueue = renderQueue
        self.materialLibrary = materialLibrary
        self.materialAssignments = materialAssignments
        self.selectedMaterialID = selectedMaterialID
        self.lightingPlan = lightingPlan
        self.selectedFixtureID = selectedFixtureID
        self.analysisProbeSet = analysisProbeSet
        self.selectedAnalysisProbeID = selectedAnalysisProbeID
        self.siteCompositing = siteCompositing
        self.importCleanupPolicy = importCleanupPolicy
        self.importedScene = importedScene
        self.importedScenes = importedScenes.isEmpty && importedScene != nil
            ? [importedScene].compactMap { $0 }
            : importedScenes
        self.weatherFile = weatherFile
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> ArchitecturalProjectPackage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let package = try decoder.decode(ArchitecturalProjectPackage.self, from: data)
        guard package.formatVersion <= currentVersion else {
            throw ArchitecturalProjectPackageError.unsupportedVersion(package.formatVersion)
        }
        return package
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion
        case project
        case workspaceMode
        case selectedRenderPresetID
        case selectedCameraID
        case activeStudyDate
        case skySettings
        case sunStudy
        case renderQueue
        case materialLibrary
        case materialAssignments
        case selectedMaterialID
        case lightingPlan
        case selectedFixtureID
        case analysisProbeSet
        case selectedAnalysisProbeID
        case siteCompositing
        case importCleanupPolicy
        case importedScene
        case importedScenes
        case weatherFile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        self.project = try container.decode(ArchitecturalProject.self, forKey: .project)
        self.workspaceMode = try container.decode(ArchitecturalWorkspaceMode.self, forKey: .workspaceMode)
        self.selectedRenderPresetID = try container.decodeIfPresent(UUID.self, forKey: .selectedRenderPresetID)
        self.selectedCameraID = try container.decodeIfPresent(UUID.self, forKey: .selectedCameraID) ?? self.project.cameras.first?.id
        self.activeStudyDate = try container.decode(Date.self, forKey: .activeStudyDate)
        self.skySettings = try container.decodeIfPresent(PhysicalSkySettings.self, forKey: .skySettings) ?? PhysicalSkySettings()
        self.sunStudy = try container.decodeIfPresent(SunStudyConfiguration.self, forKey: .sunStudy) ?? SunStudyConfiguration()
        self.renderQueue = try container.decodeIfPresent(ArchitecturalRenderQueue.self, forKey: .renderQueue) ?? ArchitecturalRenderQueue()
        self.materialLibrary = try container.decodeIfPresent(ArchitecturalMaterialLibrary.self, forKey: .materialLibrary) ?? ArchitecturalMaterialLibrary()
        self.materialAssignments = try container.decodeIfPresent(ArchitecturalMaterialAssignmentSet.self, forKey: .materialAssignments) ?? ArchitecturalMaterialAssignmentSet()
        self.selectedMaterialID = try container.decodeIfPresent(UUID.self, forKey: .selectedMaterialID) ?? self.materialLibrary.materials.first?.id
        self.lightingPlan = try container.decodeIfPresent(ArchitecturalLightingPlan.self, forKey: .lightingPlan) ?? ArchitecturalLightingPlan()
        self.selectedFixtureID = try container.decodeIfPresent(UUID.self, forKey: .selectedFixtureID) ?? self.lightingPlan.fixtures.first?.id
        self.analysisProbeSet = try container.decodeIfPresent(AnalysisProbeSet.self, forKey: .analysisProbeSet) ?? AnalysisProbeSet()
        self.selectedAnalysisProbeID = try container.decodeIfPresent(UUID.self, forKey: .selectedAnalysisProbeID) ?? self.analysisProbeSet.probes.first?.id
        self.siteCompositing = try container.decodeIfPresent(SiteCompositingContext.self, forKey: .siteCompositing) ?? SiteCompositingContext()
        self.importCleanupPolicy = try container.decodeIfPresent(CADBIMImportCleanupPolicy.self, forKey: .importCleanupPolicy) ?? CADBIMImportCleanupPolicy()
        self.importedScene = try container.decodeIfPresent(ImportedArchitecturalScene.self, forKey: .importedScene)
        let decodedScenes = try container.decodeIfPresent([ImportedArchitecturalScene].self, forKey: .importedScenes) ?? []
        self.importedScenes = decodedScenes.isEmpty && self.importedScene != nil
            ? [self.importedScene].compactMap { $0 }
            : decodedScenes
        self.weatherFile = try container.decodeIfPresent(ArchitecturalWeatherFile.self, forKey: .weatherFile)
    }
}

public enum ArchitecturalProjectPackageError: Error, Equatable, LocalizedError {
    case missingProjectManifest
    case unsupportedVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .missingProjectManifest:
            return "The RayLoom Architect project package is missing project.json."
        case .unsupportedVersion(let version):
            return "RayLoom Architect project version \(version) is newer than this app can read."
        }
    }
}
