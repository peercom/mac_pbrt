import Testing
import Foundation
import RayLoom_Core
@testable import RayLoom_ArchitectKit

@Test func lightingFixtureConvertsCandelaAndDimmingToEffectiveLumens() {
    let fixture = ArchitecturalLightFixture(
        name: "Spot",
        type: .spot,
        group: .interiorLighting,
        intensityValue: 100,
        intensityUnit: .candela,
        dimming: 0.5
    )

    #expect(abs(fixture.effectiveLumens - (100 * 4 * Double.pi * 0.5)) < 0.0001)
}

@Test func defaultLightingPlanIncludesIESFixtureAndLightingGroups() {
    let plan = ArchitecturalLightingPlan()

    #expect(plan.fixtures.contains { $0.type == .iesFixture && $0.iesProfile != nil })
    #expect(plan.fixtures(in: .interiorLighting).isEmpty == false)
    #expect(plan.totalEffectiveLumens > 0)
}

@Test func lightingPlanIsolationRestrictsActiveFixtures() {
    let interior = ArchitecturalLightFixture(
        name: "Interior",
        type: .point,
        group: .interiorLighting,
        intensityValue: 1000,
        intensityUnit: .lumens
    )
    let facade = ArchitecturalLightFixture(
        name: "Facade",
        type: .linear,
        group: .facadeLighting,
        intensityValue: 500,
        intensityUnit: .lumens
    )

    let plan = ArchitecturalLightingPlan(fixtures: [interior, facade], isolatedGroup: .facadeLighting)

    #expect(plan.activeFixtures.map(\.name) == ["Facade"])
    #expect(plan.totalEffectiveLumens == 500)
}

@Test func lightingPlanAddsAndRemovesFixturesConservatively() {
    var plan = ArchitecturalLightingPlan(fixtures: [
        ArchitecturalLightFixture(name: "Keep", type: .point, group: .interiorLighting, intensityValue: 100, intensityUnit: .lumens)
    ])

    let addedID = plan.addFixture(named: "Track Head",
                                  type: .spot,
                                  group: .presentationMoodLighting,
                                  intensityValue: 900,
                                  intensityUnit: .lumens,
                                  kelvin: 2700)
    let fallbackID = plan.removeFixture(id: addedID)
    let protectedID = plan.removeFixture(id: plan.fixtures[0].id)

    #expect(plan.fixtures.count == 1)
    #expect(fallbackID == plan.fixtures[0].id)
    #expect(protectedID == plan.fixtures[0].id)
}

@Test func rendererBridgeConvertsActiveLightingPlanFixturesToIntent() throws {
    let iesURL = try temporaryIESFile()
    let activeFixture = ArchitecturalLightFixture(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000651")!,
        name: "Gallery Downlight",
        type: .iesFixture,
        group: .interiorLighting,
        positionMeters: SIMD3<Double>(1.2, 2.8, -0.4),
        direction: SIMD3<Double>(0.1, -1, 0),
        intensityValue: 950,
        intensityUnit: .lumens,
        kelvin: 3000,
        dimming: 0.5,
        iesProfile: IESProfileReference(displayName: "Wide Beam",
                                         fileBookmark: iesURL.path,
                                         manufacturer: "Acme")
    )
    let mutedFixture = ArchitecturalLightFixture(
        name: "Muted",
        type: .linear,
        group: .presentationMoodLighting,
        intensityValue: 500,
        intensityUnit: .lumens,
        dimming: 0
    )
    let plan = ArchitecturalLightingPlan(fixtures: [activeFixture, mutedFixture])

    let intents = ArchitecturalRendererBridge().lightingIntents(plan)
    let intent = try #require(intents.first)

    #expect(intents.count == 1)
    #expect(intent.id == activeFixture.id)
    #expect(intent.name == "Gallery Downlight")
    #expect(intent.type == .iesFixture)
    #expect(intent.group == .interiorLighting)
    #expect(intent.positionMeters == SIMD3<Double>(1.2, 2.8, -0.4))
    #expect(abs(intent.direction.y + 0.9950371902) < 0.0001)
    #expect(intent.effectiveLumens == 475)
    #expect(intent.colorTemperatureKelvin == 3000)
    #expect(intent.color.red > intent.color.blue)
    #expect(intent.iesProfileName == "Wide Beam")
    #expect(intent.iesProfilePath == iesURL.path)
    #expect(intent.manufacturer == "Acme")
    #expect(intent.photometricProfile?.sourceName == iesURL.lastPathComponent)
    #expect(intent.photometricProfile?.verticalAngles == [0, 45, 90])
    #expect(intent.photometricProfile?.horizontalAngles == [0, 90])
    #expect(intent.photometricProfile?.candelaValues == [200, 160, 80, 180, 120, 60])
    #expect(intent.photometricProfile?.maxCandela == 200)
}

