import Foundation

public enum ArchitecturalLightType: String, CaseIterable, Codable, Identifiable, Sendable {
    case point
    case spot
    case area
    case linear
    case emissivePanel
    case iesFixture

    public var id: String { rawValue }
}

public enum ArchitecturalLightingGroup: String, CaseIterable, Codable, Identifiable, Sendable {
    case daylightOnly = "Daylight Only"
    case facadeLighting = "Facade Lighting"
    case interiorLighting = "Interior Lighting"
    case emergencyLighting = "Emergency Lighting"
    case nighttimeLighting = "Nighttime Lighting"
    case presentationMoodLighting = "Presentation Mood Lighting"

    public var id: String { rawValue }
}

public enum ArchitecturalLightIntensityUnit: String, CaseIterable, Codable, Identifiable, Sendable {
    case lumens
    case candela
    case watts

    public var id: String { rawValue }
}

public struct IESProfileReference: Codable, Equatable, Sendable {
    public var displayName: String
    public var fileBookmark: String?
    public var manufacturer: String?

    public init(displayName: String = "Unassigned IES",
                fileBookmark: String? = nil,
                manufacturer: String? = nil) {
        self.displayName = displayName
        self.fileBookmark = fileBookmark
        self.manufacturer = manufacturer
    }
}

public enum IESPhotometricParseError: Error, Equatable, Sendable {
    case missingTiltDeclaration
    case unsupportedTilt(String)
    case insufficientNumericData
    case invalidAngleTable
    case invalidCandelaTable
}

public struct IESPhotometricProfile: Codable, Equatable, Sendable {
    public var sourceName: String?
    public var lampCount: Int
    public var lumensPerLamp: Double
    public var candelaMultiplier: Double
    public var verticalAngles: [Double]
    public var horizontalAngles: [Double]
    public var candelaValues: [Double]
    public var photometricType: Int
    public var unitsType: Int
    public var width: Double
    public var length: Double
    public var height: Double

    public init(sourceName: String?,
                lampCount: Int,
                lumensPerLamp: Double,
                candelaMultiplier: Double,
                verticalAngles: [Double],
                horizontalAngles: [Double],
                candelaValues: [Double],
                photometricType: Int,
                unitsType: Int,
                width: Double,
                length: Double,
                height: Double) {
        self.sourceName = sourceName
        self.lampCount = max(0, lampCount)
        self.lumensPerLamp = max(0, lumensPerLamp)
        self.candelaMultiplier = max(0, candelaMultiplier)
        self.verticalAngles = verticalAngles
        self.horizontalAngles = horizontalAngles
        self.candelaValues = candelaValues.map { max(0, $0) }
        self.photometricType = photometricType
        self.unitsType = unitsType
        self.width = max(0, width)
        self.length = max(0, length)
        self.height = max(0, height)
    }

    public var maxCandela: Double {
        candelaValues.max() ?? 0
    }

    public var fixtureLumens: Double {
        Double(lampCount) * lumensPerLamp
    }
}

public struct IESPhotometricParser: Sendable {
    public init() {}

    public func parse(_ text: String, sourceName: String? = nil) throws -> IESPhotometricProfile {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let tiltIndex = lines.firstIndex(where: { $0.uppercased().hasPrefix("TILT=") }) else {
            throw IESPhotometricParseError.missingTiltDeclaration
        }
        let tilt = lines[tiltIndex].uppercased()
        guard tilt == "TILT=NONE" else {
            throw IESPhotometricParseError.unsupportedTilt(lines[tiltIndex])
        }

        let values = lines[(tiltIndex + 1)...]
            .flatMap { line in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) }
            .compactMap { Double($0) }
        guard values.count >= 13 else {
            throw IESPhotometricParseError.insufficientNumericData
        }

        let lampCount = max(0, Int(values[0].rounded()))
        let lumensPerLamp = values[1]
        let candelaMultiplier = values[2]
        let verticalCount = max(0, Int(values[3].rounded()))
        let horizontalCount = max(0, Int(values[4].rounded()))
        let photometricType = Int(values[5].rounded())
        let unitsType = Int(values[6].rounded())
        let width = values[7]
        let length = values[8]
        let height = values[9]

        guard verticalCount > 0,
              horizontalCount > 0,
              values.count >= 13 + verticalCount + horizontalCount else {
            throw IESPhotometricParseError.invalidAngleTable
        }

        let verticalStart = 13
        let horizontalStart = verticalStart + verticalCount
        let candelaStart = horizontalStart + horizontalCount
        let candelaCount = verticalCount * horizontalCount
        guard values.count >= candelaStart + candelaCount else {
            throw IESPhotometricParseError.invalidCandelaTable
        }

