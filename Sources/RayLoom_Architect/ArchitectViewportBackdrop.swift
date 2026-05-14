import RayLoom_ArchitectKit
import SwiftUI

struct ArchitectViewportBackdrop: View {
    private static let previewTriangleDrawLimit = 12_000
    private static let maxFixtureGlyphs = 10

    let importedScene: ImportedArchitecturalScene?
    let workspaceMode: ArchitecturalWorkspaceMode
    let solarPosition: SolarPosition
    let environment: EnvironmentLightingDescriptor
    let lightingPlan: ArchitecturalLightingPlan
    let selectedFixtureID: UUID?
    let analysisProbeSet: AnalysisProbeSet
    let selectedAnalysisProbeID: UUID?
    let analysisReadings: [AnalysisProbeReading]

    var body: some View {
        Canvas { context, size in
            drawBackground(in: &context, size: size)
            drawGroundGrid(in: &context, size: size)
            drawAxes(in: &context, size: size)
            drawSunVector(in: &context, size: size)
            drawLightingPools(importedScene: importedScene, in: &context, size: size)
            drawIlluminanceGroundOverlay(importedScene: importedScene, in: &context, size: size)
            if let importedScene, importedScene.summary.triangleCount > 0 {
                drawImportedScene(importedScene, in: &context, size: size)
            } else {
                drawDefaultMassing(in: &context, size: size)
            }
            drawLightingOverlay(importedScene: importedScene, in: &context, size: size)
            drawAnalysisGridOverlay(importedScene: importedScene, in: &context, size: size)
            drawAnalysisProbeOverlay(importedScene: importedScene, in: &context, size: size)
            drawViewportLabel(importedScene, in: &context, size: size)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func drawBackground(in context: inout GraphicsContext, size: CGSize) {
        let sky = Path(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.58))
        let ground = Path(CGRect(x: 0, y: size.height * 0.58, width: size.width, height: size.height * 0.42))
        context.fill(sky, with: .color(skyColor))
        context.fill(ground, with: .color(Color(red: 0.40, green: 0.45, blue: 0.43)))

        var horizon = Path()
        horizon.move(to: CGPoint(x: 0, y: size.height * 0.58))
        horizon.addLine(to: CGPoint(x: size.width, y: size.height * 0.58))
        context.stroke(horizon, with: .color(.white.opacity(0.38)), lineWidth: 1.5)
    }

    private func drawGroundGrid(in context: inout GraphicsContext, size: CGSize) {
        let horizonY = size.height * 0.58
        let vanishing = CGPoint(x: size.width * 0.52, y: horizonY)
        var grid = Path()

        for i in stride(from: -14, through: 14, by: 1) {
            let x = size.width * 0.5 + CGFloat(i) * 42
            grid.move(to: CGPoint(x: x, y: size.height))
            grid.addLine(to: vanishing)
        }

        for step in 0..<13 {
            let t = CGFloat(step) / 12
            let y = horizonY + pow(t, 1.7) * (size.height - horizonY)
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }

        context.stroke(grid, with: .color(.white.opacity(0.18)), lineWidth: 1)
    }

    private func drawAxes(in context: inout GraphicsContext, size: CGSize) {
        let origin = CGPoint(x: size.width * 0.18, y: size.height * 0.82)
        drawLine(from: origin, to: CGPoint(x: origin.x + 78, y: origin.y + 18), color: Color(red: 0.83, green: 0.28, blue: 0.24), in: &context)
        drawLine(from: origin, to: CGPoint(x: origin.x - 54, y: origin.y + 30), color: Color(red: 0.24, green: 0.60, blue: 0.35), in: &context)
        drawLine(from: origin, to: CGPoint(x: origin.x, y: origin.y - 76), color: Color(red: 0.24, green: 0.42, blue: 0.78), in: &context)
    }

    private func drawSunVector(in context: inout GraphicsContext, size: CGSize) {
        let altitude = max(0, min(90, solarPosition.altitudeDegrees)) / 90
        let start = CGPoint(x: size.width * 0.82, y: size.height * (0.20 + 0.18 * (1 - altitude)))
        let end = CGPoint(x: start.x - 74, y: start.y + 46)
        drawLine(from: start, to: end, color: Color(red: 1.0, green: 0.74, blue: 0.30), width: 3, in: &context)
        context.fill(Path(ellipseIn: CGRect(x: start.x - 13, y: start.y - 13, width: 26, height: 26)),
                     with: .color(Color(red: 1.0, green: 0.79, blue: 0.32)))
    }

    private func drawImportedScene(_ scene: ImportedArchitecturalScene, in context: inout GraphicsContext, size: CGSize) {
        if !scene.summary.previewMeshes.isEmpty, let bounds = scene.summary.bounds {
            drawPreviewMeshes(scene.summary.previewMeshes,
                              bounds: bounds,
                              materials: scene.summary.materialPreviews,
                              importedScene: scene,
                              in: &context,
                              size: size)
            return
        }

        let bounds = scene.summary.bounds
        let drawableObjects = scene.summary.objectPreviews.filter { $0.triangleCount > 0 }.prefix(6)
        guard !drawableObjects.isEmpty else {
            drawImportedBounds(scene, in: &context, size: size)
            return
        }
        drawImportedBounds(scene, in: &context, size: size, bounds: bounds)
        let maxTriangles = max(1, drawableObjects.map(\.triangleCount).max() ?? 1)
        let totalWidth = min(size.width * 0.56, CGFloat(drawableObjects.count) * 92)
        let startX = size.width * 0.5 - totalWidth / 2
        for (index, object) in drawableObjects.enumerated() {
            let weight = CGFloat(object.triangleCount) / CGFloat(maxTriangles)
            let x = drawableObjects.count == 1
                ? size.width * 0.5
                : startX + CGFloat(index) * (totalWidth / CGFloat(drawableObjects.count - 1))
            let center = CGPoint(x: x,
                                 y: size.height * (0.70 - 0.018 * CGFloat(index % 2)))
            drawBlock(center: center,
                      width: size.width * (0.08 + 0.08 * weight),
                      depth: size.height * (0.12 + 0.06 * weight),
                      height: size.height * (0.18 + 0.24 * weight),
                      color: object.visible ? Color(red: 0.70, green: 0.74, blue: 0.76) : Color(red: 0.82, green: 0.60, blue: 0.36),
                      in: &context)
        }
    }

    private func drawPreviewMeshes(_ meshes: [CADBIMPreviewMesh],
                                   bounds: CADBIMImportBounds,
                                   materials: [CADBIMImportedMaterial],
                                   importedScene: ImportedArchitecturalScene,
                                   in context: inout GraphicsContext,
                                   size: CGSize) {
        let materialColors = Dictionary(uniqueKeysWithValues: materials.map { ($0.name, $0.baseColor) })
        let allTriangles = meshes
            .flatMap { mesh in mesh.triangles.map { (mesh: mesh, triangle: $0) } }
        let triangles = sampledPreviewTriangles(allTriangles, limit: Self.previewTriangleDrawLimit)
            .sorted { lhs, rhs in
                averageDepth(lhs.triangle, bounds: bounds) > averageDepth(rhs.triangle, bounds: bounds)
            }

        for item in triangles {
            let points = [
                project(item.triangle.a, bounds: bounds, size: size),
                project(item.triangle.b, bounds: bounds, size: size),
                project(item.triangle.c, bounds: bounds, size: size)
            ]
            var path = Path()
            path.move(to: points[0])
            path.addLine(to: points[1])
            path.addLine(to: points[2])
            path.closeSubpath()

            let baseColor = item.triangle.materialName.flatMap { materialColors[$0] }
                ?? CADBIMLinearColor(red: 0.70, green: 0.74, blue: 0.76)
            let shade = shadeFactor(item.triangle, bounds: bounds)
            let artificialLight = lightingContribution(at: triangleCentroid(points),
                                                       importedScene: importedScene,
                                                       size: size)
            let fill = Color(red: clamp(baseColor.red * shade + artificialLight.red),
                             green: clamp(baseColor.green * shade + artificialLight.green),
                             blue: clamp(baseColor.blue * shade + artificialLight.blue),
                             opacity: item.mesh.visible ? 0.92 : 0.45)
            context.fill(path, with: .color(fill))
            context.stroke(path, with: .color(.black.opacity(0.18)), lineWidth: 0.7)
        }
    }

    private func sampledPreviewTriangles(_ triangles: [(mesh: CADBIMPreviewMesh, triangle: CADBIMPreviewTriangle)],
                                         limit: Int) -> [(mesh: CADBIMPreviewMesh, triangle: CADBIMPreviewTriangle)] {
        guard triangles.count > limit, limit > 0 else {
            return triangles
        }

        let step = Double(triangles.count) / Double(limit)
        return (0..<limit).map { index in
            triangles[min(Int(Double(index) * step), triangles.count - 1)]
        }
    }

    private func project(_ vertex: CADBIMPreviewVertex,
                         bounds: CADBIMImportBounds,
                         size: CGSize) -> CGPoint {
        let centerX = (bounds.minX + bounds.maxX) * 0.5
        let centerZ = (bounds.minZ + bounds.maxZ) * 0.5
        let span = max(bounds.width + bounds.depth * 0.74, bounds.height * 1.35, 0.001)
        let scale = min(size.width * 0.58, size.height * 0.62) / span
        let x = vertex.x - centerX
        let z = vertex.z - centerZ
        let y = vertex.y - bounds.minY
        let screenX = size.width * 0.52 + (x - z * 0.74) * scale
        let screenY = size.height * 0.76 - y * scale - (x + z) * 0.16 * scale
        return CGPoint(x: screenX, y: screenY)
    }

    private func averageDepth(_ triangle: CADBIMPreviewTriangle, bounds: CADBIMImportBounds) -> Double {
        let centerX = (bounds.minX + bounds.maxX) * 0.5
        let centerZ = (bounds.minZ + bounds.maxZ) * 0.5
        let points = [triangle.a, triangle.b, triangle.c]
        return points.reduce(0) { $0 + ($1.x - centerX) + ($1.z - centerZ) } / 3
    }

    private func shadeFactor(_ triangle: CADBIMPreviewTriangle, bounds: CADBIMImportBounds) -> Double {
        let depth = averageDepth(triangle, bounds: bounds)
        let span = max(bounds.width + bounds.depth, 0.001)
        return max(0.58, min(1.08, 0.86 - depth / span * 0.18))
    }

    private func triangleCentroid(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(CGPoint.zero) { partial, point in
            CGPoint(x: partial.x + point.x, y: partial.y + point.y)
        }
        return CGPoint(x: sum.x / CGFloat(points.count),
                       y: sum.y / CGFloat(points.count))
    }

    private func drawImportedBounds(_ scene: ImportedArchitecturalScene,
                                    in context: inout GraphicsContext,
                                    size: CGSize,
                                    bounds: CADBIMImportBounds? = nil) {
        let bounds = bounds ?? scene.summary.bounds
        let width = max(0.18, min(0.58, CGFloat((bounds?.width ?? 8) / max(bounds?.diagonal ?? 14, 1))))
        let depth = max(0.16, min(0.42, CGFloat((bounds?.depth ?? 6) / max(bounds?.diagonal ?? 14, 1))))
        let height = max(0.18, min(0.48, CGFloat((bounds?.height ?? 4) / max(bounds?.diagonal ?? 14, 1)) + 0.12))
        drawBlock(center: CGPoint(x: size.width * 0.52, y: size.height * 0.66),
                  width: size.width * width,
                  depth: size.height * depth,
                  height: size.height * height,
                  color: Color(red: 0.60, green: 0.66, blue: 0.70).opacity(0.42),
                  in: &context)
    }

    private func drawDefaultMassing(in context: inout GraphicsContext, size: CGSize) {
        drawBlock(center: CGPoint(x: size.width * 0.42, y: size.height * 0.70),
                  width: size.width * 0.20,
                  depth: size.height * 0.18,
                  height: size.height * 0.28,
                  color: Color(red: 0.72, green: 0.70, blue: 0.64),
                  in: &context)
        drawBlock(center: CGPoint(x: size.width * 0.58, y: size.height * 0.68),
                  width: size.width * 0.24,
                  depth: size.height * 0.22,
                  height: size.height * 0.38,
                  color: Color(red: 0.62, green: 0.68, blue: 0.72),
                  in: &context)
    }

    private func drawLightingPools(importedScene: ImportedArchitecturalScene?,
                                   in context: inout GraphicsContext,
                                   size: CGSize) {
        let fixtures = visibleFixtures
        for (index, fixture) in fixtures.enumerated() {
            let anchor = fixtureAnchor(fixture, index: index, count: fixtures.count, importedScene: importedScene, size: size)
            let rgb = fixtureRGB(fixture)
            let color = Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
            let lumenWeight = min(1.0, max(0.18, log10(max(fixture.effectiveLumens, 10)) / 4.2))
            let range = fixtureRangePixels(fixture)
            let beamFactor = fixtureBeamWidthFactor(fixture)
            let poolWidth = CGFloat(62 + lumenWeight * 104) * beamFactor
            let poolHeight = CGFloat(18 + lumenWeight * 44)
            let aim = fixtureAimOffset(fixture, magnitude: range * 0.42)
            let poolCenter = CGPoint(x: anchor.x + aim.x,
                                     y: max(size.height * 0.62, anchor.y + aim.y + poolHeight * 2.2))

            for ring in 0..<3 {
                let growth = CGFloat(ring) * 0.34
                let rect = CGRect(x: poolCenter.x - poolWidth * (0.5 + growth),
                                  y: poolCenter.y - poolHeight * (0.5 + growth),
                                  width: poolWidth * (1 + growth * 2),
                                  height: poolHeight * (1 + growth * 2))
                context.fill(Path(ellipseIn: rect),
                             with: .color(color.opacity(0.09 / Double(ring + 1))))
            }
        }

        guard let importedScene else { return }
        for (index, light) in importedScene.summary.lightPreviews.prefix(8).enumerated() {
            guard light.type != .directional else { continue }
            let anchor = importedLightAnchor(light, index: index, scene: importedScene, size: size)
            let intensity = importedLightWeight(light)
            let color = Color(red: light.color.red, green: light.color.green, blue: light.color.blue)
            let poolWidth = CGFloat(70 + intensity * 190)
            let poolHeight = CGFloat(16 + intensity * 52)
            let poolCenter = CGPoint(x: anchor.x,
                                     y: max(size.height * 0.62, anchor.y + poolHeight * 1.8))
            for ring in 0..<3 {
                let growth = CGFloat(ring) * 0.36
                let rect = CGRect(x: poolCenter.x - poolWidth * (0.5 + growth),
                                  y: poolCenter.y - poolHeight * (0.5 + growth),
                                  width: poolWidth * (1 + growth * 2),
                                  height: poolHeight * (1 + growth * 2))
                context.fill(Path(ellipseIn: rect),
                             with: .color(color.opacity(0.075 / Double(ring + 1))))
            }
        }
    }

    private func drawIlluminanceGroundOverlay(importedScene: ImportedArchitecturalScene?,
                                              in context: inout GraphicsContext,
                                              size: CGSize) {
        guard workspaceMode == .lightingAnalysis else { return }

        let columns = 9
        let rows = 4
        let horizonY = size.height * 0.58
        let topY = horizonY + size.height * 0.035
        let bottomY = size.height * 0.93
        for row in 0..<rows {
            let rowT0 = CGFloat(row) / CGFloat(rows)
            let rowT1 = CGFloat(row + 1) / CGFloat(rows)
            let y0 = topY + pow(rowT0, 1.45) * (bottomY - topY)
            let y1 = topY + pow(rowT1, 1.45) * (bottomY - topY)
            let centerY = (y0 + y1) * 0.5
            let rowWidth0 = size.width * (0.20 + rowT0 * 0.82)
            let rowWidth1 = size.width * (0.20 + rowT1 * 0.82)
            let centerX = size.width * 0.52

            for column in 0..<columns {
                let colT0 = CGFloat(column) / CGFloat(columns)
                let colT1 = CGFloat(column + 1) / CGFloat(columns)
                let x00 = centerX - rowWidth0 / 2 + rowWidth0 * colT0
                let x01 = centerX - rowWidth0 / 2 + rowWidth0 * colT1
                let x11 = centerX - rowWidth1 / 2 + rowWidth1 * colT1
                let x10 = centerX - rowWidth1 / 2 + rowWidth1 * colT0
                let cellCenter = CGPoint(x: (x00 + x01 + x11 + x10) * 0.25, y: centerY)
                let value = estimatedAnalysisValue(at: cellCenter,
                                                   importedScene: importedScene,
                                                   size: size,
                                                   metric: analysisProbeSet.activeMetric)
                let color = falseColor(for: value, metric: analysisProbeSet.activeMetric)
                let path = polygon([
                    CGPoint(x: x00, y: y0),
                    CGPoint(x: x01, y: y0),
                    CGPoint(x: x11, y: y1),
                    CGPoint(x: x10, y: y1)
                ])
                context.fill(path, with: .color(color.opacity(0.24)))
                context.stroke(path, with: .color(.white.opacity(0.12)), lineWidth: 0.7)
            }
        }

        drawFalseColorLegend(in: &context, size: size)
    }

    private func drawAnalysisProbeOverlay(importedScene: ImportedArchitecturalScene?,
                                          in context: inout GraphicsContext,
                                          size: CGSize) {
        guard workspaceMode == .lightingAnalysis else { return }
        let readingsByProbeID = Dictionary(uniqueKeysWithValues: analysisReadings.map { ($0.probeID, $0) })
        for probe in analysisProbeSet.probes {
            let point = probeAnchor(probe, importedScene: importedScene, size: size)
            let reading = readingsByProbeID[probe.id]
            let value = reading.map { analysisValue($0, metric: analysisProbeSet.activeMetric) }
                ?? estimatedAnalysisValue(at: point,
                                          importedScene: importedScene,
                                          size: size,
                                          metric: analysisProbeSet.activeMetric)
            let color = falseColor(for: value, metric: analysisProbeSet.activeMetric)
            let radius: CGFloat = 8
            context.fill(Path(ellipseIn: CGRect(x: point.x - radius,
                                                y: point.y - radius,
                                                width: radius * 2,
                                                height: radius * 2)),
                         with: .color(color.opacity(0.92)))
            context.stroke(Path(ellipseIn: CGRect(x: point.x - radius - 2,
                                                  y: point.y - radius - 2,
                                                  width: (radius + 2) * 2,
                                                  height: (radius + 2) * 2)),
                           with: .color(.white.opacity(0.85)),
                           lineWidth: 1.3)
            let label = Text(formatAnalysisValue(value, metric: analysisProbeSet.activeMetric))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)
            context.draw(label, at: CGPoint(x: point.x, y: point.y - 18), anchor: .center)
        }
    }

