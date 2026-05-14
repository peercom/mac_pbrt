import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func defaultMaterialLibraryIncludesRealWorldScaledGlassAndFavorites() {
    let library = ArchitecturalMaterialLibrary()

    #expect(library.materials.contains { $0.category == .glass && $0.glass != nil })
    #expect(library.materials.contains { $0.favorite })
    #expect(library.materials.allSatisfy { $0.realWorldWidthMeters > 0 && $0.realWorldHeightMeters > 0 })
}

@Test func glassPresetsExposeArchitectureFriendlyOpticalParameters() {
    let lowIron = ArchitecturalGlassProperties.preset(.lowIron)
    let frosted = ArchitecturalGlassProperties.preset(.frosted)

    #expect(lowIron.transmission > frosted.transmission)
    #expect(frosted.roughness > lowIron.roughness)
    #expect(lowIron.shadowTransparency > 0.8)
}

@Test func materialLibraryTracksMostRecentMaterial() {
    var library = ArchitecturalMaterialLibrary()
    let targetID = library.materials[1].id

    library.markRecentlyUsed(targetID)

    #expect(library.materials.first { $0.id == targetID }?.recentlyUsed == true)
    #expect(library.materials.filter(\.recentlyUsed).count == 1)
}

@Test func materialLibraryAddsAndRemovesMaterialsConservatively() {
    var library = ArchitecturalMaterialLibrary(materials: [
        ArchitecturalMaterialDescriptor(name: "Keep", category: .concrete)
    ])

    let addedID = library.addMaterial(named: "Walnut Slats",
                                      category: .wood,
                                      realWorldWidthMeters: 2,
                                      realWorldHeightMeters: 0.12)
    let fallbackID = library.removeMaterial(id: addedID)
    let protectedID = library.removeMaterial(id: library.materials[0].id)

    #expect(library.materials.count == 1)
    #expect(fallbackID == library.materials[0].id)
    #expect(protectedID == library.materials[0].id)
}

@Test func materialAssignmentsUpsertAndClearImportedBindings() {
    let concreteID = UUID(uuidString: "00000000-0000-0000-0000-000000000801")!
    let plasterID = UUID(uuidString: "00000000-0000-0000-0000-000000000802")!
    var assignments = ArchitecturalMaterialAssignmentSet()

    let firstID = assignments.assignImportedMaterial(named: "Material_004", to: concreteID)
    let secondID = assignments.assignImportedMaterial(named: "material_004", to: plasterID)
    assignments.assignImportedObject(named: "Feature Wall", to: concreteID)

    #expect(firstID == secondID)
    #expect(assignments.assignments.count == 2)
    #expect(assignments.materialID(forImportedMaterialName: "MATERIAL_004") == plasterID)
    #expect(assignments.materialID(forImportedObjectName: "feature wall") == concreteID)

    assignments.clearImportedMaterial(named: "material_004")
    assignments.clearImportedObject(named: "FEATURE WALL")

    #expect(assignments.assignments.isEmpty)
}

@Test func materialAssignmentsReportMissingTargetsAndStaleSources() {
    let concreteID = UUID(uuidString: "00000000-0000-0000-0000-000000000803")!
    let deletedMaterialID = UUID(uuidString: "00000000-0000-0000-0000-000000000804")!
    let library = ArchitecturalMaterialLibrary(materials: [
        ArchitecturalMaterialDescriptor(id: concreteID, name: "Concrete", category: .concrete)
    ])
    var assignments = ArchitecturalMaterialAssignmentSet(assignments: [
        ArchitecturalMaterialAssignment(scope: .importedMaterialName,
                                        sourceName: "Source Concrete",
                                        materialID: concreteID),
        ArchitecturalMaterialAssignment(scope: .importedObjectName,
                                        sourceName: "Deleted Wall",
                                        materialID: deletedMaterialID)
    ])
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "Cleaned.glb",
        materialPreviews: [CADBIMImportedMaterial(name: "Source Concrete")],
        objectPreviews: [CADBIMImportedObject(name: "Existing Wall", kind: .mesh)]
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "Cleaned.glb",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary,
                                                       policy: CADBIMImportCleanupPolicy())
    )

    let issues = assignments.validationIssues(materialLibrary: library, importedScene: importedScene)
    let report = MaterialScheduleReportGenerator().report(project: ArchitecturalProject(name: "Cleanup"),
                                                          materialLibrary: library,
                                                          materialAssignments: assignments,
                                                          importedScene: importedScene)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(issues.count == 2)
    #expect(issues.contains { $0.issue == .missingMaterial && $0.assignment.sourceName == "Deleted Wall" })
    #expect(issues.contains { $0.issue == .missingSource && $0.assignment.sourceName == "Deleted Wall" })
    #expect(report.assignmentIssueRows.count == 2)
    #expect(markdown.contains("## Assignment Issues"))
    #expect(markdown.contains("| missingMaterial | importedObjectName | Deleted Wall | Missing Material |"))
    #expect(markdown.contains("| missingSource | importedObjectName | Deleted Wall | Missing Material |"))
    #expect(csv.contains("assignment_issues\nissue,scope,source,target_material"))
    #expect(csv.contains("missingMaterial,importedObjectName,Deleted Wall,Missing Material"))
    #expect(csv.contains("missingSource,importedObjectName,Deleted Wall,Missing Material"))

    let prunedCount = assignments.pruneInvalidAssignments(materialLibrary: library, importedScene: importedScene)

    #expect(prunedCount == 1)
    #expect(assignments.assignments.count == 1)
    #expect(assignments.materialID(forImportedMaterialName: "source concrete") == concreteID)
    #expect(assignments.validationIssues(materialLibrary: library, importedScene: importedScene).isEmpty)
}

