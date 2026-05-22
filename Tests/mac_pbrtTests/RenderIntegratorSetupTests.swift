import XCTest
@testable import mac_pbrt

final class RenderIntegratorSetupTests: XCTestCase {
    func testIntegratorSetupBuildsCPUIntegratorAndResolvedFilm() throws {
        let scene = PBRTScene(
            aggregate: SimpleAggregate(primitives: []),
            integratorName: "path",
            maxDepth: 7
        )
        let camera = PerspectiveCamera(
            cameraToWorld: Transform(),
            screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
            shutterOpen: 0,
            shutterClose: 1,
            lensRadius: 0,
            focalDistance: 10,
            fov: 45,
            fullResolution: (x: 16, y: 12)
        )

        let prepared = try RenderIntegratorSetup.prepare(
            request: RenderIntegratorSetupRequest(
                scene: scene,
                camera: camera,
                resolution: (x: 16, y: 12),
                samplesPerPixel: 3,
                samplerOverrideName: "independent",
                integratorOverrideName: "simplepath",
                maxDepthOverride: 2,
                denoiserEnabled: true,
                diagnosticsLogger: DiagnosticsLogger(options: .off)
            )
        )

        XCTAssertTrue(prepared.integrator is SimplePathIntegrator)
        XCTAssertEqual(prepared.effectiveIntegratorName, "simplepath")
        XCTAssertEqual(prepared.setup.samplesPerPixel, 3)
        XCTAssertEqual(prepared.setup.effectiveMaxDepth, 2)
        XCTAssertEqual(prepared.film.fullResolution.x, 16)
        XCTAssertEqual(prepared.film.fullResolution.y, 12)
    }
}
