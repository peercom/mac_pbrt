import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func epwParserReadsStationAndHourlyWeatherRecords() throws {
    let weather = try EPWWeatherParser().parse(text: sampleEPW,
                                               sourceName: "Vienna.epw",
                                               sourcePath: "/tmp/Vienna.epw",
                                               importedAt: Date(timeIntervalSince1970: 1_700_000_000))

    #expect(weather.sourceName == "Vienna.epw")
    #expect(weather.sourcePath == "/tmp/Vienna.epw")
    #expect(weather.station.city == "Vienna")
    #expect(weather.station.country == "AUT")
    #expect(weather.station.latitude == 48.2)
    #expect(weather.station.longitude == 16.37)
    #expect(weather.station.timeZoneOffsetHours == 1)
    #expect(weather.station.elevationMeters == 198)
    #expect(weather.records.count == 3)
    #expect(weather.records[0].month == 1)
    #expect(weather.records[0].hour == 1)
    #expect(weather.records[0].dryBulbCelsius == 2.1)
    #expect(weather.records[0].globalHorizontalRadiationWhPerSquareMeter == 0)
    #expect(weather.records[1].directNormalRadiationWhPerSquareMeter == 140)
    #expect(weather.records[2].dryBulbCelsius == nil)
}

@Test func weatherSummaryAggregatesClimateValuesAndMissingWarnings() throws {
    let weather = try EPWWeatherParser().parse(text: sampleEPW)
    let summary = weather.summary

    #expect(summary.recordCount == 3)
    #expect(summary.dryBulbMinimumCelsius == 2.1)
    #expect(summary.dryBulbMaximumCelsius == 3.5)
    #expect(abs((summary.dryBulbAverageCelsius ?? 0) - 2.8) < 0.0001)
    #expect(abs(summary.annualGlobalHorizontalRadiationKWhPerSquareMeter - 0.15) < 0.0001)
    #expect(abs(summary.annualDirectNormalRadiationKWhPerSquareMeter - 0.34) < 0.0001)
    #expect(abs(summary.annualDiffuseHorizontalRadiationKWhPerSquareMeter - 0.11) < 0.0001)
    #expect(summary.averageWindSpeedMetersPerSecond == 2.5)
    #expect(summary.missingFieldWarnings.contains("1 hourly dry bulb temperature values are missing."))
}

@Test func weatherSummaryReportExportsMarkdownAndCSV() throws {
    let project = ArchitecturalProject(name: "Museum")
    let weather = try EPWWeatherParser().parse(text: sampleEPW, sourceName: "Vienna.epw")
    let report = WeatherSummaryReportGenerator().report(project: project, weatherFile: weather)

    let markdown = report.markdown()
    let csv = report.csv()

    #expect(markdown.contains("# Museum Weather Summary"))
    #expect(markdown.contains("- Station: Vienna, Vienna, AUT"))
    #expect(markdown.contains("- Global horizontal radiation: 0.1 kWh/m2"))
    #expect(csv.contains("project,source,station,station_id,latitude"))
    #expect(csv.contains("Museum,Vienna.epw,\"Vienna, Vienna, AUT\",110360,48.200000,16.370000"))
}

@Test func weatherFileMatchesEPWEndingHourForStudyDate() throws {
    let weather = try EPWWeatherParser().parse(text: sampleEPW)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 1))!

    let record = try #require(weather.record(for: date, calendar: calendar))

    #expect(record.hour == 2)
    #expect(record.directNormalRadiationWhPerSquareMeter == 140)
}

@Test func physicalSkyUsesWeatherRadiationWhenAvailable() {
    let engine = PhysicalSkyEngine()
    let solar = SolarPosition(altitudeDegrees: 35,
                              azimuthDegrees: 180,
                              projectAzimuthDegrees: 180,
                              direction: SIMD3<Double>(0, 0.57, -0.82))
    let record = ArchitecturalWeatherRecord(year: 2026,
                                            month: 6,
                                            day: 21,
                                            hour: 12,
                                            directNormalRadiationWhPerSquareMeter: 500,
                                            diffuseHorizontalRadiationWhPerSquareMeter: 100,
                                            totalSkyCoverTenths: 2)

    let environment = engine.environment(for: solar,
                                         settings: PhysicalSkySettings(),
                                         weatherRecord: record)

    #expect(environment.sun?.illuminanceLux == 60_000.0)
    #expect(abs(environment.skyLuminanceCandelaPerSquareMeter - (12_000 / Double.pi)) < 0.0001)
}

