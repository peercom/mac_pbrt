import XCTest
import CoreGraphics
import ImageIO
@testable import mac_pbrt

final class RenderFinalizationTests: XCTestCase {
    func testDiagnosticsTextContainsRenderSummaryFields() {
        let film = Film(resolution: (x: 2, y: 1), diagonal: 35, filename: "test.png")
        film.addPixelSample(pixelX: 0,
                            pixelY: 0,
                            L: Spectrumf(values: [0.25, 0.5, 0.75, 1.0]))

        let text = RenderFinalization.diagnosticsText(film: film,
                                                      resolution: (x: 2, y: 1),
                                                      samplesPerPixel: 4,
                                                      integratorName: "path",
                                                      exposure: 1.25,
                                                      useACES: true)

        XCTAssertTrue(text.contains("resolution=2x1"))
        XCTAssertTrue(text.contains("samples=4"))
        XCTAssertTrue(text.contains("integrator=path"))
        XCTAssertTrue(text.contains("exposure=1.25"))
        XCTAssertTrue(text.contains("useACES=true"))
        XCTAssertTrue(text.contains("nonZeroPixels=1"))
        XCTAssertTrue(text.contains("weightedPixels=1"))
    }

    func testEXRKeepsFilmColorSpaceValuesAndRecordsChromaticities() throws {
        func floats(_ data: Data, at offset: Int, count: Int) -> [Float] {
            (0..<count).map { i in
                var bits: UInt32 = 0
                for b in 0..<4 { bits |= UInt32(data[offset + i * 4 + b]) << (8 * UInt32(b)) }
                return Float(bitPattern: bits)
            }
        }
        func chromaticities(in data: Data) -> [Float]? {
            let marker = Data("chromaticities".utf8) + Data([0]) + Data("chromaticities".utf8) + Data([0, 32, 0, 0, 0])
            guard let range = data.range(of: marker) else { return nil }
            return floats(data, at: range.upperBound, count: 8)
        }
        func firstPixel(_ url: URL) throws -> SIMD3<Float> {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, 8)
            XCTAssertEqual(image.height, 40)
            var pixel = [Float](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 16,
                                                  space: try XCTUnwrap(image.colorSpace),
                                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return SIMD3(pixel[0], pixel[1], pixel[2])
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("exr-chromaticities-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let value = Spectrumf(values: [0.5, 0.25, 0.125, 1])
        var written: [String: SIMD3<Float>] = [:]
        for (name, expected) in [("srgb", nil as [Float]?),
                                 ("dci-p3", [0.68, 0.32, 0.265, 0.690, 0.15, 0.06, 0.3127, 0.3290]),
                                 ("rec2020", [0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290]),
                                 ("aces2065-1", [0.7347, 0.2653, 0.0, 1.0, 0.0001, -0.077, 0.32168, 0.33767])] {
            // 40 rows make more than one chunk of the default compression's 16 lines.
            let film = Film(resolution: (8, 40), diagonal: 35, filename: "", outputColorSpaceName: name)
            for y in 0..<40 { for x in 0..<8 { film.setPixel(x: x, y: y, L: value) } }
            let url = directory.appendingPathComponent("\(name).exr")
            XCTAssertTrue(film.writeEXR(to: url), name)
            let data = try Data(contentsOf: url)
            if let expected {
                let found = try XCTUnwrap(chromaticities(in: data), name)
                for i in 0..<8 { XCTAssertEqual(found[i], expected[i], accuracy: 1e-6, "\(name) \(i)") }
            } else {
                XCTAssertNil(chromaticities(in: data))
            }
            // The file still decodes, and its numbers are the film's own.
            let pixel = try firstPixel(url)
            written[name] = pixel
            XCTAssertEqual(pixel.x, 0.5, accuracy: 2e-3, name)
            XCTAssertEqual(pixel.y, 0.25, accuracy: 2e-3, name)
            XCTAssertEqual(pixel.z, 0.125, accuracy: 2e-3, name)
        }

        // A file the patcher does not understand is left alone.
        XCTAssertNil(Film.insertingEXRChromaticities([0, 0, 0, 0, 0, 0, 0, 0], into: Data(repeating: 7, count: 64)))
        XCTAssertNil(Film.insertingEXRChromaticities([0, 0], into: try Data(contentsOf: directory.appendingPathComponent("srgb.exr"))))
        // An existing attribute is replaced in place.
        let p3 = try Data(contentsOf: directory.appendingPathComponent("dci-p3.exr"))
        let replaced = try XCTUnwrap(Film.insertingEXRChromaticities([1, 2, 3, 4, 5, 6, 7, 8], into: p3))
        XCTAssertEqual(replaced.count, p3.count)
        XCTAssertEqual(chromaticities(in: replaced), [1, 2, 3, 4, 5, 6, 7, 8])
    }
}
