import SwiftUI

// MARK: - About View

struct AboutView: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(spacing: 20) {
            Text("About RayLoom")
                .font(.largeTitle)
                .bold()
            Text("This software is based on the foundational work described in:")
                .multilineTextAlignment(.center)
            Text("Physically Based Rendering: From Theory To Implementation")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("By Matt Pharr, Wenzel Jakob, and Greg Humphreys")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Divider()
            Text("A native macOS physically-based renderer with PBRT scene support.")
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Dismiss") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .padding(.top)
        }
        .padding(40)
        .frame(width: 400, height: 350)
    }
}
