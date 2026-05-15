import XCTest
import Foundation
@testable import mac_pbrt

final class RenderTests: XCTestCase {
    func testCheckedInRenderFixtureProducesNonBlackImage() throws {
        let url = fixtureURL("direct_red_sphere.pbrt")
        let lexer = try PBRTLexer(contentsOf: url)
        let parser = PBRTParser(lexer: lexer)

        guard let parsed = parser.parse() else {
            XCTFail("Failed to parse scene")
            return
        }
        if let agg = parsed.scene.aggregate as? BVHAccel {
            XCTAssertGreaterThan(agg.primitives.count, 0)
        } else if let agg = parsed.scene.aggregate as? SimpleAggregate {
            XCTAssertGreaterThan(agg.primitives.count, 0)
        }
        let res = RenderConfigurationResolver.cameraFullResolution(parsed.camera, fallback: (16, 16))
        let film = RenderConfigurationResolver.makeFilm(scene: parsed.scene,
                                                        camera: parsed.camera,
                                                        resolution: res)
        let sampler = IndependentSampler(samplesPerPixel: 4)
        let integrator = SimplePathIntegrator(camera: parsed.camera,
                                              sampler: sampler,
                                              film: film,
                                              maxDepth: parsed.scene.maxDepth,
                                              sampleLights: parsed.scene.simplePathSettings.sampleLights,
                                              sampleBSDF: parsed.scene.simplePathSettings.sampleBSDF)

        integrator.render(scene: parsed.scene) { p in }

        let summary = film.radianceSummary()
        XCTAssertGreaterThan(summary.nonZeroPixels, 0, "Checked-in render fixture produced a completely black image.")
        XCTAssertGreaterThan(summary.avg.x + summary.avg.y + summary.avg.z, 0)
    }

    private func fixtureURL(_ filename: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/render")
            .appendingPathComponent(filename)
    }
}
