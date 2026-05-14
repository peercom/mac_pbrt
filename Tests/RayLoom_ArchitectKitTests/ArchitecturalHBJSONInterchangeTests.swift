import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func hbjsonInterchangeExportsProjectGeometryMaterialsGridsAndWeather() throws {
    let glassID = UUID(uuidString: "00000000-0000-0000-0000-000000000A01")!
    let project = ArchitecturalProject(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000A02")!,
        name: "Daylight Lab",
        clientName: "North Office",
        location: GeoLocation(latitude: 52.52,
                              longitude: 13.405,
                              elevationMeters: 34,
                              timeZoneIdentifier: "Europe/Berlin"),
        orientation: ProjectOrientation(trueNorthDegrees: 12, projectNorthOffsetDegrees: 4),
        units: .meters
    )
    let glass = ArchitecturalMaterialDescriptor(
        id: glassID,
        name: "Assigned Low Iron",
        category: .glass,
        glass: .preset(.lowIron)
    )
    let materialLibrary = ArchitecturalMaterialLibrary(materials: [
        glass,
        ArchitecturalMaterialDescriptor(name: "White Wall", category: .plaster)
    ])
    let assignments = ArchitecturalMaterialAssignmentSet(assignments: [
        ArchitecturalMaterialAssignment(scope: .importedMaterialName,
                                        sourceName: "Source Glass",
                                        materialID: glassID)
    ])
    let importedScene = ImportedArchitecturalScene(
        sourceName: "lab.glb",
        sourcePath: "/tmp/lab.glb",
        summary: CADBIMImportSummary(
            format: .gltf,
            sourceName: "lab.glb",
            geometryFidelity: .exactPreview,
            bounds: CADBIMImportBounds(minX: -1, minY: 0, minZ: -2, maxX: 5, maxY: 3, maxZ: 4),
            materialPreviews: [
                CADBIMImportedMaterial(name: "Source Glass",
                                       baseColor: CADBIMLinearColor(red: 0.6, green: 0.8, blue: 0.95, alpha: 0.5),
                                       roughness: 0.02,
                                       opacity: 0.45,
                                       transmission: 0.75)
            ],
            objectPreviews: [
                CADBIMImportedObject(name: "Curtain Wall", kind: .object, triangleCount: 12, materialName: "Source Glass"),
                CADBIMImportedObject(name: "Floor", kind: .mesh, triangleCount: 2, materialName: "Concrete")
            ],
            meshCount: 2,
            triangleCount: 14,
            materialCount: 2
        ),
        cleanupPlan: CADBIMImportCleanupPlan(
            source: CADBIMImportSummary(format: .gltf, sourceName: "lab.glb"),
            actions: [],
            normalizedUnit: .meters,
            estimatedMaterialReduction: 0,
            estimatedInstanceCount: 0,
            warnings: []
        )
    )
    var probeSet = AnalysisProbeSet(probes: [
        AnalysisProbe(name: "Manual Desk", positionMeters: SIMD3<Double>(0, 0.8, 0))
    ])
    let gridID = probeSet.addSensorGrid(named: "Workplane", columns: 2, rows: 2, spacingMeters: 0.75)
    let weather = ArchitecturalWeatherFile(
        sourceName: "Berlin.epw",
        station: ArchitecturalWeatherStation(city: "Berlin",
                                             country: "DEU",
                                             stationID: "103840",
                                             latitude: 52.47,
                                             longitude: 13.4,
                                             timeZoneOffsetHours: 1,
                                             elevationMeters: 49),
        records: [
            ArchitecturalWeatherRecord(year: 2026, month: 1, day: 1, hour: 1)
        ]
    )

    let document = ArchitecturalHBJSONInterchangeExporter().document(
        project: project,
        importedScene: importedScene,
        materialLibrary: materialLibrary,
        materialAssignments: assignments,
        analysisProbeSet: probeSet,
        weatherFile: weather
    )

    #expect(document.type == "RayLoomArchitectHBJSONInterchange")
    #expect(document.project.name == "Daylight Lab")
    #expect(document.model.sourceName == "lab.glb")
    #expect(document.model.geometryFidelity == .exactPreview)
    #expect(document.model.apertureCandidateCount == 1)
    #expect(document.model.geometryReferences.first?.classification == "aperture")
    #expect(document.materials.contains { $0.name == "Assigned Low Iron" && $0.transmission == 0.92 })
    #expect(document.materials.contains { $0.name == "Assigned Low Iron" && $0.source == "Assigned RayLoom Material" })
    #expect(document.sensorGrids.count == 1)
    #expect(document.sensorGrids.first?.id == gridID)
    #expect(document.analysisProbes.filter { $0.source == "Sensor Grid" }.count == 4)
    #expect(document.weather?.sourceName == "Berlin.epw")
    #expect(document.warnings.isEmpty)

    let json = String(data: try document.encodedData(), encoding: .utf8)!
    #expect(json.contains("\"RayLoomArchitectHBJSONInterchange\""))
    #expect(json.contains("\"sensorGrids\""))
    #expect(json.contains("\"aperture\""))
}

@Test func hbjsonInterchangeReportsMissingGeometryAndGridsAsWarnings() {
    let document = ArchitecturalHBJSONInterchangeExporter().document(
        project: ArchitecturalProject(name: "Empty Export"),
        importedScene: nil,
        materialLibrary: ArchitecturalMaterialLibrary(),
        materialAssignments: ArchitecturalMaterialAssignmentSet(),
        analysisProbeSet: AnalysisProbeSet(probes: [
            AnalysisProbe(name: "Manual", positionMeters: SIMD3<Double>(0, 0.8, 0))
        ])
    )

    #expect(document.model.geometryReferences.isEmpty)
    #expect(document.sensorGrids.isEmpty)
    #expect(document.warnings.contains("No imported CAD/BIM scene is attached; geometryReferences is empty."))
    #expect(document.warnings.contains("No sensor grids are authored; annual daylight metrics will only use manual probes."))
}
