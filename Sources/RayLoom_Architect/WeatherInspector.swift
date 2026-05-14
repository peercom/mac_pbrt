import RayLoom_ArchitectKit
import SwiftUI

struct WeatherInspector: View {
    @Binding var project: ArchitecturalProject
    @Binding var weatherFile: ArchitecturalWeatherFile?
    @Binding var studyDate: Date
    let importWeatherFile: () -> Void
    let applyWeatherStationLocation: () -> Void

    var body: some View {
        Section("Weather File") {
            Button {
                importWeatherFile()
            } label: {
                Label(weatherFile == nil ? "Import EPW" : "Replace EPW", systemImage: "cloud.sun")
            }
            .help("Import an EnergyPlus Weather file for daylight studies")

            if let weatherFile {
                LabeledContent("Source", value: weatherFile.sourceName)
                LabeledContent("Records", value: "\(weatherFile.records.count)")
                LabeledContent("Imported", value: weatherFile.importedAt.formatted(date: .abbreviated, time: .shortened))
                if let sourcePath = weatherFile.sourcePath {
                    LabeledContent("State", value: FileManager.default.fileExists(atPath: sourcePath) ? "Current" : "Missing")
                }
            } else {
                Text("No EPW weather file imported.")
                    .foregroundStyle(.secondary)
            }
        }

        if let weatherFile {
            let station = weatherFile.station
            let summary = weatherFile.summary

            Section("Station") {
                LabeledContent("Name", value: station.displayName.isEmpty ? "Unspecified" : station.displayName)
                LabeledContent("Station ID", value: station.stationID.isEmpty ? "Unspecified" : station.stationID)
                LabeledContent("Latitude", value: String(format: "%.4f", station.latitude))
                LabeledContent("Longitude", value: String(format: "%.4f", station.longitude))
                LabeledContent("Elevation", value: String(format: "%.1f m", station.elevationMeters))
                LabeledContent("Time Zone", value: String(format: "UTC%+.1f", station.timeZoneOffsetHours))
                Button {
                    applyWeatherStationLocation()
                } label: {
                    Label("Use Station Location", systemImage: "location")
                }
                .help("Copy the EPW station location into the project location settings")
            }

            Section("Project Defaults") {
                LabeledContent("Latitude", value: String(format: "%.4f", project.location.latitude))
                    .foregroundStyle(defaultColor(project.location.latitude, station.latitude))
                LabeledContent("Longitude", value: String(format: "%.4f", project.location.longitude))
                    .foregroundStyle(defaultColor(project.location.longitude, station.longitude))
                LabeledContent("Elevation", value: String(format: "%.1f m", project.location.elevationMeters))
                    .foregroundStyle(defaultColor(project.location.elevationMeters, station.elevationMeters))
                LabeledContent("Time Zone", value: project.location.timeZoneIdentifier)
                    .foregroundStyle(project.location.timeZoneIdentifier == station.fixedOffsetTimeZoneIdentifier ? Color.secondary : Color.blue)
            }

            Section("Annual Climate") {
                LabeledContent("Dry Bulb", value: dryBulbRange(summary))
                LabeledContent("GHI", value: String(format: "%.1f kWh/m2", summary.annualGlobalHorizontalRadiationKWhPerSquareMeter))
                LabeledContent("DNI", value: String(format: "%.1f kWh/m2", summary.annualDirectNormalRadiationKWhPerSquareMeter))
                LabeledContent("DHI", value: String(format: "%.1f kWh/m2", summary.annualDiffuseHorizontalRadiationKWhPerSquareMeter))
                LabeledContent("Wind", value: optional(summary.averageWindSpeedMetersPerSecond, suffix: " m/s"))
            }

            Section("Study Hour") {
                if let record = weatherFile.record(for: studyDate) {
                    LabeledContent("EPW Time", value: "\(record.month)/\(record.day) hour \(record.hour)")
                    LabeledContent("Dry Bulb", value: optional(record.dryBulbCelsius, suffix: " deg C"))
                    LabeledContent("GHI", value: optional(record.globalHorizontalRadiationWhPerSquareMeter, suffix: " Wh/m2"))
                    LabeledContent("DNI", value: optional(record.directNormalRadiationWhPerSquareMeter, suffix: " Wh/m2"))
                    LabeledContent("DHI", value: optional(record.diffuseHorizontalRadiationWhPerSquareMeter, suffix: " Wh/m2"))
                    LabeledContent("Sky Cover", value: optional(record.totalSkyCoverTenths, suffix: "/10"))
                } else {
                    Text("No matching EPW hour for the active study date.")
                        .foregroundStyle(.secondary)
                }
            }

            if !summary.missingFieldWarnings.isEmpty {
                Section("Warnings") {
                    ForEach(summary.missingFieldWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func dryBulbRange(_ summary: ArchitecturalWeatherSummary) -> String {
        "\(optional(summary.dryBulbMinimumCelsius)) / \(optional(summary.dryBulbAverageCelsius)) / \(optional(summary.dryBulbMaximumCelsius)) deg C"
    }

    private func optional(_ value: Double?, suffix: String = "") -> String {
        guard let value else { return "n/a" }
        return String(format: "%.2f", value) + suffix
    }

    private func defaultColor(_ projectValue: Double, _ stationValue: Double) -> Color {
        abs(projectValue - stationValue) < 0.0001 ? .secondary : .blue
    }
}

