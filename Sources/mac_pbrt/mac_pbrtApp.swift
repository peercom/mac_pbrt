import SwiftUI
import Foundation

struct mac_pbrtApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Load Scene...") {
                    NotificationCenter.default.post(name: .init("LoadSceneNotification"), object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                
                Button("Save Image...") {
                    NotificationCenter.default.post(name: .init("SaveImageNotification"), object: nil)
                }
                .keyboardShortcut("s", modifiers: .command)
                
                Button("Scene Graph Explorer...") {
                    NotificationCenter.default.post(name: .showSceneGraphNotification, object: nil)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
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
        var filePath: String? = nil
        
        if let fileIdx = args.firstIndex(of: "--file"), fileIdx + 1 < args.count {
            filePath = args[fileIdx + 1]
        } else if let pbrtArg = args.first(where: { $0.hasSuffix(".pbrt") }) {
            filePath = pbrtArg
        }
        
        if let path = filePath {
            let fileURL = URL(fileURLWithPath: path)
            let isGPU = args.contains("--gpu")
            let outPath = args.firstIndex(of: "--out").map { args[$0 + 1] } ?? "/tmp/output.png"
            
            let samplesOpt = args.firstIndex(of: "--samples").flatMap { Int(args[$0 + 1]) }
            
            print("Starting Headless CLI Render for: \(path)")
            print("GPU Engine: \(isGPU)")
            print("Output Path: \(outPath)")
            
            // Render headlessly
            await runHeadless(sceneURL: fileURL, isGPU: isGPU, outPath: outPath, samplesOverride: samplesOpt)
            exit(0)
        } else {
            // No CLI Arguments, run standard SwiftUI app
            mac_pbrtApp.main()
        }
    }
    
    static func runHeadless(sceneURL: URL, isGPU: Bool, outPath: String, samplesOverride: Int?) async {
        do {
            let lexer = try PBRTLexer(contentsOf: sceneURL)
            let parser = PBRTParser(lexer: lexer)
            guard let parsed = parser.parse() else {
                print("Failed to parse scene!")
                return
            }
            
            let scene = parsed.scene
            let camera = parsed.camera
            
            var res = (x: 400, y: 300)
            if let perspCamera = camera as? PerspectiveCamera {
                res = perspCamera.fullResolution
            }
            
            // Hardcoding 16 samples for UI test CLI default match
            let fallbackSamples = UserDefaults.standard.integer(forKey: "pixelSamples") > 0 ? UserDefaults.standard.integer(forKey: "pixelSamples") : 16
            let samplesPerPixel = samplesOverride ?? fallbackSamples
            
            let film = Film(resolution: res,
                            diagonal: 1.0,
                            filename: "output.png",
                            filter: scene.pixelFilter,
                            outputColorSpaceName: scene.filmSensorSettings.outputColorSpaceName)
            let sampler = samplesOverride != nil ? IndependentSampler(samplesPerPixel: samplesOverride!) : (scene.sampler ?? IndependentSampler(samplesPerPixel: samplesPerPixel))
            
            let integrator: Integrator
            if isGPU {
                do {
                    integrator = try WavefrontIntegrator(camera: camera,
                                                         sampler: sampler,
                                                         film: film,
                                                         maxDepth: scene.maxDepth,
                                                         sensorSettings: scene.filmSensorSettings)
                } catch {
                    print("A compatible GPU is required.")
                    print("GPU setup failed: \(error.localizedDescription)")
                    return
                }
            } else {
                integrator = SamplerIntegrator(camera: camera, sampler: sampler, film: film, maxDepth: scene.maxDepth)
            }
            
            print("Building Acceleration Structures & Tracing Rays...")
            integrator.render(scene: scene) { p in
                print("Render Progress: \(String(format: "%.1f", p * 100))%")
            }
            
            let ext = URL(fileURLWithPath: outPath).pathExtension.lowercased()
            if ext == "exr" {
                if let hdrCGImage = film.makeHDRImage() {
                    if let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, "com.ilm.openexr-image" as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, hdrCGImage, nil)
                        if CGImageDestinationFinalize(dest) {
                            print("Finished Render. Output saved to \(outPath)")
                        }
                    }
                }
            } else {
                if let cgImage = film.makeImage(exposure: 1.0, applyOutputScale: false) {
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
}