        let verticalAngles = Array(values[verticalStart ..< horizontalStart])
        let horizontalAngles = Array(values[horizontalStart ..< candelaStart])
        let candelaValues = Array(values[candelaStart ..< candelaStart + candelaCount])
            .map { $0 * candelaMultiplier }

        return IESPhotometricProfile(sourceName: sourceName,
                                     lampCount: lampCount,
                                     lumensPerLamp: lumensPerLamp,
                                     candelaMultiplier: candelaMultiplier,
                                     verticalAngles: verticalAngles,
                                     horizontalAngles: horizontalAngles,
                                     candelaValues: candelaValues,
                                     photometricType: photometricType,
                                     unitsType: unitsType,
                                     width: width,
                                     length: length,
                                     height: height)
    }
}

public struct ArchitecturalLightFixture: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var type: ArchitecturalLightType
    public var group: ArchitecturalLightingGroup
    public var positionMeters: SIMD3<Double>
    public var direction: SIMD3<Double>
    public var rangeMeters: Double
    public var beamAngleDegrees: Double
    public var intensityValue: Double
    public var intensityUnit: ArchitecturalLightIntensityUnit
    public var kelvin: Double
    public var dimming: Double
    public var isolated: Bool
    public var iesProfile: IESProfileReference?

    public init(id: UUID = UUID(),
                name: String,
                type: ArchitecturalLightType,
                group: ArchitecturalLightingGroup,
                positionMeters: SIMD3<Double> = SIMD3<Double>(0, 2.7, 0),
                direction: SIMD3<Double> = SIMD3<Double>(0, -1, 0),
                rangeMeters: Double = 6,
                beamAngleDegrees: Double = 45,
                intensityValue: Double,
                intensityUnit: ArchitecturalLightIntensityUnit,
                kelvin: Double = 3000,
                dimming: Double = 1,
                isolated: Bool = false,
                iesProfile: IESProfileReference? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.group = group
        self.positionMeters = positionMeters
        self.direction = ArchitecturalLightingVectorMath.normalized(direction, fallback: SIMD3<Double>(0, -1, 0))
        self.rangeMeters = max(0.25, min(250, rangeMeters))
        self.beamAngleDegrees = max(1, min(179, beamAngleDegrees))
        self.intensityValue = max(0, intensityValue)
        self.intensityUnit = intensityUnit
        self.kelvin = max(1_000, min(20_000, kelvin))
        self.dimming = max(0, min(1, dimming))
        self.isolated = isolated
        self.iesProfile = iesProfile
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case group
        case positionMeters
        case direction
        case rangeMeters
        case beamAngleDegrees
        case intensityValue
        case intensityUnit
        case kelvin
        case dimming
        case isolated
        case iesProfile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(ArchitecturalLightType.self, forKey: .type)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            type: type,
            group: try container.decode(ArchitecturalLightingGroup.self, forKey: .group),
            positionMeters: try container.decodeIfPresent(SIMD3<Double>.self, forKey: .positionMeters)
                ?? ArchitecturalLightFixture.defaultPosition(for: type),
            direction: try container.decodeIfPresent(SIMD3<Double>.self, forKey: .direction) ?? SIMD3<Double>(0, -1, 0),
            rangeMeters: try container.decodeIfPresent(Double.self, forKey: .rangeMeters)
                ?? ArchitecturalLightFixture.defaultRange(for: type),
            beamAngleDegrees: try container.decodeIfPresent(Double.self, forKey: .beamAngleDegrees)
                ?? ArchitecturalLightFixture.defaultBeamAngle(for: type),
            intensityValue: try container.decode(Double.self, forKey: .intensityValue),
            intensityUnit: try container.decode(ArchitecturalLightIntensityUnit.self, forKey: .intensityUnit),
            kelvin: try container.decodeIfPresent(Double.self, forKey: .kelvin) ?? 3000,
            dimming: try container.decodeIfPresent(Double.self, forKey: .dimming) ?? 1,
            isolated: try container.decodeIfPresent(Bool.self, forKey: .isolated) ?? false,
            iesProfile: try container.decodeIfPresent(IESProfileReference.self, forKey: .iesProfile)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(type, forKey: .type)
        try container.encode(group, forKey: .group)
        try container.encode(positionMeters, forKey: .positionMeters)
        try container.encode(direction, forKey: .direction)
        try container.encode(rangeMeters, forKey: .rangeMeters)
        try container.encode(beamAngleDegrees, forKey: .beamAngleDegrees)
        try container.encode(intensityValue, forKey: .intensityValue)
        try container.encode(intensityUnit, forKey: .intensityUnit)
        try container.encode(kelvin, forKey: .kelvin)
        try container.encode(dimming, forKey: .dimming)
        try container.encode(isolated, forKey: .isolated)
        try container.encodeIfPresent(iesProfile, forKey: .iesProfile)
    }

    public static func defaultPosition(for type: ArchitecturalLightType) -> SIMD3<Double> {
        switch type {
        case .linear:
            return SIMD3<Double>(1.8, 2.6, -1.2)
        case .area, .emissivePanel:
            return SIMD3<Double>(0, 2.8, -1.6)
        default:
            return SIMD3<Double>(0, 2.7, 0)
        }
    }

    public static func defaultRange(for type: ArchitecturalLightType) -> Double {
        switch type {
        case .linear:
            return 4
        case .area, .emissivePanel:
            return 5
        case .spot, .iesFixture:
            return 8
        case .point:
            return 6
        }
    }

    public static func defaultBeamAngle(for type: ArchitecturalLightType) -> Double {
        switch type {
        case .spot:
            return 38
        case .iesFixture:
            return 55
        case .linear:
            return 95
        case .area, .emissivePanel:
            return 110
        case .point:
            return 180
        }
    }

    public var normalizedDirection: SIMD3<Double> {
        ArchitecturalLightingVectorMath.normalized(direction, fallback: SIMD3<Double>(0, -1, 0))
    }

    public var effectiveLumens: Double {
        let base: Double
        switch intensityUnit {
        case .lumens:
            base = intensityValue
        case .candela:
            base = intensityValue * 4 * Double.pi
        case .watts:
            base = intensityValue * 683
        }
        return base * dimming
    }
}

