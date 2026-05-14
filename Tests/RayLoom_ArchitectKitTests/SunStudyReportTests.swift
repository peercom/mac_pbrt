import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func sunStudyReportCapturesProjectMetadataAndRows() {
    let baseDate = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(
        name: "Courtyard House",
        clientName: "North Studio",
        location: GeoLocation(latitude: 40.7128, longitude: -74.0060, elevationMeters: 12, timeZoneIdentifier: "America/New_York"),
        orientation: ProjectOrientation(trueNorthDegrees: 8, projectNorthOffsetDegrees: 14)
    )
    let configuration = SunStudyConfiguration(preset: .springEquinox, startHour: 9, endHour: 11, hourStep: 1)
    let skySettings = PhysicalSkySettings(mode: .clearSky, turbidity: 3, groundAlbedo: 0.35)
    let samples = SunStudyPlanner().samples(
        for: project,
        baseDate: baseDate,
        configuration: configuration,
        skySettings: skySettings
    )

    let report = SunStudyReportGenerator().report(
        project: project,
        configuration: configuration,
        skySettings: skySettings,
        samples: samples,
        generatedAt: baseDate
    )

    #expect(report.projectName == "Courtyard House")
    #expect(report.clientName == "North Studio")
    #expect(report.rows.count == 3)
    #expect(report.rows[0].localTimeLabel.contains("EDT"))
    #expect(report.rows.allSatisfy { $0.projectAzimuthDegrees >= 0 && $0.projectAzimuthDegrees < 360 })
}

@Test func sunStudyReportExportsMarkdownAndCSV() {
    let baseDate = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(
        name: "Gallery",
        location: GeoLocation(latitude: 51.5, longitude: 0, timeZoneIdentifier: "UTC")
    )
    let configuration = SunStudyConfiguration(preset: .springEquinox, startHour: 12, endHour: 12)
    let skySettings = PhysicalSkySettings(mode: .overcastSky)
    let samples = SunStudyPlanner().samples(
        for: project,
        baseDate: baseDate,
        configuration: configuration,
        skySettings: skySettings
    )

    let report = SunStudyReportGenerator().report(
        project: project,
        configuration: configuration,
        skySettings: skySettings,
        samples: samples,
        generatedAt: baseDate
    )

    let markdown = report.markdown()
    let csv = report.csv()

    #expect(markdown.contains("# Gallery Sun Study"))
    #expect(markdown.contains("| Time | Altitude | Azimuth | Project Azimuth | Direct Sun | Sun Lux | Sky cd/m2 |"))
    #expect(markdown.contains("- Sky: Overcast Sky"))
    #expect(csv.contains("time,altitude_degrees,azimuth_degrees"))
    #expect(csv.contains(",false,0.00,"))
}
