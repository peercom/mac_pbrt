import Foundation

public struct ArchitecturalWeatherStation: Codable, Equatable, Sendable {
    public var city: String
    public var stateOrProvince: String
    public var country: String
    public var source: String
    public var stationID: String
    public var latitude: Double
    public var longitude: Double
    public var timeZoneOffsetHours: Double
    public var elevationMeters: Double

    public init(city: String,
                stateOrProvince: String = "",
                country: String = "",
                source: String = "",
                stationID: String = "",
                latitude: Double,
                longitude: Double,
                timeZoneOffsetHours: Double,
                elevationMeters: Double) {
        self.city = city
        self.stateOrProvince = stateOrProvince
        self.country = country
        self.source = source
        self.stationID = stationID
        self.latitude = latitude
        self.longitude = longitude
        self.timeZoneOffsetHours = timeZoneOffsetHours
        self.elevationMeters = elevationMeters
    }

    public var displayName: String {
        [city, stateOrProvince, country]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    public var geoLocation: GeoLocation {
        GeoLocation(latitude: latitude,
                    longitude: longitude,
                    elevationMeters: elevationMeters,
                    timeZoneIdentifier: fixedOffsetTimeZoneIdentifier)
    }

    public var fixedOffsetTimeZoneIdentifier: String {
        let seconds = Int((timeZoneOffsetHours * 3600).rounded())
        return TimeZone(secondsFromGMT: seconds)?.identifier ?? "GMT"
    }
}

public struct ArchitecturalWeatherRecord: Codable, Equatable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int
    public var dryBulbCelsius: Double?
    public var dewPointCelsius: Double?
    public var relativeHumidityPercent: Double?
    public var globalHorizontalRadiationWhPerSquareMeter: Double?
    public var directNormalRadiationWhPerSquareMeter: Double?
    public var diffuseHorizontalRadiationWhPerSquareMeter: Double?
    public var globalHorizontalIlluminanceLuxHours: Double?
    public var directNormalIlluminanceLuxHours: Double?
    public var diffuseHorizontalIlluminanceLuxHours: Double?
    public var windDirectionDegrees: Double?
    public var windSpeedMetersPerSecond: Double?
    public var totalSkyCoverTenths: Double?
    public var opaqueSkyCoverTenths: Double?

    public init(year: Int,
                month: Int,
                day: Int,
                hour: Int,
                minute: Int = 0,
                dryBulbCelsius: Double? = nil,
                dewPointCelsius: Double? = nil,
                relativeHumidityPercent: Double? = nil,
                globalHorizontalRadiationWhPerSquareMeter: Double? = nil,
                directNormalRadiationWhPerSquareMeter: Double? = nil,
                diffuseHorizontalRadiationWhPerSquareMeter: Double? = nil,
                globalHorizontalIlluminanceLuxHours: Double? = nil,
                directNormalIlluminanceLuxHours: Double? = nil,
                diffuseHorizontalIlluminanceLuxHours: Double? = nil,
                windDirectionDegrees: Double? = nil,
                windSpeedMetersPerSecond: Double? = nil,
                totalSkyCoverTenths: Double? = nil,
                opaqueSkyCoverTenths: Double? = nil) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.dryBulbCelsius = dryBulbCelsius
        self.dewPointCelsius = dewPointCelsius
        self.relativeHumidityPercent = relativeHumidityPercent
        self.globalHorizontalRadiationWhPerSquareMeter = globalHorizontalRadiationWhPerSquareMeter
        self.directNormalRadiationWhPerSquareMeter = directNormalRadiationWhPerSquareMeter
        self.diffuseHorizontalRadiationWhPerSquareMeter = diffuseHorizontalRadiationWhPerSquareMeter
        self.globalHorizontalIlluminanceLuxHours = globalHorizontalIlluminanceLuxHours
        self.directNormalIlluminanceLuxHours = directNormalIlluminanceLuxHours
        self.diffuseHorizontalIlluminanceLuxHours = diffuseHorizontalIlluminanceLuxHours
        self.windDirectionDegrees = windDirectionDegrees
        self.windSpeedMetersPerSecond = windSpeedMetersPerSecond
        self.totalSkyCoverTenths = totalSkyCoverTenths
        self.opaqueSkyCoverTenths = opaqueSkyCoverTenths
    }
}

