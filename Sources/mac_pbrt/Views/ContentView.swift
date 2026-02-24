import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let loadSceneNotification = Notification.Name("LoadSceneNotification")
    static let saveImageNotification = Notification.Name("SaveImageNotification")
}

struct ContentView: View {
    @State private var isRendering = false
    @State private var progress: Double = 0.0
    @State private var currentStep: String = ""
    @State private var renderedImage: NSImage?
    @State private var currentFilm: Film?
    
    @AppStorage("pixelSamples") private var samples: Int = 16
    @AppStorage("renderWidth") private var width: Int = 400
    @AppStorage("renderHeight") private var height: Int = 300
    @AppStorage("renderEngine") private var engineKey: String = "CPU"
    @AppStorage("exposure") private var exposure: Double = 1.0
    
    @State private var showAbout = false
    @State private var loadedSceneURL: URL?
    
    var body: some View {
        ZStack {
            // Background gradient
            LinearGradient(colors: [.black, Color(white: 0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                // Header
                headerView

                // Main Render Area
                renderAreaView

                // Controls
                controlsView
            }
            .padding()
            .sheet(isPresented: $showAbout) {
                AboutView()
            }
            .onReceive(NotificationCenter.default.publisher(for: .loadSceneNotification)) { _ in
                openSceneFile()
            }
            .onReceive(NotificationCenter.default.publisher(for: .saveImageNotification)) { _ in
                saveImageToFile()
            }
        }
        .preferredColorScheme(.dark)
    }
    
    private func openSceneFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.data, .plainText]
        
        if panel.runModal() == .OK, let url = panel.url {
            self.loadedSceneURL = url
            self.renderedImage = nil
            self.progress = 0.0
            self.currentStep = "Loaded \(url.lastPathComponent)"
        }
    }
    
