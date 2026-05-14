import Foundation

public enum ArchitecturalCameraPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case interiorTwoPoint = "Interior Two-Point"
    case exteriorTwoPoint = "Exterior Two-Point"
    case siteAxonometric = "Site Axonometric"
    case isometricOverview = "Isometric Overview"
    case sectionPerspective = "Section Perspective"
    case cameraMatch = "Camera Match"

    public var id: String { rawValue }
}

public struct ArchitecturalCameraBridgeSettings: Codable, Equatable, Sendable {
    public var projection: ArchitecturalCameraDescriptor.Projection
    public var focalLengthMillimeters: Double
    public var horizontalShift: Double
    public var verticalShift: Double
    public var verticalCorrectionEnabled: Bool
    public var orthographicLike: Bool

    public init(projection: ArchitecturalCameraDescriptor.Projection,
                focalLengthMillimeters: Double,
                horizontalShift: Double,
                verticalShift: Double,
                verticalCorrectionEnabled: Bool,
                orthographicLike: Bool) {
        self.projection = projection
        self.focalLengthMillimeters = focalLengthMillimeters
        self.horizontalShift = horizontalShift
        self.verticalShift = verticalShift
        self.verticalCorrectionEnabled = verticalCorrectionEnabled
        self.orthographicLike = orthographicLike
    }
}

public struct ArchitecturalCameraFactory: Sendable {
    public init() {}

    public func camera(for preset: ArchitecturalCameraPreset) -> ArchitecturalCameraDescriptor {
        switch preset {
        case .interiorTwoPoint:
            return ArchitecturalCameraDescriptor(
                name: "Interior Two-Point",
                projection: .twoPointPerspective,
                focalLengthMillimeters: 24,
                verticalShift: 0.08
            )
        case .exteriorTwoPoint:
            return ArchitecturalCameraDescriptor(
                name: "Exterior Two-Point",
                projection: .twoPointPerspective,
                focalLengthMillimeters: 35,
                verticalShift: 0.04
            )
        case .siteAxonometric:
            return ArchitecturalCameraDescriptor(
                name: "Site Axonometric",
                projection: .axonometric,
                focalLengthMillimeters: 50
            )
        case .isometricOverview:
            return ArchitecturalCameraDescriptor(
                name: "Isometric Overview",
                projection: .isometric,
                focalLengthMillimeters: 50
            )
        case .sectionPerspective:
            return ArchitecturalCameraDescriptor(
                name: "Section Perspective",
                projection: .sectionPerspective,
                focalLengthMillimeters: 28,
                verticalShift: 0.05
            )
        case .cameraMatch:
            return ArchitecturalCameraDescriptor(
                name: "Camera Match",
                projection: .perspective,
                focalLengthMillimeters: 28
            )
        }
    }
}

public extension ArchitecturalProject {
    @discardableResult
    mutating func addCamera(named name: String = "Architectural Camera",
                            projection: ArchitecturalCameraDescriptor.Projection = .perspective,
                            focalLengthMillimeters: Double = 35,
                            verticalShift: Double = 0,
                            horizontalShift: Double = 0) -> UUID {
        let camera = ArchitecturalCameraDescriptor(name: name,
                                                   projection: projection,
                                                   focalLengthMillimeters: focalLengthMillimeters,
                                                   verticalShift: verticalShift,
                                                   horizontalShift: horizontalShift)
        cameras.append(camera)
        modifiedAt = Date()
        return camera.id
    }

    mutating func removeCamera(id: UUID) -> UUID? {
        guard cameras.count > 1,
              let index = cameras.firstIndex(where: { $0.id == id }) else {
            return cameras.first?.id
        }
        cameras.remove(at: index)
        modifiedAt = Date()
        if cameras.indices.contains(index) {
            return cameras[index].id
        }
        return cameras.last?.id
    }
}