public struct ArchitecturalWeatherSummary: Codable, Equatable, Sendable {
    public var recordCount: Int
    public var dryBulbMinimumCelsius: Double?
    public var dryBulbAverageCelsius: Double?
    public var dryBulbMaximumCelsius: Double?
    public var annualGlobalHorizontalRadiationKWhPerSquareMeter: Double
    public var annualDirectNormalRadiationKWhPerSquareMeter: Double
    public var annualDiffuseHorizontalRadiationKWhPerSquareMeter: Double
    public var averageWindSpeedMetersPerSecond: Double?
    public var missingFieldWarnings: [String]

    public init(records: [ArchitecturalWeatherRecord]) {
        self.recordCount = records.count

        let dryBulbValues = records.compactMap(\.dryBulbCelsius)
        self.dryBulbMinimumCelsius = dryBulbValues.min()
        self.dryBulbAverageCelsius = Self.average(dryBulbValues)
        self.dryBulbMaximumCelsius = dryBulbValues.max()

        self.annualGlobalHorizontalRadiationKWhPerSquareMeter = Self.sum(records.compactMap(\.globalHorizontalRadiationWhPerSquareMeter)) / 1000
        self.annualDirectNormalRadiationKWhPerSquareMeter = Self.sum(records.compactMap(\.directNormalRadiationWhPerSquareMeter)) / 1000
        self.annualDiffuseHorizontalRadiationKWhPerSquareMeter = Self.sum(records.compactMap(\.diffuseHorizontalRadiationWhPerSquareMeter)) / 1000
        self.averageWindSpeedMetersPerSecond = Self.average(records.compactMap(\.windSpeedMetersPerSecond))

        var warnings: [String] = []
        Self.appendMissingWarning("dry bulb temperature", presentCount: dryBulbValues.count, total: records.count, warnings: &warnings)
        Self.appendMissingWarning("global horizontal radiation", presentCount: records.compactMap(\.globalHorizontalRadiationWhPerSquareMeter).count, total: records.count, warnings: &warnings)
        Self.appendMissingWarning("direct normal radiation", presentCount: records.compactMap(\.directNormalRadiationWhPerSquareMeter).count, total: records.count, warnings: &warnings)
        Self.appendMissingWarning("diffuse horizontal radiation", presentCount: records.compactMap(\.diffuseHorizontalRadiationWhPerSquareMeter).count, total: records.count, warnings: &warnings)
        self.missingFieldWarnings = warnings
    }

    private static func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return sum(values) / Double(values.count)
    }

    private static func sum(_ values: [Double]) -> Double {
        values.reduce(0, +)
    }

    private static func appendMissingWarning(_ label: String,
                                             presentCount: Int,
                                             total: Int,
                                             warnings: inout [String]) {
        guard total > 0, presentCount < total else { return }
        warnings.append("\(total - presentCount) hourly \(label) values are missing.")
    }
}

public struct ArchitecturalWeatherFile: Codable, Equatable, Sendable {
    public var sourceName: String
    public var sourcePath: String?
    public var importedAt: Date
    public var station: ArchitecturalWeatherStation
    public var records: [ArchitecturalWeatherRecord]

    public init(sourceName: String,
                sourcePath: String? = nil,
                importedAt: Date = Date(),
                station: ArchitecturalWeatherStation,
                records: [ArchitecturalWeatherRecord]) {
        self.sourceName = sourceName
        self.sourcePath = sourcePath
        self.importedAt = importedAt
        self.station = station
        self.records = records
    }

    public var summary: ArchitecturalWeatherSummary {
        ArchitecturalWeatherSummary(records: records)
    }

    public func record(for date: Date,
                       calendar: Calendar = .gregorianUTC) -> ArchitecturalWeatherRecord? {
        let components = calendar.dateComponents([.month, .day, .hour], from: date)
        guard let month = components.month,
              let day = components.day,
              let hour = components.hour else {
            return nil
        }

        let epwEndingHour = max(1, min(24, hour + 1))
        return records.first {
            $0.month == month && $0.day == day && $0.hour == epwEndingHour
        } ?? records.first {
            $0.month == month && $0.day == day
        }
    }
}

public enum EPWWeatherParserError: Error, Equatable, LocalizedError {
    case emptyFile
    case missingLocationHeader
    case invalidLocationHeader
    case invalidDataRow(line: Int)

    public var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The EPW weather file is empty."
        case .missingLocationHeader:
            return "The EPW weather file is missing its LOCATION header."
        case .invalidLocationHeader:
            return "The EPW LOCATION header does not contain a valid station location."
        case .invalidDataRow(let line):
            return "The EPW weather file contains an invalid hourly data row at line \(line)."
        }
    }
}

public struct EPWWeatherParser: Sendable {
    public init() {}

