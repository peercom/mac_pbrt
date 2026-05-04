import XCTest
@testable import mac_pbrt

final class TextureTests: XCTestCase {
    private func makeSurfaceInteraction(u: Float, v: Float) -> SurfaceInteraction {
        SurfaceInteraction(
            p: Point3f(0, 0, 0),
            n: Normal3f(0, 0, 1),
            wo: Vector3f(0, 0, 1),
            uv: (u, v),
            dpdu: Vector3f(1, 0, 0),
            dpdv: Vector3f(0, 1, 0),
            dndu: Normal3f(0, 0, 0),
            dndv: Normal3f(0, 0, 0),
            time: 0
        )
    }

    func testFloatBilerpTextureEvaluatesCornersAndCenter() {
        let texture = BilerpTexture<Float>(
            mapping: UVMapping2D(),
            v00: 0,
            v01: 10,
            v10: 20,
            v11: 30
        ) { v00, v01, v10, v11, s, t in
            (1 - s) * (1 - t) * v00
                + s * (1 - t) * v10
                + (1 - s) * t * v01
                + s * t * v11
        }

        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0)), 0, accuracy: 1e-6)
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 1, v: 0)), 20, accuracy: 1e-6)
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 1)), 10, accuracy: 1e-6)
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 1, v: 1)), 30, accuracy: 1e-6)
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0.5, v: 0.5)), 15, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersFloatBilerpTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "bilerpFloat",
            type: "float",
            texClass: "bilerp",
            params: [
                "v00": Float(0),
                "v01": Float(1),
                "v10": Float(2),
                "v11": Float(3)
            ]
        )

        guard let texture = builder.namedFloatTextures["bilerpFloat"] else {
            XCTFail("Expected named float texture to be registered")
            return
        }

        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0.25, v: 0.75)), 1.25, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersSpectrumBilerpTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "bilerpSpectrum",
            type: "spectrum",
            texClass: "bilerp",
            params: [
                "v00": Spectrumf(values: [0, 0, 0, 1]),
                "v01": Spectrumf(values: [0, 1, 0, 1]),
                "v10": Spectrumf(values: [1, 0, 0, 1]),
                "v11": Spectrumf(values: [1, 1, 0, 1])
            ]
        )

        guard let texture = builder.namedSpectrumTextures["bilerpSpectrum"] else {
            XCTFail("Expected named spectrum texture to be registered")
            return
        }

        let value = texture.evaluate(si: makeSurfaceInteraction(u: 0.5, v: 0.5))
        XCTAssertEqual(value.values[0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(value.values[1], 0.5, accuracy: 1e-6)
        XCTAssertEqual(value.values[2], 0.0, accuracy: 1e-6)
    }
}
