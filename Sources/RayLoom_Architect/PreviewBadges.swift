import RayLoom_ArchitectKit
import SwiftUI

struct ImportedSceneBadge: View {
    let scene: ImportedArchitecturalScene

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(scene.sourceName)
                .font(.caption.weight(.semibold))
            Text("\(scene.summary.meshCount) meshes, \(scene.summary.triangleCount) triangles")
            Text("\(scene.summary.materialCount) materials, \(scene.summary.lightCount) lights")
                .foregroundStyle(.secondary)
            Text(scene.summary.geometryFidelity.rawValue)
                .foregroundStyle(fidelityColor(scene.summary.geometryFidelity))
        }
        .font(.caption.monospacedDigit())
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func fidelityColor(_ fidelity: CADBIMImportGeometryFidelity) -> Color {
        switch fidelity {
        case .exactPreview:
            return Color(red: 0.28, green: 0.62, blue: 0.42)
        case .partialPreview:
            return Color(red: 0.78, green: 0.56, blue: 0.20)
        case .proxyPreview:
            return Color(red: 0.86, green: 0.58, blue: 0.22)
        case .metadataOnly:
            return .secondary
        }
    }
}

struct RendererReadinessBadge: View {
    let intent: ArchitecturalRendererSceneIntent

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(intent.isRenderable ? "Renderer Ready" : "Renderer Pending")
                .font(.caption.weight(.semibold))
            Text(statusLine)
                .foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var statusLine: String {
        if intent.camera == nil {
            return "No camera"
        }
        guard let importSource = intent.importSource else {
            return "Import geometry"
        }
        if importSource.triangleCount == 0 {
            return "No triangles"
        }
        if importSource.geometryFidelity == .proxyPreview {
            return "Proxy preview | \(intent.renderPreset.samplesPerPixel) spp"
        }
        if importSource.geometryFidelity == .partialPreview {
            return "Partial preview"
        }
        if importSource.geometryFidelity == .metadataOnly {
            return "Metadata only"
        }
        return "\(intent.renderPreset.samplesPerPixel) spp | depth \(intent.renderPreset.maxDepth)"
    }
}

struct GridBackdrop: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 48
            var path = Path()
            stride(from: CGFloat(0), through: size.width, by: spacing).forEach { x in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            stride(from: CGFloat(0), through: size.height, by: spacing).forEach { y in
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
        }
    }
}

struct SunBadge: View {
    let solarPosition: SolarPosition

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text("Sun")
                .font(.caption.weight(.semibold))
            Text("\(solarPosition.altitudeDegrees, specifier: "%.1f") deg altitude")
            Text("\(solarPosition.azimuthDegrees, specifier: "%.1f") deg azimuth")
        }
        .font(.caption)
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct LightingPreviewBadge: View {
    let lightingPlan: ArchitecturalLightingPlan
    let importedScene: ImportedArchitecturalScene?

    var body: some View {
        if activeFixtureCount > 0 || importedLightCount > 0 {
            VStack(alignment: .trailing, spacing: 3) {
                Text("Lighting")
                    .font(.caption.weight(.semibold))
                Text(sourceLine)
                Text(lumenLine)
                    .foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var activeFixtureCount: Int {
        lightingPlan.activeFixtures.filter { $0.effectiveLumens > 1 }.count
    }

    private var importedLightCount: Int {
        importedScene?.summary.lightPreviews.count ?? 0
    }

    private var sourceLine: String {
        switch (activeFixtureCount, importedLightCount) {
        case (0, let imported):
            return "\(imported) imported lights"
        case (let fixtures, 0):
            return "\(fixtures) active fixtures"
        case (let fixtures, let imported):
            return "\(fixtures) fixtures, \(imported) imported"
        }
    }

    private var lumenLine: String {
        guard activeFixtureCount > 0 else {
            return "scene light preview"
        }
        if lightingPlan.totalEffectiveLumens >= 10_000 {
            return String(format: "%.1f klm", lightingPlan.totalEffectiveLumens / 1_000)
        }
        return String(format: "%.0f lm", lightingPlan.totalEffectiveLumens)
    }
}

struct AnalysisPreviewBadge: View {
    let probeSet: AnalysisProbeSet
    let readings: [AnalysisProbeReading]

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(probeSet.activeMetric.rawValue)
                .font(.caption.weight(.semibold))
            Text(probeCountLine)
            Text(summaryLine)
                .foregroundStyle(.secondary)
            if !readings.isEmpty {
                Text(targetLine)
                    .foregroundStyle(summary.passingRatio >= 1 ? .green : .secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var summaryLine: String {
        guard !readings.isEmpty else {
            return "false-color preview"
        }
        let average = readings.reduce(0) { partial, reading in
            partial + value(reading)
        } / Double(readings.count)
        switch probeSet.activeMetric {
        case .illuminance:
            return String(format: "avg %.0f lx, fixtures %.0f", average, summary.averageFixtureIlluminanceLux)
        case .luminance:
            return String(format: "avg %.0f cd/m2", average)
        case .daylightFactor:
            return String(format: "avg %.1f%% DF", average)
        case .sunlightHours:
            return String(format: "avg %.1f h", average)
        }
    }

    private var probeCountLine: String {
        guard !probeSet.sensorGrids.isEmpty else {
            return "\(probeSet.probes.count) probes"
        }
        return "\(probeSet.probes.count) probes | \(probeSet.sensorGrids.count) grids"
    }

    private var summary: AnalysisProbeSummary {
        AnalysisProbeSummary(readings: readings)
    }

    private var targetLine: String {
        String(format: "%d/%d targets, %.0f%% fixture",
               summary.passingProbeCount,
               summary.probeCount,
               summary.fixtureShare * 100)
    }

    private func value(_ reading: AnalysisProbeReading) -> Double {
        switch probeSet.activeMetric {
        case .illuminance:
            return reading.totalIlluminanceLux
        case .luminance:
            return reading.estimatedLuminanceCandelaPerSquareMeter
        case .daylightFactor:
            return reading.daylightFactorPercent
        case .sunlightHours:
            return min(12, max(0, reading.targetRatio * 3))
        }
    }
}

