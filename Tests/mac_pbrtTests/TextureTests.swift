import XCTest
@testable import mac_pbrt

final class TextureTests: XCTestCase {
    private func makeSurfaceInteraction(u: Float, v: Float, p: Point3f = Point3f(0, 0, 0)) -> SurfaceInteraction {
        SurfaceInteraction(
            p: p,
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

    func testSceneBuilderRegistersFloat3DCheckerboardTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "checker3dFloat",
            type: "float",
            texClass: "checkerboard",
            params: [
                "dimension": 3,
                "tex1": Float(1),
                "tex2": Float(0)
            ]
        )

        guard let texture = builder.namedFloatTextures["checker3dFloat"] else {
            XCTFail("Expected named float texture to be registered")
            return
        }

        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(0.25, 0.25, 0.25))), 1, accuracy: 1e-6)
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(1.25, 0.25, 0.25))), 0, accuracy: 1e-6)
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(1.25, 1.25, 0.25))), 1, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersSpectrum3DCheckerboardTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "checker3dSpectrum",
            type: "spectrum",
            texClass: "checkerboard",
            params: [
                "dimension": 3,
                "tex1": Spectrumf(values: [1, 0, 0, 1]),
                "tex2": Spectrumf(values: [0, 1, 0, 1])
            ]
        )

        guard let texture = builder.namedSpectrumTextures["checker3dSpectrum"] else {
            XCTFail("Expected named spectrum texture to be registered")
            return
        }

        let first = texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(0.25, 0.25, 0.25)))
        let second = texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(0.25, 0.25, 1.25)))
        XCTAssertEqual(first.values[0], 1, accuracy: 1e-6)
        XCTAssertEqual(first.values[1], 0, accuracy: 1e-6)
        XCTAssertEqual(second.values[0], 0, accuracy: 1e-6)
        XCTAssertEqual(second.values[1], 1, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersFloatDirectionMixTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "directionMixFloat",
            type: "float",
            texClass: "directionmix",
            params: [
                "tex1": Float(0),
                "tex2": Float(10),
                "dir": Vector3f(0, 0, 1)
            ]
        )

        guard let texture = builder.namedFloatTextures["directionMixFloat"] else {
            XCTFail("Expected named float texture to be registered")
            return
        }

        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0)), 10, accuracy: 1e-6)
        let grazing = SurfaceInteraction(
            p: Point3f(0, 0, 0),
            n: Normal3f(0, 1, 0),
            wo: Vector3f(0, 0, 1),
            uv: (0, 0),
            dpdu: Vector3f(1, 0, 0),
            dpdv: Vector3f(0, 1, 0),
            dndu: Normal3f(0, 0, 0),
            dndv: Normal3f(0, 0, 0),
            time: 0
        )
        XCTAssertEqual(texture.evaluate(si: grazing), 0, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersSpectrumDirectionMixTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "directionMixSpectrum",
            type: "spectrum",
            texClass: "directionmix",
            params: [
                "tex1": Spectrumf(values: [0, 0, 1, 1]),
                "tex2": Spectrumf(values: [1, 0, 0, 1]),
                "dir": Vector3f(0, 0, 1)
            ]
        )

        guard let texture = builder.namedSpectrumTextures["directionMixSpectrum"] else {
            XCTFail("Expected named spectrum texture to be registered")
            return
        }

        let value = texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0))
        XCTAssertEqual(value.values[0], 1, accuracy: 1e-6)
        XCTAssertEqual(value.values[1], 0, accuracy: 1e-6)
        XCTAssertEqual(value.values[2], 0, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersFloatDotsTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "dotsFloat",
            type: "float",
            texClass: "dots",
            params: [
                "inside": Float(1),
                "outside": Float(0)
            ]
        )

        guard let texture = builder.namedFloatTextures["dotsFloat"] else {
            XCTFail("Expected named float texture to be registered")
            return
        }

        var sawInside = false
        var sawOutside = false
        for y in 0..<16 {
            for x in 0..<16 {
                let value = texture.evaluate(si: makeSurfaceInteraction(u: Float(x) / 4.0, v: Float(y) / 4.0))
                sawInside = sawInside || value > 0.5
                sawOutside = sawOutside || value < 0.5
            }
        }
        XCTAssertTrue(sawInside)
        XCTAssertTrue(sawOutside)
    }

    func testSceneBuilderRegistersSpectrumDotsTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "dotsSpectrum",
            type: "spectrum",
            texClass: "dots",
            params: [
                "inside": Spectrumf(values: [1, 0, 0, 1]),
                "outside": Spectrumf(values: [0, 0, 1, 1])
            ]
        )

        guard let texture = builder.namedSpectrumTextures["dotsSpectrum"] else {
            XCTFail("Expected named spectrum texture to be registered")
            return
        }

        var sawInside = false
        var sawOutside = false
        for y in 0..<16 {
            for x in 0..<16 {
                let value = texture.evaluate(si: makeSurfaceInteraction(u: Float(x) / 4.0, v: Float(y) / 4.0))
                sawInside = sawInside || value.values[0] > 0.5
                sawOutside = sawOutside || value.values[2] > 0.5
            }
        }
        XCTAssertTrue(sawInside)
        XCTAssertTrue(sawOutside)
    }

    func testSceneBuilderRegistersFloatWindyTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "windyFloat",
            type: "float",
            texClass: "windy",
            params: [:]
        )

        guard let texture = builder.namedFloatTextures["windyFloat"] else {
            XCTFail("Expected named float texture to be registered")
            return
        }

        let p = Point3f(1.3, 2.1, -0.7)
        let value = texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: p))
        let expected = abs(fbm(Point3f(0.1 * p.x, 0.1 * p.y, 0.1 * p.z), omega: 0.5, octaves: 3))
            * fbm(p, omega: 0.5, octaves: 6)
        XCTAssertEqual(value, expected, accuracy: 1e-6)
    }

    func testSceneBuilderRegistersSpectrumMarbleTexture() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "marbleSpectrum",
            type: "spectrum",
            texClass: "marble",
            params: [
                "octaves": 4,
                "roughness": Float(0.45),
                "scale": Float(1.25),
                "variation": Float(0.3)
            ]
        )

        guard let texture = builder.namedSpectrumTextures["marbleSpectrum"] else {
            XCTFail("Expected named spectrum texture to be registered")
            return
        }

        let first = texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(0.2, 0.4, 0.6)))
        let second = texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(0.2, 1.4, 0.6)))
        XCTAssertFalse(first.isBlack())
        XCTAssertFalse(second.isBlack())
        XCTAssertGreaterThan(abs(first.values[0] - second.values[0]), 1e-5)
    }

    func testSceneBuilderRegistersSobolSampler() {
        let builder = SceneBuilder(state: ParserState())
        builder.makeSampler(name: "sobol", params: ["pixelsamples": 8])

        XCTAssertTrue(builder.sampler is SobolSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, 8)
    }

    func testSobolSamplerAdvancesSamplesAndDimensions() {
        let sampler = SobolSampler(samplesPerPixel: 4, fullResolution: (16, 16))
        sampler.startPixel(p: (2, 3))
        sampler.startNextSample(sampleIndex: 0)
        let first = sampler.get2D()
        let lensFirst = sampler.get1D()

        sampler.startNextSample(sampleIndex: 1)
        let second = sampler.get2D()
        let lensSecond = sampler.get1D()

        XCTAssertGreaterThanOrEqual(first.x, 0)
        XCTAssertLessThan(first.x, 1)
        XCTAssertGreaterThanOrEqual(first.y, 0)
        XCTAssertLessThan(first.y, 1)
        XCTAssertNotEqual(first.x, second.x)
        XCTAssertNotEqual(first.y, second.y)
        XCTAssertNotEqual(lensFirst, lensSecond)
    }

    func testSceneBuilderRegistersPaddedSobolSampler() {
        let builder = SceneBuilder(state: ParserState())
        builder.makeSampler(
            name: "paddedsobol",
            params: [
                "pixelsamples": 8,
                "randomization": "permutedigits",
                "seed": 17
            ]
        )

        XCTAssertTrue(builder.sampler is PaddedSobolSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, 8)
    }

    func testSceneBuilderRegistersZSobolSampler() {
        let builder = SceneBuilder(state: ParserState())
        builder.makeSampler(
            name: "zsobol",
            params: [
                "pixelsamples": 8,
                "randomization": "fastowen",
                "seed": 23
            ]
        )

        XCTAssertTrue(builder.sampler is ZSobolSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, 8)
    }

    func testSceneBuilderRegistersPMJ02BNSampler() {
        let builder = SceneBuilder(state: ParserState())
        builder.makeSampler(
            name: "pmj02bn",
            params: [
                "pixelsamples": 16,
                "seed": 42
            ]
        )

        XCTAssertTrue(builder.sampler is PMJ02BNSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, 16)
    }

    func testSobolFamilySamplersAdvanceAcrossSamples() {
        let samplers: [Sampler] = [
            PaddedSobolSampler(samplesPerPixel: 4, randomization: .fastOwen, seed: 1),
            ZSobolSampler(samplesPerPixel: 4, fullResolution: (16, 16), randomization: .fastOwen, seed: 1)
        ]

        for sampler in samplers {
            sampler.startPixel(p: (2, 3))
            sampler.startNextSample(sampleIndex: 0)
            let first = sampler.get2D()
            sampler.startNextSample(sampleIndex: 1)
            let second = sampler.get2D()
            XCTAssertGreaterThanOrEqual(first.x, 0)
            XCTAssertLessThan(first.x, 1)
            XCTAssertGreaterThanOrEqual(first.y, 0)
            XCTAssertLessThan(first.y, 1)
            XCTAssertNotEqual(first.x, second.x)
            XCTAssertNotEqual(first.y, second.y)
        }
    }

    func testPMJ02BNSamplerAdvancesAcrossSamples() {
        let sampler = PMJ02BNSampler(samplesPerPixel: 4, seed: 7)
        sampler.startPixel(p: (2, 3))
        sampler.startNextSample(sampleIndex: 0)
        let first = sampler.get2D()
        let lensFirst = sampler.get1D()

        sampler.startNextSample(sampleIndex: 1)
        let second = sampler.get2D()
        let lensSecond = sampler.get1D()

        XCTAssertGreaterThanOrEqual(first.x, 0)
        XCTAssertLessThan(first.x, 1)
        XCTAssertGreaterThanOrEqual(first.y, 0)
        XCTAssertLessThan(first.y, 1)
        XCTAssertNotEqual(first.x, second.x)
        XCTAssertNotEqual(first.y, second.y)
        XCTAssertNotEqual(lensFirst, lensSecond)
    }

    func testSphericalCameraDefaultsToEqualAreaMapping() {
        let scene = """
        Camera "spherical"
        Film "rgb" "integer xresolution" [64] "integer yresolution" [32]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(), let camera = parsed.camera as? SphericalCamera else {
            XCTFail("Expected spherical camera")
            return
        }

        XCTAssertEqual(camera.mapping, .equalarea)
        let centerRay = camera.generateRay(sample: CameraSample(pFilm: Point3f(32, 16, 0))).ray
        XCTAssertEqual(centerRay.d.y, 1, accuracy: 1e-5)
    }

    func testSphericalCameraParsesEquirectangularMapping() {
        let scene = """
        Camera "spherical" "string mapping" ["equirectangular"]
        Film "rgb" "integer xresolution" [64] "integer yresolution" [32]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(), let camera = parsed.camera as? SphericalCamera else {
            XCTFail("Expected spherical camera")
            return
        }

        XCTAssertEqual(camera.mapping, .equirectangular)
        let topRay = camera.generateRay(sample: CameraSample(pFilm: Point3f(0, 0, 0))).ray
        XCTAssertEqual(topRay.d.y, 1, accuracy: 1e-5)
    }

    func testSimplePathIntegratorSettingsAreParsed() {
        let scene = """
        Integrator "simplepath"
            "integer maxdepth" [7]
            "bool samplelights" [false]
            "bool samplebsdf" [false]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        XCTAssertEqual(parsed.scene.integratorName, "simplepath")
        XCTAssertEqual(parsed.scene.maxDepth, 7)
        XCTAssertFalse(parsed.scene.simplePathSettings.sampleLights)
        XCTAssertFalse(parsed.scene.simplePathSettings.sampleBSDF)
    }

    func testAmbientOcclusionIntegratorSettingsAreParsed() {
        let scene = """
        Integrator "ambientocclusion"
            "bool cossample" [false]
            "float maxdistance" [3.5]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        XCTAssertEqual(parsed.scene.integratorName, "ambientocclusion")
        XCTAssertFalse(parsed.scene.aoSettings.cosSample)
        XCTAssertEqual(parsed.scene.aoSettings.maxDistance, 3.5, accuracy: 1e-5)
    }
}
