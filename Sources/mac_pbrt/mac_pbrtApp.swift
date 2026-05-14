import SwiftUI
import Foundation
import simd

struct mac_pbrtApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Load Scene...") {
                    NotificationCenter.default.post(name: .loadSceneNotification, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Import glTF...") {
                    NotificationCenter.default.post(name: .importGltfNotification, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Import Blender Scene...") {
                    NotificationCenter.default.post(name: .importBlenderNotification, object: nil)
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("Save Image...") {
                    NotificationCenter.default.post(name: .saveImageNotification, object: nil)
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Export as Loom...") {
                    NotificationCenter.default.post(name: .exportLoomNotification, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("Toggle Inspector") {
                    NotificationCenter.default.post(name: .showSceneGraphNotification, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button("Scene Stats...") {
                    NotificationCenter.default.post(name: .showSceneStatsNotification, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("RayLoom Help") {
                    HelpWindowController.shared.showHelp()
                }
                .keyboardShortcut("?", modifiers: .command)
            }
        }
        
        Settings {
            SettingsView()
        }
    }
}

@main
enum MainLoader {
    static func main() async {
        setbuf(stdout, nil)

        let args = CommandLine.arguments
        if args.contains("--help") || args.contains("-h") {
            print("""
            Usage:
              mac_pbrt --file <scene.pbrt|scene.gltf|scene.glb|scene.loom|scene.blend> --out <output.png|output.exr> [--samples <N>]
              mac_pbrt <scene.pbrt|scene.gltf|scene.glb|scene.loom|scene.blend> --out <output.png|output.exr> [--samples <N>]

            Options:
              --file <path>       Scene file to load
              --import <path>     Alias for --file
              --out <path>        Output image path (default: /tmp/output.png)
              --samples <N>       Override samples per pixel
              --import-only       Parse and validate the scene without rendering
              --import-debug      Enable verbose glTF import diagnostics
              PBRT_DIAGNOSTICS    off, summary, debug, or trace
              PBRT_GPU_DEBUG_READBACKS=1 enables debug GPU counter/pixel readbacks
              PBRT_WRITE_DEBUG_ARTIFACTS=1 writes GUI debug stats/EXR artifacts
              PBRT_MEMORY_TRACKER=1 enables periodic memory instrumentation
              --help, -h          Show this help and exit
            """)
            exit(0)
        }

        var filePath: String? = nil

        func value(after option: String) -> String? {
            guard let idx = args.firstIndex(of: option), idx + 1 < args.count else {
                return nil
            }
            let value = args[idx + 1]
            return value.hasPrefix("--") ? nil : value
        }
        
        if let value = value(after: "--file") {
            filePath = value
        } else if let value = value(after: "--import") {
            filePath = value
        } else if let sceneArg = args.first(where: {
            let ext = URL(fileURLWithPath: $0).pathExtension.lowercased()
            return ext == "pbrt" || ext == "gltf" || ext == "glb" || ext == "loom" || ext == "blend"
        }) {
            filePath = sceneArg
        }

        if args.contains("--file") && value(after: "--file") == nil {
            print("Missing value after --file")
            exit(1)
        }
        if args.contains("--import") && value(after: "--import") == nil {
            print("Missing value after --import")
            exit(1)
        }
        if args.contains("--out") && value(after: "--out") == nil {
            print("Missing value after --out")
            exit(1)
        }
        if args.contains("--samples") && value(after: "--samples") == nil {
            print("Missing integer value after --samples")
            exit(1)
        }
        let samplesOpt: Int?
        if let samplesValue = value(after: "--samples") {
            guard let parsedSamples = Int(samplesValue), parsedSamples > 0 else {
                print("Invalid --samples value: \(samplesValue)")
                exit(1)
            }
            samplesOpt = parsedSamples
        } else {
            samplesOpt = nil
        }

        let diagnostics = DiagnosticsLogger()
        if diagnostics.memoryTrackerEnabled {
            MemoryTracker.shared.start(interval: 10.0)
        }
        
        if let rawPath = filePath, let fileURL = resolveSceneURL(rawPath) {
            let importOnly = args.contains("--import-only")
            let importDebug = args.contains("--import-debug")
            let outPath = value(after: "--out") ?? "/tmp/output.png"

            print("Starting Headless CLI \(importOnly ? "Import" : "Render") for: \(fileURL.path)")
            print("Output Path: \(outPath)")
            print("Import Debug: \(importDebug)")
            if importOnly {
                print("Mode: import-only")
            }
            
            // Render headlessly
            await runHeadless(sceneURL: fileURL,
                              outPath: outPath,
                              samplesOverride: samplesOpt,
                              importOnly: importOnly,
                              importDebug: importDebug)
            exit(0)
        } else if let rawPath = filePath {
            print("Failed to resolve scene path: \(rawPath)")
            exit(0)
        } else {
            // No CLI Arguments, run standard SwiftUI app
            mac_pbrtApp.main()
        }
    }
    
    static func runHeadless(sceneURL: URL,
                            outPath: String,
                            samplesOverride: Int?,
                            importOnly: Bool,
                            importDebug: Bool) async {
        do {
            let diagnosticsLogger = DiagnosticsLogger()
            let ext = sceneURL.pathExtension.lowercased()
            let parsedScene: PBRTScene
            let parsedCamera: Camera

            if ext == "loom" {
                let result = try readLoomFile(from: sceneURL)
                parsedScene = result.scene
                parsedCamera = result.camera
            } else if ext == "blend" {
                let exportedURL = try await BlenderImporter.shared.importScene(from: sceneURL) { message in
                    print("[Blender Import] \(message)")
                }
                print("Blender export: \(exportedURL.path)")
                let lexer = try PBRTLexer(contentsOf: exportedURL)
                let parser = PBRTParser(lexer: lexer)
                guard let parsed = parser.parse() else {
                    print("Failed to parse exported Blender scene!")
                    return
                }
                parsedScene = parsed.scene
                parsedCamera = parsed.camera
            } else if ext == "gltf" || ext == "glb" {
                // CLI glTF path reuses the same importer as UI so diagnostics/parity stay aligned.
                let importer = GltfImporter(url: sceneURL, targetResolution: (x: 400, y: 300), debugLogging: importDebug)
                let imported = try importer.load()

                print("glTF Import Summary:")
                print("- Format: \(imported.summary.fileFormat)")
                print("- Scenes: \(imported.summary.sceneCount), Nodes: \(imported.summary.nodeCount)")
                print("- Meshes: \(imported.summary.meshCount), Primitives: \(imported.summary.primitiveCount)")
                print("- Materials: \(imported.summary.materialCount), Textures: \(imported.summary.textureCount), Images: \(imported.summary.imageCount)")
                print("- Buffers: \(imported.summary.bufferCount), Declared Bytes: \(imported.summary.declaredBufferBytes)")

                for warning in imported.report.warnings {
                    print("[glTF Import Warning] \(warning.message)")
                }
                for error in imported.report.errors {
                    print("[glTF Import Error] \(error.message)")
                }
                if imported.report.hasErrors {
                    print("glTF import failed with \(imported.report.errors.count) error(s).")
                    return
                }
                if importOnly {
                    // Useful for validating asset packs and URI resolution without paying render cost.
                    print("Import-only complete.")
                    return
                }

                parsedScene = imported.pbrtScene
                parsedCamera = imported.camera
            } else {
                let lexer = try PBRTLexer(contentsOf: sceneURL)
                let parser = PBRTParser(lexer: lexer)
                guard let parsed = parser.parse() else {
                    print("Failed to parse scene!")
                    return
                }
                parsedScene = parsed.scene
                parsedCamera = parsed.camera
            }
            
            let scene = parsedScene
            let camera = parsedCamera

            if importOnly {
                print("Import-only complete.")
                return
            }
            
            var fullCameraRes = (x: 400, y: 300)
            if let perspCamera = camera as? PerspectiveCamera {
                fullCameraRes = perspCamera.fullResolution
            } else if let orthoCamera = camera as? OrthographicCamera {
                fullCameraRes = orthoCamera.fullResolution
            } else if let sphCamera = camera as? SphericalCamera {
                fullCameraRes = sphCamera.fullResolution
            }
            let res = scene.filmCropWindow.croppedResolution(fullResolution: fullCameraRes)
            
            let sceneSamples = scene.sampler?.samplesPerPixel ?? 16
            let samplesPerPixel = samplesOverride ?? sceneSamples

            if let filmWarning = scene.filmSettings.rgbOutputFallbackWarning {
                print("[Film Warning] \(filmWarning)")
            }
            
            let film = Film(resolution: res,
                            diagonal: scene.filmSettings.diagonal,
                            filename: scene.filmSettings.filename,
                            filter: scene.pixelFilter,
                            outputColorSpaceName: scene.filmSensorSettings.outputColorSpaceName,
                            sampleBoundsMin: scene.filmCropWindow.sampleBoundsMin(fullResolution: fullCameraRes))

            let sampler = samplerLike(scene.sampler,
                                      samplesPerPixel: samplesPerPixel,
                                      fullResolution: fullCameraRes,
                                      preserveStratifiedShape: samplesOverride == nil,
                                      defaultSeed: scene.renderOptions.seed)

            let sceneIntegrator = scene.integratorName.lowercased()
            let mappedIntegrator: String
            switch sceneIntegrator {
            case "mlt":
                mappedIntegrator = "sppm"
            case "lightpath":
                mappedIntegrator = "bdpt"
            default:
                mappedIntegrator = sceneIntegrator
            }
            let effectiveIntegratorName = mappedIntegrator
            if mappedIntegrator != sceneIntegrator {
                print("Mapping integrator '\(sceneIntegrator)' → '\(mappedIntegrator)' (closest available estimator)")
            }
            let effectiveMaxDepth = scene.maxDepth

            let integrator: Integrator
            do {
                if let realisticCamera = camera as? RealisticCamera,
                   usesGPUCameraApproximation(integratorName: effectiveIntegratorName) {
                    diagnosticsLogger.log("[Camera Warning] \(realisticCamera.gpuApproximationWarning)")
                }
                if effectiveIntegratorName == "bdpt" {
                    integrator = try GPUBDPTIntegrator(camera: camera,
                                                        sampler: sampler,
                                                        film: film,
                                                        maxDepth: effectiveMaxDepth,
                                                        sensorSettings: scene.filmSensorSettings,
                                                        sceneSPPMSettings: scene.sppmSettings,
                                                        diagnosticsOptions: diagnosticsLogger.options)
                    print("Using GPU BDPT Integrator")
                } else if effectiveIntegratorName == "simplepath" {
                    integrator = SimplePathIntegrator(camera: camera,
                                                      sampler: sampler,
                                                      film: film,
                                                      maxDepth: effectiveMaxDepth,
                                                      sampleLights: scene.simplePathSettings.sampleLights,
                                                      sampleBSDF: scene.simplePathSettings.sampleBSDF)
                    print("Using SimplePath Integrator")
                } else if effectiveIntegratorName == "randomwalk" {
                    integrator = RandomWalkIntegrator(camera: camera,
                                                      sampler: sampler,
                                                      film: film,
                                                      maxDepth: effectiveMaxDepth)
                    print("Using RandomWalk Integrator")
                } else if effectiveIntegratorName == "function" {
                    integrator = FunctionIntegrator(sampler: sampler,
                                                    film: film,
                                                    settings: scene.functionSettings,
                                                    defaultOutputFilename: outPath)
                    print("Using Function Integrator")
                } else if effectiveIntegratorName == "ambientocclusion" || effectiveIntegratorName == "ao" {
                    integrator = AmbientOcclusionIntegrator(camera: camera,
                                                            sampler: sampler,
                                                            film: film,
                                                            cosSample: scene.aoSettings.cosSample,
                                                            maxDistance: scene.aoSettings.maxDistance)
                    print("Using Ambient Occlusion Integrator")
                } else if effectiveIntegratorName == "sppm" {
                    integrator = try SPPMIntegrator(camera: camera,
                                                     sampler: sampler,
                                                     film: film,
                                                     maxDepth: effectiveMaxDepth,
                                                     sensorSettings: scene.filmSensorSettings,
                                                     sppmSettings: scene.sppmSettings,
                                                     diagnosticsOptions: diagnosticsLogger.options)
                    print("Using SPPM Integrator")
                } else {
                    integrator = try WavefrontIntegrator(camera: camera,
                                                         sampler: sampler,
                                                         film: film,
                                                         maxDepth: effectiveMaxDepth,
                                                         sensorSettings: scene.filmSensorSettings,
                                                         diagnosticsOptions: diagnosticsLogger.options)
                }
            } catch {
                print("A compatible GPU is required.")
                print("GPU setup failed: \(error.localizedDescription)")
                return
            }
            
            print("Building Acceleration Structures & Tracing Rays...")
            integrator.render(scene: scene) { p in
                print("Render Progress: \(String(format: "%.1f", p * 100))%")
            }

            if effectiveIntegratorName == "function" {
                let functionOut = scene.functionSettings.filename.isEmpty ? outPath : scene.functionSettings.filename
                print("Finished Function Integrator. MSE report saved to \(functionOut)")
                return
            }
            
            let outputExt = URL(fileURLWithPath: outPath).pathExtension.lowercased()
            if outputExt == "exr" {
                if let hdrCGImage = film.makeHDRImage() {
                    if let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, "com.ilm.openexr-image" as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, hdrCGImage, nil)
                        if CGImageDestinationFinalize(dest) {
                            print("Finished Render. Output saved to \(outPath)")
                        }
                    }
                }
            } else {
                let cliExposure = Float(ProcessInfo.processInfo.environment["PBRT_EXPOSURE"] ?? "1.0") ?? 1.0
                if let cgImage = film.makeImage(exposure: cliExposure, useACES: false) {
                    let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
                    if let pngData = bitmapRep.representation(using: .png, properties: [:]) {
                        try? pngData.write(to: URL(fileURLWithPath: outPath))
                        print("Finished Render. Output saved to \(outPath)")
                    }
                }
            }
        } catch {
            print("CLI Render Error: \(error)")
        }
    }

    private static func resolveSceneURL(_ rawPath: String) -> URL? {
        let path = NSString(string: rawPath).expandingTildeInPath
        let fm = FileManager.default

        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path).standardizedFileURL
        }

        let cwdURL = URL(fileURLWithPath: fm.currentDirectoryPath)
        let cwdCandidate = cwdURL.appendingPathComponent(path).standardizedFileURL
        if fm.fileExists(atPath: cwdCandidate.path) {
            return cwdCandidate
        }

        let homeCandidate = fm.homeDirectoryForCurrentUser.appendingPathComponent(path).standardizedFileURL
        if fm.fileExists(atPath: homeCandidate.path) {
            return homeCandidate
        }

        return URL(fileURLWithPath: path).standardizedFileURL
    }

    static func usesGPUCameraApproximation(integratorName: String) -> Bool {
        switch integratorName.lowercased() {
        case "simplepath", "randomwalk", "function", "ambientocclusion", "ao":
            return false
        default:
            return true
        }
    }
}
