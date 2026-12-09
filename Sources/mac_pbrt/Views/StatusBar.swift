import SwiftUI

struct StatusBar: View {
    let renderState: RenderState
    let integratorName: String
    let completedSamples: Int
    let totalSamples: Int
    let renderStartTime: Date?
    let resolution: (x: Int, y: Int)
    let warnings: [RenderCompletionReport.Warning]
    let memoryBytes: UInt64

    @State private var isShowingWarnings = false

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
                    .help("Current process physical footprint, including charged GPU memory.")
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
        Button {
            isShowingWarnings.toggle()
        } label: {
            Label("\(count)", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .buttonStyle(.plain)
        .foregroundStyle(RayLoomColors.accentOrange)
        .popover(isPresented: $isShowingWarnings, arrowEdge: .bottom) {
            RenderWarningsPopover(warnings: warnings)
        }
            .help(warnings.map(\.message).joined(separator: "\n"))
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

private struct RenderWarningsPopover: View {
    let warnings: [RenderCompletionReport.Warning]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(RayLoomColors.accentOrange)
                Text("Render Warnings")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RayLoomColors.textPrimary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groupedWarnings, id: \.kind) { group in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(RayLoomColors.textSecondary)
                            ForEach(Array(group.warnings.enumerated()), id: \.offset) { _, warning in
                                Text(warning.message)
                                    .font(.system(size: 12))
                                    .foregroundStyle(RayLoomColors.textPrimary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .background(RayLoomColors.mainBackground)
    }

    private var groupedWarnings: [WarningGroup] {
        RenderCompletionReport.Warning.Kind.displayOrder.compactMap { kind in
            let matching = warnings.filter { $0.kind == kind }
            guard !matching.isEmpty else { return nil }
            return WarningGroup(kind: kind,
                                title: kind.singularTitle,
                                warnings: matching)
        }
    }
}

private struct WarningGroup {
    let kind: RenderCompletionReport.Warning.Kind
    let title: String
    let warnings: [RenderCompletionReport.Warning]
}