    public func parse(text: String,
                      sourceName: String = "Weather.epw",
                      sourcePath: String? = nil,
                      importedAt: Date = Date()) throws -> ArchitecturalWeatherFile {
        let lines = text.components(separatedBy: .newlines)
        guard !lines.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw EPWWeatherParserError.emptyFile
        }

        guard let locationLine = lines.first(where: { $0.uppercased().hasPrefix("LOCATION,") }) else {
            throw EPWWeatherParserError.missingLocationHeader
        }
        let station = try parseLocation(line: locationLine)

        let dataStart = min(8, lines.count)
        var records: [ArchitecturalWeatherRecord] = []
        for offset in dataStart..<lines.count {
            let rawLine = lines[offset].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawLine.isEmpty else { continue }
            let fields = Self.csvFields(from: rawLine)
            guard fields.count >= 22 else {
                throw EPWWeatherParserError.invalidDataRow(line: offset + 1)
            }
            guard let year = Self.int(fields[safe: 0]),
                  let month = Self.int(fields[safe: 1]),
                  let day = Self.int(fields[safe: 2]),
                  let hour = Self.int(fields[safe: 3]) else {
                throw EPWWeatherParserError.invalidDataRow(line: offset + 1)
            }
            let minute = Self.int(fields[safe: 4]) ?? 0
            records.append(ArchitecturalWeatherRecord(
                year: year,
                month: month,
                day: day,
                hour: max(1, min(24, hour)),
                minute: max(0, min(59, minute)),
                dryBulbCelsius: Self.measurement(fields[safe: 6], missingAtOrAbove: 99),
                dewPointCelsius: Self.measurement(fields[safe: 7], missingAtOrAbove: 99),
                relativeHumidityPercent: Self.measurement(fields[safe: 8], missingAtOrAbove: 999),
                globalHorizontalRadiationWhPerSquareMeter: Self.measurement(fields[safe: 13], missingAtOrAbove: 9999),
                directNormalRadiationWhPerSquareMeter: Self.measurement(fields[safe: 14], missingAtOrAbove: 9999),
                diffuseHorizontalRadiationWhPerSquareMeter: Self.measurement(fields[safe: 15], missingAtOrAbove: 9999),
                globalHorizontalIlluminanceLuxHours: Self.measurement(fields[safe: 16], missingAtOrAbove: 999900),
                directNormalIlluminanceLuxHours: Self.measurement(fields[safe: 17], missingAtOrAbove: 999900),
                diffuseHorizontalIlluminanceLuxHours: Self.measurement(fields[safe: 18], missingAtOrAbove: 999900),
                windDirectionDegrees: Self.measurement(fields[safe: 20], missingAtOrAbove: 999),
                windSpeedMetersPerSecond: Self.measurement(fields[safe: 21], missingAtOrAbove: 999),
                totalSkyCoverTenths: Self.measurement(fields[safe: 22], missingAtOrAbove: 99),
                opaqueSkyCoverTenths: Self.measurement(fields[safe: 23], missingAtOrAbove: 99)
            ))
        }

