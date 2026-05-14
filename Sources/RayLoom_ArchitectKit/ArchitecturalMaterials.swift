import Foundation

public enum ArchitecturalMaterialCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case concrete
    case plaster
    case brick
    case stone
    case marble
    case terrazzo
    case wood
    case tile
    case ceramic
    case carpet
    case asphalt
    case vegetation
    case facadePanels
    case roofing
    case fabrics
    case glass
    case metals
    case translucent

    public var id: String { rawValue }
}

public enum ArchitecturalGlassPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case none
    case lowIron
    case frosted
    case tinted
    case laminated
    case architecturalGlazing
    case translucentPolycarbonate

    public var id: String { rawValue }
}

public struct ArchitecturalGlassProperties: Codable, Equatable, Sendable {
    public var preset: ArchitecturalGlassPreset
    public var ior: Double
    public var transmission: Double
    public var absorption: Double
    public var roughness: Double
    public var tint: SIMD3<Double>
    public var thicknessMeters: Double
    public var shadowTransparency: Double

    public init(preset: ArchitecturalGlassPreset = .none,
                ior: Double = 1.52,
                transmission: Double = 0,
                absorption: Double = 0,
                roughness: Double = 0,
                tint: SIMD3<Double> = SIMD3<Double>(1, 1, 1),
                thicknessMeters: Double = 0.006,
                shadowTransparency: Double = 0) {
        self.preset = preset
        self.ior = max(1, min(2.5, ior))
        self.transmission = max(0, min(1, transmission))
        self.absorption = max(0, min(1, absorption))
        self.roughness = max(0, min(1, roughness))
        self.tint = SIMD3<Double>(
            max(0, min(1, tint.x)),
            max(0, min(1, tint.y)),
            max(0, min(1, tint.z))
        )
        self.thicknessMeters = max(0.0001, thicknessMeters)
        self.shadowTransparency = max(0, min(1, shadowTransparency))
    }

    public static func preset(_ preset: ArchitecturalGlassPreset) -> ArchitecturalGlassProperties {
        switch preset {
        case .none:
            return ArchitecturalGlassProperties()
        case .lowIron:
            return ArchitecturalGlassProperties(preset: preset, transmission: 0.92, absorption: 0.02, roughness: 0.01, tint: SIMD3<Double>(0.96, 1.0, 0.98), shadowTransparency: 0.85)
        case .frosted:
            return ArchitecturalGlassProperties(preset: preset, transmission: 0.72, absorption: 0.08, roughness: 0.42, tint: SIMD3<Double>(0.9, 0.94, 1.0), shadowTransparency: 0.5)
        case .tinted:
            return ArchitecturalGlassProperties(preset: preset, transmission: 0.55, absorption: 0.22, roughness: 0.03, tint: SIMD3<Double>(0.55, 0.68, 0.75), shadowTransparency: 0.45)
        case .laminated:
            return ArchitecturalGlassProperties(preset: preset, transmission: 0.82, absorption: 0.08, roughness: 0.02, tint: SIMD3<Double>(0.92, 0.98, 1.0), thicknessMeters: 0.012, shadowTransparency: 0.7)
        case .architecturalGlazing:
            return ArchitecturalGlassProperties(preset: preset, transmission: 0.68, absorption: 0.14, roughness: 0.02, tint: SIMD3<Double>(0.82, 0.91, 1.0), thicknessMeters: 0.024, shadowTransparency: 0.6)
        case .translucentPolycarbonate:
            return ArchitecturalGlassProperties(preset: preset, ior: 1.58, transmission: 0.62, absorption: 0.12, roughness: 0.55, tint: SIMD3<Double>(0.9, 0.93, 0.96), thicknessMeters: 0.016, shadowTransparency: 0.4)
        }
    }
}

public struct ArchitecturalMaterialDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var category: ArchitecturalMaterialCategory
    public var realWorldWidthMeters: Double
    public var realWorldHeightMeters: Double
    public var textureRotationDegrees: Double
    public var manufacturerTag: String?
    public var favorite: Bool
    public var recentlyUsed: Bool
    public var glass: ArchitecturalGlassProperties?

    public init(id: UUID = UUID(),
                name: String,
                category: ArchitecturalMaterialCategory,
                realWorldWidthMeters: Double = 1,
                realWorldHeightMeters: Double = 1,
                textureRotationDegrees: Double = 0,
                manufacturerTag: String? = nil,
                favorite: Bool = false,
                recentlyUsed: Bool = false,
                glass: ArchitecturalGlassProperties? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.realWorldWidthMeters = max(0.001, realWorldWidthMeters)
        self.realWorldHeightMeters = max(0.001, realWorldHeightMeters)
        self.textureRotationDegrees = textureRotationDegrees
        self.manufacturerTag = manufacturerTag
        self.favorite = favorite
        self.recentlyUsed = recentlyUsed
        self.glass = glass
    }
}

