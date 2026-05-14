import Foundation

public struct SunStudyReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var location: GeoLocation
    public var orientation: ProjectOrientation
    public var skySettings: PhysicalSkySettings
    public var configuration: SunStudyConfiguration
    public var generatedAt: Date
    public var rows: [SunStudyReportRow]

    public init(projectName: String,
                clientName: String,
                location: GeoLocation,
                orientation: ProjectOrientation,
                skySettings: PhysicalSkySettings,
                configuration: SunStudyConfiguration,
                generatedAt: Date,
                rows: [SunStudyReportRow]) {
        self.projectName = projectName
        self.clientName = clientName
        self.location = location
        self.orientation = orientation
        self.skySettings = skySettings
        self.configuration = configuration
        self.generatedAt = generatedAt
        self.rows = rows
    }

    public func markdown() -> String {
        var lines: [String] = [
            "# \(projectName) Sun Study",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Latitude: \(format(location.latitude, precision: 4))",
            "- Longitude: \(format(location.longitude, precision: 4))",
            "- Elevation: \(format(location.elevationMeters, precision: 1)) m",
            "- Time zone: \(location.timeZoneIdentifier)",
            "- True north: \(format(orientation.trueNorthDegrees, precision: 1)) deg",
            "- Project north offset: \(format(orientation.projectNorthOffsetDegrees, precision: 1)) deg",
            "- Sky: \(skySettings.mode.rawValue)",
            "- Turbidity: \(format(skySettings.turbidity, precision: 1))",
            "- Ground albedo: \(format(skySettings.groundAlbedo, precision: 2))",
            "",
            "## Samples",
            "",
            "| Time | Altitude | Azimuth | Project Azimuth | Direct Sun | Sun Lux | Sky cd/m2 | EPW Hour | GHI | DNI | DHI |",
            "| --- | ---: | ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |"
        ]

        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.localTimeLabel,
                format(row.altitudeDegrees, precision: 2),
                format(row.azimuthDegrees, precision: 2),
                format(row.projectAzimuthDegrees, precision: 2),
                row.hasDirectSun ? "Yes" : "No",
                format(row.sunIlluminanceLux, precision: 0),
                format(row.skyLuminanceCandelaPerSquareMeter, precision: 0),
                row.weatherHour.map { String($0) } ?? "n/a",
                optional(row.globalHorizontalRadiationWhPerSquareMeter, precision: 0),
                optional(row.directNormalRadiationWhPerSquareMeter, precision: 0),
                optional(row.diffuseHorizontalRadiationWhPerSquareMeter, precision: 0)
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "time,altitude_degrees,azimuth_degrees,project_azimuth_degrees,has_direct_sun,sun_illuminance_lux,sky_luminance_cd_m2,epw_hour,ghi_wh_m2,dni_wh_m2,dhi_wh_m2"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.localTimeLabel,
                format(row.altitudeDegrees, precision: 4),
                format(row.azimuthDegrees, precision: 4),
                format(row.projectAzimuthDegrees, precision: 4),
                row.hasDirectSun ? "true" : "false",
                format(row.sunIlluminanceLux, precision: 2),
                format(row.skyLuminanceCandelaPerSquareMeter, precision: 2),
                row.weatherHour.map { String($0) } ?? "",
                optional(row.globalHorizontalRadiationWhPerSquareMeter, precision: 2),
                optional(row.directNormalRadiationWhPerSquareMeter, precision: 2),
                optional(row.diffuseHorizontalRadiationWhPerSquareMeter, precision: 2)
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }

    private func optional(_ value: Double?, precision: Int) -> String {
        guard let value else { return "n/a" }
        return format(value, precision: precision)
    }
}

public struct SunStudyReportRow: Codable, Equatable, Sendable {
    public var localTimeLabel: String
    public var altitudeDegrees: Double
    public var azimuthDegrees: Double
    public var projectAzimuthDegrees: Double
    public var hasDirectSun: Bool
    public var sunIlluminanceLux: Double
    public var skyLuminanceCandelaPerSquareMeter: Double
    public var weatherHour: Int?
    public var globalHorizontalRadiationWhPerSquareMeter: Double?
    public var directNormalRadiationWhPerSquareMeter: Double?
    public var diffuseHorizontalRadiationWhPerSquareMeter: Double?

    public init(localTimeLabel: String,
                altitudeDegrees: Double,
                azimuthDegrees: Double,
                projectAzimuthDegrees: Double,
                hasDirectSun: Bool,
                sunIlluminanceLux: Double,
                skyLuminanceCandelaPerSquareMeter: Double,
                weatherHour: Int? = nil,
                globalHorizontalRadiationWhPerSquareMeter: Double? = nil,
                directNormalRadiationWhPerSquareMeter: Double? = nil,
                diffuseHorizontalRadiationWhPerSquareMeter: Double? = nil) {
        self.localTimeLabel = localTimeLabel
        self.altitudeDegrees = altitudeDegrees
        self.azimuthDegrees = azimuthDegrees
        self.projectAzimuthDegrees = projectAzimuthDegrees
        self.hasDirectSun = hasDirectSun
        self.sunIlluminanceLux = sunIlluminanceLux
        self.skyLuminanceCandelaPerSquareMeter = skyLuminanceCandelaPerSquareMeter
        self.weatherHour = weatherHour
        self.globalHorizontalRadiationWhPerSquareMeter = globalHorizontalRadiationWhPerSquareMeter
        self.directNormalRadiationWhPerSquareMeter = directNormalRadiationWhPerSquareMeter
        self.diffuseHorizontalRadiationWhPerSquareMeter = diffuseHorizontalRadiationWhPerSquareMeter
    }
}

public struct SunStudyReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       configuration: SunStudyConfiguration,
                       skySettings: PhysicalSkySettings,
                       samples: [SunStudySample],
                       generatedAt: Date = Date()) -> SunStudyReport {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = project.location.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"

        let rows = samples.map { sample in
            SunStudyReportRow(
                localTimeLabel: formatter.string(from: sample.date),
                altitudeDegrees: sample.solarPosition.altitudeDegrees,
                azimuthDegrees: sample.solarPosition.azimuthDegrees,
                projectAzimuthDegrees: sample.solarPosition.projectAzimuthDegrees,
                hasDirectSun: sample.environment.sun != nil,
                sunIlluminanceLux: sample.environment.sun?.illuminanceLux ?? 0,
                skyLuminanceCandelaPerSquareMeter: sample.environment.skyLuminanceCandelaPerSquareMeter,
                weatherHour: sample.weatherRecord?.hour,
                globalHorizontalRadiationWhPerSquareMeter: sample.weatherRecord?.globalHorizontalRadiationWhPerSquareMeter,
                directNormalRadiationWhPerSquareMeter: sample.weatherRecord?.directNormalRadiationWhPerSquareMeter,
                diffuseHorizontalRadiationWhPerSquareMeter: sample.weatherRecord?.diffuseHorizontalRadiationWhPerSquareMeter
            )
        }

        return SunStudyReport(
            projectName: project.name,
            clientName: project.clientName,
            location: project.location,
            orientation: project.orientation,
            skySettings: skySettings,
            configuration: configuration,
            generatedAt: generatedAt,
            rows: rows
        )
    }
}
