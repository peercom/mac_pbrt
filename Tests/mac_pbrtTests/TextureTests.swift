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

    func testMIPMapLookupFiltersBilinearlyWhenFilteringIsEnabled() {
        let mipmap = MIPMap<Float>(
            data: [0, 10, 20, 30],
            width: 2,
            height: 2,
            wrapMode: .clamp,
            disableFiltering: false
        ) { spec in spec.values[0] }

        XCTAssertEqual(mipmap.lookup(s: 0.5, t: 0.5), 15, accuracy: 1e-6)
    }

    func testMIPMapLookupUsesNearestWhenFilteringIsDisabled() {
        let mipmap = MIPMap<Float>(
            data: [0, 10, 20, 30],
            width: 2,
            height: 2,
            wrapMode: .clamp,
            disableFiltering: true
        ) { spec in spec.values[0] }

        XCTAssertEqual(mipmap.lookup(s: 0.5, t: 0.5), 30, accuracy: 1e-6)
    }

    func testSceneBuilderImageMapMappingKeepsReferenceScaleAndOffset() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "offsetImage",
            type: "spectrum",
            texClass: "imagemap",
            params: [
                "filename": "not-loaded.png",
                "uscale": Float(2.5),
                "vscale": Float(0.25),
                "udelta": Float(-0.75),
                "vdelta": Float(0.125)
            ]
        )

        guard let texture = builder.namedSpectrumTextures["offsetImage"] as? ImageTexture<Spectrumf>,
              let mapping = texture.mapping as? UVMapping2D else {
            XCTFail("Expected image texture with UV mapping")
            return
        }

        XCTAssertEqual(mapping.su, 2.5, accuracy: 1e-6)
        XCTAssertEqual(mapping.sv, 0.25, accuracy: 1e-6)
        XCTAssertEqual(mapping.du, -0.75, accuracy: 1e-6)
        XCTAssertEqual(mapping.dv, 0.125, accuracy: 1e-6)
    }

    func testSpectrumTextureCanUseNamedFloatTextureAsScale() {
        let builder = SceneBuilder(state: ParserState())
        builder.addTexture(
            name: "mask",
            type: "float",
            texClass: "constant",
            params: ["value": Float(0.25)]
        )
        builder.addTexture(
            name: "maskedReflectance",
            type: "spectrum",
            texClass: "scale",
            params: [
                "tex": Spectrumf(values: [0.8, 0.4, 0.2, 1.0]),
                "scale_ref": "mask"
            ]
        )

        guard let texture = builder.namedSpectrumTextures["maskedReflectance"] else {
            XCTFail("Expected spectrum scale texture to be registered")
            return
        }

        let value = texture.evaluate(si: makeSurfaceInteraction(u: 0.5, v: 0.5))
        XCTAssertEqual(value.values[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(value.values[1], 0.1, accuracy: 1e-6)
        XCTAssertEqual(value.values[2], 0.05, accuracy: 1e-6)
    }

    func testNamedGlassSpectrumAliasesResolveForDielectricEta() {
        let material = SceneBuilder(state: ParserState()).makeMaterial(
            type: "dielectric",
            params: ["eta": "glass-BK7"]
        )

        guard let glass = material as? GlassMaterial,
              let etaSpectrum = glass.etaSpectrum else {
            XCTFail("Expected glass material with named eta spectrum")
            return
        }

        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        let eta = etaSpectrum.evaluate(si: si)
        XCTAssertGreaterThan(eta.values[0], 1.4)
        XCTAssertGreaterThan(glass.index.evaluate(si: si), 1.4)
        XCTAssertLessThan(glass.index.evaluate(si: si), 1.7)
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

    func testLegacyBestCandidateSamplerUsesLowDiscrepancyFallback() {
        let builder = SceneBuilder(state: ParserState())
        builder.makeSampler(name: "bestcandidate", params: ["pixelsamples": 64])

        XCTAssertTrue(builder.sampler is HaltonSampler)
        XCTAssertEqual(builder.sampler?.samplesPerPixel, 64)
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

    func testPBRTFilterDirectiveParsesPixelFilter() {
        let scene = """
        Filter "mitchell" "float xradius" [3] "float yradius" [2] "float B" [0.4] "float C" [0.2]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        guard let filter = parsed.scene.pixelFilter as? MitchellFilter else {
            XCTFail("Expected MitchellFilter")
            return
        }
        XCTAssertEqual(filter.radius.x, 3, accuracy: 1e-5)
        XCTAssertEqual(filter.radius.y, 2, accuracy: 1e-5)
        XCTAssertEqual(filter.B, 0.4, accuracy: 1e-5)
        XCTAssertEqual(filter.C, 0.2, accuracy: 1e-5)
    }

    func testLegacyFilterWidthParametersMapToRadius() {
        let scene = """
        PixelFilter "mitchell" "float xwidth" [3] "float ywidth" [2]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let filter = parsed.scene.pixelFilter as? MitchellFilter else {
            XCTFail("Expected legacy filter parameters to configure MitchellFilter")
            return
        }

        XCTAssertEqual(filter.radius.x, 3, accuracy: 1e-5)
        XCTAssertEqual(filter.radius.y, 2, accuracy: 1e-5)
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

    func testProjectiveCameraParsesScreenWindow() {
        let scene = """
        Camera "perspective" "float screenwindow" [-2 2 -1 1]
        Film "rgb" "integer xresolution" [100] "integer yresolution" [100]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(), let camera = parsed.camera as? PerspectiveCamera else {
            XCTFail("Expected perspective camera")
            return
        }

        let left = camera.rasterToScreen.apply(Point3f(0, 50, 0))
        let right = camera.rasterToScreen.apply(Point3f(100, 50, 0))
        XCTAssertEqual(left.x, -2, accuracy: 1e-4)
        XCTAssertEqual(right.x, 2, accuracy: 1e-4)
    }

    func testProjectiveCameraPortraitDefaultScreenWindowMatchesPBRT() {
        let scene = """
        Camera "orthographic"
        Film "rgb" "integer xresolution" [50] "integer yresolution" [100]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(), let camera = parsed.camera as? OrthographicCamera else {
            XCTFail("Expected orthographic camera")
            return
        }

        let top = camera.rasterToScreen.apply(Point3f(25, 0, 0))
        let bottom = camera.rasterToScreen.apply(Point3f(25, 100, 0))
        XCTAssertEqual(top.y, 2, accuracy: 1e-4)
        XCTAssertEqual(bottom.y, -2, accuracy: 1e-4)
    }

    func testRealisticCameraFallbackUsesLensFileFocalLength() {
        let scene = """
        Camera "realistic"
            "string lensfile" ["dgauss.50mm.dat"]
            "float aperturediameter" [8]
            "float focusdistance" [5]
        Film "rgb" "integer xresolution" [16] "integer yresolution" [16]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(), let camera = parsed.camera as? PerspectiveCamera else {
            XCTFail("Expected realistic camera fallback to build a perspective camera")
            return
        }

        let m00 = camera.cameraToScreen.m.m[0][0]
        let fov = 2.0 * atan(1.0 / m00) * 180.0 / Float.pi
        let expected = 2.0 * atan((35.0 / sqrt(2.0)) / (2.0 * 50.0)) * 180.0 / Float.pi
        XCTAssertEqual(fov, expected, accuracy: 1e-4)
        XCTAssertEqual(camera.lensRadius, 4, accuracy: 1e-6)
        XCTAssertEqual(camera.focalDistance, 5, accuracy: 1e-6)
    }

    func testFilmCropWindowIsParsedAndMapsSamplesToCroppedStorage() {
        let scene = """
        Film "rgb" "integer xresolution" [100] "integer yresolution" [80]
            "float cropwindow" [0.25 0.75 0.5 1.0]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected parsed scene")
            return
        }

        let crop = parsed.scene.filmCropWindow
        XCTAssertEqual(crop.sampleBoundsMin(fullResolution: (100, 80)).x, 25)
        XCTAssertEqual(crop.sampleBoundsMin(fullResolution: (100, 80)).y, 40)
        XCTAssertEqual(crop.croppedResolution(fullResolution: (100, 80)).x, 50)
        XCTAssertEqual(crop.croppedResolution(fullResolution: (100, 80)).y, 40)

        let film = Film(resolution: crop.croppedResolution(fullResolution: (100, 80)),
                        diagonal: 1,
                        filename: "crop-test.exr",
                        sampleBoundsMin: crop.sampleBoundsMin(fullResolution: (100, 80)))
        film.addSample(pFilm: Point3f(25.2, 40.4, 0), L: Spectrumf(values: [1, 0, 0, 1]))
        XCTAssertEqual(film.getPixel(x: 0, y: 0).values[0], 1, accuracy: 1e-5)
    }

    func testFilmCropWindowUsesReferenceCeilBounds() {
        let scene = """
        Film "rgb" "integer xresolution" [100] "integer yresolution" [80]
            "float cropwindow" [0.331 0.752 0.126 0.876]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected parsed scene")
            return
        }

        let bounds = parsed.scene.filmCropWindow.pixelBounds(fullResolution: (100, 80))
        XCTAssertEqual(bounds.minX, 34)
        XCTAssertEqual(bounds.maxX, 76)
        XCTAssertEqual(bounds.minY, 11)
        XCTAssertEqual(bounds.maxY, 71)
    }

    func testFilmPixelBoundsAreParsedAndCropWindowOverridesThem() {
        let scene = """
        Film "rgb" "integer xresolution" [100] "integer yresolution" [80]
            "integer pixelbounds" [10 60 20 70]
            "float cropwindow" [0.25 0.75 0.5 1.0]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected parsed scene")
            return
        }

        let crop = parsed.scene.filmCropWindow
        XCTAssertEqual(crop.sampleBoundsMin(fullResolution: (100, 80)).x, 25)
        XCTAssertEqual(crop.sampleBoundsMin(fullResolution: (100, 80)).y, 40)
        XCTAssertEqual(crop.croppedResolution(fullResolution: (100, 80)).x, 50)
        XCTAssertEqual(crop.croppedResolution(fullResolution: (100, 80)).y, 40)
    }

    func testFilmPixelBoundsMapToCroppedStorage() {
        let scene = """
        Film "rgb" "integer xresolution" [100] "integer yresolution" [80]
            "integer pixelbounds" [10 60 20 70]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected parsed scene")
            return
        }

        let crop = parsed.scene.filmCropWindow
        XCTAssertEqual(crop.sampleBoundsMin(fullResolution: (100, 80)).x, 10)
        XCTAssertEqual(crop.sampleBoundsMin(fullResolution: (100, 80)).y, 20)
        XCTAssertEqual(crop.croppedResolution(fullResolution: (100, 80)).x, 50)
        XCTAssertEqual(crop.croppedResolution(fullResolution: (100, 80)).y, 50)
    }

    func testFilmFilenameAndDiagonalAreParsed() {
        let scene = """
        Film "rgb" "string filename" ["beauty.exr"] "float diagonal" [70]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected parsed scene")
            return
        }

        XCTAssertEqual(parsed.scene.filmSettings.typeName, "rgb")
        XCTAssertEqual(parsed.scene.filmSettings.filename, "beauty.exr")
        XCTAssertEqual(parsed.scene.filmSettings.diagonal, 70, accuracy: 1e-5)
    }

    func testFilmFilenameDefaultsToReferenceEXRName() {
        let scene = """
        Film "rgb"
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected parsed scene")
            return
        }

        XCTAssertEqual(parsed.scene.filmSettings.filename, "pbrt.exr")
    }

    func testNamedCoordinateSystemRestoresTransformForShapes() {
        let scene = """
        WorldBegin
        Translate 3 4 5
        CoordinateSystem "moved"
        Identity
        CoordSysTransform "moved"
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        let bounds = parsed.scene.worldBound()
        XCTAssertEqual(bounds.pMin.x, 2, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMin.y, 3, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMin.z, 4, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMax.x, 4, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMax.y, 5, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMax.z, 6, accuracy: 1e-5)
    }

    func testObjectDefinitionRestoresGraphicsStateLikeReference() {
        let scene = """
        WorldBegin
        ObjectBegin "prototype"
            Translate 10 0 0
            ReverseOrientation
            Shape "sphere" "float radius" [1]
        ObjectEnd
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        let bounds = parsed.scene.worldBound()
        XCTAssertEqual(bounds.pMin.x, -1, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMax.x, 1, accuracy: 1e-5)
    }

    func testDefaultMaterialBindsAsMatteWithoutNamedMaterial() {
        let scene = """
        WorldBegin
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let aggregate = parsed.scene.aggregate as? SimpleAggregate,
              let primitive = aggregate.primitives.first as? GeometricPrimitive else {
            XCTFail("Expected scene with default-material primitive")
            return
        }

        XCTAssertTrue(primitive.material is MatteMaterial)
    }

    func testForwardNamedMaterialResolvesWhenDefinedLater() {
        let scene = """
        WorldBegin
        NamedMaterial "late"
        AreaLightSource "diffuse" "rgb L" [1 1 1]
        Shape "sphere" "float radius" [1]
        MakeNamedMaterial "late"
            "string type" ["coateddiffuse"]
            "rgb reflectance" [0.2 0.4 0.6]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let aggregate = parsed.scene.aggregate as? SimpleAggregate,
              let primitive = aggregate.primitives.first as? GeometricPrimitive else {
            XCTFail("Expected scene with a resolved forward named material")
            return
        }

        XCTAssertTrue(primitive.material is CoatedDiffuseMaterial)
    }

    func testTriangleMeshAcceptsLegacyFloatUVAndSTAlias() {
        let scene = """
        WorldBegin
        Shape "trianglemesh"
            "integer indices" [0 1 2]
            "point3 P" [0 0 0  1 0 0  0 1 0]
            "float uv" [0 0  1 0  0 1]
        Shape "trianglemesh"
            "integer indices" [0 1 2]
            "point3 P" [0 0 1  1 0 1  0 1 1]
            "point2 st" [0.25 0.5  0.75 0.5  0.25 1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let aggregate = parsed.scene.aggregate as? BVHAccel,
              aggregate.primitives.count == 2,
              let firstMesh = aggregate.primitives[0] as? MeshPrimitive,
              let secondMesh = aggregate.primitives[1] as? MeshPrimitive else {
            XCTFail("Expected two triangle meshes")
            return
        }

        guard let firstUV = firstMesh.mesh.uv,
              let secondUV = secondMesh.mesh.uv else {
            XCTFail("Expected UVs on both meshes")
            return
        }

        XCTAssertEqual(firstUV[2].u, 0, accuracy: 1e-6)
        XCTAssertEqual(firstUV[2].v, 1, accuracy: 1e-6)
        XCTAssertEqual(secondUV[0].u, 0.25, accuracy: 1e-6)
        XCTAssertEqual(secondUV[0].v, 0.5, accuracy: 1e-6)
    }

    func testShapeAttributeAppliesAndDirectiveParametersOverrideIt() {
        let scene = """
        WorldBegin
        Attribute "shape" "float radius" [2]
        Shape "sphere"
        Translate 10 0 0
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        let bounds = parsed.scene.worldBound()
        XCTAssertEqual(bounds.pMin.x, -2, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMax.x, 11, accuracy: 1e-5)
    }

    func testTransformBeginRestoresFullGraphicsStateLikeReferenceV4() {
        let scene = """
        WorldBegin
        TransformBegin
            AreaLightSource "diffuse" "rgb L" [1 1 1]
        TransformEnd
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        XCTAssertEqual(parsed.scene.lights.count, 0)
    }

    func testSingleNameMediumInterfaceSetsInsideAndOutside() {
        let scene = """
        WorldBegin
        MediumInterface "fog"
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let aggregate = parsed.scene.aggregate as? SimpleAggregate,
              let primitive = aggregate.primitives.first as? GeometricPrimitive else {
            XCTFail("Expected scene with one geometric primitive")
            return
        }

        XCTAssertEqual(primitive.insideMedium, "fog")
        XCTAssertEqual(primitive.outsideMedium, "fog")
    }

    func testUnquotedActiveTransformArgumentsAreAccepted() {
        let scene = """
        WorldBegin
        ActiveTransform EndTime
        Translate 4 0 0
        ActiveTransform StartTime
        Shape "sphere" "float radius" [1]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        let bounds = parsed.scene.worldBound()
        XCTAssertEqual(bounds.pMin.x, -1, accuracy: 1e-5)
        XCTAssertEqual(bounds.pMax.x, 1, accuracy: 1e-5)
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

    func testLegacySurfaceIntegratorAliasesToIntegrator() {
        let scene = """
        SurfaceIntegrator "path" "integer maxdepth" [3]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        XCTAssertEqual(parsed.scene.integratorName, "path")
        XCTAssertEqual(parsed.scene.maxDepth, 3)
    }

    func testBracketedOptionValuesAreParsedAsScalars() {
        let scene = """
        Option "seed" [19]
        Option "disablepixeljitter" [true]
        Option "rendercoordsys" ["world"]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse() else {
            XCTFail("Expected scene to parse")
            return
        }

        XCTAssertEqual(parsed.scene.renderOptions.seed, 19)
        XCTAssertTrue(parsed.scene.renderOptions.disablePixelJitter)
        XCTAssertEqual(parsed.scene.renderOptions.renderCoordinateSystem, "world")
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

    func testBracketedBoolMaterialParameterParsesAsScalar() {
        let scene = """
        MakeNamedMaterial "roughGlass"
            "string type" ["glass"]
            "float roughness" [0.2]
            "bool remaproughness" [false]
        WorldBegin
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let material = parsed.scene.namedMaterials["roughGlass"] as? GlassMaterial else {
            XCTFail("Expected glass material to parse")
            return
        }

        XCTAssertFalse(material.remapRoughness)
    }

    func testMaterialNormalMapIsParsedForGPUUse() {
        let scene = """
        Texture "nmap" "spectrum" "imagemap" "string filename" ["normal.png"]
        MakeNamedMaterial "mat"
            "string type" ["matte"]
            "texture normalmap" ["nmap"]
        NamedMaterial "mat"
        WorldBegin
        Shape "trianglemesh"
            "point3 P" [0 0 0 1 0 0 0 1 0]
            "integer indices" [0 1 2]
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let material = parsed.scene.namedMaterials["mat"] else {
            XCTFail("Expected named material to parse")
            return
        }

        XCTAssertNotNil(MaterialNormalMapStore.texture(for: material))
    }

    func testInlineMaterialDisplacementFloatIsAttachedAsBumpTexture() {
        let scene = """
        MakeNamedMaterial "mat"
            "string type" ["matte"]
            "float displacement" [0.125]
        WorldBegin
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let material = parsed.scene.namedMaterials["mat"],
              let displacement = material.displacement else {
            XCTFail("Expected inline displacement to attach a float texture")
            return
        }

        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        XCTAssertEqual(displacement.evaluate(si: si), 0.125, accuracy: 1e-6)
    }

    func testInlineMaterialBumpMapFloatIsAttachedAsBumpTexture() {
        let scene = """
        MakeNamedMaterial "mat"
            "string type" ["matte"]
            "float bumpmap" [0.25]
        WorldBegin
        WorldEnd
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let material = parsed.scene.namedMaterials["mat"],
              let displacement = material.displacement else {
            XCTFail("Expected inline bumpmap to attach a float texture")
            return
        }

        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        XCTAssertEqual(displacement.evaluate(si: si), 0.25, accuracy: 1e-6)
    }

    func testDiffuseTransmissionDefaultsMatchReference() {
        let builder = SceneBuilder(state: ParserState())
        guard let material = builder.makeMaterial(type: "diffusetransmission", params: [:]) as? DiffuseTransmissionMaterial else {
            XCTFail("Expected diffusetransmission material")
            return
        }

        let si = makeSurfaceInteraction(u: 0, v: 0)
        let r = material.reflectance.evaluate(si: si)
        let t = material.transmittance.evaluate(si: si)

        XCTAssertEqual(r.values[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(r.values[1], 0.25, accuracy: 1e-6)
        XCTAssertEqual(r.values[2], 0.25, accuracy: 1e-6)
        XCTAssertEqual(t.values[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(t.values[1], 0.25, accuracy: 1e-6)
        XCTAssertEqual(t.values[2], 0.25, accuracy: 1e-6)
    }

    func testDiffuseTransmissionBxDFTransmitsAcrossSurface() {
        let material = DiffuseTransmissionMaterial(
            reflectance: ConstantTexture(value: Spectrumf(constant: 0.2)),
            transmittance: ConstantTexture(value: Spectrumf(constant: 0.6)),
            scale: ConstantTexture(value: Float(0.5))
        )
        var si = makeSurfaceInteraction(u: 0, v: 0)
        material.computeBSDF(si: &si)

        guard let bsdf = si.bsdf else {
            XCTFail("Expected BSDF")
            return
        }

        let reflected = bsdf.f(woW: Vector3f(0, 0, 1), wiW: Vector3f(0, 0, 1))
        let transmitted = bsdf.f(woW: Vector3f(0, 0, 1), wiW: Vector3f(0, 0, -1))

        XCTAssertEqual(reflected.values[0], 0.1 / Float.pi, accuracy: 1e-6)
        XCTAssertEqual(transmitted.values[0], 0.3 / Float.pi, accuracy: 1e-6)
    }

    func testDiffuseTransmissionMaterialClampsScaledAlbedoLikeReference() {
        let material = DiffuseTransmissionMaterial(
            reflectance: ConstantTexture(value: Spectrumf(constant: 0.8)),
            transmittance: ConstantTexture(value: Spectrumf(values: [1.5, -0.5, 0.5, 1.0])),
            scale: ConstantTexture(value: Float(2.0))
        )
        var si = makeSurfaceInteraction(u: 0, v: 0)
        material.computeBSDF(si: &si)

        guard let bsdf = si.bsdf else {
            XCTFail("Expected BSDF")
            return
        }

        let reflected = bsdf.f(woW: Vector3f(0, 0, 1), wiW: Vector3f(0, 0, 1))
        let transmitted = bsdf.f(woW: Vector3f(0, 0, 1), wiW: Vector3f(0, 0, -1))

        XCTAssertEqual(reflected.values[0], 1.0 / Float.pi, accuracy: 1e-6)
        XCTAssertEqual(transmitted.values[0], 1.0 / Float.pi, accuracy: 1e-6)
        XCTAssertEqual(transmitted.values[1], 0.0, accuracy: 1e-6)
        XCTAssertEqual(transmitted.values[2], 1.0 / Float.pi, accuracy: 1e-6)
    }

    func testMatteMaterialClampsReflectanceLikeReference() {
        let material = MatteMaterial(
            kd: ConstantTexture(value: Spectrumf(values: [1.5, -0.5, 0.5, 1.0])),
            sigma: ConstantTexture(value: Float(0.0))
        )
        var si = makeSurfaceInteraction(u: 0, v: 0)
        material.computeBSDF(si: &si)

        guard let reflected = si.bsdf?.f(woW: Vector3f(0, 0, 1), wiW: Vector3f(0, 0, 1)) else {
            XCTFail("Expected BSDF")
            return
        }

        XCTAssertEqual(reflected.values[0], 1.0 / Float.pi, accuracy: 1e-6)
        XCTAssertEqual(reflected.values[1], 0.0, accuracy: 1e-6)
        XCTAssertEqual(reflected.values[2], 0.5 / Float.pi, accuracy: 1e-6)
    }

    func testDiffuseReflectionReturnsBlackAcrossOppositeHemisphere() {
        let lambert = LambertianReflection(r: Spectrumf(constant: 0.8))
        let orenNayar = OrenNayar(r: Spectrumf(constant: 0.8), sigma: 30.0)
        let wo = Vector3f(0, 0, 1)
        let wi = Vector3f(0, 0, -1)

        XCTAssertTrue(lambert.f(wo: wo, wi: wi).isBlack())
        XCTAssertTrue(orenNayar.f(wo: wo, wi: wi).isBlack())
    }

    func testMicrofacetReflectionReturnsBlackAcrossOppositeHemisphere() {
        let bxdf = MicrofacetReflection(
            r: Spectrumf(constant: 1.0),
            distribution: TrowbridgeReitzDistribution(alphax: 0.5, alphay: 0.5),
            fresnel: FresnelNoOp()
        )

        XCTAssertTrue(bxdf.f(wo: Vector3f(0, 0, 1), wi: Vector3f(0, 0, -1)).isBlack())
    }

    func testSmoothMicrofacetReflectionSamplesSpecularConductor() {
        let eta = Spectrumf(constant: 0.2)
        let k = Spectrumf(constant: 3.0)
        let bxdf = MicrofacetReflection(
            r: Spectrumf(constant: 1.0),
            distribution: TrowbridgeReitzDistribution(alphax: 0.0, alphay: 0.0),
            fresnel: FresnelConductor(etaI: Spectrumf(constant: 1.0), etaT: eta, k: k)
        )

        guard let sample = bxdf.sample_f(wo: Vector3f(0, 0, 1), u: (0.4, 0.7)) else {
            XCTFail("Expected smooth conductor sample")
            return
        }

        let expected = MathFresnel.frConductor(
            cosThetaI: 1.0,
            etaI: Spectrumf(constant: 1.0),
            etaT: eta,
            k: k
        )
        XCTAssertTrue(bxdf.type.contains(.specular))
        XCTAssertEqual(sample.pdf, 1.0, accuracy: 1e-6)
        XCTAssertEqual(sample.wi.x, 0.0, accuracy: 1e-6)
        XCTAssertEqual(sample.wi.y, 0.0, accuracy: 1e-6)
        XCTAssertEqual(sample.wi.z, 1.0, accuracy: 1e-6)
        XCTAssertEqual(sample.f.values[0], expected.values[0], accuracy: 1e-6)
    }

    func testMicrofacetReflectionPDFMatchesSampledGGXDirection() {
        let bxdf = MicrofacetReflection(
            r: Spectrumf(constant: 1.0),
            distribution: TrowbridgeReitzDistribution(alphax: 0.4, alphay: 0.4),
            fresnel: FresnelNoOp()
        )

        guard let sample = bxdf.sample_f(wo: Vector3f(0, 0, 1), u: (0.25, 0.125)) else {
            XCTFail("Expected rough microfacet reflection sample")
            return
        }

        XCTAssertGreaterThan(sample.pdf, 0.0)
        XCTAssertEqual(bxdf.pdf(wo: Vector3f(0, 0, 1), wi: sample.wi), sample.pdf, accuracy: 1e-5)
    }

    func testGlassMaterialUsesUnifiedDielectricFresnelSampling() {
        var si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        let material = GlassMaterial(
            kr: ConstantTexture(value: Spectrumf(constant: 1.0)),
            kt: ConstantTexture(value: Spectrumf(constant: 1.0)),
            uRoughness: ConstantTexture(value: Float(0.0)),
            vRoughness: ConstantTexture(value: Float(0.0)),
            index: ConstantTexture(value: Float(1.5)),
            remapRoughness: true
        )
        material.computeBSDF(si: &si)

        guard let reflected = si.bsdf?.sample_f(woW: Vector3f(0, 0, 1), u: (0.0, 0.5)),
              let transmitted = si.bsdf?.sample_f(woW: Vector3f(0, 0, 1), u: (0.9, 0.5)) else {
            XCTFail("Expected glass BSDF to sample both Fresnel branches")
            return
        }

        XCTAssertTrue(reflected.sampledType.contains(.specular))
        XCTAssertGreaterThan(reflected.wiW.z, 0.0)
        XCTAssertLessThan(transmitted.wiW.z, 0.0)
        XCTAssertEqual(reflected.f.values[0], 0.04, accuracy: 1e-4)
        XCTAssertEqual(transmitted.f.values[0], 0.96 / (1.5 * 1.5), accuracy: 1e-4)
    }

    func testConductorFresnelUsesReferenceParallelTerm() {
        let eta = Spectrumf(constant: 0.2)
        let k = Spectrumf(constant: 3.0)
        let value = MathFresnel.frConductor(
            cosThetaI: 0.5,
            etaI: Spectrumf(constant: 1.0),
            etaT: eta,
            k: k
        )

        XCTAssertEqual(value.values[0], 0.9184109, accuracy: 1e-5)
        XCTAssertEqual(value.values[1], 0.9184109, accuracy: 1e-5)
        XCTAssertEqual(value.values[2], 0.9184109, accuracy: 1e-5)
    }

    func testBSDFSamplePreservesSpecularDeltaWeight() {
        let si = makeSurfaceInteraction(u: 0, v: 0)
        let bsdf = BSDF(si: si)
        bsdf.add(SpecularReflection(r: Spectrumf(values: [0.25, 0.5, 0.75, 1.0])))

        guard let sample = bsdf.sample_f(woW: Vector3f(0, 0, 1), u: (0.3, 0.7)) else {
            XCTFail("Expected specular BSDF sample")
            return
        }

        XCTAssertTrue(sample.sampledType.contains(.specular))
        XCTAssertEqual(sample.pdf, 1.0, accuracy: 1e-6)
        XCTAssertEqual(sample.wiW.x, 0.0, accuracy: 1e-6)
        XCTAssertEqual(sample.wiW.y, 0.0, accuracy: 1e-6)
        XCTAssertEqual(sample.wiW.z, 1.0, accuracy: 1e-6)
        XCTAssertEqual(sample.f.values[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(sample.f.values[1], 0.5, accuracy: 1e-6)
        XCTAssertEqual(sample.f.values[2], 0.75, accuracy: 1e-6)
    }

    func testTrowbridgeReitzRoughnessRemapMatchesPBRTv4() {
        XCTAssertEqual(TrowbridgeReitzDistribution.roughnessToAlpha(roughness: 0.0), 0.0, accuracy: 1e-6)
        XCTAssertEqual(TrowbridgeReitzDistribution.roughnessToAlpha(roughness: 0.25), 0.5, accuracy: 1e-6)
        XCTAssertEqual(TrowbridgeReitzDistribution.roughnessToAlpha(roughness: 1.0), 1.0, accuracy: 1e-6)
    }

    func testTrowbridgeReitzZeroRoughnessStaysEffectivelySmooth() {
        let smooth = TrowbridgeReitzDistribution(alphax: 0.0, alphay: 0.0)
        XCTAssertTrue(smooth.effectivelySmooth)

        let rough = TrowbridgeReitzDistribution(alphax: 0.2, alphay: 0.0)
        XCTAssertFalse(rough.effectivelySmooth)
        XCTAssertGreaterThanOrEqual(rough.alphay, 1e-4)
    }

    func testSmoothDielectricSamplingUsesProvidedSampleDimension() {
        let bxdf = DielectricBxDF(
            eta: 1.5,
            distrib: TrowbridgeReitzDistribution(alphax: 0.0, alphay: 0.0)
        )

        let reflected = bxdf.sample_f(wo: Vector3f(0, 0, 1), u: (0.0, 0.5))
        let transmitted = bxdf.sample_f(wo: Vector3f(0, 0, 1), u: (0.9, 0.5))

        XCTAssertNotNil(reflected)
        XCTAssertNotNil(transmitted)
        XCTAssertGreaterThan(reflected?.wi.z ?? 0, 0)
        XCTAssertLessThan(transmitted?.wi.z ?? 0, 0)
        XCTAssertEqual(reflected?.pdf ?? 0, 0.04, accuracy: 1e-4)
        XCTAssertEqual(transmitted?.pdf ?? 0, 0.96, accuracy: 1e-4)
    }

    func testRoughDielectricTransmissionSamplesNonBlackBTDF() {
        let bxdf = DielectricBxDF(
            eta: 1.5,
            distrib: TrowbridgeReitzDistribution(alphax: 0.35, alphay: 0.35)
        )

        guard let sample = bxdf.sample_f(wo: Vector3f(0, 0, 1), u: (0.9, 0.35)) else {
            XCTFail("Expected rough dielectric transmission sample")
            return
        }

        XCTAssertLessThan(sample.wi.z, 0.0)
        XCTAssertGreaterThan(sample.pdf, 0.0)
        XCTAssertFalse(sample.f.isBlack())
        XCTAssertGreaterThan(bxdf.pdf(wo: Vector3f(0, 0, 1), wi: sample.wi), 0.0)
    }

    func testConductorReflectanceMapsToReferenceEtaK() {
        let builder = SceneBuilder(state: ParserState())
        guard let material = builder.makeMaterial(
            type: "conductor",
            params: ["reflectance": Spectrumf(constant: 0.25)]
        ) as? MetalMaterial else {
            XCTFail("Expected conductor material")
            return
        }

        let si = makeSurfaceInteraction(u: 0, v: 0)
        let eta = material.eta.evaluate(si: si)
        let k = material.k.evaluate(si: si)
        let expectedK: Float = 2.0 * sqrt(0.25) / sqrt(0.75)

        XCTAssertEqual(eta.values[0], 1.0, accuracy: 1e-6)
        XCTAssertEqual(eta.values[1], 1.0, accuracy: 1e-6)
        XCTAssertEqual(eta.values[2], 1.0, accuracy: 1e-6)
        XCTAssertEqual(k.values[0], expectedK, accuracy: 1e-6)
        XCTAssertEqual(k.values[1], expectedK, accuracy: 1e-6)
        XCTAssertEqual(k.values[2], expectedK, accuracy: 1e-6)
    }

    func testCoatedConductorReflectanceMapsToReferenceEtaK() {
        let builder = SceneBuilder(state: ParserState())
        guard let material = builder.makeMaterial(
            type: "coatedconductor",
            params: ["reflectance": Spectrumf(constant: 0.25)]
        ) as? CoatedConductorMaterial else {
            XCTFail("Expected coatedconductor material")
            return
        }

        let si = makeSurfaceInteraction(u: 0, v: 0)
        let eta = material.conductorEta.evaluate(si: si)
        let k = material.conductorK.evaluate(si: si)
        let expectedK: Float = 2.0 * sqrt(0.25) / sqrt(0.75)

        XCTAssertEqual(eta.values[0], 1.0, accuracy: 1e-6)
        XCTAssertEqual(eta.values[1], 1.0, accuracy: 1e-6)
        XCTAssertEqual(eta.values[2], 1.0, accuracy: 1e-6)
        XCTAssertEqual(k.values[0], expectedK, accuracy: 1e-6)
        XCTAssertEqual(k.values[1], expectedK, accuracy: 1e-6)
        XCTAssertEqual(k.values[2], expectedK, accuracy: 1e-6)
    }

    func testLegacyMetalMaterialAliasesToReferenceConductor() {
        let builder = SceneBuilder(state: ParserState())
        guard let material = builder.makeMaterial(
            type: "metal",
            params: ["reflectance": Spectrumf(constant: 0.25)]
        ) as? MetalMaterial else {
            XCTFail("Expected legacy metal to parse as conductor")
            return
        }

        let k = material.k.evaluate(si: makeSurfaceInteraction(u: 0, v: 0))
        let expectedK: Float = 2.0 * sqrt(0.25) / sqrt(0.75)
        XCTAssertEqual(k.values[0], expectedK, accuracy: 1e-6)
    }

    func testLegacySubstrateUsesKdAsCoatedDiffuseReflectance() {
        let builder = SceneBuilder(state: ParserState())
        guard let material = builder.makeMaterial(
            type: "substrate",
            params: ["Kd": Spectrumf(values: [0.1, 0.2, 0.3, 1.0])]
        ) as? CoatedDiffuseMaterial else {
            XCTFail("Expected legacy substrate to parse as coateddiffuse")
            return
        }

        let r = material.reflectance.evaluate(si: makeSurfaceInteraction(u: 0, v: 0))
        XCTAssertEqual(r.values[0], 0.1, accuracy: 1e-6)
        XCTAssertEqual(r.values[1], 0.2, accuracy: 1e-6)
        XCTAssertEqual(r.values[2], 0.3, accuracy: 1e-6)
    }

    func testLegacyTranslucentUsesKdAsDiffuseTransmittance() {
        let builder = SceneBuilder(state: ParserState())
        guard let material = builder.makeMaterial(
            type: "translucent",
            params: ["Kd": Spectrumf(values: [0.2, 0.4, 0.6, 1.0])]
        ) as? DiffuseTransmissionMaterial else {
            XCTFail("Expected legacy translucent to parse as diffusetransmission")
            return
        }

        let t = material.transmittance.evaluate(si: makeSurfaceInteraction(u: 0, v: 0))
        XCTAssertEqual(t.values[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(t.values[1], 0.4, accuracy: 1e-6)
        XCTAssertEqual(t.values[2], 0.6, accuracy: 1e-6)
    }
}
