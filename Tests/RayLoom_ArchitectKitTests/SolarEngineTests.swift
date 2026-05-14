import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func solarPositionProducesHighNoonSunNearEquatorOnEquinox() {
    let date = Date(timeIntervalSince1970: 1_742_472_000) // 2025-03-20 12:00:00 UTC
    let input = SolarStudyInput(
        location: GeoLocation(latitude: 0, longitude: 0, timeZoneIdentifier: "UTC"),
        date: date
    )

    let position = SolarEngine().position(for: input)

    #expect(position.altitudeDegrees > 87)
    #expect(position.direction.y > 0.99)
}

@Test func solarPositionAppliesProjectNorthOffset() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let base = SolarStudyInput(
        location: GeoLocation(latitude: 51.5, longitude: 0, timeZoneIdentifier: "UTC"),
        orientation: ProjectOrientation(trueNorthDegrees: 0, projectNorthOffsetDegrees: 0),
        date: date
    )
    let rotated = SolarStudyInput(
        location: base.location,
        orientation: ProjectOrientation(trueNorthDegrees: 0, projectNorthOffsetDegrees: 90),
        date: date
    )

    let basePosition = SolarEngine().position(for: base)
    let rotatedPosition = SolarEngine().position(for: rotated)
    let expected = (basePosition.projectAzimuthDegrees + 270).truncatingRemainder(dividingBy: 360)

    #expect(abs(rotatedPosition.projectAzimuthDegrees - expected) < 0.0001)
}

@Test func solarDaySummaryReturnsReasonableEquinoxDaylightDuration() {
    let date = Date(timeIntervalSince1970: 1_742_428_800) // 2025-03-20 00:00:00 UTC
    let input = SolarStudyInput(
        location: GeoLocation(latitude: 51.5, longitude: 0, timeZoneIdentifier: "UTC"),
        date: date
    )

    let summary = SolarEngine().daySummary(for: input)

    #expect(summary.sunrise != nil)
    #expect(summary.sunset != nil)
    #expect(summary.daylightDurationSeconds > 11.5 * 3600)
    #expect(summary.daylightDurationSeconds < 12.5 * 3600)
}