public struct ArchitecturalLightingPlan: Codable, Equatable, Sendable {
    public var fixtures: [ArchitecturalLightFixture]
    public var isolatedGroup: ArchitecturalLightingGroup?

    public init(fixtures: [ArchitecturalLightFixture] = ArchitecturalLightingPlan.defaults,
                isolatedGroup: ArchitecturalLightingGroup? = nil) {
        self.fixtures = fixtures
        self.isolatedGroup = isolatedGroup
    }

    @discardableResult
    public mutating func addFixture(named name: String = "Lighting Fixture",
                                    type: ArchitecturalLightType = .point,
                                    group: ArchitecturalLightingGroup = .interiorLighting,
                                    intensityValue: Double = 800,
                                    intensityUnit: ArchitecturalLightIntensityUnit = .lumens,
                                    kelvin: Double = 3000) -> UUID {
        let fixture = ArchitecturalLightFixture(name: name,
                                                type: type,
                                                group: group,
                                                positionMeters: ArchitecturalLightFixture.defaultPosition(for: type),
                                                rangeMeters: ArchitecturalLightFixture.defaultRange(for: type),
                                                beamAngleDegrees: ArchitecturalLightFixture.defaultBeamAngle(for: type),
                                                intensityValue: intensityValue,
                                                intensityUnit: intensityUnit,
                                                kelvin: kelvin)
        fixtures.append(fixture)
        return fixture.id
    }

    public mutating func removeFixture(id: UUID) -> UUID? {
        guard fixtures.count > 1,
              let index = fixtures.firstIndex(where: { $0.id == id }) else {
            return fixtures.first?.id
        }
        fixtures.remove(at: index)
        if fixtures.indices.contains(index) {
            return fixtures[index].id
        }
        return fixtures.last?.id
    }

    public func fixtures(in group: ArchitecturalLightingGroup) -> [ArchitecturalLightFixture] {
        fixtures.filter { $0.group == group }
    }

    public var activeFixtures: [ArchitecturalLightFixture] {
        guard let isolatedGroup else {
            return fixtures.filter { !$0.isolated || $0.dimming > 0 }
        }
        return fixtures.filter { $0.group == isolatedGroup }
    }

    public var totalEffectiveLumens: Double {
        activeFixtures.reduce(0) { $0 + $1.effectiveLumens }
    }

    public static let defaults: [ArchitecturalLightFixture] = [
        ArchitecturalLightFixture(name: "Daylight Reference", type: .area, group: .daylightOnly, intensityValue: 0, intensityUnit: .lumens, kelvin: 6500, dimming: 0),
        ArchitecturalLightFixture(name: "Warm Interior Downlight", type: .iesFixture, group: .interiorLighting, intensityValue: 950, intensityUnit: .lumens, kelvin: 3000, iesProfile: IESProfileReference(displayName: "Downlight Wide Beam")),
        ArchitecturalLightFixture(name: "Linear Cove", type: .linear, group: .presentationMoodLighting, intensityValue: 420, intensityUnit: .lumens, kelvin: 2700, dimming: 0.65)
    ]
}

enum ArchitecturalLightingVectorMath {
    static func dot(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>) -> Double {
        lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
    }

    static func normalized(_ vector: SIMD3<Double>, fallback: SIMD3<Double>) -> SIMD3<Double> {
        let length = sqrt(dot(vector, vector))
        guard length > 0 else { return fallback }
        return vector / length
    }
}