public struct ArchitecturalMaterialLibrary: Codable, Equatable, Sendable {
    public var materials: [ArchitecturalMaterialDescriptor]

    public init(materials: [ArchitecturalMaterialDescriptor] = ArchitecturalMaterialLibrary.defaults) {
        self.materials = materials
    }

    public func materials(in category: ArchitecturalMaterialCategory) -> [ArchitecturalMaterialDescriptor] {
        materials.filter { $0.category == category }
    }

    public var favorites: [ArchitecturalMaterialDescriptor] {
        materials.filter(\.favorite)
    }

    @discardableResult
    public mutating func addMaterial(named name: String = "Architectural Material",
                                     category: ArchitecturalMaterialCategory = .concrete,
                                     realWorldWidthMeters: Double = 1,
                                     realWorldHeightMeters: Double = 1) -> UUID {
        let material = ArchitecturalMaterialDescriptor(name: name,
                                                       category: category,
                                                       realWorldWidthMeters: realWorldWidthMeters,
                                                       realWorldHeightMeters: realWorldHeightMeters)
        materials.append(material)
        return material.id
    }

    public mutating func removeMaterial(id: UUID) -> UUID? {
        guard materials.count > 1,
              let index = materials.firstIndex(where: { $0.id == id }) else {
            return materials.first?.id
        }
        materials.remove(at: index)
        if materials.indices.contains(index) {
            return materials[index].id
        }
        return materials.last?.id
    }

    public mutating func markRecentlyUsed(_ id: UUID) {
        for index in materials.indices {
            materials[index].recentlyUsed = materials[index].id == id
        }
    }

    public static let defaults: [ArchitecturalMaterialDescriptor] = [
        ArchitecturalMaterialDescriptor(name: "Cast Concrete 1m", category: .concrete, realWorldWidthMeters: 1, realWorldHeightMeters: 1, favorite: true),
        ArchitecturalMaterialDescriptor(name: "White Plaster", category: .plaster, realWorldWidthMeters: 2, realWorldHeightMeters: 2),
        ArchitecturalMaterialDescriptor(name: "Modular Brick Running Bond", category: .brick, realWorldWidthMeters: 0.6, realWorldHeightMeters: 0.2),
        ArchitecturalMaterialDescriptor(name: "Oak Floor Boards", category: .wood, realWorldWidthMeters: 1.8, realWorldHeightMeters: 0.18, favorite: true),
        ArchitecturalMaterialDescriptor(name: "Terrazzo Large Aggregate", category: .terrazzo, realWorldWidthMeters: 1.2, realWorldHeightMeters: 1.2),
        ArchitecturalMaterialDescriptor(name: "Low Iron Glass", category: .glass, realWorldWidthMeters: 1, realWorldHeightMeters: 1, glass: .preset(.lowIron)),
        ArchitecturalMaterialDescriptor(name: "Frosted Interior Glass", category: .glass, realWorldWidthMeters: 1, realWorldHeightMeters: 1, glass: .preset(.frosted))
    ]
}

public enum ArchitecturalMaterialAssignmentScope: String, Codable, Equatable, Sendable {
    case importedMaterialName
    case importedObjectName
}

public struct ArchitecturalMaterialAssignment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var scope: ArchitecturalMaterialAssignmentScope
    public var sourceName: String
    public var materialID: UUID

    public init(id: UUID = UUID(),
                scope: ArchitecturalMaterialAssignmentScope = .importedMaterialName,
                sourceName: String,
                materialID: UUID) {
        self.id = id
        self.scope = scope
        self.sourceName = sourceName
        self.materialID = materialID
    }
}

public struct ArchitecturalMaterialAssignmentSet: Codable, Equatable, Sendable {
    public var assignments: [ArchitecturalMaterialAssignment]

    public init(assignments: [ArchitecturalMaterialAssignment] = []) {
        self.assignments = assignments
    }

