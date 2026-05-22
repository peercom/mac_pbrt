import XCTest
@testable import mac_pbrt

@MainActor
final class RenderSessionControllerTests: XCTestCase {
    func testRenderSessionLifecycleOwnsProgressWarningsAndCancellation() {
        let controller = RenderSessionController()

        let token = controller.begin()
        XCTAssertTrue(controller.isRendering)
        XCTAssertEqual(controller.progress, 0)
        XCTAssertTrue(controller.warnings.isEmpty)
        XCTAssertNotNil(controller.startTime)
        XCTAssertFalse(token.isCancelled())

        controller.updateProgress(1.5)
        XCTAssertEqual(controller.progress, 1)

        controller.resetProgress()
        XCTAssertEqual(controller.progress, 1, "Non-render resets must not overwrite an active render.")

        controller.requestCancellation()
        XCTAssertTrue(token.isCancelled())

        let warning = RenderCompletionReport.Warning(kind: .texture, message: "missing texture")
        controller.finish(warnings: [warning], progress: 0.5)
        XCTAssertFalse(controller.isRendering)
        XCTAssertEqual(controller.progress, 0.5)
        XCTAssertEqual(controller.warnings, [warning])

        controller.resetProgress()
        XCTAssertEqual(controller.progress, 0)
        XCTAssertTrue(controller.warnings.isEmpty)
        XCTAssertNil(controller.startTime)
    }
}
