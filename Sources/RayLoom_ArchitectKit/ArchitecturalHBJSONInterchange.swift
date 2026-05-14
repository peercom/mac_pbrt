import Foundation

public struct ArchitecturalHBJSONInterchangeDocument: Codable, Equatable, Sendable {
    public var type: String
    public var version: Int
    public var project: ArchitecturalHBJSONProject
    public var model: ArchitecturalHBJSONModel
    public var materials: [ArchitecturalHBJSONMaterial]
    public var sensorGrids: [ArchitecturalHBJSONSensorGrid]
    public var analysisProbes: [ArchitecturalHBJSONAnalysisProbe]
    public var weather: ArchitecturalHBJSONWeatherReference?
    public var warnings: [String]

    public init(type: String = "RayLoomArchitectHBJSONInterchange",
                version: Int = 1,
                project: ArchitecturalHBJSONProject,
                model: ArchitecturalHBJSONModel,
                materials: [ArchitecturalHBJSONMaterial],
                sensorGrids: [ArchitecturalHBJSONSensorGrid],
                analysisProbes: [ArchitecturalHBJSONAnalysisProbe],
                weather: ArchitecturalHBJSONWeatherReference? = nil,
                warnings: [String] = []) {
        self.type = type
        self.version = version
        self.project = project
        self.model = model
        self.materials = materials
        self.sensorGrids = sensorGrids
        self.analysisProbes = analysisProbes
        self.weather = weather
        self.warnings = warnings
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

public struct ArchitecturalHBJSONProject: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var clientName: String
    public var units: ArchitecturalUnit
    public var latitude: Double
    public var longitude: Double
    public var elevationMeters: Double
    public var timeZoneIdentifier: String
    public var trueNorthDegrees: Double
    public var projectNorthOffsetDegrees: Double

    public init(project: ArchitecturalProject) {
        self.id = project.id
        self.name = project.name
        self.clientName = project.clientName
        self.units = project.units
        self.latitude = project.location.latitude
        self.longitude = project.location.longitude
        self.elevationMeters = project.location.elevationMeters
        self.timeZoneIdentifier = project.location.timeZoneIdentifier
        self.trueNorthDegrees = project.orientation.trueNorthDegrees
        self.projectNorthOffsetDegrees = project.orientation.projectNorthOffsetDegrees
    }
}

public struct ArchitecturalHBJSONModel: Codable, Equatable, Sendable {
    public var sourceName: String?
    public var sourcePath: String?
    public var format: ArchitecturalImportFormat?
    public var geometryFidelity: CADBIMImportGeometryFidelity?
    public var bounds: CADBIMImportBounds?
    public var meshCount: Int
    public var triangleCount: Int
    public var objectCount: Int
    public var apertureCandidateCount: Int
    public var geometryReferences: [ArchitecturalHBJSONGeometryReference]

    public init(importedScene: ImportedArchitecturalScene?,
                apertureCandidateCount: Int,
                geometryReferences: [ArchitecturalHBJSONGeometryReference]) {
        self.sourceName = importedScene?.sourceName
        self.sourcePath = importedScene?.sourcePath
        self.format = importedScene?.summary.format
        self.geometryFidelity = importedScene?.summary.geometryFidelity
        self.bounds = importedScene?.summary.bounds
        self.meshCount = importedScene?.summary.meshCount ?? 0
        self.triangleCount = importedScene?.summary.triangleCount ?? 0
        self.objectCount = importedScene?.summary.objectPreviews.count ?? 0
        self.apertureCandidateCount = max(0, apertureCandidateCount)
        self.geometryReferences = geometryReferences
    }
}

public struct ArchitecturalHBJSONGeometryReference: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var kind: CADBIMImportedObjectKind
    public var visible: Bool
    public var triangleCount: Int
    public var materialName: String?
    public var assignedMaterialID: UUID?
    public var classification: String

    public init(object: CADBIMImportedObject,
                assignedMaterialID: UUID? = nil,
                classification: String) {
        self.name = object.name
        self.kind = object.kind
        self.visible = object.visible
        self.triangleCount = object.triangleCount
        self.materialName = object.materialName
        self.assignedMaterialID = assignedMaterialID
        self.classification = classification
    }
}

public struct ArchitecturalHBJSONMaterial: Codable, Equatable, Identifiable, Sendable {
    public var id: String { materialID?.uuidString ?? name }
    public var materialID: UUID?
    public var name: String
    public var category: ArchitecturalMaterialCategory?
    public var source: String
    public var baseColor: CADBIMLinearColor?
    public var roughness: Double?
    public var metallic: Double?
    public var opacity: Double?
    public var realWorldWidthMeters: Double?
    public var realWorldHeightMeters: Double?
    public var glass: ArchitecturalGlassProperties?
    public var transmission: Double?
    public var textureReferences: [String]