public extension ArchitecturalCameraDescriptor.Projection {
    var displayName: String {
        switch self {
        case .perspective:
            return "Perspective"
        case .twoPointPerspective:
            return "Two-Point"
        case .orthographic:
            return "Orthographic"
        case .axonometric:
            return "Axonometric"
        case .isometric:
            return "Isometric"
        case .sectionPerspective:
            return "Section"
        }
    }
}

public struct CameraScheduleReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var generatedAt: Date
    public var rows: [CameraScheduleReportRow]

    public init(projectName: String,
                clientName: String,
                generatedAt: Date,
                rows: [CameraScheduleReportRow]) {
        self.projectName = projectName
        self.clientName = clientName
        self.generatedAt = generatedAt
        self.rows = rows
    }

    public func markdown() -> String {
        var lines: [String] = [
            "# \(projectName) Camera Schedule",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Cameras: \(rows.count)",
            "",
            "## Cameras",
            "",
            "| Camera | Projection | Focal mm | Horizontal Shift | Vertical Shift | Vertical Correction | Viewport |",
            "| --- | --- | ---: | ---: | ---: | --- | --- |"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.name,
                row.projection.displayName,
                format(row.focalLengthMillimeters, precision: 1),
                format(row.horizontalShift, precision: 2),
                format(row.verticalShift, precision: 2),
                row.verticalCorrectionEnabled ? "On" : "Off",
                row.orthographicLike ? "Parallel" : "Perspective"
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "camera,projection,focal_length_mm,horizontal_shift,vertical_shift,vertical_correction,viewport_mode"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.name,
                row.projection.displayName,
                format(row.focalLengthMillimeters, precision: 4),
                format(row.horizontalShift, precision: 4),
                format(row.verticalShift, precision: 4),
                row.verticalCorrectionEnabled ? "true" : "false",
                row.orthographicLike ? "parallel" : "perspective"
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct CameraScheduleReportRow: Codable, Equatable, Sendable {
    public var cameraID: UUID
    public var name: String
    public var projection: ArchitecturalCameraDescriptor.Projection
    public var focalLengthMillimeters: Double
    public var horizontalShift: Double
    public var verticalShift: Double
    public var verticalCorrectionEnabled: Bool
    public var orthographicLike: Bool

    public init(camera: ArchitecturalCameraDescriptor) {
        let settings = camera.bridgeSettings
        self.cameraID = camera.id
        self.name = camera.name
        self.projection = settings.projection
        self.focalLengthMillimeters = settings.focalLengthMillimeters
        self.horizontalShift = settings.horizontalShift
        self.verticalShift = settings.verticalShift
        self.verticalCorrectionEnabled = settings.verticalCorrectionEnabled
        self.orthographicLike = settings.orthographicLike
    }
}

public struct CameraScheduleReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       generatedAt: Date = Date()) -> CameraScheduleReport {
        CameraScheduleReport(
            projectName: project.name,
            clientName: project.clientName,
            generatedAt: generatedAt,
            rows: project.cameras.map(CameraScheduleReportRow.init)
        )
    }
}

public extension ArchitecturalCameraDescriptor {
    func clampedForArchitecturalUse() -> ArchitecturalCameraDescriptor {
        ArchitecturalCameraDescriptor(
            id: id,
            name: name,
            projection: projection,
            focalLengthMillimeters: max(8, min(300, focalLengthMillimeters)),
            verticalShift: max(-1, min(1, verticalShift)),
            horizontalShift: max(-1, min(1, horizontalShift))
        )
    }

    var bridgeSettings: ArchitecturalCameraBridgeSettings {
        let clamped = clampedForArchitecturalUse()
        return ArchitecturalCameraBridgeSettings(
            projection: clamped.projection,
            focalLengthMillimeters: clamped.focalLengthMillimeters,
            horizontalShift: clamped.horizontalShift,
            verticalShift: clamped.verticalShift,
            verticalCorrectionEnabled: clamped.projection == .twoPointPerspective,
            orthographicLike: [.orthographic, .axonometric, .isometric].contains(clamped.projection)
        )
    }
}
