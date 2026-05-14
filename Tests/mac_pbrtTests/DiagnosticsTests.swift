import XCTest
@testable import mac_pbrt

final class DiagnosticsTests: XCTestCase {
    func testDiagnosticsDefaultToOff() {
        let options = RendererDiagnosticsOptions.fromEnvironment([:])
        let logger = DiagnosticsLogger(options: options)

        XCTAssertFalse(logger.allows(.summary))
        XCTAssertFalse(logger.gpuReadbacksEnabled)
        XCTAssertFalse(logger.debugArtifactsEnabled)
        XCTAssertFalse(logger.memoryTrackerEnabled)
    }

    func testDiagnosticsFlagsRequireDebugLevel() {
        let summaryOptions = RendererDiagnosticsOptions.fromEnvironment([
            "PBRT_DIAGNOSTICS": "summary",
            "PBRT_GPU_DEBUG_READBACKS": "1",
            "PBRT_WRITE_DEBUG_ARTIFACTS": "1",
            "PBRT_MEMORY_TRACKER": "1",
        ])
        let summaryLogger = DiagnosticsLogger(options: summaryOptions)

        XCTAssertTrue(summaryLogger.allows(.summary))
        XCTAssertFalse(summaryLogger.gpuReadbacksEnabled)
        XCTAssertFalse(summaryLogger.debugArtifactsEnabled)
        XCTAssertFalse(summaryLogger.memoryTrackerEnabled)

        let debugOptions = RendererDiagnosticsOptions.fromEnvironment([
            "PBRT_DIAGNOSTICS": "debug",
            "PBRT_GPU_DEBUG_READBACKS": "true",
            "PBRT_WRITE_DEBUG_ARTIFACTS": "yes",
            "PBRT_MEMORY_TRACKER": "on",
        ])
        let debugLogger = DiagnosticsLogger(options: debugOptions)

        XCTAssertTrue(debugLogger.allows(.debug))
        XCTAssertTrue(debugLogger.gpuReadbacksEnabled)
        XCTAssertTrue(debugLogger.debugArtifactsEnabled)
        XCTAssertTrue(debugLogger.memoryTrackerEnabled)
    }

    func testDebugArtifactURLRequiresDebugArtifactsAndUsesConfiguredDirectory() {
        let disabledLogger = DiagnosticsLogger(options: .fromEnvironment([
            "PBRT_DIAGNOSTICS": "debug",
        ]))
        XCTAssertNil(disabledLogger.debugArtifactURL(named: "artifact.txt"))

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rayloom-diagnostics-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let enabledLogger = DiagnosticsLogger(options: .fromEnvironment([
            "PBRT_DIAGNOSTICS": "debug",
            "PBRT_WRITE_DEBUG_ARTIFACTS": "1",
            "PBRT_DEBUG_ARTIFACT_DIR": directory.path,
        ]))
        let artifactURL = enabledLogger.debugArtifactURL(named: "../sensor.txt")

        XCTAssertEqual(artifactURL?.deletingLastPathComponent(), directory)
        XCTAssertEqual(artifactURL?.lastPathComponent, "sensor.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    }
}
