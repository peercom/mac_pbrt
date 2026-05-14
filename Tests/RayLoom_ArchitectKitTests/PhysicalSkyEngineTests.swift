import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func clearSkyProducesDirectionalSunForPositiveAltitude() {
    let solar = SolarPosition(
        altitudeDegrees: 45,
        azimuthDegrees: 180,
        projectAzimuthDegrees: 180,
        direction: SIMD3<Double>(0, 0.707, -0.707)
    )

    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())

    #expect(environment.mode == .clearSky)
    #expect(environment.sun != nil)
    #expect((environment.sun?.illuminanceLux ?? 0) > 70_000)
    #expect(environment.skyLuminanceCandelaPerSquareMeter > 4_000)
}

@Test func overcastSkySuppressesDirectSun() {
    let solar = SolarPosition(
        altitudeDegrees: 35,
        azimuthDegrees: 150,
        projectAzimuthDegrees: 150,
        direction: SIMD3<Double>(0.4, 0.57, -0.71)
    )

    let environment = PhysicalSkyEngine().environment(
        for: solar,
        settings: PhysicalSkySettings(mode: .overcastSky, groundAlbedo: 0.35)
    )

    #expect(environment.sun == nil)
    #expect(environment.groundAlbedo == 0.35)
    #expect(environment.skyLuminanceCandelaPerSquareMeter > 1_000)
}

@Test func packageDecodesLegacyManifestWithDefaultSkySettings() throws {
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

    #expect(package.skySettings.mode == .clearSky)
    #expect(package.skySettings.groundAlbedo == 0.2)
}