    public func materialID(forImportedMaterialName name: String) -> UUID? {
        assignments.first {
            $0.scope == .importedMaterialName && namesMatch($0.sourceName, name)
        }?.materialID
    }

    public func materialID(forImportedObjectName name: String) -> UUID? {
        assignments.first {
            $0.scope == .importedObjectName && namesMatch($0.sourceName, name)
        }?.materialID
    }

    @discardableResult
    public mutating func assignImportedMaterial(named sourceName: String,
                                                to materialID: UUID) -> UUID {
        upsert(scope: .importedMaterialName, sourceName: sourceName, materialID: materialID)
    }

    @discardableResult
    public mutating func assignImportedObject(named sourceName: String,
                                              to materialID: UUID) -> UUID {
        upsert(scope: .importedObjectName, sourceName: sourceName, materialID: materialID)
    }

    public mutating func clearImportedMaterial(named sourceName: String) {
        clear(scope: .importedMaterialName, sourceName: sourceName)
    }

    public mutating func clearImportedObject(named sourceName: String) {
        clear(scope: .importedObjectName, sourceName: sourceName)
    }

    public func validationIssues(materialLibrary: ArchitecturalMaterialLibrary,
                                 importedScene: ImportedArchitecturalScene?) -> [ArchitecturalMaterialAssignmentIssue] {
        let materialIDs = Set(materialLibrary.materials.map(\.id))
        return assignments.flatMap { assignment in
            var issues: [ArchitecturalMaterialAssignmentIssue] = []
            if materialIDs.contains(assignment.materialID) == false {
                issues.append(ArchitecturalMaterialAssignmentIssue(assignment: assignment,
                                                                   issue: .missingMaterial))
            }
            if let importedScene, sourceExists(for: assignment, in: importedScene) == false {
                issues.append(ArchitecturalMaterialAssignmentIssue(assignment: assignment,
                                                                   issue: .missingSource))
            }
            return issues
        }
    }

    @discardableResult
    public mutating func pruneInvalidAssignments(materialLibrary: ArchitecturalMaterialLibrary,
                                                 importedScene: ImportedArchitecturalScene?) -> Int {
        let invalidAssignmentIDs = Set(validationIssues(materialLibrary: materialLibrary,
                                                        importedScene: importedScene).map { $0.assignment.id })
        guard invalidAssignmentIDs.isEmpty == false else {
            return 0
        }
        let originalCount = assignments.count
        assignments.removeAll { invalidAssignmentIDs.contains($0.id) }
        return originalCount - assignments.count
    }

    @discardableResult
    private mutating func upsert(scope: ArchitecturalMaterialAssignmentScope,
                                 sourceName: String,
                                 materialID: UUID) -> UUID {
        let trimmedName = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = assignments.firstIndex(where: {
            $0.scope == scope && namesMatch($0.sourceName, trimmedName)
        }) {
            assignments[index].sourceName = trimmedName
            assignments[index].materialID = materialID
            return assignments[index].id
        }
        let assignment = ArchitecturalMaterialAssignment(scope: scope,
                                                         sourceName: trimmedName,
                                                         materialID: materialID)
        assignments.append(assignment)
        return assignment.id
    }

    private mutating func clear(scope: ArchitecturalMaterialAssignmentScope,
                                sourceName: String) {
        let trimmedName = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        assignments.removeAll {
            $0.scope == scope
                && $0.sourceName.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    private func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func sourceExists(for assignment: ArchitecturalMaterialAssignment,
                              in importedScene: ImportedArchitecturalScene) -> Bool {
        switch assignment.scope {
        case .importedMaterialName:
            return importedScene.summary.materialPreviews.contains {
                namesMatch($0.name, assignment.sourceName)
            }
        case .importedObjectName:
            return importedScene.summary.objectPreviews.contains {
                namesMatch($0.name, assignment.sourceName)
            }
        }
    }
}

public enum ArchitecturalMaterialAssignmentIssueKind: String, Codable, Equatable, Sendable {
    case missingMaterial
    case missingSource
}

public struct ArchitecturalMaterialAssignmentIssue: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var assignment: ArchitecturalMaterialAssignment
    public var issue: ArchitecturalMaterialAssignmentIssueKind

    public init(id: UUID = UUID(),
                assignment: ArchitecturalMaterialAssignment,
                issue: ArchitecturalMaterialAssignmentIssueKind) {
        self.id = id
        self.assignment = assignment
        self.issue = issue
    }
}

enum ArchitecturalCSV {
    static func row(_ fields: [String]) -> String {
        fields.map(escape).joined(separator: ",")
    }