    private func saveImageToFile() {
        guard let image = renderedImage,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print("No image to save")
            return
        }
        
        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            print("Failed to convert image to PNG data")
            return
        }
        
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Render.png"
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        
        let formatView = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 30))
        let formatLabel = NSTextField(labelWithString: "Format:")
        formatLabel.isEditable = false
        formatLabel.isBordered = false
        formatLabel.drawsBackground = false
        formatLabel.frame = NSRect(x: 0, y: 5, width: 60, height: 20)
        let formatPopup = NSPopUpButton(frame: NSRect(x: 65, y: 4, width: 140, height: 24))
        formatPopup.addItems(withTitles: ["PNG Image", "OpenEXR Image"])
        formatView.addSubview(formatLabel)
        formatView.addSubview(formatPopup)
        
        let accessoryWrapper = SavePanelDelegateWrapper(panel: panel)
        formatPopup.target = accessoryWrapper
        formatPopup.action = #selector(SavePanelDelegateWrapper.formatChanged(_:))
        
        panel.accessoryView = formatView
        var retainedWrapper: SavePanelDelegateWrapper? = accessoryWrapper
        
        if panel.runModal() == .OK, let url = panel.url {
            retainedWrapper = nil
            let ext = url.pathExtension.lowercased()
            do {
                if ext == "exr" {
                    guard let film = currentFilm, let hdrCGImage = film.makeHDRImage() else {
                        print("Failed to generate HDR image")
                        return
                    }
                    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "com.ilm.openexr-image" as CFString, 1, nil) else {
                        print("Failed to create EXR destination")
                        return
                    }
                    CGImageDestinationAddImage(dest, hdrCGImage, nil)
                    if CGImageDestinationFinalize(dest) {
                        print("EXR saved successfully to \(url.path)")
                    } else {
                        print("Failed to finalize EXR")
                    }
                } else {
                    try pngData.write(to: url)
                    print("Image saved successfully to \(url.path)")
                }
            } catch {
                print("Error saving image: \(error.localizedDescription)")
            }
        }
    }

    var headerView: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("PBRT Swift")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Physically Based Rendering Engine")
                    .font(.subheadline)
                    .foregroundStyle(.gray)
            }
            Spacer()
            
            Button(action: { showAbout.toggle() }) {
                Image(systemName: "info.circle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            
            Circle()
                .fill(isRendering ? Color.green : Color.gray)
                .frame(width: 12, height: 12)
                .blur(radius: isRendering ? 4 : 0)
        }
    }

    var renderAreaView: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(.ultraThinMaterial)
            .overlay {
                if let image = renderedImage {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(8)
                } else {
                    Text("Ready to Render")
                        .foregroundStyle(.secondary)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(.white.opacity(0.1), lineWidth: 1)
            }
    }

    var controlsView: some View {
        VStack(spacing: 12) {
            HStack(spacing: 20) {
                // Resolution
                VStack(alignment: .leading, spacing: 4) {
                    Text("Resolution")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("W", value: $width, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 60)
                        Text("×")
                        TextField("H", value: $height, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 60)
                    }
                }

                // Samples
                VStack(alignment: .leading, spacing: 4) {
                    Text("Samples")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("", value: $samples, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 60)
                        Stepper("", value: $samples, in: 1...8192, step: 16)
                            .labelsHidden()
                    }
                }

                // Engine
                VStack(alignment: .leading, spacing: 4) {
                    Text("Engine")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $engineKey) {
                        Text("CPU").tag("CPU")
                        Text("GPU (Metal)").tag("GPU")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
                
                Spacer()
                
                Button(action: {
                    if isRendering {
                        isRendering = false
                    } else {
                        startRender()
                    }
                }) {
                    Label(isRendering ? "Stop" : "Render Scene", systemImage: isRendering ? "stop.fill" : "play.fill")
                        .font(.headline)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                }
                .buttonStyle(.borderedProminent)
                .tint(isRendering ? .red : .blue)
                .disabled(width < 1 || height < 1)
            }

            if isRendering {
                VStack(spacing: 4) {
                    ProgressView(value: progress)
                        .tint(.blue)
                    Text(currentStep)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
    }

    func startRender() {
        isRendering = true
        progress = 0
        currentStep = "Parsing Scene..."
        // We do *not* clear the previous renderedImage here, so it remains visible as the background until the new render updates it.
        
        // Capture state values before entering detached task
        let currentWidth = width
        let currentHeight = height
        let currentSamples = samples
        let isGPU = (engineKey == "GPU")
        let currentExposure = Float(exposure)
        let customSceneURL = loadedSceneURL
        
        Task.detached(priority: .userInitiated) {
            // 1. Setup Scene & Camera
            var scene: PBRTScene
            var camera: Camera
            var res = (x: currentWidth, y: currentHeight)

            let samplesPerPixel = currentSamples
            
            if let targetURL = customSceneURL {
                do {
                    let lexer = try PBRTLexer(contentsOf: targetURL)
                    let parser = PBRTParser(lexer: lexer, overrideResolution: res)
                    if let parsed = parser.parse() {
                        scene = parsed.scene
                        camera = parsed.camera
                        // Use the parsed film resolution so camera coordinates match the film
                        if let perspCamera = parsed.camera as? PerspectiveCamera {
                            res = perspCamera.fullResolution
                        }
                    } else {
                        fatalError("Failed to parse scene")
                    }
                } catch {
                    fatalError("Could not load scene file: \(error)")
                }
            } else {
                // Hardcoded fallback
                let identity = Transform()
                let greyMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.5, 0.5, 0.5, 1.0])), sigma: ConstantTexture(value: 0.0))
                let redMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.8, 0.2, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
                let greenMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.2, 0.8, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
                let mirror = MirrorMaterial(kr: ConstantTexture(value: Spectrumf(values: [0.9, 0.9, 0.9, 1.0])))
                
                let floorTransform = Transform(Matrix4x4([
                    [1, 0, 0, 0], [0, 1, 0, -101], [0, 0, 1, 0], [0, 0, 0, 1]
                ]))
                let floorSphere = Sphere(objectToWorld: floorTransform, worldToObject: floorTransform.inverse(), reverseOrientation: false, radius: 100.0, zMin: -100, zMax: 100, phiMax: 360)
                
                let mirrorSphere = Sphere(objectToWorld: identity, worldToObject: identity, reverseOrientation: false, radius: 1.0, zMin: -1, zMax: 1, phiMax: 360)
                
                let leftTransform = Transform(Matrix4x4([[1, 0, 0, -2.5], [0, 1, 0, -0.5], [0, 0, 1, 1], [0, 0, 0, 1]]))
                let rightTransform = Transform(Matrix4x4([[1, 0, 0, 2.5], [0, 1, 0, -0.5], [0, 0, 1, 1], [0, 0, 0, 1]]))
                
                let leftSphere = Sphere(objectToWorld: leftTransform, worldToObject: leftTransform.inverse(), reverseOrientation: false, radius: 0.5, zMin: -0.5, zMax: 0.5, phiMax: 360)
                let rightSphere = Sphere(objectToWorld: rightTransform, worldToObject: rightTransform.inverse(), reverseOrientation: false, radius: 0.5, zMin: -0.5, zMax: 0.5, phiMax: 360)
                
                let primitives: [Primitive] = [
                    GeometricPrimitive(shape: floorSphere, material: greyMatte),
                    GeometricPrimitive(shape: mirrorSphere, material: mirror),
                    GeometricPrimitive(shape: leftSphere, material: redMatte),
                    GeometricPrimitive(shape: rightSphere, material: greenMatte)
                ]
                let aggregate = SimpleAggregate(primitives: primitives)
                
                let light1 = PointLight(pLight: Point3f(5, 10, -5), i: Spectrumf(values: [500, 500, 500, 1.0]))
                let light2 = PointLight(pLight: Point3f(-5, 5, -5), i: Spectrumf(values: [100, 100, 100, 1.0]))
                
                scene = PBRTScene(aggregate: aggregate, lights: [light1, light2])
                
                let cameraToWorld = Transform(Matrix4x4([[1, 0, 0, 0], [0, 0.9659, -0.2588, 1.5], [0, 0.2588, 0.9659, -5], [0, 0, 0, 1]]))
                let screenWindow = Bounds3f(Point3f(-1, -0.75, 0), Point3f(1, 0.75, 0))
                
                camera = PerspectiveCamera(
                    cameraToWorld: cameraToWorld,
                    screenWindow: screenWindow,
                    shutterOpen: 0,
                    shutterClose: 1,
                    lensRadius: 0,
                    focalDistance: 10,
                    fov: 60,
                    fullResolution: res
                )
            }
            
            Task { @MainActor in
                self.currentStep = "Building Acceleration Structures..."
            }
            
            // 3. Setup Film & Sampler
            let film = Film(resolution: res, diagonal: 1.0, filename: "output.png", filter: scene.pixelFilter)
            let sampler = scene.sampler ?? IndependentSampler(samplesPerPixel: samplesPerPixel)
            
            Task { @MainActor in
                self.currentFilm = film
            }
            
            // 4. Integrator
            let integrator: Integrator
            if isGPU {
                integrator = WavefrontIntegrator(camera: camera, sampler: sampler, film: film, maxDepth: scene.maxDepth)
            } else {
                integrator = SamplerIntegrator(camera: camera, sampler: sampler, film: film, maxDepth: scene.maxDepth)
            }
            
            // 5. Render
            Task { @MainActor in
                self.currentStep = "Tracing Rays..."
            }
            
            var lastUpdateTime = Date()
            let resX = res.x
            let resY = res.y
            
            integrator.render(scene: scene) { p in
                let now = Date()
                var previewImage: CGImage? = nil
                
                if now.timeIntervalSince(lastUpdateTime) >= 0.5 || p >= 1.0 {
                    let centerColor = film.getPixel(x: resX / 2, y: resY / 2)
                    let debugText = "GUI Live Preview [\(String(format: "%.1f", p * 100))%]: Center Pixel = (\(centerColor.values[0]), \(centerColor.values[1]), \(centerColor.values[2]))\n"
                    print(debugText)
                    if let data = debugText.data(using: .utf8) {
                        let fileURL = URL(fileURLWithPath: "/Users/holgervonameln/Desktop/pbrt_debug.txt")
                        if let handle = try? FileHandle(forWritingTo: fileURL) {
                            handle.seekToEndOfFile()
                            handle.write(data)
                            try? handle.close()
                        } else {
                            try? data.write(to: fileURL)
                        }
                    }
                    
                    previewImage = film.makeImage(exposure: currentExposure)
                    lastUpdateTime = now
                }
                
                Task { @MainActor in
                    self.progress = p
                    if let cgImage = previewImage {
                        self.renderedImage = NSImage(cgImage: cgImage, size: NSSize(width: resX, height: resY))
                    }
                }
            }
            
            // 6. Finalize
            let outPath = UserDefaults.standard.string(forKey: "cli_out") ?? "/tmp/output.png"
            let outExt = URL(fileURLWithPath: outPath).pathExtension.lowercased()
            
            if outExt == "exr" {
                if let hdrCGImage = film.makeHDRImage() {
                    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, "com.ilm.openexr-image" as CFString, 1, nil)!
                    CGImageDestinationAddImage(dest, hdrCGImage, nil)
                    CGImageDestinationFinalize(dest)
                }
            } else {
                if let cgImage = film.makeImage(exposure: currentExposure) {
                    let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
                    if let pngData = bitmapRep.representation(using: .png, properties: [:]) {
                        try? pngData.write(to: URL(fileURLWithPath: outPath))
                    }
                }
            }

            if let cgImage = film.makeImage(exposure: currentExposure) {
                let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: resX, height: resY))
                await MainActor.run {
                    self.renderedImage = nsImage
                    self.isRendering = false
                    self.currentStep = "Finished"
                    self.progress = 1.0
                    if UserDefaults.standard.string(forKey: "cli_file") != nil {
                        exit(0)
                    }
                }
            } else {
                await MainActor.run {
                    self.isRendering = false
                    self.currentStep = "Finished"
                    self.progress = 1.0
                    if UserDefaults.standard.string(forKey: "cli_file") != nil {
                        exit(0)
                    }
                }
            }
        }
    }
}

@MainActor
class SavePanelDelegateWrapper: NSObject {
    weak var panel: NSSavePanel?
    init(panel: NSSavePanel) { self.panel = panel }
    
    @objc func formatChanged(_ sender: NSPopUpButton) {
        guard let panel = panel else { return }
        let isEXR = sender.indexOfSelectedItem == 1
        panel.allowedContentTypes = isEXR ? [UTType("com.ilm.openexr-image")!] : [.png]
        
        let currentName = panel.nameFieldStringValue as NSString
        let base = currentName.deletingPathExtension
        
        if !base.isEmpty {
            panel.nameFieldStringValue = base + (isEXR ? ".exr" : ".png")
        }
    }
}

struct AboutView: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text("About PBRT Swift")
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
            
            Text("This macOS application brings the PBRT architecture to Swift and accelerates the rendering pipeline using Apple Metal.")
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            
            Button("Dismiss") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .padding(.top)
        }
        .padding(40)
        .frame(width: 400, height: 350)
    }
}
