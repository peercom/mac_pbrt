import Foundation

public enum ArchitecturalAnalysisMetric: String, CaseIterable, Codable, Identifiable, Sendable {
    case illuminance = "Illuminance"
    case luminance = "Luminance"
    case daylightFactor = "Daylight Factor"
    case sunlightHours = "Sunlight Hours"

    public var id: String { rawValue }
}

public struct AnalysisProbe: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var positionMeters: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var targetIlluminanceLux: Double
    public var tags: [String]

    public init(id: UUID = UUID(),
                name: String,
                positionMeters: SIMD3<Double>,
                normal: SIMD3<Double> = SIMD3<Double>(0, 1, 0),
                targetIlluminanceLux: Double = 300,
                tags: [String] = []) {
        self.id = id
        self.name = name
        self.positionMeters = positionMeters
        self.normal = AnalysisVectorMath.normalized(normal, fallback: SIMD3<Double>(0, 1, 0))
        self.targetIlluminanceLux = max(0, targetIlluminanceLux)
        self.tags = tags
    }
}

public struct AnalysisSensorGrid: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var originMeters: SIMD3<Double>
    public var uAxis: SIMD3<Double>
    public var vAxis: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var columns: Int
    public var rows: Int
    public var spacingMeters: Double
    public var targetIlluminanceLux: Double

    public init(id: UUID = UUID(),
                name: String,
                originMeters: SIMD3<Double> = SIMD3<Double>(0, 0.8, 0),
                uAxis: SIMD3<Double> = SIMD3<Double>(1, 0, 0),
                vAxis: SIMD3<Double> = SIMD3<Double>(0, 0, 1),
                normal: SIMD3<Double> = SIMD3<Double>(0, 1, 0),
                columns: Int = 3,
                rows: Int = 3,
                spacingMeters: Double = 1,
                targetIlluminanceLux: Double = 300) {
        self.id = id
        self.name = name
        self.originMeters = originMeters
        self.uAxis = AnalysisVectorMath.normalized(uAxis, fallback: SIMD3<Double>(1, 0, 0))
        self.vAxis = AnalysisVectorMath.normalized(vAxis, fallback: SIMD3<Double>(0, 0, 1))
        self.normal = AnalysisVectorMath.normalized(normal, fallback: SIMD3<Double>(0, 1, 0))
        self.columns = max(1, min(64, columns))
        self.rows = max(1, min(64, rows))
        self.spacingMeters = max(0.05, min(20, spacingMeters))
        self.targetIlluminanceLux = max(0, targetIlluminanceLux)
    }

    public var probeCount: Int {
        clampedColumns * clampedRows
    }

    public func generatedProbes() -> [AnalysisProbe] {
        let columns = clampedColumns
        let rows = clampedRows
        let spacing = clampedSpacingMeters
        let target = max(0, targetIlluminanceLux)
        let centerColumn = Double(columns - 1) * 0.5
        let centerRow = Double(rows - 1) * 0.5
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in
                let uOffset = (Double(column) - centerColumn) * spacing
                let vOffset = (Double(row) - centerRow) * spacing
                return AnalysisProbe(
                    name: "\(name) \(row + 1)-\(column + 1)",
                    positionMeters: originMeters + uAxis * uOffset + vAxis * vOffset,
                    normal: normal,
                    targetIlluminanceLux: target,
                    tags: ["sensor-grid", id.uuidString]
                )
            }
        }
    }

    private var clampedColumns: Int { max(1, min(64, columns)) }
    private var clampedRows: Int { max(1, min(64, rows)) }
    private var clampedSpacingMeters: Double { max(0.05, min(20, spacingMeters)) }
}

public struct AnalysisProbeSet: Codable, Equatable, Sendable {
    public var probes: [AnalysisProbe]
    public var sensorGrids: [AnalysisSensorGrid]
    public var activeMetric: ArchitecturalAnalysisMetric

    public init(probes: [AnalysisProbe] = AnalysisProbeSet.defaults,
                sensorGrids: [AnalysisSensorGrid] = [],
                activeMetric: ArchitecturalAnalysisMetric = .illuminance) {
        self.probes = probes
        self.sensorGrids = sensorGrids
        self.activeMetric = activeMetric
    }

