import XCTest
import Foundation
import AppKit
@testable import mac_pbrt

final class RenderTests: XCTestCase {
    func testHeadlessRender() throws {
        let sceneURL = URL(fileURLWithPath: "/Users/holgervonameln/Downloads/pbrt-scenes/cornell-box.pbrt")
        let lexer = try PBRTLexer(contentsOf: sceneURL)
        let parser = PBRTParser(lexer: lexer)
        
        guard let parsed = parser.parse() else {
            XCTFail("Failed to parse scene")
            return
        }
        
        let res = (x: 100, y: 75)
        let film = Film(resolution: res, diagonal: 1.0, filename: "out.png")
        let sampler = IndependentSampler(samplesPerPixel: 16)
        
        let integrator = SamplerIntegrator(camera: parsed.camera, sampler: sampler, film: film)
        
        let start = Date()
        
        // Render specifically 1 pixel to check hits
        var hitCount = 0
        integrator.render(scene: parsed.scene) { p in
            hitCount += 1
        }
        let end = Date()
        print("Render finished in \(end.timeIntervalSince(start)) seconds.")
        
        var nonBlackPixels = 0
        
        if let cgImage = film.makeImage(exposure: 1.0) {
            let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
            if let ptr = bitmapRep.bitmapData {
                let bytesPerPixel = bitmapRep.bitsPerPixel / 8
                let totalPixels = bitmapRep.pixelsWide * bitmapRep.pixelsHigh
                for i in 0..<totalPixels {
                    let r = ptr[i * bytesPerPixel]
                    let g = ptr[i * bytesPerPixel + 1]
                    let b = ptr[i * bytesPerPixel + 2]
                    if r > 0 || g > 0 || b > 0 {
                        nonBlackPixels += 1
                        if nonBlackPixels <= 20 {
                            let y = i / bitmapRep.pixelsWide
                            let x = i % bitmapRep.pixelsWide
                            print("Lit pixel at (\(x), \(y)) - rgb(\(r),\(g),\(b))")
                        }
                    }
                }
                print("Non-black pixels rendered: \(nonBlackPixels) out of \(totalPixels)")
            }
            
            if let pngData = bitmapRep.representation(using: .png, properties: [:]) {
                try pngData.write(to: URL(fileURLWithPath: "/tmp/output.png"))
                print("Wrote to /tmp/output.png")
            }
        }
        
        XCTAssertTrue(end.timeIntervalSince(start) < 5.0, "Render should be very fast with BVH")
        XCTAssertTrue(nonBlackPixels > 0, "Scene produced a completely black image!")
        print("Done")
    }
    
    func testHeadlessRenderGPU() throws {
        let url = URL(fileURLWithPath: "/Users/holgervonameln/Desktop/quadrics.pbrt")
        let lexer = try PBRTLexer(contentsOf: url)
        let parser = PBRTParser(lexer: lexer)
        
        guard let parsed = parser.parse() else {
            XCTFail("Failed to parse scene")
            return
        }
        print("Test Parsed Quadrics scene!")
        if let agg = parsed.scene.aggregate as? BVHAccel {
            print("Test Scene BVH has \(agg.primitives.count) primitives")
        } else if let agg = parsed.scene.aggregate as? SimpleAggregate {
            print("Test Scene SimpleAgg has \(agg.primitives.count) primitives")
        }
        
        // Use parsed resolution if available
        var res = (x: 400, y: 300)
        if let perspCamera = parsed.camera as? PerspectiveCamera {
            res = perspCamera.fullResolution
        }
        let film = Film(resolution: res, diagonal: 1.0, filename: "out_gpu.png")
        let sampler = IndependentSampler(samplesPerPixel: 25)
        
        let integrator = WavefrontIntegrator(camera: parsed.camera, sampler: sampler, film: film)
        
        let start = Date()
        integrator.render(scene: parsed.scene) { p in }
        let end = Date()
        print("GPU Render finished in \(end.timeIntervalSince(start)) seconds.")
        
        var nonBlackPixels = 0
        if let cgImage = film.makeImage(exposure: 1.0) {
            let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
            if let ptr = bitmapRep.bitmapData {
                let bytesPerPixel = bitmapRep.bitsPerPixel / 8
                let totalPixels = bitmapRep.pixelsWide * bitmapRep.pixelsHigh
                for i in 0..<totalPixels {
                    let r = ptr[i * bytesPerPixel]
                    let g = ptr[i * bytesPerPixel + 1]
                    let b = ptr[i * bytesPerPixel + 2]
                    if r > 0 || g > 0 || b > 0 {
                        nonBlackPixels += 1
                        if nonBlackPixels <= 20 {
                            let y = i / bitmapRep.pixelsWide
                            let x = i % bitmapRep.pixelsWide
                            print("GPU Lit pixel at (\(x), \(y)) - rgb(\(r),\(g),\(b))")
                        }
                    }
                }
                print("GPU Non-black pixels rendered: \(nonBlackPixels) out of \(totalPixels)")
            }
            if let pngData = bitmapRep.representation(using: .png, properties: [:]) {
                try? pngData.write(to: URL(fileURLWithPath: "/tmp/out_gpu.png"))
                print("Wrote to /tmp/out_gpu.png")
            }
        }
        
        XCTAssertTrue(nonBlackPixels > 0, "GPU Scene produced a completely black image!")
    }
}
