import Foundation

public enum ArchitecturalUnit: String, CaseIterable, Codable, Sendable, Identifiable {
    case meters
    case centimeters
    case millimeters
    case inches
    case feet

    public var id: String { rawValue }

    public var metersPerUnit: Double {
        switch self {
        case .meters:
            return 1.0
        case .centimeters:
            return 0.01
        case .millimeters:
            return 0.001
        case .inches:
            return 0.0254
        case .feet:
            return 0.3048
        }
    }

    public func toMeters(_ value: Double) -> Double {
        value * metersPerUnit
    }

    public func fromMeters(_ meters: Double) -> Double {
        meters / metersPerUnit
    }
}

public struct GeoLocation: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var elevationMeters: Double
    public var timeZoneIdentifier: String

    public init(latitude: Double = 51.5074,
                longitude: Double = -0.1278,
                elevationMeters: Double = 0,
                timeZoneIdentifier: String = TimeZone.current.identifier) {
        self.latitude = latitude
        self.longitude = longitude
        self.elevationMeters = elevationMeters
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? .current
    }
}

public struct ProjectOrientation: Codable, Equatable, Sendable {
    public var trueNorthDegrees: Double
    public var projectNorthOffsetDegrees: Double

    public init(trueNorthDegrees: Double = 0, projectNorthOffsetDegrees: Double = 0) {
        self.trueNorthDegrees = trueNorthDegrees
        self.projectNorthOffsetDegrees = projectNorthOffsetDegrees
    }

    public var rendererNorthDegrees: Double {
        AngleMath.normalizedDegrees(trueNorthDegrees + projectNorthOffsetDegrees)
    }
}

public struct ArchitecturalCameraDescriptor: Codable, Equatable, Identifiable, Sendable {
    public enum Projection: String, Codable, CaseIterable, Sendable {
        case perspective
        case twoPointPerspective
        case orthographic
        case axonometric
        case isometric
        case sectionPerspective
    }

    public var id: UUID
    public var name: String
    public var projection: Projection
    public var focalLengthMillimeters: Double
    public var verticalShift: Double
    public var horizontalShift: Double

    public init(id: UUID = UUID(),
                name: String,
                projection: Projection = .twoPointPerspective,
                focalLengthMillimeters: Double = 28,
                verticalShift: Double = 0,
                horizontalShift: Double = 0) {
        self.id = id
        self.name = name
        self.projection = projection
        self.focalLengthMillimeters = focalLengthMillimeters
        self.verticalShift = verticalShift
        self.horizontalShift = horizontalShift
    }
}

public struct ArchitecturalProject: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var clientName: String
    public var location: GeoLocation
    public var orientation: ProjectOrientation
    public var units: ArchitecturalUnit
    public var cameras: [ArchitecturalCameraDescriptor]
    public var renderPresets: [ArchitecturalRenderPreset]
    public var createdAt: Date
    public var modifiedAt: Date

    public init(id: UUID = UUID(),
                name: String = "Untitled Architecture Project",
                clientName: String = "",
                location: GeoLocation = GeoLocation(),
                orientation: ProjectOrientation = ProjectOrientation(),
                units: ArchitecturalUnit = .meters,
                cameras: [ArchitecturalCameraDescriptor] = [
                    ArchitecturalCameraDescriptor(name: "Hero Interior"),
                    ArchitecturalCameraDescriptor(name: "Site Axonometric", projection: .axonometric, focalLengthMillimeters: 50)
                ],
                renderPresets: [ArchitecturalRenderPreset] = ArchitecturalRenderPreset.defaults,
                createdAt: Date = Date(),
                modifiedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.clientName = clientName
        self.location = location
        self.orientation = orientation
        self.units = units
        self.cameras = cameras
        self.renderPresets = renderPresets
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}

public struct ArchitecturalMetadata: Codable, Equatable, Sendable {
    public enum BuildingElement: String, Codable, CaseIterable, Sendable {
        case site
        case floor
        case wall
        case ceiling
        case roof
        case glazing
        case facade
        case furniture
        case vegetation
        case lightingFixture
        case unknown
    }

