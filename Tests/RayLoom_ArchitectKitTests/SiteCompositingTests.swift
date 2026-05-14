import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func siteCompositingDefaultsProvideBackplateAndHDRISlots() {
    let context = SiteCompositingContext()

    #expect(context.backgrounds.count == 2)
    #expect(context.selectedBackground?.kind == .sitePhoto)
    #expect(context.backgrounds.contains { $0.kind == .hdri && $0.projection == .equirectangular })
    #expect(context.shadowCatcher.enabled)
}

@Test func siteCompositingClampsCameraMatchAndBackplateControls() {
    let background = SiteBackgroundAsset(
        name: "Reference",
        kind: .backplateImage,
        projection: .planar,
        exposureEV: 1.25,
        rotationDegrees: -30,
        opacity: 4
    )
    let cameraMatch = CameraMatchSettings(
        enabled: true,
        estimatedFocalLengthMillimeters: 500,
        horizonOffset: 4,
        lensShiftX: -4,
        lensShiftY: 2,
        verticalCorrection: 2
    )
    let shadowCatcher = ShadowCatcherSettings(
        opacity: -1,
        groundTint: SIMD3<Double>(1.5, -0.2, 0.5)
    )
    let context = SiteCompositingContext(
        backgrounds: [background],
        selectedBackgroundID: background.id,
        cameraMatch: cameraMatch,
        shadowCatcher: shadowCatcher
    )

    #expect(context.selectedBackground?.rotationDegrees == 330)
    #expect(context.selectedBackground?.opacity == 1)
    #expect(context.cameraMatch.estimatedFocalLengthMillimeters == 300)
    #expect(context.cameraMatch.horizonOffset == 1)
    #expect(context.cameraMatch.lensShiftX == -1)
    #expect(context.cameraMatch.lensShiftY == 1)
    #expect(context.cameraMatch.verticalCorrection == 1)
    #expect(context.shadowCatcher.opacity == 0)
    #expect(context.shadowCatcher.groundTint == SIMD3<Double>(1, 0, 0.5))
}

@Test func siteCompositingAddsAndRemovesBackgroundsConservatively() {
    var context = SiteCompositingContext(backgrounds: [
        SiteBackgroundAsset(name: "Keep", kind: .sitePhoto, projection: .planar)
    ])

    let addedID = context.addBackground(named: "Drone Photo",
                                        kind: .dronePhoto,
                                        projection: .verticalPerspective)
    let fallbackID = context.removeBackground(id: addedID)
    let protectedID = context.removeBackground(id: context.backgrounds[0].id)

    #expect(context.backgrounds.count == 1)
    #expect(fallbackID == context.backgrounds[0].id)
    #expect(protectedID == context.backgrounds[0].id)
    #expect(context.selectedBackgroundID == context.backgrounds[0].id)
}

@Test func siteCompositingScheduleReportExportsMarkdownAndCSV() {
    let project = ArchitecturalProject(name: "Gallery", clientName: "North Studio")
    let active = SiteBackgroundAsset(
        name: "Courtyard Photo",
        kind: .sitePhoto,
        projection: .planar,
        securityBookmark: "bookmark",
        exposureEV: -0.5,
        rotationDegrees: 370,
        opacity: 0.8
    )
    let hdri = SiteBackgroundAsset(name: "Evening HDRI", kind: .hdri, projection: .equirectangular)
    let context = SiteCompositingContext(
        backgrounds: [active, hdri],
        selectedBackgroundID: active.id,
        cameraMatch: CameraMatchSettings(enabled: true,
                                         estimatedFocalLengthMillimeters: 35,
                                         horizonOffset: -0.1,
                                         verticalCorrection: 0.8),
        shadowCatcher: ShadowCatcherSettings(enabled: true, opacity: 0.6)
    )

    let report = SiteCompositingScheduleReportGenerator().report(project: project, siteCompositing: context)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(report.rows.count == 2)
    #expect(markdown.contains("# Gallery Site Compositing Schedule"))
    #expect(markdown.contains("- Camera match: On"))
    #expect(markdown.contains("| Yes | Courtyard Photo | Site Photo | Planar | -0.50 | 10.0 | 80% | Yes |"))
    #expect(csv.contains("active,background,kind,projection,exposure_ev"))
    #expect(csv.contains("true,Courtyard Photo,Site Photo,Planar,-0.5000,10.0000,0.8000,true,true,35.0000,-0.1000,0.8000,true,0.6000"))
}

@Test func packageDecodesLegacyManifestWithDefaultSiteCompositing() throws {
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
      "workspaceMode": "Site Compositing",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    let package = try ArchitecturalProjectPackage.decode(from: json)

    #expect(package.siteCompositing.backgrounds.count == 2)
    #expect(package.siteCompositing.selectedBackground?.name == "Site Backplate")
    #expect(package.siteCompositing.cameraMatch.enabled == false)
}