    private func drawAnalysisGridOverlay(importedScene: ImportedArchitecturalScene?,
                                         in context: inout GraphicsContext,
                                         size: CGSize) {
        guard workspaceMode == .lightingAnalysis else { return }
        let selectedGridTag = selectedAnalysisProbeID
            .flatMap { selectedID in analysisProbeSet.probes.first { $0.id == selectedID } }
            .flatMap { probe in probe.tags.first { $0 != "sensor-grid" && UUID(uuidString: $0) != nil } }
        for grid in analysisProbeSet.sensorGrids.prefix(8) {
            let isSelected = selectedGridTag == grid.id.uuidString
            let points = grid.generatedProbes().map {
                probeAnchor($0, importedScene: importedScene, size: size)
            }
            guard !points.isEmpty else { continue }

            let hull = gridFootprint(grid, importedScene: importedScene, size: size)
            context.fill(hull, with: .color(Color.cyan.opacity(isSelected ? 0.13 : 0.08)))
            context.stroke(hull, with: .color(Color.cyan.opacity(isSelected ? 0.78 : 0.48)), lineWidth: isSelected ? 1.8 : 1.2)

            drawSensorGridLines(grid, importedScene: importedScene, selected: isSelected, in: &context, size: size)

            for point in points.prefix(256) {
                let rect = CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: rect), with: .color(Color.cyan.opacity(0.70)))
            }