    public init(material: ArchitecturalMaterialDescriptor) {
        self.materialID = material.id
        self.name = material.name
        self.category = material.category
        self.source = "RayLoom Material Library"
        self.baseColor = nil
        self.roughness = material.glass?.roughness
        self.metallic = nil
        self.opacity = material.glass.map { 1 - $0.transmission }
        self.realWorldWidthMeters = material.realWorldWidthMeters
        self.realWorldHeightMeters = material.realWorldHeightMeters
        self.glass = material.glass
        self.transmission = material.glass?.transmission
        self.textureReferences = []
    }

    public init(importedMaterial: CADBIMImportedMaterial,
                assignedMaterial: ArchitecturalMaterialDescriptor?) {
        self.materialID = assignedMaterial?.id
        self.name = assignedMaterial?.name ?? importedMaterial.name
        self.category = assignedMaterial?.category
        self.source = assignedMaterial == nil ? "Imported CAD/BIM" : "Assigned RayLoom Material"
        self.baseColor = importedMaterial.baseColor
        self.roughness = importedMaterial.roughness ?? assignedMaterial?.glass?.roughness
        self.metallic = importedMaterial.metallic
        self.opacity = importedMaterial.opacity
        self.realWorldWidthMeters = assignedMaterial?.realWorldWidthMeters ?? importedMaterial.realWorldWidthMeters
        self.realWorldHeightMeters = assignedMaterial?.realWorldHeightMeters ?? importedMaterial.realWorldHeightMeters
        self.glass = assignedMaterial?.glass
        self.transmission = importedMaterial.transmission ?? assignedMaterial?.glass?.transmission
        self.textureReferences = importedMaterial.textureReferences
    }
}

public struct ArchitecturalHBJSONSensorGrid: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var originMeters: SIMD3<Double>
    public var uAxis: SIMD3<Double>
    public var vAxis: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var columns: Int
    public var rows: Int
    public var spacingMeters: Double
    public var targetIlluminanceLux: Double
    public var generatedProbeCount: Int

    public init(grid: AnalysisSensorGrid) {
        self.id = grid.id
        self.name = grid.name
        self.originMeters = grid.originMeters
        self.uAxis = grid.uAxis
        self.vAxis = grid.vAxis
        self.normal = grid.normal
        self.columns = max(1, grid.columns)
        self.rows = max(1, grid.rows)
        self.spacingMeters = max(0.05, grid.spacingMeters)
        self.targetIlluminanceLux = max(0, grid.targetIlluminanceLux)
        self.generatedProbeCount = grid.probeCount
    }
}

public struct ArchitecturalHBJSONAnalysisProbe: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var positionMeters: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var targetIlluminanceLux: Double
    public var source: String
    public var sourceGridID: UUID?

    public init(probe: AnalysisProbe) {
        let sourceGridID = probe.tags.first { $0 != "sensor-grid" && UUID(uuidString: $0) != nil }
            .flatMap { UUID(uuidString: $0) }
        self.id = probe.id
        self.name = probe.name
        self.positionMeters = probe.positionMeters
        self.normal = probe.normal
        self.targetIlluminanceLux = probe.targetIlluminanceLux
        self.sourceGridID = sourceGridID
        self.source = sourceGridID == nil ? "Manual" : "Sensor Grid"
    }
}

public struct ArchitecturalHBJSONWeatherReference: Codable, Equatable, Sendable {
    public var sourceName: String
    public var sourcePath: String?
    public var stationName: String
    public var latitude: Double
    public var longitude: Double
    public var elevationMeters: Double
    public var timeZoneOffsetHours: Double
    public var recordCount: Int

    public init(weatherFile: ArchitecturalWeatherFile) {
        self.sourceName = weatherFile.sourceName
        self.sourcePath = weatherFile.sourcePath
        self.stationName = weatherFile.station.displayName
        self.latitude = weatherFile.station.latitude
        self.longitude = weatherFile.station.longitude
        self.elevationMeters = weatherFile.station.elevationMeters
        self.timeZoneOffsetHours = weatherFile.station.timeZoneOffsetHours
        self.recordCount = weatherFile.records.count
    }
}

public struct ArchitecturalHBJSONInterchangeExporter: Sendable {
    public init() {}