    enum CodingKeys: String, CodingKey {
        case probes
        case sensorGrids
        case activeMetric
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.probes = try container.decodeIfPresent([AnalysisProbe].self, forKey: .probes) ?? AnalysisProbeSet.defaults
        self.sensorGrids = try container.decodeIfPresent([AnalysisSensorGrid].self, forKey: .sensorGrids) ?? []
        self.activeMetric = try container.decodeIfPresent(ArchitecturalAnalysisMetric.self, forKey: .activeMetric) ?? .illuminance
    }

    @discardableResult
    public mutating func addProbe(named name: String = "Analysis Probe",
                                  positionMeters: SIMD3<Double> = SIMD3<Double>(0, 0.8, 0),
                                  normal: SIMD3<Double> = SIMD3<Double>(0, 1, 0),
                                  targetIlluminanceLux: Double = 300,
                                  tags: [String] = []) -> UUID {
        let probe = AnalysisProbe(name: name,
                                  positionMeters: positionMeters,
                                  normal: normal,
                                  targetIlluminanceLux: targetIlluminanceLux,
                                  tags: tags)
        probes.append(probe)
        return probe.id
    }

    public mutating func removeProbe(id: UUID) -> UUID? {
        guard probes.count > 1,
              let index = probes.firstIndex(where: { $0.id == id }) else {
            return probes.first?.id
        }
        probes.remove(at: index)
        if probes.indices.contains(index) {
            return probes[index].id
        }
        return probes.last?.id
    }

    @discardableResult
    public mutating func addSensorGrid(named name: String = "Sensor Grid",
                                       originMeters: SIMD3<Double> = SIMD3<Double>(0, 0.8, 0),
                                       columns: Int = 3,
                                       rows: Int = 3,
                                       spacingMeters: Double = 1,
                                       targetIlluminanceLux: Double = 300) -> UUID {
        let grid = AnalysisSensorGrid(name: name,
                                      originMeters: originMeters,
                                      columns: columns,
                                      rows: rows,
                                      spacingMeters: spacingMeters,
                                      targetIlluminanceLux: targetIlluminanceLux)
        sensorGrids.append(grid)
        regenerateSensorGridProbes(gridID: grid.id)
        return grid.id
    }

    public mutating func removeSensorGrid(id: UUID) -> UUID? {
        sensorGrids.removeAll { $0.id == id }
        probes.removeAll { $0.tags.contains("sensor-grid") && $0.tags.contains(id.uuidString) }
        return sensorGrids.first?.id
    }

    public mutating func regenerateSensorGridProbes(gridID: UUID) {
        guard let grid = sensorGrids.first(where: { $0.id == gridID }) else { return }
        probes.removeAll { $0.tags.contains("sensor-grid") && $0.tags.contains(gridID.uuidString) }
        probes.append(contentsOf: grid.generatedProbes())
    }

    public static let defaults: [AnalysisProbe] = [
        AnalysisProbe(
            name: "Workplane Center",
            positionMeters: SIMD3<Double>(0, 0.8, 0),
            normal: SIMD3<Double>(0, 1, 0),
            targetIlluminanceLux: 300,
            tags: ["workplane"]
        ),
        AnalysisProbe(
            name: "Facade Reference",
            positionMeters: SIMD3<Double>(0, 1.5, -2),
            normal: SIMD3<Double>(0, 0, 1),
            targetIlluminanceLux: 100,
            tags: ["facade"]
        )
    ]
}