        return ArchitecturalWeatherFile(sourceName: sourceName,
                                        sourcePath: sourcePath,
                                        importedAt: importedAt,
                                        station: station,
                                        records: records)
    }

    public func parse(url: URL, importedAt: Date = Date()) throws -> ArchitecturalWeatherFile {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try parse(text: text,
                         sourceName: url.lastPathComponent,
                         sourcePath: url.path,
                         importedAt: importedAt)
    }

    private func parseLocation(line: String) throws -> ArchitecturalWeatherStation {
        let fields = Self.csvFields(from: line)
        guard fields.count >= 10,
              let latitude = Self.double(fields[safe: 6]),
              let longitude = Self.double(fields[safe: 7]),
              let timeZone = Self.double(fields[safe: 8]),
              let elevation = Self.double(fields[safe: 9]) else {
            throw EPWWeatherParserError.invalidLocationHeader
        }

        return ArchitecturalWeatherStation(city: fields[safe: 1]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                           stateOrProvince: fields[safe: 2]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                           country: fields[safe: 3]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                           source: fields[safe: 4]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                           stationID: fields[safe: 5]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                           latitude: latitude,
                                           longitude: longitude,
                                           timeZoneOffsetHours: timeZone,
                                           elevationMeters: elevation)
    }

    static func csvFields(from line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        var iterator = line.makeIterator()

        while let character = iterator.next() {
            if character == "\"" {
                if inQuotes, let next = iterator.next() {
                    if next == "\"" {
                        current.append("\"")
                    } else {
                        inQuotes = false
                        if next == "," {
                            fields.append(current)
                            current = ""
                        } else {
                            current.append(next)
                        }
                    }
                } else {
                    inQuotes.toggle()
                }
            } else if character == ",", !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        fields.append(current)
        return fields
    }

    private static func measurement(_ text: String?, missingAtOrAbove missingThreshold: Double) -> Double? {
        guard let value = double(text) else { return nil }
        guard abs(value) < missingThreshold else { return nil }
        return value
    }

    private static func int(_ text: String?) -> Int? {
        guard let text else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func double(_ text: String?) -> Double? {
        guard let text else { return nil }
        return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public struct WeatherSummaryReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var sourceName: String
    public var station: ArchitecturalWeatherStation
    public var summary: ArchitecturalWeatherSummary
    public var generatedAt: Date

    public init(projectName: String,
                sourceName: String,
                station: ArchitecturalWeatherStation,
                summary: ArchitecturalWeatherSummary,
                generatedAt: Date = Date()) {
        self.projectName = projectName
        self.sourceName = sourceName
        self.station = station
        self.summary = summary
        self.generatedAt = generatedAt
    }

    public func markdown() -> String {
        var lines = [
            "# \(projectName) Weather Summary",
            "",
            "## Source",
            "",
            "- File: \(sourceName)",
            "- Station: \(station.displayName.isEmpty ? "Unspecified" : station.displayName)",
            "- Station ID: \(station.stationID.isEmpty ? "Unspecified" : station.stationID)",
            "- Latitude: \(format(station.latitude, precision: 4))",
            "- Longitude: \(format(station.longitude, precision: 4))",
            "- Elevation: \(format(station.elevationMeters, precision: 1)) m",
            "- Time zone offset: UTC\(station.timeZoneOffsetHours >= 0 ? "+" : "")\(format(station.timeZoneOffsetHours, precision: 1))",
            "",
            "## Annual Summary",
            "",
            "- Records: \(summary.recordCount)",
            "- Dry bulb min/avg/max: \(optional(summary.dryBulbMinimumCelsius)) / \(optional(summary.dryBulbAverageCelsius)) / \(optional(summary.dryBulbMaximumCelsius)) deg C",
            "- Global horizontal radiation: \(format(summary.annualGlobalHorizontalRadiationKWhPerSquareMeter, precision: 1)) kWh/m2",
            "- Direct normal radiation: \(format(summary.annualDirectNormalRadiationKWhPerSquareMeter, precision: 1)) kWh/m2",
            "- Diffuse horizontal radiation: \(format(summary.annualDiffuseHorizontalRadiationKWhPerSquareMeter, precision: 1)) kWh/m2",
            "- Average wind speed: \(optional(summary.averageWindSpeedMetersPerSecond)) m/s"
        ]

        if !summary.missingFieldWarnings.isEmpty {
            lines += ["", "## Warnings", ""]
            lines += summary.missingFieldWarnings.map { "- \($0)" }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        [
            "project,source,station,station_id,latitude,longitude,elevation_m,time_zone_offset,records,dry_bulb_min_c,dry_bulb_avg_c,dry_bulb_max_c,ghi_kwh_m2,dni_kwh_m2,dhi_kwh_m2,avg_wind_m_s,warnings",
            ArchitecturalCSV.row([
                projectName,
                sourceName,
                station.displayName,
                station.stationID,
                format(station.latitude, precision: 6),
                format(station.longitude, precision: 6),
                format(station.elevationMeters, precision: 2),
                format(station.timeZoneOffsetHours, precision: 2),
                "\(summary.recordCount)",
                optional(summary.dryBulbMinimumCelsius),
                optional(summary.dryBulbAverageCelsius),
                optional(summary.dryBulbMaximumCelsius),
                format(summary.annualGlobalHorizontalRadiationKWhPerSquareMeter, precision: 3),
                format(summary.annualDirectNormalRadiationKWhPerSquareMeter, precision: 3),
                format(summary.annualDiffuseHorizontalRadiationKWhPerSquareMeter, precision: 3),
                optional(summary.averageWindSpeedMetersPerSecond),
                summary.missingFieldWarnings.joined(separator: " ")
            ]),
            ""
        ].joined(separator: "\n")
    }

    private func optional(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return format(value, precision: 2)
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct WeatherSummaryReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       weatherFile: ArchitecturalWeatherFile,
                       generatedAt: Date = Date()) -> WeatherSummaryReport {
        WeatherSummaryReport(projectName: project.name,
                             sourceName: weatherFile.sourceName,
                             station: weatherFile.station,
                             summary: weatherFile.summary,
                             generatedAt: generatedAt)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        guard indices.contains(index) else { return nil }
        return self[index]
    }
}
