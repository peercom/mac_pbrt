import XCTest
import Metal
@testable import mac_pbrt

final class RenderSetupFailureTests: XCTestCase {
    func testGPUExecutionFailureUsesCommandError() {
        let fault = NSError(domain: "MetalTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "GPU fault"])
        XCTAssertNil(MetalContext.executionFailure(status: .completed, error: nil))
        XCTAssertEqual(MetalContext.executionFailure(status: .error, error: fault), .gpuExecution("GPU fault"))
    }

    func testRenderSetupFailureDescriptionsAreActionable() {
        let failures: [WavefrontIntegrator.RenderSetupFailure] = [
            .mediumResources,
            .sceneBufferUpload,
            .topLevelAccelerationStructure,
            .bufferAllocation("ray/hit/pixel buffers"),
            .commandBuffer("ray generation"),
            .blitEncoder("initial clear"),
            .computeEncoder("surface shading"),
        ]

        for failure in failures {
            let description = failure.errorDescription ?? ""
            XCTAssertFalse(description.isEmpty)
            XCTAssertTrue(description.contains("Failed"), "Expected actionable failure text for \(failure)")
        }
    }

    func testMissingSceneResourcesDescriptionNamesEveryMissingResource() {
        let failure = WavefrontIntegrator.RenderSetupFailure.missingSceneResources([
            "ias",
            "vertexBuffer",
            "materialBuffer",
        ])
        let description = failure.errorDescription ?? ""

        XCTAssertTrue(description.contains("ias"))
        XCTAssertTrue(description.contains("vertexBuffer"))
        XCTAssertTrue(description.contains("materialBuffer"))
    }

    func testSPPMRenderFailureDescriptionsAreActionable() {
        let failures: [SPPMIntegrator.RenderFailure] = [
            .wavefrontSetup(.mediumResources),
            .missingWavefrontResources(["ias", "lightBuffer"]),
            .bufferAllocation("visible point buffer"),
            .textureAllocation("dummy density texture"),
            .commandBuffer("SPPM iteration"),
            .blitEncoder("iteration clear"),
            .computeEncoder("photon tracing"),
        ]

        for failure in failures {
            let description = failure.errorDescription ?? ""
            XCTAssertFalse(description.isEmpty)
            XCTAssertTrue(
                description.contains("Failed") || description.contains("Missing"),
                "Expected actionable failure text for \(failure)"
            )
        }
    }

    func testTextureUploadIssueDescriptionsAreActionable() {
        let issues: [WavefrontIntegrator.TextureUploadIssue] = [
            .materialTextureTableFull(kind: "color", filename: "albedo.png"),
            .imageTextureLoad(filename: "normal.png", reason: "file missing"),
            .textureAllocation("RGBA8 texture albedo.png"),
            .textureOptimizationSkipped("scaled texture allocation"),
            .mipmapGenerationSkipped("roughness.png"),
        ]

        for issue in issues {
            let description = issue.errorDescription ?? ""
            XCTAssertFalse(description.isEmpty)
            XCTAssertTrue(
                description.contains("Failed")
                    || description.contains("Skipped")
                    || description.contains("full"),
                "Expected actionable texture issue text for \(issue)"
            )
        }
    }
}
