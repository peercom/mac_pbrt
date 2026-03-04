import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            RenderingSettingsView()
                .tabItem {
                    Label("Rendering", systemImage: "rays")
                }

            SamplerSettingsView()
                .tabItem {
                    Label("Sampler", systemImage: "grid.circle")
                }

            CameraSettingsView()
                .tabItem {
                    Label("Camera", systemImage: "camera")
                }

            FilmSettingsView()
                .tabItem {
                    Label("Film", systemImage: "macwindow")
                }
        }
        .padding(20)
        .frame(width: 500, height: 350)
    }
}

// MARK: - Rendering

struct RenderingSettingsView: View {
    @AppStorage("renderEngine") private var renderEngine = "GPU"
    @AppStorage("integratorOverride") private var integratorOverride = "scene"
    @AppStorage("overrideMaxDepth") private var overrideMaxDepth = false
    @AppStorage("maxDepth") private var maxDepth: Int = 5

    var body: some View {
        Form {
            Picker("Engine:", selection: $renderEngine) {
                Text("CPU").tag("CPU")
                Text("GPU (Metal)").tag("GPU")
            }
            .pickerStyle(.menu)

            Picker("Integrator:", selection: $integratorOverride) {
                Text("Use Scene Default").tag("scene")
                Text("Path Tracer (GPU)").tag("path")
                Text("SPPM (GPU)").tag("sppm")
            }
            .pickerStyle(.menu)

            if integratorOverride != "scene" {
                Text("Overrides the integrator specified in the scene file.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Max Bounce Depth")) {
                Toggle("Override scene value", isOn: $overrideMaxDepth)

                if overrideMaxDepth {
                    Stepper(value: $maxDepth, in: 1...100, step: 1) {
                        Text("Max Depth: \(maxDepth)")
                    }
                } else {
                    Text("Using value from scene file")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

// MARK: - Sampler

struct SamplerSettingsView: View {
    @AppStorage("samplerOverride") private var samplerOverride = "scene"
    @AppStorage("pixelSamples") private var pixelSamples: Int = 16

    var body: some View {
        Form {
            Picker("Sampler:", selection: $samplerOverride) {
                Text("Use Scene Default").tag("scene")
                Text("Independent").tag("independent")
                Text("Halton").tag("halton")
            }
            .pickerStyle(.menu)

            if samplerOverride != "scene" {
                Text("Overrides the sampler specified in the scene file.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Quality")) {
                Stepper(value: $pixelSamples, in: 1...4096, step: 16) {
                    Text("Samples Per Pixel:")
                }
                Text("\(pixelSamples)")
                    .font(.headline)
            }
        }
    }
}

// MARK: - Camera

struct CameraSettingsView: View {
    @AppStorage("fov") private var fov: Double = 60.0
    @AppStorage("lensRadius") private var lensRadius: Double = 0.0
    @AppStorage("focalDistance") private var focalDistance: Double = 10.0

    var body: some View {
        Form {
            Section(header: Text("Camera Type")) {
                Text("Determined by scene file (Perspective, Orthographic, Spherical)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Perspective Settings")) {
                Slider(value: $fov, in: 10...150, step: 1) {
                    Text("Field of View")
                }
                Text(String(format: "%.0f\u{00B0}", fov))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Depth of Field")) {
                TextField("Lens Radius:", value: $lensRadius, format: .number)
                TextField("Focal Distance:", value: $focalDistance, format: .number)
            }
        }
    }
}

// MARK: - Film & Tone Mapping

struct FilmSettingsView: View {
    @AppStorage("exposure") private var exposure: Double = 1.0

    var body: some View {
        Form {
            Section(header: Text("Film")) {
                Text("Spectral (4\u{03BB}) — always active")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Tone Mapping (ACES Filmic)")) {
                Slider(value: $exposure, in: 0.1...5.0, step: 0.1) {
                    Text("Exposure")
                }
                Text(String(format: "%.1f", exposure))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
