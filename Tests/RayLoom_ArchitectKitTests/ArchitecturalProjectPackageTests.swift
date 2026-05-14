import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func projectPackageRoundTripsStableJSONManifest() throws {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(
        name: "Museum Daylight Study",
        clientName: "RayLoom Studio",
        location: GeoLocation(latitude: 52.52, longitude: 13.405, elevationMeters: 34, timeZoneIdentifier: "Europe/Berlin"),
        orientation: ProjectOrientation(trueNorthDegrees: 12, projectNorthOffsetDegrees: 5),
        units: .centimeters,
        createdAt: date,
        modifiedAt: date
    )
    let package = ArchitecturalProjectPackage(
        project: project,
        workspaceMode: .presentationRendering,
        selectedRenderPresetID: project.renderPresets.last?.id,
        activeStudyDate: date,
        materialAssignments: ArchitecturalMaterialAssignmentSet(assignments: [
            ArchitecturalMaterialAssignment(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000731")!,
                scope: .importedMaterialName,
                sourceName: "Imported Concrete",
                materialID: ArchitecturalMaterialLibrary.defaults[0].id
            )
        ])
    )

    let decoded = try ArchitecturalProjectPackage.decode(from: package.encodedData())

    #expect(decoded == package)
    #expect(decoded.project.location.timeZoneIdentifier == "Europe/Berlin")
    #expect(decoded.workspaceMode == .presentationRendering)
    #expect(decoded.materialAssignments.assignments.count == 1)
}

@Test func projectPackageRejectsFutureVersions() throws {
    let json = """
    {
      "formatVersion": 999,
      "project": {
        "id": "00000000-0000-0000-0000-000000000001",
        "name": "Future",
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
      "workspaceMode": "Daylight Study",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    #expect(throws: ArchitecturalProjectPackageError.unsupportedVersion(999)) {
        _ = try ArchitecturalProjectPackage.decode(from: json)
    }
}

@Test func packageDecodesLegacyManifestWithDefaultMaterialAssignments() throws {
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
      "workspaceMode": "Daylight Study",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    let package = try ArchitecturalProjectPackage.decode(from: json)

    #expect(package.materialAssignments.assignments.isEmpty)
}
