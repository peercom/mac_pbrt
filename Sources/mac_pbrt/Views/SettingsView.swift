import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            // 1. System / Accelerator
            SystemSettingsView()
                .tabItem {
                    Label("System", systemImage: "cpu")
                }
            
            // 2. Film
            FilmSettingsView()
                .tabItem {
                    Label("Film", systemImage: "macwindow")
                }
            
            // 3. Camera
            CameraSettingsView()
                .tabItem {
                    Label("Camera", systemImage: "camera")
                }
            
            // 4. Sampler
            SamplerSettingsView()
                .tabItem {
                    Label("Sampler", systemImage: "grid.circle")
                }
            
            // 5. Integrator
            IntegratorSettingsView()
                .tabItem {
                    Label("Integrator", systemImage: "rays")
                }
        }
        .padding(20)
        .frame(width: 500, height: 350)
    }
}

// MARK: - Subviews

struct SystemSettingsView: View {
    @AppStorage("renderEngine") private var renderEngine = "GPU"
    @AppStorage("accelerator") private var accelerator = "BVH"
    
    var body: some View {
        Form {
            Picker("Engine:", selection: $renderEngine) {
                Text("CPU").tag("CPU")
                Text("GPU (Metal)").tag("GPU")
            }
            .pickerStyle(.menu)
            
            Picker("Accelerator:", selection: $accelerator) {
                Text("BVH").tag("BVH")
                Text("KD-Tree (Unsupported)").tag("KDTree")
            }
            .pickerStyle(.menu)
            
            if accelerator == "KDTree" {
                Text("KD-Tree acceleration is not yet implemented. BVH will be used.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }
}

struct FilmSettingsView: View {
    @AppStorage("filmType") private var filmType = "RGB"
    @AppStorage("renderWidth") private var width: Int = 400
    @AppStorage("renderHeight") private var height: Int = 300
    @AppStorage("exposure") private var exposure: Double = 1.0
    
    var body: some View {
        Form {
            Picker("Film Type:", selection: $filmType) {
                Text("RGB").tag("RGB")
                Text("GBuffer").tag("GBuffer")
                Text("Spectral").tag("Spectral")
            }
            .pickerStyle(.menu)
            
            if filmType != "RGB" {
                Text("Selected film type is unsupported. Falling back to RGB.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            
            Section(header: Text("Resolution")) {
                TextField("Width:", value: $width, format: .number)
                TextField("Height:", value: $height, format: .number)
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

struct CameraSettingsView: View {
    @AppStorage("cameraType") private var cameraType = "Perspective"
    @AppStorage("fov") private var fov: Double = 60.0
    @AppStorage("lensRadius") private var lensRadius: Double = 0.0
    @AppStorage("focalDistance") private var focalDistance: Double = 10.0
    
    var body: some View {
        Form {
            Picker("Camera Type:", selection: $cameraType) {
                Text("Perspective").tag("Perspective")
                Text("Orthographic (Unsupported)").tag("Orthographic")
                Text("Realistic (Unsupported)").tag("Realistic")
                Text("Spherical (Unsupported)").tag("Spherical")
            }
            .pickerStyle(.menu)
            
            if cameraType != "Perspective" {
                Text("Selected camera type is unsupported. Falling back to Perspective.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            
            Section(header: Text("Perspective Settings")) {
                Slider(value: $fov, in: 10...150, step: 1) {
                    Text("Field of View")
                }
                Text(String(format: "%.0f°", fov))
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

struct SamplerSettingsView: View {
    @AppStorage("samplerType") private var samplerType = "Independent"
    @AppStorage("pixelSamples") private var pixelSamples: Int = 16
    
    var body: some View {
        Form {
            Picker("Sampler Type:", selection: $samplerType) {
                Text("Independent").tag("Independent")
                Text("Stratified (Unsupported)").tag("Stratified")
                Text("Halton (Unsupported)").tag("Halton")
                Text("Sobol (Unsupported)").tag("Sobol")
            }
            .pickerStyle(.menu)
            
            if samplerType != "Independent" {
                Text("Selected sampler is unsupported. Falling back to Independent.")
                    .font(.caption)
                    .foregroundColor(.orange)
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

struct IntegratorSettingsView: View {
    @AppStorage("integratorType") private var integratorType = "Path"
    @AppStorage("maxDepth") private var maxDepth: Int = 5
    
    var body: some View {
        Form {
            Picker("Integrator Type:", selection: $integratorType) {
                Text("Path").tag("Path")
                Text("VolPath (Unsupported)").tag("VolPath")
                Text("BDPT (Unsupported)").tag("BDPT")
                Text("MLT (Unsupported)").tag("MLT")
            }
            .pickerStyle(.menu)
            
            if integratorType != "Path" {
                Text("Selected integrator is unsupported. Falling back to Path Tracer.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            
            Section(header: Text("Ray Tracing")) {
                Stepper(value: $maxDepth, in: 1...100, step: 1) {
                    Text("Maximum Bounce Depth:")
                }
                Text("\(maxDepth)")
                    .font(.headline)
            }
        }
    }
}
