import XCTest
@testable import mac_pbrt

final class UserInputRecoveryTests: XCTestCase {
    func testLexerTreatsMalformedNumericTokenAsTextInsteadOfTerminating() {
        let lexer = PBRTLexer(string: ".")

        XCTAssertEqual(lexer.nextToken(), .unquotedString("."))
    }

    func testPMJ02BNSamplerClampsUserSampleCountInsteadOfTerminating() {
        let builder = SceneBuilder(state: ParserState())

        builder.makeSampler(name: "pmj02bn", params: ["pixelsamples": 70_000])

        XCTAssertTrue(builder.sampler is PMJ02BNSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, pbrtPMJ02BNMaxSamples)
    }

    func testUnsupportedSamplerRandomizationFallsBackInsteadOfTerminating() {
        let builder = SceneBuilder(state: ParserState())

        builder.makeSampler(name: "halton", params: ["randomization": "fastowen", "pixelsamples": 4])

        XCTAssertTrue(builder.sampler is HaltonSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, 4)
    }

    func testInvalidImageInfiniteLightFileUsesFallbackInsteadOfTerminating() {
        let light = ImageInfiniteLight(
            lightToWorld: Transform(),
            L: Spectrumf(constant: 1),
            filename: FileManager.default.temporaryDirectory
                .appendingPathComponent("rayloom-definitely-missing-environment.exr")
                .path
        )

        XCTAssertEqual(light.resolution.x, 1)
        XCTAssertEqual(light.resolution.y, 1)
        XCTAssertEqual(light.imagePixels.count, 1)
        XCTAssertEqual(light.imagePixels[0].x, 1.0, accuracy: 1e-6)
    }

    func testUnknownFunctionIntegratorNameFallsBackInsteadOfTerminating() {
        let film = Film(resolution: (x: 2, y: 2),
                        diagonal: 1.0,
                        filename: FileManager.default.temporaryDirectory
                            .appendingPathComponent("rayloom-function-test.png")
                            .path)
        let sampler = IndependentSampler(samplesPerPixel: 1)
        let integrator = FunctionIntegrator(
            sampler: sampler,
            film: film,
            settings: FunctionIntegratorSettings(
                functionName: "bogus-user-input",
                filename: FileManager.default.temporaryDirectory
                    .appendingPathComponent("rayloom-function-test-mse.txt")
                    .path
            )
        )
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: []), lights: [])

        integrator.render(scene: scene)

        XCTAssertNotNil(film.makeImage(exposure: 1.0))
    }
}
