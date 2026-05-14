import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func analysisProbeEvaluatorCombinesDirectSunAndSkyIlluminance() {
    let probe = AnalysisProbe(
        name: "Desk",
        positionMeters: SIMD3<Double>(1, 0.8, 2),
        normal: SIMD3<Double>(0, 1, 0),
        targetIlluminanceLux: 500
    )
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(
            direction: SIMD3<Double>(0, 1, 0),
            illuminanceLux: 50_000,
            colorTemperatureKelvin: 5_500
        ),
        skyLuminanceCandelaPerSquareMeter: 1_000,
        groundAlbedo: 0.2,
        exposureEV: 0
    )

    let reading = AnalysisProbeEvaluator().reading(for: probe, environment: environment)

    #expect(reading.directIlluminanceLux == 50_000)
    #expect(reading.skyIlluminanceLux > 3_000)
    #expect(reading.totalIlluminanceLux > 53_000)
    #expect(reading.targetRatio > 100)
}

@Test func verticalProbeReceivesNoDirectSunFromOppositeSideAndPartialSky() {
    let probe = AnalysisProbe(
        name: "North Facade",
        positionMeters: SIMD3<Double>(0, 1.5, -2),
        normal: SIMD3<Double>(0, 0, 1)
    )
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(
            direction: SIMD3<Double>(0, 0, -1),
            illuminanceLux: 80_000,
            colorTemperatureKelvin: 5_800
        ),
        skyLuminanceCandelaPerSquareMeter: 2_000,
        groundAlbedo: 0.2,
        exposureEV: 0
    )

    let reading = AnalysisProbeEvaluator().reading(for: probe, environment: environment)

    #expect(reading.directIlluminanceLux == 0)
    #expect(reading.skyIlluminanceLux > 3_000)
    #expect(reading.skyIlluminanceLux < 3_200)
}

@Test func analysisProbeEvaluatorIncludesArchitecturalFixtureIlluminance() {
    let probe = AnalysisProbe(
        name: "Workplane",
        positionMeters: SIMD3<Double>(0, 0.8, 0),
        normal: SIMD3<Double>(0, 1, 0),
        targetIlluminanceLux: 300
    )
    let environment = EnvironmentLightingDescriptor(
        mode: .overcastSky,
        sun: nil,
        skyLuminanceCandelaPerSquareMeter: 0,
        groundAlbedo: 0.2,
        exposureEV: 0
    )
    let fixture = ArchitecturalLightFixture(
        name: "Aimed Downlight",
        type: .spot,
        group: .interiorLighting,
        positionMeters: SIMD3<Double>(0, 2.8, 0),
        direction: SIMD3<Double>(0, -1, 0),
        rangeMeters: 5,
        beamAngleDegrees: 42,
        intensityValue: 900,
        intensityUnit: .lumens
    )
    let awayFixture = ArchitecturalLightFixture(
        name: "Aimed Away",
        type: .spot,
        group: .interiorLighting,
        positionMeters: SIMD3<Double>(0, 2.8, 0),
        direction: SIMD3<Double>(1, 0, 0),
        rangeMeters: 5,
        beamAngleDegrees: 20,
        intensityValue: 900,
        intensityUnit: .lumens
    )

    let aimed = AnalysisProbeEvaluator().reading(
        for: probe,
        environment: environment,
        lightingPlan: ArchitecturalLightingPlan(fixtures: [fixture])
    )
    let away = AnalysisProbeEvaluator().reading(
        for: probe,
        environment: environment,
        lightingPlan: ArchitecturalLightingPlan(fixtures: [awayFixture])
    )

    #expect(aimed.fixtureIlluminanceLux > 10)
    #expect(aimed.totalIlluminanceLux == aimed.fixtureIlluminanceLux)
    #expect(away.fixtureIlluminanceLux == 0)
}

@Test func analysisProbeSetAddsAndRemovesUserProbesConservatively() {
    var probeSet = AnalysisProbeSet(probes: [
        AnalysisProbe(name: "Keep", positionMeters: SIMD3<Double>(0, 0.8, 0))
    ])

    let addedID = probeSet.addProbe(named: "Counter",
                                    positionMeters: SIMD3<Double>(1, 0.75, 2),
                                    normal: SIMD3<Double>(0, 0, 1),
                                    targetIlluminanceLux: 500,
                                    tags: ["workplane"])
    let fallbackID = probeSet.removeProbe(id: addedID)
    let protectedID = probeSet.removeProbe(id: probeSet.probes[0].id)

    #expect(probeSet.probes.count == 1)
    #expect(fallbackID == probeSet.probes[0].id)
    #expect(protectedID == probeSet.probes[0].id)
}

@Test func analysisSensorGridGeneratesCenteredProbeLayout() {
    let grid = AnalysisSensorGrid(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000901")!,
        name: "Office Grid",
        originMeters: SIMD3<Double>(10, 0.8, 20),
        columns: 3,
        rows: 2,
        spacingMeters: 0.5,
        targetIlluminanceLux: 500
    )

    let probes = grid.generatedProbes()

    #expect(grid.probeCount == 6)
    #expect(probes.count == 6)
    #expect(probes[0].positionMeters == SIMD3<Double>(9.5, 0.8, 19.75))
    #expect(probes[5].positionMeters == SIMD3<Double>(10.5, 0.8, 20.25))
    #expect(probes.allSatisfy { $0.tags.contains("sensor-grid") })
    #expect(probes.allSatisfy { $0.tags.contains("00000000-0000-0000-0000-000000000901") })
    #expect(probes.allSatisfy { $0.targetIlluminanceLux == 500 })
}

