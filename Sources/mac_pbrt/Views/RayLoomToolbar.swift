import SwiftUI

struct RayLoomToolbar: View {
    let renderState: RenderState
    let hasScene: Bool
    let canSaveImage: Bool
    let isGPUCompatible: Bool
    let hasSceneAccess: Bool

    @Binding var denoiserEnabled: Bool
    @Binding var useACES: Bool
    @Binding var exposure: Double
    @Binding var showPreview: Bool
    @Binding var showSidebar: Bool
    @Binding var showInspector: Bool

    let resolutionText: String
    let samplesText: String
    let usesFileResolution: Bool
    let usesFileSamples: Bool

    let onImport: () -> Void
    let onSave: () -> Void
    let onStartRender: () -> Void
    let onStopRender: () -> Void

    private var isActive: Bool {
        if case .idle = renderState { return false }
        if case .finished = renderState { return false }
        return true
    }

    private var canRender: Bool {
        hasScene && !isActive && isGPUCompatible && hasSceneAccess
    }

    var body: some View {
        HStack(spacing: 12) {
            fileGroup
            toolbarDivider
            renderGroup
            toolbarDivider
            viewGroup

            Spacer()

            renderSummaryGroup
            toolbarDivider
            exposureGroup
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(height: 42)
        .background(RayLoomColors.panelBackground)
    }

    // MARK: - File Group

    private var fileGroup: some View {
        HStack(spacing: 6) {
            Button(action: onImport) {
                Label("Import", systemImage: "square.and.arrow.down")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Import Scene")
            .disabled(isActive)

            Button(action: onSave) {
                Label("Save", systemImage: "square.and.arrow.up")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Save Image")
            .disabled(!canSaveImage)
        }
    }

    // MARK: - Render Group

    private var renderGroup: some View {
        HStack(spacing: 6) {
            if isActive {
                Button(action: onStopRender) {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(RayLoomColors.warningRed)

                if case .rendering(let progress) = renderState {
                    ProgressView(value: progress)
                        .tint(RayLoomColors.accentOrange)
                        .frame(width: 80)
                }
            } else {
                Button(action: onStartRender) {
                    Label("Render", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(RayLoomColors.accentBlue)
                .disabled(!canRender)
            }
        }
    }

    // MARK: - View Group

    private var viewGroup: some View {
        HStack(spacing: 8) {
            Button {
                showSidebar.toggle()
            } label: {
                Label("Scene Browser", systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(showSidebar ? RayLoomColors.accentBlue : RayLoomColors.textSecondary)
            .help("Show or hide scene browser")

            if hasScene {
                Picker("", selection: $showPreview) {
                    Text("3D").tag(true)
                    Text("Render").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 100)
            }

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(showInspector ? RayLoomColors.accentBlue : RayLoomColors.textSecondary)
            .help("Show or hide inspector")
        }
    }

    private var renderSummaryGroup: some View {
        HStack(spacing: 10) {
            summaryChip("Res", value: resolutionText, isOverride: !usesFileResolution)
            summaryChip("SPP", value: samplesText, isOverride: !usesFileSamples)
            Toggle("Denoise", isOn: $denoiserEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .disabled(isActive)
        }
    }

    private func summaryChip(_ label: String, value: String, isOverride: Bool) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(RayLoomColors.textSecondary)
            Text(value)
                .foregroundStyle(isOverride ? RayLoomColors.appOverride : RayLoomColors.fileDefault)
        }
        .font(.system(size: 10, design: .monospaced))
        .help(isOverride ? "Using app override" : "Using scene file default")
    }

    // MARK: - Exposure Group

    private var exposureGroup: some View {
        HStack(spacing: 6) {
            Toggle("ACES", isOn: $useACES)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
            Text("EV")
                .font(.system(size: 10))
                .foregroundStyle(RayLoomColors.textSecondary)
            TextField("", value: $exposure, format: .number.precision(.fractionLength(2)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 50)
                .font(.system(size: 11))
        }
    }

    private var toolbarDivider: some View {
        RayLoomColors.divider
            .frame(width: 1, height: 24)
    }
}
