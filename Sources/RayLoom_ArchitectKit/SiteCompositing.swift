import Foundation

public enum SiteBackgroundKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case backplateImage = "Backplate Image"
    case hdri = "HDRI"
    case panorama = "Panorama"
    case dronePhoto = "Drone Photo"
    case sitePhoto = "Site Photo"
    case licensedMap = "Licensed Map"

    public var id: String { rawValue }
}

public enum SiteBackgroundProjection: String, CaseIterable, Codable, Identifiable, Sendable {
    case planar = "Planar"
    case equirectangular = "Equirectangular"
    case verticalPerspective = "Vertical Perspective"

    public var id: String { rawValue }
}

public struct SiteBackgroundAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: SiteBackgroundKind
    public var projection: SiteBackgroundProjection
    public var securityBookmark: String?
    public var exposureEV: Double
    public var rotationDegrees: Double
    public var opacity: Double

    public init(id: UUID = UUID(),
                name: String,
                kind: SiteBackgroundKind,
                projection: SiteBackgroundProjection,
                securityBookmark: String? = nil,
                exposureEV: Double = 0,
                rotationDegrees: Double = 0,
                opacity: Double = 1) {
        self.id = id
        self.name = name
        self.kind = kind
        self.projection = projection
        self.securityBookmark = securityBookmark
        self.exposureEV = exposureEV
        self.rotationDegrees = AngleMath.normalizedDegrees(rotationDegrees)
        self.opacity = max(0, min(1, opacity))
    }
}

public struct CameraMatchSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var estimatedFocalLengthMillimeters: Double
    public var horizonOffset: Double
    public var lensShiftX: Double
    public var lensShiftY: Double
    public var verticalCorrection: Double

    public init(enabled: Bool = false,
                estimatedFocalLengthMillimeters: Double = 28,
                horizonOffset: Double = 0,
                lensShiftX: Double = 0,
                lensShiftY: Double = 0,
                verticalCorrection: Double = 1) {
        self.enabled = enabled
        self.estimatedFocalLengthMillimeters = max(8, min(300, estimatedFocalLengthMillimeters))
        self.horizonOffset = max(-1, min(1, horizonOffset))
        self.lensShiftX = max(-1, min(1, lensShiftX))
        self.lensShiftY = max(-1, min(1, lensShiftY))
        self.verticalCorrection = max(0, min(1, verticalCorrection))
    }
}

public struct ShadowCatcherSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var planeHeightMeters: Double
    public var opacity: Double
    public var groundTint: SIMD3<Double>

    public init(enabled: Bool = true,
                planeHeightMeters: Double = 0,
                opacity: Double = 0.75,
                groundTint: SIMD3<Double> = SIMD3<Double>(0.8, 0.8, 0.8)) {
        self.enabled = enabled
        self.planeHeightMeters = planeHeightMeters
        self.opacity = max(0, min(1, opacity))
        self.groundTint = SIMD3<Double>(
            max(0, min(1, groundTint.x)),
            max(0, min(1, groundTint.y)),
            max(0, min(1, groundTint.z))
        )
    }
}

public struct SiteCompositingContext: Codable, Equatable, Sendable {
    public var backgrounds: [SiteBackgroundAsset]
    public var selectedBackgroundID: UUID?
    public var cameraMatch: CameraMatchSettings
    public var shadowCatcher: ShadowCatcherSettings

    public init(backgrounds: [SiteBackgroundAsset] = SiteCompositingContext.defaults,
                selectedBackgroundID: UUID? = SiteCompositingContext.defaults.first?.id,
                cameraMatch: CameraMatchSettings = CameraMatchSettings(),
                shadowCatcher: ShadowCatcherSettings = ShadowCatcherSettings()) {
        self.backgrounds = backgrounds
        self.selectedBackgroundID = selectedBackgroundID ?? backgrounds.first?.id
        self.cameraMatch = cameraMatch
        self.shadowCatcher = shadowCatcher
    }

    public var selectedBackground: SiteBackgroundAsset? {
        guard let selectedBackgroundID else { return backgrounds.first }
        return backgrounds.first { $0.id == selectedBackgroundID } ?? backgrounds.first
    }

    @discardableResult
    public mutating func addBackground(named name: String = "Site Background",
                                       kind: SiteBackgroundKind = .sitePhoto,
                                       projection: SiteBackgroundProjection = .planar) -> UUID {
        let background = SiteBackgroundAsset(name: name,
                                             kind: kind,
                                             projection: projection)
        backgrounds.append(background)
        selectedBackgroundID = background.id
        return background.id
    }

    public mutating func removeBackground(id: UUID) -> UUID? {
        guard backgrounds.count > 1,
              let index = backgrounds.firstIndex(where: { $0.id == id }) else {
            selectedBackgroundID = backgrounds.first?.id
            return backgrounds.first?.id
        }
        backgrounds.remove(at: index)
        if backgrounds.indices.contains(index) {
            selectedBackgroundID = backgrounds[index].id
        } else {
            selectedBackgroundID = backgrounds.last?.id
        }
        return selectedBackgroundID
    }