@Test func analysisProbeSetAddsRegeneratesAndRemovesSensorGridProbes() {
    var probeSet = AnalysisProbeSet(probes: [
        AnalysisProbe(name: "Manual", positionMeters: SIMD3<Double>(0, 0.8, 0))
    ])

    let gridID = probeSet.addSensorGrid(named: "Desk Grid", columns: 2, rows: 2, spacingMeters: 1)
    #expect(probeSet.sensorGrids.count == 1)
    #expect(probeSet.probes.count == 5)

    probeSet.sensorGrids[0].columns = 3
    probeSet.regenerateSensorGridProbes(gridID: gridID)
    #expect(probeSet.probes.count == 7)

    _ = probeSet.removeSensorGrid(id: gridID)
    #expect(probeSet.sensorGrids.isEmpty)
    #expect(probeSet.probes.map(\.name) == ["Manual"])
}

@Test func analysisProbeReportExportsMarkdownAndCSV() {
    let project = ArchitecturalProject(
        name: "Studio",
        clientName: "North Office",
        location: GeoLocation(latitude: 52.5, longitude: 13.4, timeZoneIdentifier: "Europe/Berlin")
    )
    let probe = AnalysisProbe(name: "Desk",
                              positionMeters: SIMD3<Double>(1, 0.8, 2),
                              normal: SIMD3<Double>(0, 1, 0),
                              targetIlluminanceLux: 500)
    let probeSet = AnalysisProbeSet(probes: [probe], activeMetric: .daylightFactor)
    let environment = EnvironmentLightingDescriptor(
        mode: .clearSky,
        sun: DirectionalSunDescriptor(
            direction: SIMD3<Double>(0, 1, 0),
            illuminanceLux: 50_000,
            colorTemperatureKelvin: 5_500
        ),
        skyLuminanceCandelaPerSquareMeter: 1_000,
        groundAlbedo: 0.2,
        exposureEV: 0
    )
    let readings = AnalysisProbeEvaluator().readings(for: probeSet, environment: environment)

    let report = AnalysisProbeReportGenerator().report(project: project,
                                                       probeSet: probeSet,
                                                       readings: readings,
                                                       environment: environment)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(report.rows.count == 1)
    #expect(markdown.contains("# Studio Lighting Analysis"))
    #expect(markdown.contains("- Metric: Daylight Factor"))
    #expect(markdown.contains("## Summary"))
    #expect(markdown.contains("- Passing target: 1 / 1 (100%)"))
    #expect(markdown.contains("| Probe | Source | Position m | Normal | Target lux | Total lux |"))
    #expect(csv.contains("probe,x_m,y_m,z_m,nx,ny,nz,target_lux,total_lux,direct_lux,sky_lux,fixture_lux"))
    #expect(csv.contains("Desk,1.0000,0.8000,2.0000"))
}

@Test func analysisProbeReportCapturesSensorGridSourceSummary() {
    var probeSet = AnalysisProbeSet(probes: [])
    _ = probeSet.addSensorGrid(named: "Workplane Grid", columns: 2, rows: 1, spacingMeters: 0.5)
    let environment = EnvironmentLightingDescriptor(
        mode: .overcastSky,
        sun: nil,
        skyLuminanceCandelaPerSquareMeter: 1_000,
        groundAlbedo: 0.2,
        exposureEV: 0
    )
    let readings = AnalysisProbeEvaluator().readings(for: probeSet, environment: environment)

    let report = AnalysisProbeReportGenerator().report(project: ArchitecturalProject(name: "Grid Room"),
                                                       probeSet: probeSet,
                                                       readings: readings,
                                                       environment: environment)

    #expect(report.sensorGridCount == 1)
    #expect(report.generatedGridProbeCount == 2)
    #expect(report.rows.allSatisfy { $0.sourceLabel == "Sensor Grid" })
    #expect(report.markdown().contains("- Sensor grids: 1"))
    #expect(report.csv().contains(",Sensor Grid"))
}

@Test func analysisProbeSummaryReportsTargetsAndFixtureShare() {
    let readings = [
        AnalysisProbeReading(
            probeID: UUID(),
            probeName: "Desk",
            directIlluminanceLux: 100,
            skyIlluminanceLux: 150,
            fixtureIlluminanceLux: 250,
            totalIlluminanceLux: 500,
            estimatedLuminanceCandelaPerSquareMeter: 159,
            daylightFactorPercent: 5,
            targetRatio: 1.25
        ),
        AnalysisProbeReading(
            probeID: UUID(),
            probeName: "Corner",
            directIlluminanceLux: 20,
            skyIlluminanceLux: 80,
            fixtureIlluminanceLux: 50,
            totalIlluminanceLux: 150,
            estimatedLuminanceCandelaPerSquareMeter: 48,
            daylightFactorPercent: 1.5,
            targetRatio: 0.5
        )
    ]

    let summary = AnalysisProbeSummary(readings: readings)

    #expect(summary.probeCount == 2)
    #expect(summary.passingProbeCount == 1)
    #expect(summary.passingRatio == 0.5)
    #expect(summary.minimumIlluminanceLux == 150)
    #expect(summary.averageIlluminanceLux == 325)
    #expect(summary.maximumIlluminanceLux == 500)
    #expect(abs(summary.fixtureShare - (150.0 / 325.0)) < 0.0001)
}

@Test func packageDecodesLegacyManifestWithDefaultAnalysisProbes() throws {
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

    #expect(package.analysisProbeSet.probes.count == 2)
    #expect(package.analysisProbeSet.sensorGrids.isEmpty)
    #expect(package.analysisProbeSet.activeMetric == .illuminance)
    #expect(package.selectedAnalysisProbeID == package.analysisProbeSet.probes.first?.id)
}
