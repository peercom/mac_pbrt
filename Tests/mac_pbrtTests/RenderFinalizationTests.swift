import XCTest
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
}
