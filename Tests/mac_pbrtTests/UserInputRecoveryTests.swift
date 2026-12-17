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

    private func parseWorld(_ text: String) -> SceneBuilder {
        let parser = PBRTParser(lexer: PBRTLexer(string: text))
        parser.parseWorld()
        return parser.builder
    }

    /// pbrt-v4 splits a parameter declaration at any run of white space.
    func testParameterDeclarationAllowsTabsAndRepeatedSpaces() {
        let builder = parseWorld("Shape \"sphere\" \"float   radius\" [2.5]\nShape \"sphere\" \"float\tradius\" [0.5]\n")
        let radii = builder.primitives.compactMap { (($0 as? GeometricPrimitive)?.shape as? Sphere)?.radius }
        XCTAssertEqual(radii, [2.5, 0.5])
    }

    /// pbrt-v4: a `trianglemesh` of exactly three points needs no `indices`.
    func testThreePointTriangleMeshNeedsNoIndices() {
        let builder = parseWorld("Shape \"trianglemesh\" \"point3 P\" [0 0 0  1 0 0  0 1 0]\n")
        let meshes = builder.primitives.compactMap { ($0 as? MeshPrimitive)?.mesh }
        XCTAssertEqual(meshes.map(\.nTriangles), [1])
    }

    /// pbrt-v4 SpectrumConstantTexture: `value` defaults to 1 and may be a named spectrum.
    func testConstantSpectrumTextureDefaultsToOne() {
        let builder = parseWorld("""
            Texture "one" "spectrum" "constant"
            Material "diffuse" "texture reflectance" "one"
            Shape "sphere"
            """)
        let material = (builder.primitives.first as? GeometricPrimitive)?.material as? MatteMaterial
        let si = SurfaceInteraction(p: Point3f(0, 0, 0), n: Normal3f(0, 1, 0), wo: Vector3f(0, 1, 0), uv: (0.5, 0.5),
                                    dpdu: Vector3f(0, 0, 1), dpdv: Vector3f(1, 0, 0),
                                    dndu: Normal3f(0, 0, 0), dndv: Normal3f(0, 0, 0), time: 0)
        let value = material?.kd.evaluate(si: si)
        XCTAssertEqual(value?.values[0] ?? 0, 1, accuracy: 1e-6)
        XCTAssertEqual(value?.values[2] ?? 0, 1, accuracy: 1e-6)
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
