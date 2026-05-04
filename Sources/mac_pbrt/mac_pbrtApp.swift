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
        MemoryTracker.shared.start(interval: 10.0)
        
        let args = CommandLine.arguments
        var filePath: String? = nil
        
        if let fileIdx = args.firstIndex(of: "--file"), fileIdx + 1 < args.count {
            filePath = args[fileIdx + 1]
        } else if let importIdx = args.firstIndex(of: "--import"), importIdx + 1 < args.count {
            filePath = args[importIdx + 1]
        } else if let sceneArg = args.first(where: {
            let ext = URL(fileURLWithPath: $0).pathExtension.lowercased()
            return ext == "pbrt" || ext == "gltf" || ext == "glb" || ext == "loom"
        }) {
            filePath = sceneArg
        }
        
        if let rawPath = filePath, let fileURL = resolveSceneURL(rawPath) {
            let importOnly = args.contains("--import-only")
            let importDebug = args.contains("--import-debug")
            let outPath = args.firstIndex(of: "--out").map { args[$0 + 1] } ?? "/tmp/output.png"
            
            let samplesOpt = args.firstIndex(of: "--samples").flatMap { Int(args[$0 + 1]) }
            
            print("Starting Headless CLI Render for: \(fileURL.path)")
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
            let ext = sceneURL.pathExtension.lowercased()
            let parsedScene: PBRTScene
            let parsedCamera: Camera

            if ext == "loom" {
                let result = try readLoomFile(from: sceneURL)
                parsedScene = result.scene
                parsedCamera = result.camera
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
            
            var fullCameraRes = (x: 400, y: 300)
            if let perspCamera = camera as? PerspectiveCamera {
                fullCameraRes = perspCamera.fullResolution
            } else if let orthoCamera = camera as? OrthographicCamera {
                fullCameraRes = orthoCamera.fullResolution
            } else if let sphCamera = camera as? SphericalCamera {
                fullCameraRes = sphCamera.fullResolution
            }
            let res = scene.filmCropWindow.croppedResolution(fullResolution: fullCameraRes)
            
            // Hardcoding 16 samples for UI test CLI default match
            let fallbackSamples = UserDefaults.standard.integer(forKey: "pixelSamples") > 0 ? UserDefaults.standard.integer(forKey: "pixelSamples") : 16
            let samplesPerPixel = samplesOverride ?? fallbackSamples
            
            let film = Film(resolution: res,
                            diagonal: scene.filmSettings.diagonal,
                            filename: scene.filmSettings.filename,
                            filter: scene.pixelFilter,
                            outputColorSpaceName: scene.filmSensorSettings.outputColorSpaceName,
                            sampleBoundsMin: scene.filmCropWindow.sampleBoundsMin(fullResolution: fullCameraRes))

            // Sampler override from settings
            let samplerOverrideSetting = UserDefaults.standard.string(forKey: "samplerOverride") ?? "scene"
            let sampler: Sampler
            if samplesOverride != nil {
                sampler = IndependentSampler(samplesPerPixel: samplesOverride!)
            } else if samplerOverrideSetting == "halton" {
                sampler = HaltonSampler(samplesPerPixel: samplesPerPixel,
                                        fullResolution: simd_int2(Int32(fullCameraRes.x), Int32(fullCameraRes.y)))
            } else if samplerOverrideSetting == "sobol" {
                sampler = SobolSampler(samplesPerPixel: samplesPerPixel, fullResolution: fullCameraRes)
            } else if samplerOverrideSetting == "pmj02bn" {
                sampler = PMJ02BNSampler(samplesPerPixel: samplesPerPixel)
            } else if samplerOverrideSetting == "stratified" {
                let side = max(1, Int((Float(samplesPerPixel).squareRoot()).rounded(.down)))
                sampler = StratifiedSampler(xSamples: side, ySamples: max(1, samplesPerPixel / side))
            } else if samplerOverrideSetting == "independent" {
                sampler = IndependentSampler(samplesPerPixel: samplesPerPixel)
            } else {
                sampler = scene.sampler ?? IndependentSampler(samplesPerPixel: samplesPerPixel)
            }

            // Integrator + max depth overrides from settings
            let integratorOverrideSetting = UserDefaults.standard.string(forKey: "integratorOverride") ?? "scene"
            let sceneIntegrator = scene.integratorName.lowercased()
            let mappedIntegrator = ["mlt", "lightpath"].contains(sceneIntegrator) ? "sppm" : sceneIntegrator
            let effectiveIntegratorName = (integratorOverrideSetting == "scene") ? mappedIntegrator : integratorOverrideSetting
            if mappedIntegrator != sceneIntegrator {
                print("Mapping integrator '\(sceneIntegrator)' → 'sppm' (best available for caustic-heavy scenes)")
            }
            let shouldOverrideMaxDepth = UserDefaults.standard.bool(forKey: "overrideMaxDepth")
            let maxDepthFromSettings = UserDefaults.standard.integer(forKey: "maxDepth")
            let effectiveMaxDepth = shouldOverrideMaxDepth ? max(maxDepthFromSettings, 1) : scene.maxDepth

            let integrator: Integrator
            do {
                if effectiveIntegratorName == "bdpt" {
                    integrator = try GPUBDPTIntegrator(camera: camera,
                                                        sampler: sampler,
                                                        film: film,
                                                        maxDepth: effectiveMaxDepth,
                                                        sensorSettings: scene.filmSensorSettings,
                                                        sceneSPPMSettings: scene.sppmSettings)
                    print("Using GPU BDPT Integrator")
                } else if effectiveIntegratorName == "simplepath" {
                    integrator = SimplePathIntegrator(camera: camera,
                                                      sampler: sampler,
                                                      film: film,
                                                      maxDepth: effectiveMaxDepth,
                                                      sampleLights: scene.simplePathSettings.sampleLights,
                                                      sampleBSDF: scene.simplePathSettings.sampleBSDF)
                    print("Using SimplePath Integrator")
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
                                                     sppmSettings: scene.sppmSettings)
                    print("Using SPPM Integrator")
                } else {
                    integrator = try WavefrontIntegrator(camera: camera,
                                                         sampler: sampler,
                                                         film: film,
                                                         maxDepth: effectiveMaxDepth,
                                                         sensorSettings: scene.filmSensorSettings)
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
}