            let labelPoint = points[0]
            let label = Text("\(grid.name)\n\(grid.probeCount) pts")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.86))
            context.draw(label, at: CGPoint(x: labelPoint.x, y: labelPoint.y - 26), anchor: .center)
        }
    }

    private func drawSensorGridLines(_ grid: AnalysisSensorGrid,
                                     importedScene: ImportedArchitecturalScene?,
                                     selected: Bool,
                                     in context: inout GraphicsContext,
                                     size: CGSize) {
        let columns = max(1, min(64, grid.columns))
        let rows = max(1, min(64, grid.rows))
        let spacing = max(0.05, min(20, grid.spacingMeters))
        let centerColumn = Double(columns - 1) * 0.5
        let centerRow = Double(rows - 1) * 0.5
        let color = Color.cyan.opacity(selected ? 0.42 : 0.28)

        for column in 0..<columns {
            let uOffset = (Double(column) - centerColumn) * spacing
            let start = grid.originMeters + grid.uAxis * uOffset + grid.vAxis * (-centerRow * spacing)
            let end = grid.originMeters + grid.uAxis * uOffset + grid.vAxis * (centerRow * spacing)
            drawLine(from: worldPoint(start, importedScene: importedScene, size: size),
                     to: worldPoint(end, importedScene: importedScene, size: size),
                     color: color,
                     width: selected ? 1.0 : 0.8,
                     in: &context)
        }

        for row in 0..<rows {
            let vOffset = (Double(row) - centerRow) * spacing
            let start = grid.originMeters + grid.uAxis * (-centerColumn * spacing) + grid.vAxis * vOffset
            let end = grid.originMeters + grid.uAxis * (centerColumn * spacing) + grid.vAxis * vOffset
            drawLine(from: worldPoint(start, importedScene: importedScene, size: size),
                     to: worldPoint(end, importedScene: importedScene, size: size),
                     color: color,
                     width: selected ? 1.0 : 0.8,
                     in: &context)
        }
    }

    private func gridFootprint(_ grid: AnalysisSensorGrid,
                               importedScene: ImportedArchitecturalScene?,
                               size: CGSize) -> Path {
        let columns = max(1, min(64, grid.columns))
        let rows = max(1, min(64, grid.rows))
        let spacing = max(0.05, min(20, grid.spacingMeters))
        let halfU = Double(columns - 1) * spacing * 0.5
        let halfV = Double(rows - 1) * spacing * 0.5
        let corners = [
            grid.originMeters + grid.uAxis * -halfU + grid.vAxis * -halfV,
            grid.originMeters + grid.uAxis * halfU + grid.vAxis * -halfV,
            grid.originMeters + grid.uAxis * halfU + grid.vAxis * halfV,
            grid.originMeters + grid.uAxis * -halfU + grid.vAxis * halfV
        ].map { worldPoint($0, importedScene: importedScene, size: size) }
        return polygon(corners)
    }

    private func drawFalseColorLegend(in context: inout GraphicsContext, size: CGSize) {
        let origin = CGPoint(x: size.width * 0.50 - 155, y: size.height - 78)
        let swatches = analysisLegendSwatches(for: analysisProbeSet.activeMetric)
        for (index, swatch) in swatches.enumerated() {
            let x = origin.x + CGFloat(index) * 76
            let rect = CGRect(x: x, y: origin.y, width: 42, height: 8)
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(swatch.color.opacity(0.82)))
            let label = Text(swatch.0)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.88))
            context.draw(label, at: CGPoint(x: x + 21, y: origin.y + 20), anchor: .center)
        }
    }

    private func drawLightingOverlay(importedScene: ImportedArchitecturalScene?,
                                     in context: inout GraphicsContext,
                                     size: CGSize) {
        let fixtures = visibleFixtures
        for (index, fixture) in fixtures.enumerated() {
            let anchor = fixtureAnchor(fixture, index: index, count: fixtures.count, importedScene: importedScene, size: size)
            drawFixtureGlyph(fixture, at: anchor, index: index, in: &context)
        }

        guard let importedScene else { return }
        let importedLights = importedScene.summary.lightPreviews.prefix(8)
        for (index, light) in importedLights.enumerated() {
            let anchor = importedLightAnchor(light, index: index, scene: importedScene, size: size)
            drawImportedLightGlyph(light, at: anchor, in: &context)
        }
    }

    private func fixtureAnchor(_ fixture: ArchitecturalLightFixture,
                               index: Int,
                               count: Int,
                               importedScene: ImportedArchitecturalScene?,
                               size: CGSize) -> CGPoint {
        if let bounds = importedScene?.summary.bounds {
            let vertex = CADBIMPreviewVertex(x: fixture.positionMeters.x,
                                             y: fixture.positionMeters.y,
                                             z: fixture.positionMeters.z)
            return project(vertex, bounds: bounds, size: size)
        }
        let placed = CGPoint(x: size.width * (0.52 + fixture.positionMeters.x * 0.055 - fixture.positionMeters.z * 0.035),
                             y: size.height * (0.72 - fixture.positionMeters.y * 0.07 - fixture.positionMeters.z * 0.035))
        if abs(fixture.positionMeters.x) > 0.001 || abs(fixture.positionMeters.z) > 0.001 {
            return placed
        }
        guard count > 1 else {
            return placed
        }
        let spacing = min(size.width * 0.10, 92)
        let total = spacing * CGFloat(count - 1)
        return CGPoint(x: size.width * 0.50 - total / 2 + CGFloat(index) * spacing,
                       y: size.height * (0.47 + CGFloat(index % 2) * 0.045))
    }

    private func importedLightAnchor(_ light: CADBIMImportedLight,
                                     index: Int,
                                     scene: ImportedArchitecturalScene,
                                     size: CGSize) -> CGPoint {
        if let bounds = scene.summary.bounds,
           let position = light.position,
           position.count >= 3 {
            let vertex = CADBIMPreviewVertex(x: position[0], y: position[1], z: position[2])
            return project(vertex, bounds: bounds, size: size)
        }
        return CGPoint(x: size.width * (0.34 + CGFloat(index % 4) * 0.11),
                       y: size.height * (0.42 + CGFloat(index / 4) * 0.06))
    }

    private func fixtureAimOffset(_ fixture: ArchitecturalLightFixture,
                                  magnitude: CGFloat) -> CGPoint {
        let direction = normalized(fixture.direction, fallback: SIMD3<Double>(0, -1, 0))
        let screenX = CGFloat(direction.x - direction.z * 0.74)
        let screenY = CGFloat(-direction.y - (direction.x + direction.z) * 0.16)
        let length = max(0.001, hypot(screenX, screenY))
        return CGPoint(x: screenX / length * magnitude,
                       y: screenY / length * magnitude)
    }

    private func probeAnchor(_ probe: AnalysisProbe,
                             importedScene: ImportedArchitecturalScene?,
                             size: CGSize) -> CGPoint {
        worldPoint(probe.positionMeters, importedScene: importedScene, size: size)
    }

    private func worldPoint(_ position: SIMD3<Double>,
                            importedScene: ImportedArchitecturalScene?,
                            size: CGSize) -> CGPoint {
        if let bounds = importedScene?.summary.bounds {
            let vertex = CADBIMPreviewVertex(x: position.x,
                                             y: position.y,
                                             z: position.z)
            return project(vertex, bounds: bounds, size: size)
        }
        return CGPoint(x: size.width * (0.52 + position.x * 0.055 - position.z * 0.035),
                       y: size.height * (0.72 - position.y * 0.07 - position.z * 0.035))
    }

    private var visibleFixtures: [ArchitecturalLightFixture] {
        Array(lightingPlan.activeFixtures
            .filter { $0.effectiveLumens > 1 }
            .prefix(Self.maxFixtureGlyphs))
    }

    private func lightingContribution(at point: CGPoint,
                                      importedScene: ImportedArchitecturalScene?,
                                      size: CGSize) -> CADBIMLinearColor {
        let fixtures = visibleFixtures

        var red = 0.0
        var green = 0.0
        var blue = 0.0
        for (index, fixture) in fixtures.enumerated() {
            let anchor = fixtureAnchor(fixture, index: index, count: fixtures.count, importedScene: importedScene, size: size)
            let dx = point.x - anchor.x
            let dy = point.y - anchor.y
            let distance = sqrt(dx * dx + dy * dy)
            let reach = fixtureRangePixels(fixture)
            let normalized = max(0, 1 - Double(distance / reach))
            let falloff = normalized * normalized
            let aim = fixtureAimOffset(fixture, magnitude: reach)
            let aimedPoint = CGPoint(x: anchor.x + aim.x, y: anchor.y + aim.y)
            let aimedDistance = hypot(point.x - aimedPoint.x, point.y - aimedPoint.y)
            let beamWidth = max(24, reach * fixtureBeamWidthFactor(fixture) * 0.42)
            let aimedFalloff = max(0, 1 - Double(aimedDistance / beamWidth))
            let directionalBoost = fixture.type == .spot || fixture.type == .iesFixture || fixture.type == .linear
                ? 0.45 + aimedFalloff * aimedFalloff * 0.75
                : 1
            let strength = min(0.32, log10(max(fixture.effectiveLumens, 10)) / 13.0) * falloff * directionalBoost
            let rgb = fixtureRGB(fixture)
            red += rgb.red * strength
            green += rgb.green * strength
            blue += rgb.blue * strength
        }

        if let importedScene {
            for (index, light) in importedScene.summary.lightPreviews.prefix(8).enumerated() {
                let rgb = light.color
                if light.type == .directional {
                    let directionalStrength = 0.035 + importedLightWeight(light) * 0.045
                    red += rgb.red * directionalStrength
                    green += rgb.green * directionalStrength
                    blue += rgb.blue * directionalStrength
                    continue
                }

                let anchor = importedLightAnchor(light, index: index, scene: importedScene, size: size)
                let dx = point.x - anchor.x
                let dy = point.y - anchor.y
                let distance = sqrt(dx * dx + dy * dy)
                let reach = CGFloat(90 + importedLightWeight(light) * 260)
                let normalized = max(0, 1 - Double(distance / reach))
                let falloff = normalized * normalized
                let strength = min(0.28, 0.07 + importedLightWeight(light) * 0.23) * falloff
                red += rgb.red * strength
                green += rgb.green * strength
                blue += rgb.blue * strength
            }
        }
        return CADBIMLinearColor(red: min(red, 0.38),
                                 green: min(green, 0.38),
                                 blue: min(blue, 0.38))
    }

    private func estimatedPreviewLux(at point: CGPoint,
                                     importedScene: ImportedArchitecturalScene?,
                                     size: CGSize) -> Double {
        let daylightLux = max(0, (environment.sun?.illuminanceLux ?? 0) * 0.08)
            + environment.skyLuminanceCandelaPerSquareMeter * .pi * 0.12
        let artificial = lightingContribution(at: point, importedScene: importedScene, size: size)
        let artificialLux = (artificial.red * 0.26 + artificial.green * 0.67 + artificial.blue * 0.07) * 2_600
        return max(0, daylightLux + artificialLux)
    }

    private func estimatedAnalysisValue(at point: CGPoint,
                                        importedScene: ImportedArchitecturalScene?,
                                        size: CGSize,
                                        metric: ArchitecturalAnalysisMetric) -> Double {
        let lux = estimatedPreviewLux(at: point, importedScene: importedScene, size: size)
        switch metric {
        case .illuminance:
            return lux
        case .luminance:
            return lux / .pi
        case .daylightFactor:
            return lux / 10_000 * 100
        case .sunlightHours:
            guard solarPosition.altitudeDegrees > 0 else { return 0 }
            let lateralFalloff = 1 - min(0.45, abs(point.x / max(size.width, 1) - 0.52) * 1.3)
            return min(12, max(0, solarPosition.altitudeDegrees / 90 * 10.5 * lateralFalloff))
        }
    }

    private func analysisValue(_ reading: AnalysisProbeReading,
                               metric: ArchitecturalAnalysisMetric) -> Double {
        switch metric {
        case .illuminance:
            return reading.totalIlluminanceLux
        case .luminance:
            return reading.estimatedLuminanceCandelaPerSquareMeter
        case .daylightFactor:
            return reading.daylightFactorPercent
        case .sunlightHours:
            guard solarPosition.altitudeDegrees > 0 else { return 0 }
            let targetInfluence = min(1, max(0, reading.targetRatio / 2))
            return min(12, solarPosition.altitudeDegrees / 90 * 10.5 * (0.65 + targetInfluence * 0.35))
        }
    }

    private func formatAnalysisValue(_ value: Double,
                                     metric: ArchitecturalAnalysisMetric) -> String {
        switch metric {
        case .illuminance:
            return String(format: "%.0f lx", value)
        case .luminance:
            return String(format: "%.0f cd/m2", value)
        case .daylightFactor:
            return String(format: "%.1f%% DF", value)
        case .sunlightHours:
            return String(format: "%.1f h", value)
        }
    }

    private func falseColor(for value: Double,
                            metric: ArchitecturalAnalysisMetric) -> Color {
        let normalized = min(1, max(0, value / analysisScaleMaximum(for: metric)))
        return falseColor(normalized: normalized)
    }

    private func falseColor(normalized value: Double) -> Color {
        switch value {
        case ..<0.22:
            let t = value / 0.22
            return Color(red: 0.12, green: 0.24 + 0.30 * t, blue: 0.86)
        case ..<0.48:
            let t = (value - 0.22) / 0.26
            return Color(red: 0.10, green: 0.56 + 0.34 * t, blue: 0.86 - 0.58 * t)
        case ..<0.72:
            let t = (value - 0.48) / 0.24
            return Color(red: 0.20 + 0.78 * t, green: 0.88, blue: 0.24 - 0.18 * t)
        default:
            let t = (value - 0.72) / 0.28
            return Color(red: 0.98, green: 0.88 - 0.52 * t, blue: 0.06)
        }
    }

    private func analysisScaleMaximum(for metric: ArchitecturalAnalysisMetric) -> Double {
        switch metric {
        case .illuminance:
            return 1_500
        case .luminance:
            return 500
        case .daylightFactor:
            return 10
        case .sunlightHours:
            return 8
        }
    }

    private func analysisLegendSwatches(for metric: ArchitecturalAnalysisMetric) -> [(String, color: Color)] {
        switch metric {
        case .illuminance:
            return [
                ("<100", falseColor(for: 50, metric: metric)),
                ("300", falseColor(for: 300, metric: metric)),
                ("750", falseColor(for: 750, metric: metric)),
                ("1500+", falseColor(for: 1_500, metric: metric))
            ]
        case .luminance:
            return [
                ("<50", falseColor(for: 25, metric: metric)),
                ("150", falseColor(for: 150, metric: metric)),
                ("300", falseColor(for: 300, metric: metric)),
                ("500+", falseColor(for: 500, metric: metric))
            ]
        case .daylightFactor:
            return [
                ("<1%", falseColor(for: 0.5, metric: metric)),
                ("2%", falseColor(for: 2, metric: metric)),
                ("5%", falseColor(for: 5, metric: metric)),
                ("10%+", falseColor(for: 10, metric: metric))
            ]
        case .sunlightHours:
            return [
                ("<1h", falseColor(for: 0.5, metric: metric)),
                ("2h", falseColor(for: 2, metric: metric)),
                ("5h", falseColor(for: 5, metric: metric)),
                ("8h+", falseColor(for: 8, metric: metric))
            ]
        }
    }

    private func importedLightWeight(_ light: CADBIMImportedLight) -> Double {
        let base = max(light.intensity ?? 80, 1)
        let rangeBoost = min(1.4, max(0.75, (light.range ?? 8) / 8))
        return min(1, max(0.14, log10(base + 10) / 4.0 * rangeBoost))
    }

    private func fixtureRangePixels(_ fixture: ArchitecturalLightFixture) -> CGFloat {
        let lumenBoost = min(74, log10(max(fixture.effectiveLumens, 10)) * 18)
        return CGFloat(76 + min(220, fixture.rangeMeters * 21) + lumenBoost)
    }

    private func fixtureBeamWidthFactor(_ fixture: ArchitecturalLightFixture) -> CGFloat {
        CGFloat(max(0.20, min(1.65, fixture.beamAngleDegrees / 90)))
    }

    private func drawFixtureGlyph(_ fixture: ArchitecturalLightFixture,
                                  at anchor: CGPoint,
                                  index: Int,
                                  in context: inout GraphicsContext) {
        let color = fixtureColor(fixture)
        let lumenWeight = min(1.0, max(0.18, log10(max(fixture.effectiveLumens, 10)) / 4.2))
        let radius = CGFloat(18 + lumenWeight * 34)
        let isSelected = fixture.id == selectedFixtureID

        context.fill(Path(ellipseIn: CGRect(x: anchor.x - radius,
                                            y: anchor.y - radius,
                                            width: radius * 2,
                                            height: radius * 2)),
                     with: .color(color.opacity(0.14)))
        context.stroke(Path(ellipseIn: CGRect(x: anchor.x - radius * 0.42,
                                              y: anchor.y - radius * 0.42,
                                              width: radius * 0.84,
                                              height: radius * 0.84)),
                       with: .color(color.opacity(0.45)),
                       lineWidth: 1.2)
        if isSelected {
            context.stroke(Path(ellipseIn: CGRect(x: anchor.x - radius - 5,
                                                  y: anchor.y - radius - 5,
                                                  width: (radius + 5) * 2,
                                                  height: (radius + 5) * 2)),
                           with: .color(.white.opacity(0.78)),
                           lineWidth: 2)
        }

        switch fixture.type {
        case .spot, .iesFixture:
            let aim = fixtureAimOffset(fixture, magnitude: min(fixtureRangePixels(fixture) * 0.28, radius * 2.8))
            let target = CGPoint(x: anchor.x + aim.x, y: anchor.y + aim.y)
            let halfWidth = radius * max(0.18, min(1.15, CGFloat(tan(fixture.beamAngleDegrees * Double.pi / 360))))
            let cone = polygon([
                anchor,
                CGPoint(x: target.x - halfWidth, y: target.y + halfWidth * 0.42),
                CGPoint(x: target.x + halfWidth, y: target.y + halfWidth * 0.42)
            ])
            context.fill(cone, with: .color(color.opacity(fixture.type == .iesFixture ? 0.17 : 0.12)))
            context.stroke(cone,
                           with: .color(color.opacity(isSelected ? 0.66 : 0.36)),
                           lineWidth: fixture.type == .iesFixture || isSelected ? 1.5 : 1)
            drawLine(from: anchor, to: target, color: color.opacity(isSelected ? 0.76 : 0.50), width: isSelected ? 1.5 : 1, in: &context)
        case .linear:
            let aim = fixtureAimOffset(fixture, magnitude: radius * 0.60)
            var line = Path()
            line.move(to: CGPoint(x: anchor.x - radius * 0.95, y: anchor.y))
            line.addLine(to: CGPoint(x: anchor.x + radius * 0.95, y: anchor.y))
            context.stroke(line, with: .color(color.opacity(0.28)), lineWidth: 10)
            context.stroke(line, with: .color(color.opacity(0.88)), lineWidth: 2.5)
            drawLine(from: anchor,
                     to: CGPoint(x: anchor.x + aim.x, y: anchor.y + aim.y),
                     color: color.opacity(isSelected ? 0.72 : 0.45),
                     width: isSelected ? 1.5 : 1,
                     in: &context)
        case .area, .emissivePanel:
            let rect = CGRect(x: anchor.x - radius * 0.65,
                              y: anchor.y - radius * 0.32,
                              width: radius * 1.3,
                              height: radius * 0.64)
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color.opacity(0.28)))
            context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(color.opacity(0.70)), lineWidth: 1.2)
        case .point:
            break
        }

        let bulbRect = CGRect(x: anchor.x - 5, y: anchor.y - 5, width: 10, height: 10)
        context.fill(Path(ellipseIn: bulbRect), with: .color(color))

        if index < 4 {
            let label = Text(fixtureLabel(fixture))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
            context.draw(label, at: CGPoint(x: anchor.x, y: anchor.y + radius + 13), anchor: .center)
        }
    }

    private func drawImportedLightGlyph(_ light: CADBIMImportedLight,
                                        at anchor: CGPoint,
                                        in context: inout GraphicsContext) {
        let color = Color(red: light.color.red, green: light.color.green, blue: light.color.blue)
        let intensity = min(1.0, max(0.16, log10(max(light.intensity ?? 80, 10)) / 3.6))
        let radius = CGFloat(10 + intensity * 18)
        context.fill(Path(ellipseIn: CGRect(x: anchor.x - radius,
                                            y: anchor.y - radius,
                                            width: radius * 2,
                                            height: radius * 2)),
                     with: .color(color.opacity(0.12)))
        context.stroke(Path(ellipseIn: CGRect(x: anchor.x - 6, y: anchor.y - 6, width: 12, height: 12)),
                       with: .color(color.opacity(0.78)),
                       lineWidth: 1.3)
        if light.type == .spot {
            let cone = polygon([
                anchor,
                CGPoint(x: anchor.x - radius * 0.42, y: anchor.y + radius),
                CGPoint(x: anchor.x + radius * 0.42, y: anchor.y + radius)
            ])
            context.fill(cone, with: .color(color.opacity(0.12)))
        }
    }

    private func fixtureLabel(_ fixture: ArchitecturalLightFixture) -> String {
        let lumens = fixture.effectiveLumens >= 1_000
            ? String(format: "%.1fklm", fixture.effectiveLumens / 1_000)
            : String(format: "%.0flm", fixture.effectiveLumens)
        switch fixture.type {
        case .iesFixture:
            return "IES \(lumens)"
        case .linear:
            return "Linear \(lumens)"
        case .emissivePanel:
            return "Panel \(lumens)"
        default:
            return lumens
        }
    }

    private func fixtureColor(_ fixture: ArchitecturalLightFixture) -> Color {
        let rgb = fixtureRGB(fixture)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private func fixtureRGB(_ fixture: ArchitecturalLightFixture) -> CADBIMLinearColor {
        let temperature = max(1_000, min(20_000, fixture.kelvin)) / 100
        let red = temperature <= 66
            ? 1.0
            : clamp(1.292936186062745 * pow(temperature - 60, -0.1332047592))
        let green = temperature <= 66
            ? clamp(0.3900815787690196 * log(temperature) - 0.6318414437886275)
            : clamp(1.129890860895294 * pow(temperature - 60, -0.0755148492))
        let blue = temperature >= 66
            ? 1.0
            : temperature <= 19 ? 0.0 : clamp(0.5432067891101961 * log(temperature - 10) - 1.19625408914)
        return CADBIMLinearColor(red: red, green: green, blue: blue)
    }

    private func normalized(_ vector: SIMD3<Double>, fallback: SIMD3<Double>) -> SIMD3<Double> {
        let length = sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z)
        guard length > 0 else { return fallback }
        return vector / length
    }

    private func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    private func drawBlock(center: CGPoint,
                           width: CGFloat,
                           depth: CGFloat,
                           height: CGFloat,
                           color: Color,
                           in context: inout GraphicsContext) {
        let halfWidth = width / 2
        let halfDepth = depth / 2
        let roofLift = height

        let frontLeft = CGPoint(x: center.x - halfWidth, y: center.y + halfDepth)
        let frontRight = CGPoint(x: center.x + halfWidth, y: center.y + halfDepth)
        let backRight = CGPoint(x: center.x + halfWidth * 0.78, y: center.y - halfDepth)
        let backLeft = CGPoint(x: center.x - halfWidth * 0.78, y: center.y - halfDepth)
        let topFrontLeft = CGPoint(x: frontLeft.x, y: frontLeft.y - roofLift)
        let topFrontRight = CGPoint(x: frontRight.x, y: frontRight.y - roofLift)
        let topBackRight = CGPoint(x: backRight.x, y: backRight.y - roofLift)
        let topBackLeft = CGPoint(x: backLeft.x, y: backLeft.y - roofLift)

        let side = polygon([frontRight, backRight, topBackRight, topFrontRight])
        let front = polygon([frontLeft, frontRight, topFrontRight, topFrontLeft])
        let roof = polygon([topFrontLeft, topFrontRight, topBackRight, topBackLeft])

        context.fill(side, with: .color(color.opacity(0.72)))
        context.fill(front, with: .color(color))
        context.fill(roof, with: .color(Color(red: 0.82, green: 0.84, blue: 0.82)))
        context.stroke(side, with: .color(.black.opacity(0.24)), lineWidth: 1)
        context.stroke(front, with: .color(.black.opacity(0.26)), lineWidth: 1)
        context.stroke(roof, with: .color(.black.opacity(0.20)), lineWidth: 1)
    }

    private func drawViewportLabel(_ scene: ImportedArchitecturalScene?, in context: inout GraphicsContext, size: CGSize) {
        let title = scene == nil ? "Architectural Preview" : "Imported Scene Preview"
        let subtitle = scene.map { "\($0.summary.meshCount) meshes | \($0.summary.triangleCount) triangles" }
            ?? "No scene imported yet"
        let text = Text("\(title)\n\(subtitle)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white)
        context.draw(text, at: CGPoint(x: size.width * 0.50, y: size.height - 42), anchor: .center)
    }

    private func drawLine(from start: CGPoint,
                          to end: CGPoint,
                          color: Color,
                          width: CGFloat = 2,
                          in context: inout GraphicsContext) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func polygon(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }

    private var skyColor: Color {
        switch environment.mode {
        case .clearSky, .physicalAtmosphere:
            return Color(red: 0.58, green: 0.72, blue: 0.88)
        case .overcastSky:
            return Color(red: 0.62, green: 0.66, blue: 0.68)
        case .hdri:
            return Color(red: 0.50, green: 0.56, blue: 0.60)
        }
    }
}