public struct AnalysisProbeReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var location: GeoLocation
    public var activeMetric: ArchitecturalAnalysisMetric
    public var environmentMode: ArchitecturalSkyMode
    public var generatedAt: Date
    public var sensorGridCount: Int
    public var generatedGridProbeCount: Int
    public var rows: [AnalysisProbeReportRow]

    public init(projectName: String,
                clientName: String,
                location: GeoLocation,
                activeMetric: ArchitecturalAnalysisMetric,
                environmentMode: ArchitecturalSkyMode,
                generatedAt: Date,
                sensorGridCount: Int = 0,
                generatedGridProbeCount: Int = 0,
                rows: [AnalysisProbeReportRow]) {
        self.projectName = projectName
        self.clientName = clientName
        self.location = location
        self.activeMetric = activeMetric
        self.environmentMode = environmentMode
        self.generatedAt = generatedAt
        self.sensorGridCount = max(0, sensorGridCount)
        self.generatedGridProbeCount = max(0, generatedGridProbeCount)
        self.rows = rows
    }

    public func markdown() -> String {
        let summary = AnalysisProbeSummary(rows: rows)
        var lines: [String] = [
            "# \(projectName) Lighting Analysis",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Latitude: \(format(location.latitude, precision: 4))",
            "- Longitude: \(format(location.longitude, precision: 4))",
            "- Time zone: \(location.timeZoneIdentifier)",
            "- Metric: \(activeMetric.rawValue)",
            "- Environment: \(environmentMode.rawValue)",
            "",
            "## Summary",
            "",
            "- Probes: \(summary.probeCount)",
            "- Sensor grids: \(sensorGridCount)",
            "- Grid-generated probes: \(generatedGridProbeCount)",
            "- Passing target: \(summary.passingProbeCount) / \(summary.probeCount) (\(format(summary.passingRatio * 100, precision: 0))%)",
            "- Average illuminance: \(format(summary.averageIlluminanceLux, precision: 0)) lux",
            "- Minimum illuminance: \(format(summary.minimumIlluminanceLux, precision: 0)) lux",
            "- Maximum illuminance: \(format(summary.maximumIlluminanceLux, precision: 0)) lux",
            "- Average fixture contribution: \(format(summary.averageFixtureIlluminanceLux, precision: 0)) lux",
            "- Fixture share: \(format(summary.fixtureShare * 100, precision: 0))%",
            "",
            "## Probe Schedule",
            "",
            "| Probe | Source | Position m | Normal | Target lux | Total lux | Direct lux | Sky lux | Fixture lux | Luminance cd/m2 | DF % | Target |",
            "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
        ]

        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.probeName,
                row.sourceLabel,
                row.positionLabel,
                row.normalLabel,
                format(row.targetIlluminanceLux, precision: 0),
                format(row.totalIlluminanceLux, precision: 0),
                format(row.directIlluminanceLux, precision: 0),
                format(row.skyIlluminanceLux, precision: 0),
                format(row.fixtureIlluminanceLux, precision: 0),
                format(row.estimatedLuminanceCandelaPerSquareMeter, precision: 1),
                format(row.daylightFactorPercent, precision: 1),
                "\(format(row.targetRatio, precision: 2))x"
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "probe,x_m,y_m,z_m,nx,ny,nz,target_lux,total_lux,direct_lux,sky_lux,fixture_lux,luminance_cd_m2,daylight_factor_percent,target_ratio,source"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.probeName,
                format(row.positionMeters.x, precision: 4),
                format(row.positionMeters.y, precision: 4),
                format(row.positionMeters.z, precision: 4),
                format(row.normal.x, precision: 4),
                format(row.normal.y, precision: 4),
                format(row.normal.z, precision: 4),
                format(row.targetIlluminanceLux, precision: 2),
                format(row.totalIlluminanceLux, precision: 2),
                format(row.directIlluminanceLux, precision: 2),
                format(row.skyIlluminanceLux, precision: 2),
                format(row.fixtureIlluminanceLux, precision: 2),
                format(row.estimatedLuminanceCandelaPerSquareMeter, precision: 2),
                format(row.daylightFactorPercent, precision: 2),
                format(row.targetRatio, precision: 4),
                row.sourceLabel
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct AnalysisProbeSummary: Codable, Equatable, Sendable {
    public var probeCount: Int
    public var passingProbeCount: Int
    public var minimumIlluminanceLux: Double
    public var averageIlluminanceLux: Double
    public var maximumIlluminanceLux: Double
    public var averageDirectIlluminanceLux: Double
    public var averageSkyIlluminanceLux: Double
    public var averageFixtureIlluminanceLux: Double
    public var fixtureShare: Double

    public init(rows: [AnalysisProbeReportRow]) {
        self.init(readings: rows.map {
            AnalysisProbeReading(
                probeID: $0.probeID,
                probeName: $0.probeName,
                directIlluminanceLux: $0.directIlluminanceLux,
                skyIlluminanceLux: $0.skyIlluminanceLux,
                fixtureIlluminanceLux: $0.fixtureIlluminanceLux,
                totalIlluminanceLux: $0.totalIlluminanceLux,
                estimatedLuminanceCandelaPerSquareMeter: $0.estimatedLuminanceCandelaPerSquareMeter,
                daylightFactorPercent: $0.daylightFactorPercent,
                targetRatio: $0.targetRatio
            )
        })
    }

    public init(readings: [AnalysisProbeReading]) {
        self.probeCount = readings.count
        self.passingProbeCount = readings.filter { $0.targetRatio >= 1 }.count
        guard !readings.isEmpty else {
            self.minimumIlluminanceLux = 0
            self.averageIlluminanceLux = 0
            self.maximumIlluminanceLux = 0
            self.averageDirectIlluminanceLux = 0
            self.averageSkyIlluminanceLux = 0
            self.averageFixtureIlluminanceLux = 0
            self.fixtureShare = 0
            return
        }
        self.minimumIlluminanceLux = readings.map(\.totalIlluminanceLux).min() ?? 0
        self.maximumIlluminanceLux = readings.map(\.totalIlluminanceLux).max() ?? 0
        self.averageIlluminanceLux = readings.reduce(0) { $0 + $1.totalIlluminanceLux } / Double(readings.count)
        self.averageDirectIlluminanceLux = readings.reduce(0) { $0 + $1.directIlluminanceLux } / Double(readings.count)
        self.averageSkyIlluminanceLux = readings.reduce(0) { $0 + $1.skyIlluminanceLux } / Double(readings.count)
        self.averageFixtureIlluminanceLux = readings.reduce(0) { $0 + $1.fixtureIlluminanceLux } / Double(readings.count)
        self.fixtureShare = averageIlluminanceLux > 0 ? averageFixtureIlluminanceLux / averageIlluminanceLux : 0
    }

    public var passingRatio: Double {
        probeCount > 0 ? Double(passingProbeCount) / Double(probeCount) : 0
    }
}

public struct AnalysisProbeReportRow: Codable, Equatable, Sendable {
    public var probeID: UUID
    public var probeName: String
    public var positionMeters: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var targetIlluminanceLux: Double
    public var directIlluminanceLux: Double
    public var skyIlluminanceLux: Double
    public var fixtureIlluminanceLux: Double
    public var totalIlluminanceLux: Double
    public var estimatedLuminanceCandelaPerSquareMeter: Double
    public var daylightFactorPercent: Double
    public var targetRatio: Double
    public var sourceLabel: String

    public init(probeID: UUID,
                probeName: String,
                positionMeters: SIMD3<Double>,
                normal: SIMD3<Double>,
                targetIlluminanceLux: Double,
                directIlluminanceLux: Double,
                skyIlluminanceLux: Double,
                fixtureIlluminanceLux: Double = 0,
                totalIlluminanceLux: Double,
                estimatedLuminanceCandelaPerSquareMeter: Double,
                daylightFactorPercent: Double,
                targetRatio: Double,
                sourceLabel: String = "Manual") {
        self.probeID = probeID
        self.probeName = probeName
        self.positionMeters = positionMeters
        self.normal = normal
        self.targetIlluminanceLux = max(0, targetIlluminanceLux)
        self.directIlluminanceLux = max(0, directIlluminanceLux)
        self.skyIlluminanceLux = max(0, skyIlluminanceLux)
        self.fixtureIlluminanceLux = max(0, fixtureIlluminanceLux)
        self.totalIlluminanceLux = max(0, totalIlluminanceLux)
        self.estimatedLuminanceCandelaPerSquareMeter = max(0, estimatedLuminanceCandelaPerSquareMeter)
        self.daylightFactorPercent = max(0, daylightFactorPercent)
        self.targetRatio = max(0, targetRatio)
        self.sourceLabel = sourceLabel
    }

    public var positionLabel: String {
        String(format: "%.2f, %.2f, %.2f", positionMeters.x, positionMeters.y, positionMeters.z)
    }

    public var normalLabel: String {
        String(format: "%.2f, %.2f, %.2f", normal.x, normal.y, normal.z)
    }
}

public struct AnalysisProbeReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       probeSet: AnalysisProbeSet,
                       readings: [AnalysisProbeReading],
                       environment: EnvironmentLightingDescriptor,
                       generatedAt: Date = Date()) -> AnalysisProbeReport {
        let readingsByProbeID = Dictionary(uniqueKeysWithValues: readings.map { ($0.probeID, $0) })
        let rows = probeSet.probes.compactMap { probe -> AnalysisProbeReportRow? in
            guard let reading = readingsByProbeID[probe.id] else {
                return nil
            }
            return AnalysisProbeReportRow(
                probeID: probe.id,
                probeName: probe.name,
                positionMeters: probe.positionMeters,
                normal: probe.normal,
                targetIlluminanceLux: probe.targetIlluminanceLux,
                directIlluminanceLux: reading.directIlluminanceLux,
                skyIlluminanceLux: reading.skyIlluminanceLux,
                fixtureIlluminanceLux: reading.fixtureIlluminanceLux,
                totalIlluminanceLux: reading.totalIlluminanceLux,
                estimatedLuminanceCandelaPerSquareMeter: reading.estimatedLuminanceCandelaPerSquareMeter,
                daylightFactorPercent: reading.daylightFactorPercent,
                targetRatio: reading.targetRatio,
                sourceLabel: probe.tags.contains("sensor-grid") ? "Sensor Grid" : "Manual"
            )
        }
        return AnalysisProbeReport(
            projectName: project.name,
            clientName: project.clientName,
            location: project.location,
            activeMetric: probeSet.activeMetric,
            environmentMode: environment.mode,
            generatedAt: generatedAt,
            sensorGridCount: probeSet.sensorGrids.count,
            generatedGridProbeCount: probeSet.probes.filter { $0.tags.contains("sensor-grid") }.count,
            rows: rows
        )
    }
}