    public static let defaults: [SiteBackgroundAsset] = [
        SiteBackgroundAsset(
            name: "Site Backplate",
            kind: .sitePhoto,
            projection: .planar
        ),
        SiteBackgroundAsset(
            name: "Sky HDRI",
            kind: .hdri,
            projection: .equirectangular
        )
    ]
}

public struct SiteCompositingScheduleReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var generatedAt: Date
    public var selectedBackgroundID: UUID?
    public var cameraMatch: CameraMatchSettings
    public var shadowCatcher: ShadowCatcherSettings
    public var rows: [SiteCompositingScheduleReportRow]

    public init(projectName: String,
                clientName: String,
                generatedAt: Date,
                selectedBackgroundID: UUID?,
                cameraMatch: CameraMatchSettings,
                shadowCatcher: ShadowCatcherSettings,
                rows: [SiteCompositingScheduleReportRow]) {
        self.projectName = projectName
        self.clientName = clientName
        self.generatedAt = generatedAt
        self.selectedBackgroundID = selectedBackgroundID
        self.cameraMatch = cameraMatch
        self.shadowCatcher = shadowCatcher
        self.rows = rows
    }

    public func markdown() -> String {
        var lines: [String] = [
            "# \(projectName) Site Compositing Schedule",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Backgrounds: \(rows.count)",
            "- Camera match: \(cameraMatch.enabled ? "On" : "Off")",
            "- Match focal length: \(format(cameraMatch.estimatedFocalLengthMillimeters, precision: 1)) mm",
            "- Horizon offset: \(format(cameraMatch.horizonOffset, precision: 2))",
            "- Vertical correction: \(format(cameraMatch.verticalCorrection, precision: 2))",
            "- Shadow catcher: \(shadowCatcher.enabled ? "On" : "Off")",
            "- Shadow opacity: \(format(shadowCatcher.opacity, precision: 2))",
            "",
            "## Backgrounds",
            "",
            "| Active | Background | Kind | Projection | Exposure EV | Rotation | Opacity | Bookmark |",
            "| --- | --- | --- | --- | ---: | ---: | ---: | --- |"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.id == selectedBackgroundID ? "Yes" : "No",
                row.name,
                row.kind.rawValue,
                row.projection.rawValue,
                format(row.exposureEV, precision: 2),
                format(row.rotationDegrees, precision: 1),
                "\(format(row.opacity * 100, precision: 0))%",
                row.hasSecurityBookmark ? "Yes" : "No"
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "active,background,kind,projection,exposure_ev,rotation_degrees,opacity,has_bookmark,camera_match_enabled,focal_length_mm,horizon_offset,vertical_correction,shadow_catcher_enabled,shadow_opacity"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.id == selectedBackgroundID ? "true" : "false",
                row.name,
                row.kind.rawValue,
                row.projection.rawValue,
                format(row.exposureEV, precision: 4),
                format(row.rotationDegrees, precision: 4),
                format(row.opacity, precision: 4),
                row.hasSecurityBookmark ? "true" : "false",
                cameraMatch.enabled ? "true" : "false",
                format(cameraMatch.estimatedFocalLengthMillimeters, precision: 4),
                format(cameraMatch.horizonOffset, precision: 4),
                format(cameraMatch.verticalCorrection, precision: 4),
                shadowCatcher.enabled ? "true" : "false",
                format(shadowCatcher.opacity, precision: 4)
            ])
        })
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct SiteCompositingScheduleReportRow: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: SiteBackgroundKind
    public var projection: SiteBackgroundProjection
    public var exposureEV: Double
    public var rotationDegrees: Double
    public var opacity: Double
    public var hasSecurityBookmark: Bool

    public init(background: SiteBackgroundAsset) {
        self.id = background.id
        self.name = background.name
        self.kind = background.kind
        self.projection = background.projection
        self.exposureEV = background.exposureEV
        self.rotationDegrees = background.rotationDegrees
        self.opacity = background.opacity
        self.hasSecurityBookmark = background.securityBookmark != nil
    }
}

public struct SiteCompositingScheduleReportGenerator: Sendable {
    public init() {}

    public func report(project: ArchitecturalProject,
                       siteCompositing: SiteCompositingContext,
                       generatedAt: Date = Date()) -> SiteCompositingScheduleReport {
        SiteCompositingScheduleReport(
            projectName: project.name,
            clientName: project.clientName,
            generatedAt: generatedAt,
            selectedBackgroundID: siteCompositing.selectedBackground?.id,
            cameraMatch: siteCompositing.cameraMatch,
            shadowCatcher: siteCompositing.shadowCatcher,
            rows: siteCompositing.backgrounds.map(SiteCompositingScheduleReportRow.init)
        )
    }
}
