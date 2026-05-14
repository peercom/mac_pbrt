import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func sunStudySolsticePresetKeepsBaseYearAndGeneratesHourlySamples() {
    let baseDate = Date(timeIntervalSince1970: 1_742_472_000) // 2025-03-20 12:00:00 UTC
    let study = SunStudyConfiguration(preset: .summerSolstice, startHour: 9, endHour: 15, hourStep: 3)

    let dates = study.sampleDates(baseDate: baseDate)
    let calendar = Calendar.gregorianUTC
    let components = dates.map { calendar.dateComponents([.year, .month, .day, .hour], from: $0) }

    #expect(dates.count == 3)
    #expect(components[0].year == 2025)
    #expect(components[0].month == 6)
    #expect(components[0].day == 21)
    #expect(components.map(\.hour) == [9, 12, 15])
}

@Test func sunStudyPlannerProducesSolarAndEnvironmentSamples() {
    let baseDate = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(
        location: GeoLocation(latitude: 51.5, longitude: 0, timeZoneIdentifier: "UTC")
    )
    let study = SunStudyConfiguration(preset: .springEquinox, startHour: 10, endHour: 12, hourStep: 1)

    let samples = SunStudyPlanner().samples(
        for: project,
        baseDate: baseDate,
        configuration: study,
        skySettings: PhysicalSkySettings()
    )

    #expect(samples.count == 3)
    #expect(samples[1].solarPosition.altitudeDegrees > samples[0].solarPosition.altitudeDegrees)
    #expect(samples[1].environment.mode == .clearSky)
}
