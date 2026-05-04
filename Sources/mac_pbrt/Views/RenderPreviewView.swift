import SwiftUI
import SceneKit

struct RenderPreviewView: View {
    let renderedImage: NSImage?
    let previewScene: SCNScene?
    let previewCameraNode: SCNNode?
    let previewSceneBounds: (min: simd_float3, max: simd_float3)?
    let isPreviewLoading: Bool
    let cameraState: EditableCameraState?
    let selectedNodeID: String?
    let showPreview: Bool
    let renderState: RenderState
    let resolution: (x: Int, y: Int)
    let completedSamples: Int
    let totalSamples: Int
    let renderStartTime: Date?
    let integratorName: String
    let cameraName: String

    let onCameraChanged: (simd_float3, simd_float3, simd_float3, Float) -> Void
    @Binding var frameAllTrigger: UUID?

    var body: some View {
        ZStack {
            // Dark charcoal surround
            RayLoomColors.viewportSurround

            // Main content
            if showPreview {
                if let scene = previewScene {
                    SceneKitPreviewView(
                        scene: scene,
                        pointOfView: previewCameraNode,
                        sceneBounds: previewSceneBounds,
                        initialEye: cameraState.map { simd_float3($0.eyeX, $0.eyeY, $0.eyeZ) },
                        initialLookAt: cameraState.map { simd_float3($0.lookAtX, $0.lookAtY, $0.lookAtZ) },
                        initialUp: cameraState.map { simd_float3($0.upX, $0.upY, $0.upZ) },
                        fov: cameraState?.fov,
                        onCameraChanged: onCameraChanged,
                        frameAllTrigger: frameAllTrigger,
                        selectedNodeID: selectedNodeID
                    )
                    .padding(2)
                } else if isPreviewLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Building 3D Preview")
                            .font(.system(size: 13))
                            .foregroundStyle(RayLoomColors.textSecondary.opacity(0.7))
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 40))
                            .foregroundStyle(RayLoomColors.textSecondary.opacity(0.3))
                        Text("Preview loads on demand")
                            .font(.system(size: 13))
                            .foregroundStyle(RayLoomColors.textSecondary.opacity(0.5))
                    }
                }
            } else if let image = renderedImage {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(2)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo.artframe")
                        .font(.system(size: 40))
                        .foregroundStyle(RayLoomColors.textSecondary.opacity(0.3))
                    Text("Ready to Render")
                        .font(.system(size: 13))
                        .foregroundStyle(RayLoomColors.textSecondary.opacity(0.5))
                }
            }

            // Overlays
            VStack {
                // Top overlays
                HStack {
                    Spacer()
                    if showPreview, previewScene != nil {
                        Button {
                            frameAllTrigger = UUID()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Frame All")
                        .padding(8)
                    }
                }

                Spacer()

                // Bottom overlays
                HStack(alignment: .bottom) {
                    // Bottom-left: render stats
                    if case .rendering(let progress) = renderState {
                        renderStatsOverlay(progress: progress)
                    } else if case .finished = renderState {
                        renderStatsOverlay(progress: 1.0)
                    }

                    Spacer()

                    // Bottom-right: camera/integrator info
                    if renderedImage != nil || previewScene != nil {
                        cameraInfoOverlay
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Overlays

    private func renderStatsOverlay(progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(resolution.x) \u{00D7} \(resolution.y)")
            Text("Samples: \(completedSamples) / \(totalSamples)")
            if let start = renderStartTime {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    Text("Time: \(formatElapsed(context.date.timeIntervalSince(start)))")
                }
            }
            ProgressView(value: progress)
                .tint(RayLoomColors.accentOrange)
                .frame(width: 140)
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    private var cameraInfoOverlay: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("Camera: \(cameraName)")
            Text("Integrator: \(integratorName)")
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(.white.opacity(0.7))
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    private func formatElapsed(_ interval: TimeInterval) -> String {
        let h = Int(interval) / 3600
        let m = (Int(interval) % 3600) / 60
        let s = Int(interval) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}