    static func escape(_ field: String) -> String {
        guard field.contains(",")
            || field.contains("\"")
            || field.contains("\n")
            || field.contains("\r") else {
            return field
        }
        return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}

enum ArchitecturalMarkdown {
    static func tableRow(_ fields: [String]) -> String {
        "| \(fields.map(escapeTableCell).joined(separator: " | ")) |"
    }

    static func escapeTableCell(_ field: String) -> String {
        field
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\r\n", with: "<br>")
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "\r", with: "<br>")
    }
}

public struct MaterialScheduleReport: Codable, Equatable, Sendable {
    public var projectName: String
    public var clientName: String
    public var generatedAt: Date
    public var rows: [MaterialScheduleReportRow]
    public var assignmentRows: [MaterialAssignmentReportRow]
    public var sourceCoverageRows: [MaterialSourceCoverageReportRow]
    public var coverageSummary: MaterialAssignmentCoverageSummary
    public var assignmentIssueRows: [MaterialAssignmentIssueReportRow]

    public init(projectName: String,
                clientName: String,
                generatedAt: Date,
                rows: [MaterialScheduleReportRow],
                assignmentRows: [MaterialAssignmentReportRow] = [],
                sourceCoverageRows: [MaterialSourceCoverageReportRow] = [],
                coverageSummary: MaterialAssignmentCoverageSummary? = nil,
                assignmentIssueRows: [MaterialAssignmentIssueReportRow] = []) {
        self.projectName = projectName
        self.clientName = clientName
        self.generatedAt = generatedAt
        self.rows = rows
        self.assignmentRows = assignmentRows
        self.sourceCoverageRows = sourceCoverageRows
        self.coverageSummary = coverageSummary ?? MaterialAssignmentCoverageSummary(rows: sourceCoverageRows)
        self.assignmentIssueRows = assignmentIssueRows
    }

