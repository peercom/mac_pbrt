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

            GeometrySettingsView()
                .tabItem {
                    Label("Geometry", systemImage: "cube")
                }
        }
        .padding(20)
        .frame(width: 500, height: 380)
    }
}

// MARK: - Rendering

struct RenderingSettingsView: View {
    @AppStorage("integratorOverride") private var integratorOverride = "scene"
    @AppStorage("overrideMaxDepth") private var overrideMaxDepth = false
    @AppStorage("maxDepth") private var maxDepth: Int = 5
    @AppStorage("maxTextureSize") private var maxTextureSize: Int = 0

    var body: some View {
        Form {
            Picker("Integrator:", selection: $integratorOverride) {
                Text("Use Scene Default").tag("scene")
                Text("Path Tracer (GPU)").tag("path")
                Text("BDPT (GPU)").tag("bdpt")
                Text("SimplePath (CPU)").tag("simplepath")
                Text("Ambient Occlusion (CPU)").tag("ambientocclusion")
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

            Section(header: Text("Texture Memory")) {
                Picker("Max Texture Size:", selection: $maxTextureSize) {
                    Text("Unlimited").tag(0)
                    Text("1024 px").tag(1024)
                    Text("2048 px").tag(2048)
                    Text("4096 px").tag(4096)
                    Text("8192 px").tag(8192)
                }
                .pickerStyle(.menu)
                if maxTextureSize > 0 {
                    Text("Textures larger than \(maxTextureSize)px are downscaled before upload.")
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
                Text("Sobol").tag("sobol")
                Text("PMJ02BN").tag("pmj02bn")
                Text("Stratified").tag("stratified")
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

// MARK: - Geometry

struct GeometrySettingsView: View {
    @AppStorage("tessellateSpheres") private var tessellateSpheres = true
    @AppStorage("tessellateCylinders") private var tessellateCylinders = false
    @AppStorage("tessellateDisks") private var tessellateDisks = false

    var body: some View {
        Form {
            Section(header: Text("Analytic Shape Handling")) {
                Text("Analytic shapes use Metal bounding-box intersection. Tessellation converts them to triangle meshes instead, which is more robust (e.g. for large enclosing spheres) but uses more memory.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Toggle("Tessellate Spheres", isOn: $tessellateSpheres)
                Toggle("Tessellate Cylinders", isOn: $tessellateCylinders)
                Toggle("Tessellate Disks", isOn: $tessellateDisks)
            }
        }
    }
}

// MARK: - Film & Tone Mapping

struct FilmSettingsView: View {
    @AppStorage("exposure") private var exposure: Double = 1.0
    @AppStorage("useACESToneMap") private var useACESToneMap: Bool = false

    var body: some View {
        Form {
            Section(header: Text("Film")) {
                Text("Spectral (4\u{03BB}) — always active")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Tone Mapping")) {
                Toggle("ACES Filmic", isOn: $useACESToneMap)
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