@Test func sunStudyPlannerAttachesWeatherRecordsToSamples() throws {
    let weather = try EPWWeatherParser().parse(text: sampleEPW)
    let project = ArchitecturalProject(location: GeoLocation(latitude: 48.2,
                                                            longitude: 16.37,
                                                            elevationMeters: 198,
                                                            timeZoneIdentifier: "UTC"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let baseDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 0))!
    let configuration = SunStudyConfiguration(preset: .custom, startHour: 0, endHour: 2, hourStep: 1)

    let samples = SunStudyPlanner().samples(for: project,
                                            baseDate: baseDate,
                                            configuration: configuration,
                                            skySettings: PhysicalSkySettings(),
                                            weatherFile: weather)

    #expect(samples.compactMap { $0.weatherRecord?.hour } == [1, 2, 3])
    #expect(samples[1].environment.sun?.illuminanceLux == 16_800)
}

@Test func sunStudyReportIncludesMatchedWeatherRadiationColumns() throws {
    let weather = try EPWWeatherParser().parse(text: sampleEPW)
    let project = ArchitecturalProject(name: "Weather Study",
                                       location: GeoLocation(latitude: 48.2,
                                                             longitude: 16.37,
                                                             elevationMeters: 198,
                                                             timeZoneIdentifier: "UTC"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let baseDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 1))!
    let samples = SunStudyPlanner().samples(for: project,
                                            baseDate: baseDate,
                                            configuration: SunStudyConfiguration(preset: .custom, startHour: 1, endHour: 1),
                                            skySettings: PhysicalSkySettings(),
                                            weatherFile: weather)

    let report = SunStudyReportGenerator().report(project: project,
                                                  configuration: SunStudyConfiguration(preset: .custom, startHour: 1, endHour: 1),
                                                  skySettings: PhysicalSkySettings(),
                                                  samples: samples)

    #expect(report.rows.first?.weatherHour == 2)
    #expect(report.rows.first?.directNormalRadiationWhPerSquareMeter == 140)
    #expect(report.markdown().contains("| Time | Altitude | Azimuth | Project Azimuth | Direct Sun | Sun Lux | Sky cd/m2 | EPW Hour | GHI | DNI | DHI |"))
    #expect(report.csv().contains("epw_hour,ghi_wh_m2,dni_wh_m2,dhi_wh_m2"))
}

@Test func packageDecodesLegacyManifestWithNoWeatherFile() throws {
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

    #expect(package.weatherFile == nil)
}

private let sampleEPW = """
LOCATION,Vienna,Vienna,AUT,IWEC,110360,48.20,16.37,1.0,198.0
DESIGN CONDITIONS,0
TYPICAL/EXTREME PERIODS,0
GROUND TEMPERATURES,0
HOLIDAYS/DAYLIGHT SAVINGS,No,0,0,0
COMMENTS 1,RayLoom test fixture
COMMENTS 2,Small EPW subset
DATA PERIODS,1,1,Data,Sunday,1/1,12/31
2024,1,1,1,60,?,2.1,0.5,82,101325,0,0,315,0,0,0,0,0,0,0,270,2.0,8,8,20,0,0,0,0,0,0,0,0,0
2024,1,1,2,60,?,3.5,1.2,80,101300,0,0,320,150,140,110,12000,10000,8000,0,260,3.0,7,7,20,0,0,0,0,0,0,0,0,0
2024,1,1,3,60,?,99.9,1.0,75,101280,0,0,320,0,200,0,0,0,0,0,250,2.5,6,6,20,0,0,0,0,0,0,0,0,0
"""