@Test func materialScheduleReportExportsMarkdownAndCSV() {
    let project = ArchitecturalProject(name: "Gallery", clientName: "North Studio")
    var library = ArchitecturalMaterialLibrary(materials: [
        ArchitecturalMaterialDescriptor(
            name: "Low Iron Glass",
            category: .glass,
            realWorldWidthMeters: 1.2,
            realWorldHeightMeters: 2.4,
            textureRotationDegrees: 15,
            manufacturerTag: "Acme",
            favorite: true,
            recentlyUsed: true,
            glass: .preset(.lowIron)
        )
    ])
    library.markRecentlyUsed(library.materials[0].id)
    let materialID = library.materials[0].id
    let assignments = ArchitecturalMaterialAssignmentSet(assignments: [
        ArchitecturalMaterialAssignment(scope: .importedMaterialName,
                                        sourceName: "Material_004",
                                        materialID: materialID),
        ArchitecturalMaterialAssignment(scope: .importedObjectName,
                                        sourceName: "Curtain Wall",
                                        materialID: materialID)
    ])
    let importSummary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "Gallery.glb",
        materialPreviews: [
            CADBIMImportedMaterial(name: "Material_004"),
            CADBIMImportedMaterial(name: "Unassigned Paint")
        ],
        objectPreviews: [
            CADBIMImportedObject(name: "Curtain Wall",
                                 kind: .mesh,
                                 triangleCount: 128,
                                 materialName: "Material_004"),
            CADBIMImportedObject(name: "Loose Chair",
                                 kind: .mesh,
                                 triangleCount: 42,
                                 materialName: "Unassigned Paint")
        ]
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "Gallery.glb",
        summary: importSummary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: importSummary,
                                                       policy: CADBIMImportCleanupPolicy())
    )

    let report = MaterialScheduleReportGenerator().report(project: project,
                                                          materialLibrary: library,
                                                          materialAssignments: assignments,
                                                          importedScene: importedScene)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(report.rows.count == 1)
    #expect(report.assignmentRows.count == 2)
    #expect(report.sourceCoverageRows.count == 4)
    #expect(report.coverageSummary.materialSourceCount == 2)
    #expect(report.coverageSummary.mappedMaterialSourceCount == 1)
    #expect(report.coverageSummary.objectSourceCount == 2)
    #expect(report.coverageSummary.mappedObjectSourceCount == 1)
    #expect(report.coverageSummary.triangleSourceCount == 170)
    #expect(report.coverageSummary.mappedTriangleSourceCount == 128)
    #expect(markdown.contains("# Gallery Material Schedule"))
    #expect(markdown.contains("- Assignments: 2"))
    #expect(markdown.contains("- Import sources: 4"))
    #expect(markdown.contains("- Import coverage: 50%"))
    #expect(markdown.contains("- Triangle coverage: 75%"))
    #expect(markdown.contains("| Low Iron Glass | glass | 1.200 x 2.400 | 15.0 | Acme | Yes | Yes | lowIron |"))
    #expect(markdown.contains("| importedMaterialName | Material_004 | Low Iron Glass | glass |"))
    #expect(markdown.contains("| importedObjectName | Curtain Wall | Low Iron Glass | glass |"))
    #expect(markdown.contains("## Import Coverage"))
    #expect(markdown.contains("| importedMaterialName | Unassigned Paint | No |  |  |  |"))
    #expect(markdown.contains("| importedObjectName | Loose Chair | No |  |  | 42 |"))
    #expect(csv.contains("material,category,width_m,height_m,rotation_degrees"))
    #expect(csv.contains("Low Iron Glass,glass,1.2000,2.4000,15.00,Acme,true,true,lowIron"))
    #expect(csv.contains("assignments\nscope,source,target_material,category"))
    #expect(csv.contains("importedMaterialName,Material_004,Low Iron Glass,glass"))
    #expect(csv.contains("import_coverage\nscope,source,assigned,target_material,category,triangles"))
    #expect(csv.contains("importedObjectName,Curtain Wall,true,Low Iron Glass,glass,128"))
    #expect(csv.contains("importedObjectName,Loose Chair,false,,,42"))
}

