import SwiftUI

struct StatusBar: View {
    let renderState: RenderState
    let integratorName: String
    let completedSamples: Int
    let totalSamples: Int
    let renderStartTime: Date?
    let resolution: (x: Int, y: Int)
    let warnings: [String]
    let memoryBytes: UInt64

    var body: some View {
        HStack(spacing: 0) {
            // Render state indicator
            HStack(spacing: 6) {
                Circle()
                    .fill(renderState.color)
                    .frame(width: 6, height: 6)
                Text(renderState.label)
                    .foregroundStyle(renderState.color)
            }
            .frame(width: 90)

            statusDivider

            // Integrator
            statusItem("Integrator", integratorName)
            statusDivider

            // Samples
            if totalSamples > 0 {
                statusItem("Samples", "\(completedSamples) / \(totalSamples)")
                statusDivider
            }

            // Time
            if let start = renderStartTime, case .rendering = renderState {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    statusItem("Time", formatElapsed(context.date.timeIntervalSince(start)))
                }
                statusDivider
            }

            // Resolution
            statusItem("Resolution", "\(resolution.x) \u{00D7} \(resolution.y)")
            statusDivider

            // Device
            statusItem("Device", "GPU (Metal)")

            Spacer()

            if !warnings.isEmpty {
                warningItem(count: warnings.count)
                    .padding(.trailing, 8)
            }

            // Memory
            if memoryBytes > 0 {
                statusItem("Memory", formatMemory(memoryBytes))
                    .padding(.trailing, 8)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(RayLoomColors.mainBackground)
    }

    private func statusItem(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(RayLoomColors.textSecondary)
            Text(value)
                .foregroundStyle(RayLoomColors.textPrimary)
        }
        .padding(.horizontal, 8)
    }

    private func warningItem(count: Int) -> some View {
        Label("\(count)", systemImage: "exclamationmark.triangle.fill")
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(RayLoomColors.accentOrange)
            .help(warnings.joined(separator: "\n"))
            .accessibilityLabel("\(count) render warning\(count == 1 ? "" : "s")")
    }

    private var statusDivider: some View {
        RayLoomColors.divider
            .frame(width: 1, height: 12)
    }

    private func formatElapsed(_ interval: TimeInterval) -> String {
        let h = Int(interval) / 3600
        let m = (Int(interval) % 3600) / 60
        let s = Int(interval) % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb > 1024 {
            return String(format: "%.1f GB", mb / 1024)
        }
        return String(format: "%.0f MB", mb)
    }
}