    public var element: BuildingElement
    public var levelName: String?
    public var materialTag: String?
    public var sunStudyTags: [String]

    public init(element: BuildingElement = .unknown,
                levelName: String? = nil,
                materialTag: String? = nil,
                sunStudyTags: [String] = []) {
        self.element = element
        self.levelName = levelName
        self.materialTag = materialTag
        self.sunStudyTags = sunStudyTags
    }
}

public struct ProjectSummaryReport: Codable, Equatable, Sendable {
    public var projectID: UUID
    public var projectName: String
    public var clientName: String
    public var location: GeoLocation
    public var orientation: ProjectOrientation
    public var units: ArchitecturalUnit
    public var cameraCount: Int
    public var renderPresetCount: Int
    public var createdAt: Date
    public var modifiedAt: Date
    public var generatedAt: Date

    public init(projectID: UUID,
                projectName: String,
                clientName: String,
                location: GeoLocation,
                orientation: ProjectOrientation,
                units: ArchitecturalUnit,
                cameraCount: Int,
                renderPresetCount: Int,
                createdAt: Date,
                modifiedAt: Date,
                generatedAt: Date) {
        self.projectID = projectID
        self.projectName = projectName
        self.clientName = clientName
        self.location = location
        self.orientation = orientation
        self.units = units
        self.cameraCount = max(0, cameraCount)
        self.renderPresetCount = max(0, renderPresetCount)
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.generatedAt = generatedAt
    }

    public func markdown() -> String {
        [
            "# \(projectName) Project Summary",
            "",
            "## Identity",
            "",
            "- Project ID: \(projectID.uuidString)",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Units: \(units.rawValue)",
            "- Cameras: \(cameraCount)",
            "- Render presets: \(renderPresetCount)",
            "",
            "## Location",
            "",
            "- Latitude: \(format(location.latitude, precision: 4))",
            "- Longitude: \(format(location.longitude, precision: 4))",
            "- Elevation: \(format(location.elevationMeters, precision: 1)) m",
            "- Time zone: \(location.timeZoneIdentifier)",
            "",
            "## Orientation",
            "",
            "- True north: \(format(orientation.trueNorthDegrees, precision: 1)) deg",
            "- Project north offset: \(format(orientation.projectNorthOffsetDegrees, precision: 1)) deg",
            "- Renderer north: \(format(orientation.rendererNorthDegrees, precision: 1)) deg",
            ""
        ].joined(separator: "\n")
    }

    public func csv() -> String {
        [
            "project_id,project,client,units,latitude,longitude,elevation_m,time_zone,true_north_degrees,project_north_offset_degrees,renderer_north_degrees,cameras,render_presets",
            ArchitecturalCSV.row([
                projectID.uuidString,
                projectName,
                clientName,
                units.rawValue,
                format(location.latitude, precision: 6),
                format(location.longitude, precision: 6),
                format(location.elevationMeters, precision: 2),
                location.timeZoneIdentifier,
                format(orientation.trueNorthDegrees, precision: 4),
                format(orientation.projectNorthOffsetDegrees, precision: 4),
                format(orientation.rendererNorthDegrees, precision: 4),
                "\(cameraCount)",
                "\(renderPresetCount)"
            ]),
            ""
        ].joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct ProjectSummaryReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       generatedAt: Date = Date()) -> ProjectSummaryReport {
        ProjectSummaryReport(
            projectID: project.id,
            projectName: project.name,
            clientName: project.clientName,
            location: project.location,
            orientation: project.orientation,
            units: project.units,
            cameraCount: project.cameras.count,
            renderPresetCount: project.renderPresets.count,
            createdAt: project.createdAt,
            modifiedAt: project.modifiedAt,
            generatedAt: generatedAt
        )
    }
}

enum AngleMath {
    static func normalizedDegrees(_ value: Double) -> Double {
        let wrapped = value.truncatingRemainder(dividingBy: 360)
        return wrapped >= 0 ? wrapped : wrapped + 360
    }
}