    public func markdown() -> String {
        var lines: [String] = [
            "# \(projectName) Material Schedule",
            "",
            "## Project",
            "",
            "- Client: \(clientName.isEmpty ? "Unspecified" : clientName)",
            "- Materials: \(rows.count)",
            "- Assignments: \(assignmentRows.count)",
            "- Import sources: \(sourceCoverageRows.count)",
            "- Import coverage: \(format(coverageSummary.coverageFraction * 100, precision: 0))%",
            "- Triangle coverage: \(format(coverageSummary.triangleCoverageFraction * 100, precision: 0))%",
            "- Assignment issues: \(assignmentIssueRows.count)",
            "",
            "## Materials",
            "",
            "| Material | Category | Size m | Rotation | Manufacturer | Favorite | Recent | Glass Preset |",
            "| --- | --- | ---: | ---: | --- | --- | --- | --- |"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalMarkdown.tableRow([
                row.name,
                row.category.rawValue,
                "\(format(row.realWorldWidthMeters, precision: 3)) x \(format(row.realWorldHeightMeters, precision: 3))",
                format(row.textureRotationDegrees, precision: 1),
                row.manufacturerTag ?? "",
                row.favorite ? "Yes" : "No",
                row.recentlyUsed ? "Yes" : "No",
                row.glassPreset?.rawValue ?? ""
            ])
        })
        if assignmentRows.isEmpty == false {
            lines.append("")
            lines.append("## Assignments")
            lines.append("")
            lines.append("| Scope | Source | Material | Category |")
            lines.append("| --- | --- | --- | --- |")
            lines.append(contentsOf: assignmentRows.map { row in
                ArchitecturalMarkdown.tableRow([
                    row.scope.rawValue,
                    row.sourceName,
                    row.targetMaterialName,
                    row.targetCategory?.rawValue ?? "missing"
                ])
            })
        }
        if sourceCoverageRows.isEmpty == false {
            lines.append("")
            lines.append("## Import Coverage")
            lines.append("")
            lines.append("| Scope | Source | Assigned | Material | Category | Triangles |")
            lines.append("| --- | --- | --- | --- | --- | ---: |")
            lines.append(contentsOf: sourceCoverageRows.map { row in
                ArchitecturalMarkdown.tableRow([
                    row.scope.rawValue,
                    row.sourceName,
                    row.isAssigned ? "Yes" : "No",
                    row.assignedMaterialName ?? "",
                    row.targetCategory?.rawValue ?? "",
                    row.triangleCount.map(String.init) ?? ""
                ])
            })
        }
        if assignmentIssueRows.isEmpty == false {
            lines.append("")
            lines.append("## Assignment Issues")
            lines.append("")
            lines.append("| Issue | Scope | Source | Material |")
            lines.append("| --- | --- | --- | --- |")
            lines.append(contentsOf: assignmentIssueRows.map { row in
                ArchitecturalMarkdown.tableRow([
                    row.issue.rawValue,
                    row.scope.rawValue,
                    row.sourceName,
                    row.targetMaterialName
                ])
            })
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public func csv() -> String {
        var lines = [
            "material,category,width_m,height_m,rotation_degrees,manufacturer,favorite,recent,glass_preset,ior,transmission,roughness,thickness_m"
        ]
        lines.append(contentsOf: rows.map { row in
            ArchitecturalCSV.row([
                row.name,
                row.category.rawValue,
                format(row.realWorldWidthMeters, precision: 4),
                format(row.realWorldHeightMeters, precision: 4),
                format(row.textureRotationDegrees, precision: 2),
                row.manufacturerTag ?? "",
                row.favorite ? "true" : "false",
                row.recentlyUsed ? "true" : "false",
                row.glassPreset?.rawValue ?? "",
                row.ior.map { format($0, precision: 4) } ?? "",
                row.transmission.map { format($0, precision: 4) } ?? "",
                row.roughness.map { format($0, precision: 4) } ?? "",
                row.thicknessMeters.map { format($0, precision: 4) } ?? ""
            ])
        })
        if assignmentRows.isEmpty == false {
            lines.append("")
            lines.append("assignments")
            lines.append("scope,source,target_material,category")
            lines.append(contentsOf: assignmentRows.map { row in
                ArchitecturalCSV.row([
                    row.scope.rawValue,
                    row.sourceName,
                    row.targetMaterialName,
                    row.targetCategory?.rawValue ?? "missing"
                ])
            })
        }
        if sourceCoverageRows.isEmpty == false {
            lines.append("")
            lines.append("import_coverage")
            lines.append("scope,source,assigned,target_material,category,triangles")
            lines.append(contentsOf: sourceCoverageRows.map { row in
                ArchitecturalCSV.row([
                    row.scope.rawValue,
                    row.sourceName,
                    row.isAssigned ? "true" : "false",
                    row.assignedMaterialName ?? "",
                    row.targetCategory?.rawValue ?? "",
                    row.triangleCount.map(String.init) ?? ""
                ])
            })
        }
        if assignmentIssueRows.isEmpty == false {
            lines.append("")
            lines.append("assignment_issues")
            lines.append("issue,scope,source,target_material")
            lines.append(contentsOf: assignmentIssueRows.map { row in
                ArchitecturalCSV.row([
                    row.issue.rawValue,
                    row.scope.rawValue,
                    row.sourceName,
                    row.targetMaterialName
                ])
            })
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double, precision: Int) -> String {
        String(format: "%.\(precision)f", value)
    }
}

public struct MaterialScheduleReportRow: Codable, Equatable, Sendable {
    public var materialID: UUID
    public var name: String
    public var category: ArchitecturalMaterialCategory
    public var realWorldWidthMeters: Double
    public var realWorldHeightMeters: Double
    public var textureRotationDegrees: Double
    public var manufacturerTag: String?
    public var favorite: Bool
    public var recentlyUsed: Bool
    public var glassPreset: ArchitecturalGlassPreset?
    public var ior: Double?
    public var transmission: Double?
    public var roughness: Double?
    public var thicknessMeters: Double?

    public init(material: ArchitecturalMaterialDescriptor) {
        self.materialID = material.id
        self.name = material.name
        self.category = material.category
        self.realWorldWidthMeters = material.realWorldWidthMeters
        self.realWorldHeightMeters = material.realWorldHeightMeters
        self.textureRotationDegrees = material.textureRotationDegrees
        self.manufacturerTag = material.manufacturerTag
        self.favorite = material.favorite
        self.recentlyUsed = material.recentlyUsed
        self.glassPreset = material.glass?.preset
        self.ior = material.glass?.ior
        self.transmission = material.glass?.transmission
        self.roughness = material.glass?.roughness
        self.thicknessMeters = material.glass?.thicknessMeters
    }
}

public struct MaterialAssignmentReportRow: Codable, Equatable, Sendable {
    public var scope: ArchitecturalMaterialAssignmentScope
    public var sourceName: String
    public var targetMaterialID: UUID
    public var targetMaterialName: String
    public var targetCategory: ArchitecturalMaterialCategory?

    public init(assignment: ArchitecturalMaterialAssignment,
                materialLibrary: ArchitecturalMaterialLibrary) {
        let material = materialLibrary.materials.first { $0.id == assignment.materialID }
        self.scope = assignment.scope
        self.sourceName = assignment.sourceName
        self.targetMaterialID = assignment.materialID
        self.targetMaterialName = material?.name ?? "Missing Material"
        self.targetCategory = material?.category
    }
}

public struct MaterialSourceCoverageReportRow: Codable, Equatable, Sendable {
    public var scope: ArchitecturalMaterialAssignmentScope
    public var sourceName: String
    public var assignedMaterialID: UUID?
    public var assignedMaterialName: String?
    public var targetCategory: ArchitecturalMaterialCategory?
    public var triangleCount: Int?

    public var isAssigned: Bool { assignedMaterialID != nil }

    public init(scope: ArchitecturalMaterialAssignmentScope,
                sourceName: String,
                assignedMaterialID: UUID?,
                materialLibrary: ArchitecturalMaterialLibrary,
                triangleCount: Int? = nil) {
        let material = assignedMaterialID.flatMap { materialID in
            materialLibrary.materials.first { $0.id == materialID }
        }
        self.scope = scope
        self.sourceName = sourceName
        self.assignedMaterialID = assignedMaterialID
        self.assignedMaterialName = assignedMaterialID == nil ? nil : (material?.name ?? "Missing Material")
        self.targetCategory = material?.category
        self.triangleCount = triangleCount.map { max(0, $0) }
    }
}

public struct MaterialAssignmentCoverageSummary: Codable, Equatable, Sendable {
    public var materialSourceCount: Int
    public var mappedMaterialSourceCount: Int
    public var objectSourceCount: Int
    public var mappedObjectSourceCount: Int
    public var triangleSourceCount: Int
    public var mappedTriangleSourceCount: Int

    public var sourceCount: Int { materialSourceCount + objectSourceCount }
    public var mappedSourceCount: Int { mappedMaterialSourceCount + mappedObjectSourceCount }
    public var unmappedSourceCount: Int { max(0, sourceCount - mappedSourceCount) }
    public var coverageFraction: Double {
        guard sourceCount > 0 else { return 0 }
        return Double(mappedSourceCount) / Double(sourceCount)
    }
    public var triangleCoverageFraction: Double {
        guard triangleSourceCount > 0 else { return 0 }
        return Double(mappedTriangleSourceCount) / Double(triangleSourceCount)
    }

    public init(materialSourceCount: Int = 0,
                mappedMaterialSourceCount: Int = 0,
                objectSourceCount: Int = 0,
                mappedObjectSourceCount: Int = 0,
                triangleSourceCount: Int = 0,
                mappedTriangleSourceCount: Int = 0) {
        self.materialSourceCount = max(0, materialSourceCount)
        self.mappedMaterialSourceCount = max(0, min(mappedMaterialSourceCount, self.materialSourceCount))
        self.objectSourceCount = max(0, objectSourceCount)
        self.mappedObjectSourceCount = max(0, min(mappedObjectSourceCount, self.objectSourceCount))
        self.triangleSourceCount = max(0, triangleSourceCount)
        self.mappedTriangleSourceCount = max(0, min(mappedTriangleSourceCount, self.triangleSourceCount))
    }

    public init(rows: [MaterialSourceCoverageReportRow]) {
        let materialRows = rows.filter { $0.scope == .importedMaterialName }
        let objectRows = rows.filter { $0.scope == .importedObjectName }
        self.init(
            materialSourceCount: materialRows.count,
            mappedMaterialSourceCount: materialRows.filter(\.isAssigned).count,
            objectSourceCount: objectRows.count,
            mappedObjectSourceCount: objectRows.filter(\.isAssigned).count,
            triangleSourceCount: objectRows.reduce(0) { $0 + ($1.triangleCount ?? 0) },
            mappedTriangleSourceCount: objectRows.filter(\.isAssigned).reduce(0) { $0 + ($1.triangleCount ?? 0) }
        )
    }
}

public struct MaterialAssignmentIssueReportRow: Codable, Equatable, Sendable {
    public var issue: ArchitecturalMaterialAssignmentIssueKind
    public var scope: ArchitecturalMaterialAssignmentScope
    public var sourceName: String
    public var targetMaterialID: UUID
    public var targetMaterialName: String

    public init(issue: ArchitecturalMaterialAssignmentIssue,
                materialLibrary: ArchitecturalMaterialLibrary) {
        let material = materialLibrary.materials.first { $0.id == issue.assignment.materialID }
        self.issue = issue.issue
        self.scope = issue.assignment.scope
        self.sourceName = issue.assignment.sourceName
        self.targetMaterialID = issue.assignment.materialID
        self.targetMaterialName = material?.name ?? "Missing Material"
    }
}

public struct MaterialScheduleReportGenerator: Sendable {
    public init() {}

    public func coverageSummary(importedScene: ImportedArchitecturalScene?,
                                materialLibrary: ArchitecturalMaterialLibrary,
                                materialAssignments: ArchitecturalMaterialAssignmentSet) -> MaterialAssignmentCoverageSummary {
        MaterialAssignmentCoverageSummary(
            rows: sourceCoverageRows(importedScene: importedScene,
                                     materialLibrary: materialLibrary,
                                     materialAssignments: materialAssignments)
        )
    }

    public func report(project: ArchitecturalProject,
                       materialLibrary: ArchitecturalMaterialLibrary,
                       materialAssignments: ArchitecturalMaterialAssignmentSet = ArchitecturalMaterialAssignmentSet(),
                       importedScene: ImportedArchitecturalScene? = nil,
                       generatedAt: Date = Date()) -> MaterialScheduleReport {
        let assignmentRows = materialAssignments.assignments
            .sorted {
                if $0.scope.rawValue == $1.scope.rawValue {
                    return $0.sourceName.localizedCaseInsensitiveCompare($1.sourceName) == .orderedAscending
                }
                return $0.scope.rawValue < $1.scope.rawValue
            }
            .map {
                MaterialAssignmentReportRow(assignment: $0, materialLibrary: materialLibrary)
            }
        let sourceCoverageRows = sourceCoverageRows(importedScene: importedScene,
                                                    materialLibrary: materialLibrary,
                                                    materialAssignments: materialAssignments)
        let assignmentIssueRows = materialAssignments.validationIssues(materialLibrary: materialLibrary,
                                                                       importedScene: importedScene)
            .map { MaterialAssignmentIssueReportRow(issue: $0, materialLibrary: materialLibrary) }
        return MaterialScheduleReport(
            projectName: project.name,
            clientName: project.clientName,
            generatedAt: generatedAt,
            rows: materialLibrary.materials.map(MaterialScheduleReportRow.init),
            assignmentRows: assignmentRows,
            sourceCoverageRows: sourceCoverageRows,
            coverageSummary: MaterialAssignmentCoverageSummary(rows: sourceCoverageRows),
            assignmentIssueRows: assignmentIssueRows
        )
    }

    private func sourceCoverageRows(importedScene: ImportedArchitecturalScene?,
                                    materialLibrary: ArchitecturalMaterialLibrary,
                                    materialAssignments: ArchitecturalMaterialAssignmentSet) -> [MaterialSourceCoverageReportRow] {
        guard let importedScene else {
            return []
        }

        let materialRows = importedScene.summary.materialPreviews.map { material in
            MaterialSourceCoverageReportRow(
                scope: .importedMaterialName,
                sourceName: material.name,
                assignedMaterialID: materialAssignments.materialID(forImportedMaterialName: material.name),
                materialLibrary: materialLibrary
            )
        }
        let objectRows = importedScene.summary.objectPreviews.map { object in
            let assignedMaterialID = materialAssignments.materialID(forImportedObjectName: object.name)
                ?? object.materialName.flatMap { materialAssignments.materialID(forImportedMaterialName: $0) }
            return MaterialSourceCoverageReportRow(
                scope: .importedObjectName,
                sourceName: object.name,
                assignedMaterialID: assignedMaterialID,
                materialLibrary: materialLibrary,
                triangleCount: object.triangleCount
            )
        }

        return (materialRows + objectRows).sorted {
            if $0.scope.rawValue == $1.scope.rawValue {
                return $0.sourceName.localizedCaseInsensitiveCompare($1.sourceName) == .orderedAscending
            }
            return $0.scope.rawValue < $1.scope.rawValue
        }
    }
}