public struct AnalysisProbeReading: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var probeID: UUID
    public var probeName: String
    public var directIlluminanceLux: Double
    public var skyIlluminanceLux: Double
    public var fixtureIlluminanceLux: Double
    public var totalIlluminanceLux: Double
    public var estimatedLuminanceCandelaPerSquareMeter: Double
    public var daylightFactorPercent: Double
    public var targetRatio: Double

    public init(id: UUID = UUID(),
                probeID: UUID,
                probeName: String,
                directIlluminanceLux: Double,
                skyIlluminanceLux: Double,
                fixtureIlluminanceLux: Double = 0,
                totalIlluminanceLux: Double,
                estimatedLuminanceCandelaPerSquareMeter: Double,
                daylightFactorPercent: Double,
                targetRatio: Double) {
        self.id = id
        self.probeID = probeID
        self.probeName = probeName
        self.directIlluminanceLux = max(0, directIlluminanceLux)
        self.skyIlluminanceLux = max(0, skyIlluminanceLux)
        self.fixtureIlluminanceLux = max(0, fixtureIlluminanceLux)
        self.totalIlluminanceLux = max(0, totalIlluminanceLux)
        self.estimatedLuminanceCandelaPerSquareMeter = max(0, estimatedLuminanceCandelaPerSquareMeter)
        self.daylightFactorPercent = max(0, daylightFactorPercent)
        self.targetRatio = max(0, targetRatio)
    }
}

