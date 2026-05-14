import SwiftUI

struct ArchitectToolbar: View {
    let queuedFrameCount: Int
    let canRenderFrame: Bool
    let importScene: () -> Void
    let enqueueContactSheet: () -> Void
    let exportActiveReport: () -> Void
    let renderFrame: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Spacer()
            Button {
                importScene()
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help("Import a CAD/BIM scene for cleanup analysis")
            Button {
                enqueueContactSheet()
            } label: {
                Label("Queue", systemImage: "list.bullet.rectangle")
            }
            .help("Queue the current sun study as a contact sheet")
            Button {
                exportActiveReport()
            } label: {
                Label("Export", systemImage: "doc.richtext")
            }
            .help("Export the active study, weather summary, site compositing schedule, render presets, camera schedule, material schedule, lighting schedule, or analysis report")
            Text("\(queuedFrameCount) queued")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                renderFrame()
            } label: {
                Label("Render", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canRenderFrame)
            .help(canRenderFrame ? "Queue a presentation render" : "Import exact preview geometry and select a camera before rendering")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