@Test func lightingFixtureDecodesLegacyPlacementDefaults() throws {
    let json = """
    {
      "id": "00000000-0000-0000-0000-000000000653",
      "name": "Legacy Downlight",
      "type": "iesFixture",
      "group": "Interior Lighting",
      "intensityValue": 850,
      "intensityUnit": "lumens",
      "kelvin": 3000,
      "dimming": 1,
      "isolated": false
    }
    """.data(using: .utf8)!

    let fixture = try JSONDecoder().decode(ArchitecturalLightFixture.self, from: json)

    #expect(fixture.positionMeters == SIMD3<Double>(0, 2.7, 0))
    #expect(fixture.direction == SIMD3<Double>(0, -1, 0))
}

@Test func iesPhotometricParserReadsTiltNoneCandelaTable() throws {
    let profile = try IESPhotometricParser().parse(ArchitecturalLightingTestFixtures.sampleIES,
                                                   sourceName: "sample.ies")

    #expect(profile.sourceName == "sample.ies")
    #expect(profile.lampCount == 1)
    #expect(profile.lumensPerLamp == 950)
    #expect(profile.candelaMultiplier == 2)
    #expect(profile.verticalAngles == [0, 45, 90])
    #expect(profile.horizontalAngles == [0, 90])
    #expect(profile.candelaValues == [200, 160, 80, 180, 120, 60])
    #expect(profile.fixtureLumens == 950)
    #expect(profile.maxCandela == 200)
    #expect(profile.width == 0.2)
    #expect(profile.length == 0.2)
    #expect(profile.height == 0.1)
}

@Test func corePhotometricDistributionInterpolatesCandelaTable() {
    let distribution = RayLoomCorePhotometricDistribution(
        format: "IES",
        sourceName: "sample.ies",
        lampCount: 1,
        lumensPerLamp: 950,
        candelaMultiplier: 2,
        verticalAngles: [0, 45, 90],
        horizontalAngles: [0, 90],
        candelaValues: [200, 160, 80, 180, 120, 60],
        maxCandela: 200,
        photometricType: 1,
        unitsType: 1,
        dimensions: [0.2, 0.2, 0.1]
    )

    #expect(distribution.expectedCandelaCount == 6)
    #expect(distribution.hasValidCandelaTable)
    #expect(distribution.candela(horizontalDegrees: 0, verticalDegrees: 0) == 200)
    #expect(distribution.candela(horizontalDegrees: 90, verticalDegrees: 90) == 60)
    #expect(distribution.candela(horizontalDegrees: 45, verticalDegrees: 22.5) == 165)
    #expect(distribution.candela(horizontalDegrees: -10, verticalDegrees: -10) == 200)
    #expect(distribution.candela(horizontalDegrees: 120, verticalDegrees: 120) == 60)
}