@Test func materialScheduleReportEscapesCADBIMReportNames() {
    let materialID = UUID(uuidString: "00000000-0000-0000-0000-000000000901")!
    let project = ArchitecturalProject(name: "Atrium, West", clientName: "Client \"A\"")
    let library = ArchitecturalMaterialLibrary(materials: [
        ArchitecturalMaterialDescriptor(id: materialID,
                                        name: "Glass | Low, \"Iron\"",
                                        category: .glass,
                                        manufacturerTag: "Maker, Inc.",
                                        glass: .preset(.lowIron))
    ])
    let assignments = ArchitecturalMaterialAssignmentSet(assignments: [
        ArchitecturalMaterialAssignment(scope: .importedMaterialName,
                                        sourceName: "Material, 004",
                                        materialID: materialID),
        ArchitecturalMaterialAssignment(scope: .importedObjectName,
                                        sourceName: "Lobby \"Curtain\"\nWall",
                                        materialID: materialID)
    ])
    let importSummary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "Atrium.glb",
        materialPreviews: [CADBIMImportedMaterial(name: "Material, 004")],
        objectPreviews: [
            CADBIMImportedObject(name: "Lobby \"Curtain\"\nWall",
                                 kind: .mesh,
                                 triangleCount: 12,
                                 materialName: "Material, 004")
        ]
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "Atrium.glb",
        summary: importSummary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: importSummary,
                                                       policy: CADBIMImportCleanupPolicy())
    )

    let report = MaterialScheduleReportGenerator().report(
        project: project,
        materialLibrary: library,
        materialAssignments: assignments,
        importedScene: importedScene
    )
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(markdown.contains("| Glass \\| Low, \"Iron\" | glass |"))
    #expect(markdown.contains("| importedObjectName | Lobby \"Curtain\"<br>Wall | Glass \\| Low, \"Iron\" | glass |"))
    #expect(csv.contains("\"Glass | Low, \"\"Iron\"\"\",glass,1.0000,1.0000,0.00,\"Maker, Inc.\""))
    #expect(csv.contains("importedMaterialName,\"Material, 004\",\"Glass | Low, \"\"Iron\"\"\",glass"))
    #expect(csv.contains("importedObjectName,\"Lobby \"\"Curtain\"\"\nWall\",\"Glass | Low, \"\"Iron\"\"\",glass"))
    #expect(csv.contains("importedObjectName,\"Lobby \"\"Curtain\"\"\nWall\",true,\"Glass | Low, \"\"Iron\"\"\",glass,12"))
}

@Test func packageDecodesLegacyManifestWithDefaultMaterialLibrary() throws {
    let json = """
    {
      "formatVersion": 1,
      "project": {
        "id": "00000000-0000-0000-0000-000000000001",
        "name": "Legacy",
        "clientName": "",
        "location": {
          "latitude": 0,
          "longitude": 0,
          "elevationMeters": 0,
          "timeZoneIdentifier": "UTC"
        },
        "orientation": {
          "trueNorthDegrees": 0,
          "projectNorthOffsetDegrees": 0
        },
        "units": "meters",
        "cameras": [],
        "renderPresets": [],
        "createdAt": "2025-03-20T12:00:00Z",
        "modifiedAt": "2025-03-20T12:00:00Z"
      },
      "workspaceMode": "Material Assignment",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    let package = try ArchitecturalProjectPackage.decode(from: json)

    #expect(package.materialLibrary.materials.isEmpty == false)
    #expect(package.selectedMaterialID != nil)
}