    public func document(project: ArchitecturalProject,
                         importedScene: ImportedArchitecturalScene?,
                         materialLibrary: ArchitecturalMaterialLibrary,
                         materialAssignments: ArchitecturalMaterialAssignmentSet,
                         analysisProbeSet: AnalysisProbeSet,
                         weatherFile: ArchitecturalWeatherFile? = nil) -> ArchitecturalHBJSONInterchangeDocument {
        let libraryByID = Dictionary(uniqueKeysWithValues: materialLibrary.materials.map { ($0.id, $0) })
        let geometryReferences = geometryReferences(importedScene: importedScene,
                                                    materialAssignments: materialAssignments,
                                                    libraryByID: libraryByID)
        let materials = materialDocuments(importedScene: importedScene,
                                          materialLibrary: materialLibrary,
                                          materialAssignments: materialAssignments,
                                          libraryByID: libraryByID)
        let apertureCount = geometryReferences.filter { $0.classification == "aperture" }.count
        let warnings = warnings(importedScene: importedScene, analysisProbeSet: analysisProbeSet)

        return ArchitecturalHBJSONInterchangeDocument(
            project: ArchitecturalHBJSONProject(project: project),
            model: ArchitecturalHBJSONModel(importedScene: importedScene,
                                            apertureCandidateCount: apertureCount,
                                            geometryReferences: geometryReferences),
            materials: materials,
            sensorGrids: analysisProbeSet.sensorGrids.map(ArchitecturalHBJSONSensorGrid.init(grid:)),
            analysisProbes: analysisProbeSet.probes.map(ArchitecturalHBJSONAnalysisProbe.init(probe:)),
            weather: weatherFile.map(ArchitecturalHBJSONWeatherReference.init(weatherFile:)),
            warnings: warnings
        )
    }

    private func geometryReferences(importedScene: ImportedArchitecturalScene?,
                                    materialAssignments: ArchitecturalMaterialAssignmentSet,
                                    libraryByID: [UUID: ArchitecturalMaterialDescriptor]) -> [ArchitecturalHBJSONGeometryReference] {
        guard let importedScene else { return [] }
        return importedScene.summary.objectPreviews.map { object in
            let assignedID = materialAssignments.materialID(forImportedObjectName: object.name)
                ?? object.materialName.flatMap { materialAssignments.materialID(forImportedMaterialName: $0) }
            let assignedMaterial = assignedID.flatMap { libraryByID[$0] }
            let classification = classification(object: object, assignedMaterial: assignedMaterial)
            return ArchitecturalHBJSONGeometryReference(object: object,
                                                        assignedMaterialID: assignedID,
                                                        classification: classification)
        }
    }

    private func materialDocuments(importedScene: ImportedArchitecturalScene?,
                                   materialLibrary: ArchitecturalMaterialLibrary,
                                   materialAssignments: ArchitecturalMaterialAssignmentSet,
                                   libraryByID: [UUID: ArchitecturalMaterialDescriptor]) -> [ArchitecturalHBJSONMaterial] {
        var documents = materialLibrary.materials.map(ArchitecturalHBJSONMaterial.init(material:))
        let importedDocuments = (importedScene?.summary.materialPreviews ?? []).map { importedMaterial in
            let assigned = materialAssignments.materialID(forImportedMaterialName: importedMaterial.name)
                .flatMap { libraryByID[$0] }
            return ArchitecturalHBJSONMaterial(importedMaterial: importedMaterial, assignedMaterial: assigned)
        }
        documents.append(contentsOf: importedDocuments)
        return documents
    }

    private func classification(object: CADBIMImportedObject,
                                assignedMaterial: ArchitecturalMaterialDescriptor?) -> String {
        if assignedMaterial?.category == .glass || assignedMaterial?.glass != nil {
            return "aperture"
        }
        let materialName = object.materialName?.lowercased() ?? ""
        if materialName.contains("glass") || materialName.contains("glazing") || materialName.contains("window") {
            return "aperture"
        }
        switch object.kind {
        case .light:
            return "light"
        case .group:
            return "group"
        case .node:
            return "node"
        case .mesh, .object:
            return object.visible ? "opaque_geometry" : "hidden_geometry"
        }
    }

    private func warnings(importedScene: ImportedArchitecturalScene?,
                          analysisProbeSet: AnalysisProbeSet) -> [String] {
        var warnings: [String] = []
        if importedScene == nil {
            warnings.append("No imported CAD/BIM scene is attached; geometryReferences is empty.")
        } else if importedScene?.summary.geometryFidelity != .exactPreview {
            warnings.append("Imported scene geometry is not Exact Preview; exported geometry references may not be renderable.")
        }
        if analysisProbeSet.sensorGrids.isEmpty {
            warnings.append("No sensor grids are authored; annual daylight metrics will only use manual probes.")
        }
        return warnings
    }
}
