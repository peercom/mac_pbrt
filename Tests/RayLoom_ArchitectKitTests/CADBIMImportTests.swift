import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func importCleanupPolicyDefaultsEnableArchitectureCleanupActions() {
    let policy = CADBIMImportCleanupPolicy()

    #expect(policy.preferredUnit == .meters)
    #expect(policy.contains(.detectUnits))
    #expect(policy.contains(.repairNormals))
    #expect(policy.contains(.detectGlass))
    #expect(policy.glassNameHints.contains("glazing"))
}

@Test func importCleanupPlannerProducesConservativePlanAndWarnings() {
    let policy = CADBIMImportCleanupPolicy(mergeMaterialNameSimilarity: 0.8)
    let summary = CADBIMImportSummary(
        format: .blender,
        sourceName: "Atrium.blend",
        detectedUnit: nil,
        meshCount: 42,
        triangleCount: 180_000,
        materialCount: 50,
        lightCount: 8,
        hiddenObjectCount: 12,
        repeatedGeometryCandidateCount: 30,
        glassMaterialCandidateCount: 4
    )

    let plan = CADBIMImportPlanner().cleanupPlan(for: summary, policy: policy)

    #expect(plan.normalizedUnit == .meters)
    #expect(plan.actions.first == .detectUnits)
    #expect(plan.estimatedMaterialReduction == 9)
    #expect(plan.estimatedInstanceCount == 30)
    #expect(plan.warnings.contains { $0.contains("Unit detection") })
}

@Test func disabledImportCleanupActionsAreOmittedFromPlan() {
    var policy = CADBIMImportCleanupPolicy()
    policy.set(.instanceRepeatedGeometry, enabled: false)
    policy.set(.normalizeToMeters, enabled: false)
    let summary = CADBIMImportSummary(
        format: .gltf,
        sourceName: "Room.glb",
        detectedUnit: .feet,
        triangleCount: 10,
        materialCount: 4,
        repeatedGeometryCandidateCount: 5
    )

    let plan = CADBIMImportPlanner().cleanupPlan(for: summary, policy: policy)

    #expect(!plan.actions.contains(.instanceRepeatedGeometry))
    #expect(plan.normalizedUnit == .feet)
    #expect(plan.estimatedInstanceCount == 0)
}

@Test func packageDecodesLegacyManifestWithDefaultImportCleanupPolicy() throws {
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
      "workspaceMode": "Modeling Review",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    let package = try ArchitecturalProjectPackage.decode(from: json)

    #expect(package.importCleanupPolicy.contains(.normalizeToMeters))
    #expect(package.importCleanupPolicy.hiddenLayerNameHints.contains("reference"))
}
