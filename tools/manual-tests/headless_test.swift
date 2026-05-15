import Foundation
import CoreGraphics
@testable import mac_pbrt

func main() {
    let scenePath = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_SCENE"]
        ?? "Tests/Fixtures/render/direct_red_sphere.pbrt"
    let url = URL(fileURLWithPath: scenePath,
                  relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath,
                                  isDirectory: true)).standardizedFileURL
    let parser = PBRTParser()
    do {
        let (scene, camera, film, sampler) = try parser.parse(url: url)
        
        // Force small resolution and few samples for test
        let testFilm = Film(resolution: (x: 200, y: 200), diagonal: 1.0, filename: "output.png")
        let testSampler = RandomSampler(samplesPerPixel: 20)
        
        let integrator = WavefrontIntegrator(camera: camera, sampler: testSampler, film: testFilm)
        
        print("Starting headless render...")
        integrator.render(scene: scene) { p in
            // Progress
        }
        print("Render finished.")
        
    } catch {
        print("Parse error: \(error)")
    }
}
main()