@Test func corePhotometricDistributionBuildsCandelaSamplingCDF() throws {
    let distribution = RayLoomCorePhotometricDistribution(
        format: "IES",
        sourceName: "sample.ies",
        lampCount: 1,
        lumensPerLamp: 950,
        candelaMultiplier: 2,
        verticalAngles: [0, 45, 90],
        horizontalAngles: [0, 90],
        candelaValues: [200, 160, 80, 180, 120, 60],
        maxCandela: 200,
        photometricType: 1,
        unitsType: 1,
        dimensions: [0.2, 0.2, 0.1]
    )

    let first = try #require(distribution.sampleCandelaBin(unitSample: 0))
    let middle = try #require(distribution.sampleCandelaBin(unitSample: 0.6))
    let last = try #require(distribution.sampleCandelaBin(unitSample: 1))

    #expect(distribution.totalCandelaWeight == 800)
    #expect(distribution.normalizedCandelaWeights[0] == 0.25)
    #expect(distribution.cumulativeCandelaWeights.last == 1)
    #expect(first.horizontalIndex == 0)
    #expect(first.verticalIndex == 0)
    #expect(first.probability == 0.25)
    #expect(first.candela == 200)
    #expect(middle.horizontalIndex == 1)
    #expect(middle.verticalIndex == 0)
    #expect(middle.candela == 180)
    #expect(last.horizontalIndex == 1)
    #expect(last.verticalIndex == 2)
    #expect(last.candela == 60)
}

@Test func lightingScheduleReportExportsActiveFixturesAsMarkdownAndCSV() {
    let project = ArchitecturalProject(name: "Lobby", clientName: "North Studio")
    let interior = ArchitecturalLightFixture(
        name: "Downlight A",
        type: .iesFixture,
        group: .interiorLighting,
        positionMeters: SIMD3<Double>(1.2, 2.8, -0.4),
        direction: SIMD3<Double>(0.2, -1, 0),
        rangeMeters: 8.5,
        beamAngleDegrees: 52,
        intensityValue: 950,
        intensityUnit: .lumens,
        kelvin: 3000,
        dimming: 0.5,
        iesProfile: IESProfileReference(displayName: "Wide Beam", manufacturer: "Acme")
    )
    let facade = ArchitecturalLightFixture(
        name: "Facade",
        type: .linear,
        group: .facadeLighting,
        intensityValue: 500,
        intensityUnit: .lumens
    )
    let plan = ArchitecturalLightingPlan(fixtures: [interior, facade], isolatedGroup: .interiorLighting)

    let report = LightingScheduleReportGenerator().report(project: project, lightingPlan: plan)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(report.rows.count == 1)
    #expect(report.totalEffectiveLumens == 475)
    #expect(report.rows[0].rangeMeters == 8.5)
    #expect(report.rows[0].beamAngleDegrees == 52)
    #expect(abs(report.rows[0].direction.y + 0.9805806757) < 0.0001)
    #expect(markdown.contains("# Lobby Lighting Schedule"))
    #expect(markdown.contains("- Isolated group: Interior Lighting"))
    #expect(markdown.contains("| Downlight A | iesFixture | Interior Lighting | 1.20, 2.80, -0.40 | 0.20, -0.98, 0.00 | 8.50 | 52.0 | 950.0 lumens | 50% | 3000 | 475 | Wide Beam | Acme |"))
    #expect(csv.contains("fixture,type,group,position_x_m"))
    #expect(csv.contains("Downlight A,iesFixture,Interior Lighting,1.2000,2.8000,-0.4000,0.1961,-0.9806,0.0000,8.5000,52.0000,950.0000,lumens,0.5000,3000.00,475.00,Wide Beam,Acme"))
}

private func temporaryIESFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("ies")
    try ArchitecturalLightingTestFixtures.sampleIES.write(to: url, atomically: true, encoding: .utf8)
    return url
}

private enum ArchitecturalLightingTestFixtures {
    static var sampleIES: String {
        """
        IESNA:LM-63-2002
        [TEST] RayLoom Fixture
        [MANUFAC] Acme
        TILT=NONE
        1 950 2 3 2 1 1 0.2 0.2 0.1
        1 1 50
        0 45 90
        0 90
        100 80 40
        90 60 30
        """
    }
}

@Test func packageDecodesLegacyManifestWithDefaultLightingPlan() throws {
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
      "workspaceMode": "Lighting Analysis",
      "selectedRenderPresetID": null,
      "activeStudyDate": "2025-03-20T12:00:00Z"
    }
    """.data(using: .utf8)!

    let package = try ArchitecturalProjectPackage.decode(from: json)

    #expect(package.lightingPlan.fixtures.isEmpty == false)
    #expect(package.selectedFixtureID != nil)
}
