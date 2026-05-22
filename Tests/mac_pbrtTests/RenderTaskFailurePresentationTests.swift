import XCTest
@testable import mac_pbrt

final class RenderTaskFailurePresentationTests: XCTestCase {
    func testKnownRenderFailurePresentations() {
        XCTAssertEqual(RenderTaskFailurePresentation.cancelled.status, "Cancelled")
        XCTAssertFalse(RenderTaskFailurePresentation.cancelled.marksGPUIncompatible)

        XCTAssertEqual(RenderTaskFailurePresentation.noGeometry.status,
                       "Render aborted: parsed scene contains no geometry.")
        XCTAssertFalse(RenderTaskFailurePresentation.noGeometry.marksGPUIncompatible)

        let renderFailure = RenderTaskFailurePresentation.renderFailure("Render failed: missing buffer")
        XCTAssertEqual(renderFailure.status, "Render failed: missing buffer")
        XCTAssertFalse(renderFailure.marksGPUIncompatible)
    }

    func testParseAndGPUSetupPresentationsUseProvidedMessages() {
        let parseError = NSError(domain: "RayLoom.test",
                                 code: 12,
                                 userInfo: [NSLocalizedDescriptionKey: "bad scene"])
        let parseFailure = RenderTaskFailurePresentation.parseFailure(parseError)
        XCTAssertEqual(parseFailure.status, "Scene parse failed: bad scene")
        XCTAssertFalse(parseFailure.marksGPUIncompatible)

        let gpuFailure = RenderTaskFailurePresentation.gpuSetupFailure(parseError) { error in
            "GPU setup failed: \(error.localizedDescription)"
        }
        XCTAssertEqual(gpuFailure.status, "GPU setup failed: bad scene")
        XCTAssertTrue(gpuFailure.marksGPUIncompatible)
    }
}