public struct AnalysisProbeEvaluator: Sendable {
    public init() {}

    public func readings(for probeSet: AnalysisProbeSet,
                         environment: EnvironmentLightingDescriptor,
                         lightingPlan: ArchitecturalLightingPlan? = nil,
                         exteriorReferenceIlluminanceLux: Double = 10_000) -> [AnalysisProbeReading] {
        probeSet.probes.map { probe in
            reading(for: probe,
                    environment: environment,
                    lightingPlan: lightingPlan,
                    exteriorReferenceIlluminanceLux: exteriorReferenceIlluminanceLux)
        }
    }

    public func reading(for probe: AnalysisProbe,
                        environment: EnvironmentLightingDescriptor,
                        lightingPlan: ArchitecturalLightingPlan? = nil,
                        exteriorReferenceIlluminanceLux: Double = 10_000) -> AnalysisProbeReading {
        let normal = AnalysisVectorMath.normalized(probe.normal, fallback: SIMD3<Double>(0, 1, 0))
        let sunDirection = environment.sun.map { AnalysisVectorMath.normalized($0.direction, fallback: SIMD3<Double>(0, 1, 0)) }
        let direct = environment.sun.map { sun in
            sun.illuminanceLux * max(0, AnalysisVectorMath.dot(normal, sunDirection ?? SIMD3<Double>(0, 1, 0)))
        } ?? 0

        let skyViewFactor = max(0, min(1, (normal.y + 1) * 0.5))
        let sky = environment.skyLuminanceCandelaPerSquareMeter * .pi * skyViewFactor
        let fixture = lightingPlan.map { fixtureIlluminanceLux(for: probe, normal: normal, lightingPlan: $0) } ?? 0
        let total = max(0, direct + sky + fixture)
        let daylightFactor = exteriorReferenceIlluminanceLux > 0 ? total / exteriorReferenceIlluminanceLux * 100 : 0
        let targetRatio = probe.targetIlluminanceLux > 0 ? total / probe.targetIlluminanceLux : 0

        return AnalysisProbeReading(
            probeID: probe.id,
            probeName: probe.name,
            directIlluminanceLux: direct,
            skyIlluminanceLux: sky,
            fixtureIlluminanceLux: fixture,
            totalIlluminanceLux: total,
            estimatedLuminanceCandelaPerSquareMeter: total / .pi,
            daylightFactorPercent: daylightFactor,
            targetRatio: targetRatio
        )
    }

