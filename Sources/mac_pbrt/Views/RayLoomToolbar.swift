import SwiftUI

struct RayLoomToolbar: View {
    let renderState: RenderState
    let hasScene: Bool
    let isGPUCompatible: Bool
    let hasSceneAccess: Bool

    @Binding var samples: Int
    @Binding var maxDepth: Int
    @Binding var renderEngine: String
    @Binding var denoiserEnabled: Bool
    @Binding var useACES: Bool
    @Binding var exposure: Double
    @Binding var showPreview: Bool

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
        hasScene && !isActive && (isGPUCompatible || renderEngine != "GPU") && hasSceneAccess
    }

    var body: some View {
        HStack(spacing: 12) {
            // File group
            fileGroup
            toolbarDivider

            // Render controls
            renderGroup
            toolbarDivider

            // Quality controls
            qualityGroup
            toolbarDivider

            // View controls
            viewGroup

            Spacer()

            // Exposure
            exposureGroup
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(height: 48)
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
            .disabled(!hasScene)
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

    // MARK: - Quality Group

    private var qualityGroup: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("SPP")
                    .font(.system(size: 10))
                    .foregroundStyle(RayLoomColors.textSecondary)
                TextField("", value: $samples, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 48)
                    .font(.system(size: 11))
                    .disabled(isActive)
            }

            HStack(spacing: 4) {
                Text("Depth")
                    .font(.system(size: 10))
                    .foregroundStyle(RayLoomColors.textSecondary)
                TextField("", value: $maxDepth, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 36)
                    .font(.system(size: 11))
                    .disabled(isActive)
            }

            Picker("", selection: $renderEngine) {
                Text("GPU").tag("GPU")
                Text("CPU").tag("CPU")
            }
            .pickerStyle(.segmented)
            .frame(width: 80)
            .disabled(isActive)

            Toggle("Denoise", isOn: $denoiserEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .disabled(isActive || renderEngine != "GPU")
        }
    }

    // MARK: - View Group

    private var viewGroup: some View {
        HStack(spacing: 6) {
            if hasScene {
                Picker("", selection: $showPreview) {
                    Text("3D").tag(true)
                    Text("Render").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 100)
            }

            Toggle("ACES", isOn: $useACES)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
        }
    }

    // MARK: - Exposure Group

    private var exposureGroup: some View {
        HStack(spacing: 4) {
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