public struct LightingScheduleReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var isolatedGroup: ArchitecturalLightingGroup?
    public var generatedAt: Date
    public var rows: [LightingScheduleReportRow]

    public init(projectName: String,
                clientName: String,
                isolatedGroup: ArchitecturalLightingGroup?,
                generatedAt: Date,
                rows: [LightingScheduleReportRow]) {
        self.projectName = projectName
        self.clientName = clientName
        self.isolatedGroup = isolatedGroup
        self.generatedAt = generatedAt
        self.rows = rows
    }

    public var totalEffectiveLumens: Double {
        rows.reduce(0) { $0 + $1.effectiveLumens }
    }

    public func markdown() -> String {
        var lines: [String] = [
            "# \(projectName) Lighting Schedule",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Isolated group: \(isolatedGroup?.rawValue ?? "None")",
            "- Active effective lumens: \(format(totalEffectiveLumens, precision: 0))",
            "",
            "## Fixtures",
            "",
            "| Fixture | Type | Group | Position m | Direction | Range m | Beam deg | Input | Dimming | Kelvin | Effective lm | IES | Manufacturer |",
            "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.name,
                row.type.rawValue,
                row.group.rawValue,
                row.positionDescription,
                row.directionDescription,
                format(row.rangeMeters, precision: 2),
                format(row.beamAngleDegrees, precision: 1),
                "\(format(row.intensityValue, precision: 1)) \(row.intensityUnit.rawValue)",
                "\(format(row.dimming * 100, precision: 0))%",
                format(row.kelvin, precision: 0),
                format(row.effectiveLumens, precision: 0),
                row.iesProfileName ?? "",
                row.manufacturer ?? ""
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "fixture,type,group,position_x_m,position_y_m,position_z_m,direction_x,direction_y,direction_z,range_m,beam_angle_degrees,intensity_value,intensity_unit,dimming,kelvin,effective_lumens,ies_profile,manufacturer"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.name,
                row.type.rawValue,
                row.group.rawValue,
                format(row.positionMeters.x, precision: 4),
                format(row.positionMeters.y, precision: 4),
                format(row.positionMeters.z, precision: 4),
                format(row.direction.x, precision: 4),
                format(row.direction.y, precision: 4),
                format(row.direction.z, precision: 4),
                format(row.rangeMeters, precision: 4),
                format(row.beamAngleDegrees, precision: 4),
                format(row.intensityValue, precision: 4),
                row.intensityUnit.rawValue,
                format(row.dimming, precision: 4),
                format(row.kelvin, precision: 2),
                format(row.effectiveLumens, precision: 2),
                row.iesProfileName ?? "",
                row.manufacturer ?? ""
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct LightingScheduleReportRow: Codable, Equatable, Sendable {
    public var fixtureID: UUID
    public var name: String
    public var type: ArchitecturalLightType
    public var group: ArchitecturalLightingGroup
    public var positionMeters: SIMD3<Double>
    public var direction: SIMD3<Double>
    public var rangeMeters: Double
    public var beamAngleDegrees: Double
    public var intensityValue: Double
    public var intensityUnit: ArchitecturalLightIntensityUnit
    public var dimming: Double
    public var kelvin: Double
    public var effectiveLumens: Double
    public var iesProfileName: String?
    public var manufacturer: String?

    public init(fixture: ArchitecturalLightFixture) {
        self.fixtureID = fixture.id
        self.name = fixture.name
        self.type = fixture.type
        self.group = fixture.group
        self.positionMeters = fixture.positionMeters
        self.direction = fixture.normalizedDirection
        self.rangeMeters = fixture.rangeMeters
        self.beamAngleDegrees = fixture.beamAngleDegrees
        self.intensityValue = fixture.intensityValue
        self.intensityUnit = fixture.intensityUnit
        self.dimming = fixture.dimming
        self.kelvin = fixture.kelvin
        self.effectiveLumens = fixture.effectiveLumens
        self.iesProfileName = fixture.iesProfile?.displayName
        self.manufacturer = fixture.iesProfile?.manufacturer
    }

    public var positionDescription: String {
        "\(format(positionMeters.x, precision: 2)), \(format(positionMeters.y, precision: 2)), \(format(positionMeters.z, precision: 2))"
    }

    public var directionDescription: String {
        "\(format(direction.x, precision: 2)), \(format(direction.y, precision: 2)), \(format(direction.z, precision: 2))"
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct LightingScheduleReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       lightingPlan: ArchitecturalLightingPlan,
                       generatedAt: Date = Date()) -> LightingScheduleReport {
        LightingScheduleReport(
            projectName: project.name,
            clientName: project.clientName,
            isolatedGroup: lightingPlan.isolatedGroup,
            generatedAt: generatedAt,
            rows: lightingPlan.activeFixtures.map(LightingScheduleReportRow.init)
        )
    }
}