    private func fixtureIlluminanceLux(for probe: AnalysisProbe,
                                       normal: SIMD3<Double>,
                                       lightingPlan: ArchitecturalLightingPlan) -> Double {
        lightingPlan.activeFixtures
            .filter { $0.effectiveLumens > 0 }
            .reduce(0) { partial, fixture in
                partial + fixtureIlluminanceLux(for: probe, normal: normal, fixture: fixture)
            }
    }

    private func fixtureIlluminanceLux(for probe: AnalysisProbe,
                                       normal: SIMD3<Double>,
                                       fixture: ArchitecturalLightFixture) -> Double {
        let fixtureToProbe = probe.positionMeters - fixture.positionMeters
        let distanceSquared = max(0.04, AnalysisVectorMath.dot(fixtureToProbe, fixtureToProbe))
        let distance = sqrt(distanceSquared)
        guard distance <= fixture.rangeMeters else {
            return 0
        }

        let directionToProbe = AnalysisVectorMath.normalized(fixtureToProbe, fallback: SIMD3<Double>(0, -1, 0))
        let directionToFixture = -directionToProbe
        let surfaceFacing = max(0, AnalysisVectorMath.dot(normal, directionToFixture))
        guard surfaceFacing > 0 else {
            return 0
        }

        let beam = beamFactor(for: fixture, directionToProbe: directionToProbe)
        let rangeFade = max(0, 1 - pow(distance / max(fixture.rangeMeters, 0.25), 2))
        let fixtureEfficiency = fixture.type == .iesFixture ? 1.12 : fixture.type == .linear ? 0.72 : 0.85
        let rawLux = fixture.effectiveLumens / (4 * Double.pi * distanceSquared)
        return max(0, rawLux * surfaceFacing * beam * rangeFade * fixtureEfficiency)
    }

    private func beamFactor(for fixture: ArchitecturalLightFixture,
                            directionToProbe: SIMD3<Double>) -> Double {
        switch fixture.type {
        case .point:
            return 1
        case .area, .emissivePanel:
            return 0.75 + 0.25 * max(0, AnalysisVectorMath.dot(fixture.normalizedDirection, directionToProbe))
        case .linear:
            return 0.42 + 0.58 * softBeamFactor(for: fixture, directionToProbe: directionToProbe)
        case .spot, .iesFixture:
            return softBeamFactor(for: fixture, directionToProbe: directionToProbe)
        }
    }

    private func softBeamFactor(for fixture: ArchitecturalLightFixture,
                                directionToProbe: SIMD3<Double>) -> Double {
        let cosAngle = max(-1, min(1, AnalysisVectorMath.dot(fixture.normalizedDirection, directionToProbe)))
        let angle = acos(cosAngle) * 180 / Double.pi
        let halfAngle = max(0.5, fixture.beamAngleDegrees * 0.5)
        guard angle < halfAngle * 1.35 else {
            return 0
        }
        if angle <= halfAngle {
            return 1
        }
        let fade = 1 - (angle - halfAngle) / max(halfAngle * 0.35, 0.5)
        return max(0, fade * fade)
    }
}

enum AnalysisVectorMath {
    static func dot(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>) -> Double {
        lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
    }

    static func normalized(_ vector: SIMD3<Double>, fallback: SIMD3<Double>) -> SIMD3<Double> {
        let length = sqrt(dot(vector, vector))
        guard length > 0 else { return fallback }
        return vector / length
    }
}
