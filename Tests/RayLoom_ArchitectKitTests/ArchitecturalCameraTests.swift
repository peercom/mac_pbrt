import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func architecturalCameraFactoryCreatesExpectedPresets() {
    let factory = ArchitecturalCameraFactory()
    let interior = factory.camera(for: .interiorTwoPoint)
    let iso = factory.camera(for: .isometricOverview)

    #expect(interior.projection == .twoPointPerspective)
    #expect(interior.focalLengthMillimeters == 24)
    #expect(interior.bridgeSettings.verticalCorrectionEnabled)
    #expect(iso.projection == .isometric)
    #expect(iso.bridgeSettings.orthographicLike)
}

@Test func architecturalCameraBridgeSettingsClampUnsafeValues() {
    let camera = ArchitecturalCameraDescriptor(
        name: "Wild",
        projection: .perspective,
        focalLengthMillimeters: 800,
        verticalShift: -4,
        horizontalShift: 3
    )

    let settings = camera.bridgeSettings

    #expect(settings.focalLengthMillimeters == 300)
    #expect(settings.verticalShift == -1)
    #expect(settings.horizontalShift == 1)
    #expect(!settings.verticalCorrectionEnabled)
}

@Test func projectAddsAndRemovesCamerasConservatively() {
    var project = ArchitecturalProject(cameras: [
        ArchitecturalCameraDescriptor(name: "Keep")
    ])

    let addedID = project.addCamera(named: "Exterior",
                                    projection: .twoPointPerspective,
                                    focalLengthMillimeters: 35,
                                    verticalShift: 0.05)
    let fallbackID = project.removeCamera(id: addedID)
    let protectedID = project.removeCamera(id: project.cameras[0].id)

    #expect(project.cameras.count == 1)
    #expect(fallbackID == project.cameras[0].id)
    #expect(protectedID == project.cameras[0].id)
}

@Test func cameraScheduleReportExportsMarkdownAndCSV() {
    let project = ArchitecturalProject(
        name: "Museum",
        clientName: "North Studio",
        cameras: [
            ArchitecturalCameraDescriptor(
                name: "Interior Two Point",
                projection: .twoPointPerspective,
                focalLengthMillimeters: 35,
                verticalShift: 0.04,
                horizontalShift: -0.02
            ),
            ArchitecturalCameraDescriptor(
                name: "Iso",
                projection: .isometric,
                focalLengthMillimeters: 500
            )
        ]
    )

    let report = CameraScheduleReportGenerator().report(project: project)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(report.rows.count == 2)
    #expect(report.rows[1].focalLengthMillimeters == 300)
    #expect(markdown.contains("# Museum Camera Schedule"))
    #expect(markdown.contains("| Interior Two Point | Two-Point | 35.0 | -0.02 | 0.04 | On | Perspective |"))
    #expect(markdown.contains("| Iso | Isometric | 300.0 | 0.00 | 0.00 | Off | Parallel |"))
    #expect(csv.contains("camera,projection,focal_length_mm"))
    #expect(csv.contains("Interior Two Point,Two-Point,35.0000,-0.0200,0.0400,true,perspective"))
}

@Test func packageDecodesLegacyManifestWithSelectedDefaultCamera() throws {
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
        "cameras": [
          {
            "id": "00000000-0000-0000-0000-000000000101",
            "name": "Legacy Camera",
            "projection": "twoPointPerspective",
            "focalLengthMillimeters": 35,
            "verticalShift": 0,
            "horizontalShift": 0
          }
        ],
        "renderPresets": [],
        "createdAt": "2025-03-20T12:00:00Z",
        "modifiedAt": "2025-03-20T12:00:00Z"
      },
      "workspaceMode": "Presentation Rendering",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    let package = try ArchitecturalProjectPackage.decode(from: json)

    #expect(package.selectedCameraID == package.project.cameras.first?.id)
}
