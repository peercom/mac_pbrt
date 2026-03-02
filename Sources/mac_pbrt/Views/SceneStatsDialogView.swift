import SwiftUI

struct SceneStatsDialogView: View {
    @Environment(\.dismiss) private var dismiss
    let sceneStats: SceneStats?
    let activeSceneName: String
    let activeEngine: String
    let activeResolution: (x: Int, y: Int)
    let activeSamples: Int
    let activeMaxDepth: Int
    let progress: Double
    let currentStep: String
    let isRendering: Bool
    let renderStartTime: Date?
    let latestImportReport: ImportReport?
    let latestImportSummary: GltfImportSummary?
    let estimatedRendererMemoryBytes: UInt64
    let appResidentMemoryBytes: UInt64

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Scene Stats")
                        .font(.headline)

                    statRow("Scene", activeSceneName)
                    statRow("Engine", activeEngine)
                    statRow("Resolution", "\(activeResolution.x) x \(activeResolution.y)")
                    statRow("Samples/Pixel", "\(activeSamples)")
                    statRow("Max Depth", "\(activeMaxDepth)")
                    statRow("Progress", String(format: "%.1f%%", progress * 100.0))
                    statRow("Status", currentStep)

                    if let start = renderStartTime, isRendering {
                        statRow("Elapsed", elapsedString(since: start))
                    }

                    Divider()

                    if let stats = sceneStats {
                        statRow("Objects", "\(stats.objectCount)")
                        statRow("Meshes", "\(stats.meshCount)")
                        statRow("Instances", "\(stats.instanceCount)")
                        statRow("Triangles", "\(stats.triangleCount)")
                        statRow("Vertices", "\(stats.vertexCount)")
                        statRow("Lights", "\(stats.lightCount) (env \(stats.environmentLightCount), area \(stats.areaLightCount))")
                        statRow("Media", "\(stats.namedMediumCount)")
                        statRow(
                            "World Size",
                            String(
                                format: "%.2f x %.2f x %.2f",
                                stats.worldSize.x,
                                stats.worldSize.y,
                                stats.worldSize.z
                            )
                        )
                        statRow("Scene Geometry", formatBytes(stats.estimatedGeometryBytes))
                    } else {
                        Text("Load a scene to view detailed stats.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    if let summary = latestImportSummary {
                        Text("Import Summary")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        statRow("Format", summary.fileFormat)
                        statRow("Scene Index", "\(summary.selectedSceneIndex) / \(max(0, summary.sceneCount - 1))")
                        statRow("Nodes", "\(summary.nodeCount)")
                        statRow("Meshes/Prims", "\(summary.meshCount) / \(summary.primitiveCount)")
                        statRow("Materials", "\(summary.materialCount)")
                        statRow("Textures/Images", "\(summary.textureCount) / \(summary.imageCount)")
                        statRow("Accessors", "\(summary.accessorCount)")
                        statRow("Buffers", "\(summary.bufferCount) (\(formatBytes(UInt64(summary.declaredBufferBytes))))")
                        statRow("Extensions", "\(summary.extensionCount)")
                        Divider()
                    }

                    if let report = latestImportReport {
                        Text("Import Report")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        statRow("Warnings", "\(report.warnings.count)")
                        statRow("Errors", "\(report.errors.count)")
                        let issues = (report.errors + report.warnings).prefix(4)
                        ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                            Text(issue.message)
                                .font(.caption2)
                                .foregroundStyle(issue.severity == .error ? .red : .yellow)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                    }

                    statRow("Renderer Memory", formatBytes(estimatedRendererMemoryBytes))
                    statRow("App Memory", formatBytes(appResidentMemoryBytes))
                }
                .padding()
            }

            Divider()

            HStack {
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .padding()
            }
        }
        .frame(minWidth: 360, minHeight: 400)
    }

    private func statRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption)
                .multilineTextAlignment(.trailing)
        }
    }

    private func elapsedString(since date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
        let m = Int(elapsed) / 60
        let s = Int(elapsed) % 60
        return String(format: "%02d:%02d", m, s)
    }

    private func formatBytes(_ value: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(value))
    }
}
