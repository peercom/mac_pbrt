import XCTest
import AppKit
import simd
@testable import mac_pbrt

final class TextureTests: XCTestCase {
    private final class CameraSampleTrackingSampler: Sampler {
        let samplesPerPixel = 1
        private(set) var calls: [String] = []

        func get1D() -> Float {
            calls.append("get1D")
            return 0.25
        }

        func get2D() -> (x: Float, y: Float) {
            calls.append("get2D")
            return (0.75, 0.125)
        }

        func getPixel2D() -> (x: Float, y: Float) {
            calls.append("getPixel2D")
            return (0.2, 0.3)
        }

        func startPixel(p: (x: Int, y: Int)) {}
    }

    override func setUp() {
        super.setUp()
        clearMIPMapCache()
    }

    override func tearDown() {
        clearMIPMapCache()
        super.tearDown()
    }

    private func makeTestEnvironmentPNG() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac_pbrt_test_env_\(UUID().uuidString).png")
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                        pixelsWide: 1,
                                        pixelsHigh: 1,
                                        bitsPerSample: 8,
                                        samplesPerPixel: 4,
                                        hasAlpha: true,
                                        isPlanar: false,
                                        colorSpaceName: .deviceRGB,
                                        bytesPerRow: 0,
                                        bitsPerPixel: 0) else {
            throw NSError(domain: "TextureTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create test bitmap"])
        }
        rep.setColor(NSColor(calibratedRed: 0.25, green: 0.5, blue: 1.0, alpha: 1.0), atX: 0, y: 0)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "TextureTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode test bitmap"])
        }
        try data.write(to: url)
        return url
    }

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

    func testBaseFloatTextureReturnsFallbackInsteadOfTerminating() {
        let texture = Texture<Float>()
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0.5, v: 0.5)), 0, accuracy: 1e-6)
    }

    func testBaseSpectrumTextureReturnsFallbackInsteadOfTerminating() {
        let texture = Texture<Spectrumf>()
        let value = texture.evaluate(si: makeSurfaceInteraction(u: 0.5, v: 0.5))
        XCTAssertEqual(value.values[0], 0, accuracy: 1e-6)
        XCTAssertEqual(value.values[1], 0, accuracy: 1e-6)
        XCTAssertEqual(value.values[2], 0, accuracy: 1e-6)
    }

    func testWhiteHairColorMapsToZeroAbsorption() {
        let sigmaA = HairMaterial.sigmaAFromReflectance(
            c: Spectrumf(values: [1, 1, 1, 1]),
            betaN: 0.3
        )

        XCTAssertEqual(sigmaA.values[0], 0, accuracy: 1e-6)
        XCTAssertEqual(sigmaA.values[1], 0, accuracy: 1e-6)
        XCTAssertEqual(sigmaA.values[2], 0, accuracy: 1e-6)
    }

    func testHairReflectanceToAbsorptionMatchesPBRTFormula() {
        let betaN: Float = 0.1
        let color = Spectrumf(values: [0.85, 0.6, 0.2, 1])
        let sigmaA = HairMaterial.sigmaAFromReflectance(c: color, betaN: betaN)
        let denom = 5.969
            - 0.215 * betaN
            + 2.532 * betaN * betaN
            - 10.73 * betaN * betaN * betaN
            + 5.574 * betaN * betaN * betaN * betaN
            + 0.245 * betaN * betaN * betaN * betaN * betaN

        XCTAssertEqual(sigmaA.values[0], pow(log(0.85) / denom, 2), accuracy: 1e-6)
        XCTAssertEqual(sigmaA.values[1], pow(log(0.6) / denom, 2), accuracy: 1e-6)
        XCTAssertEqual(sigmaA.values[2], pow(log(0.2) / denom, 2), accuracy: 1e-6)
    }

    func testCPUHairMaterialBuildsNonBlackBSDFForWhiteColor() {
        var si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        let material = HairMaterial(
            sigmaA: nil,
            color: ConstantTexture(value: Spectrumf(values: [1, 1, 1, 1])),
            eumelanin: nil,
            pheomelanin: nil,
            eta: ConstantTexture(value: Float(1.55)),
            betaM: ConstantTexture(value: Float(0.3)),
            betaN: ConstantTexture(value: Float(0.3)),
            alpha: ConstantTexture(value: Float(2.0))
        )

        material.computeBSDF(si: &si)

        guard let bsdf = si.bsdf else {
            XCTFail("Expected hair material to attach a BSDF")
            return
        }
        let f = bsdf.f(woW: Vector3f(0, 0, 1), wiW: Vector3f(0, 0, 1))
        XCTAssertFalse(f.isBlack())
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

    func testSpectrumMIPMapLookupFiltersWithoutRuntimeCasts() {
        let mipmap = MIPMap<Spectrumf>(
            data: [
                Spectrumf(values: [0, 0, 0, 1]),
                Spectrumf(values: [10, 10, 10, 1]),
                Spectrumf(values: [20, 20, 20, 1]),
                Spectrumf(values: [30, 30, 30, 1])
            ],
            width: 2,
            height: 2,
            wrapMode: .clamp,
            disableFiltering: false
        ) { $0 }

        let sample = mipmap.lookup(s: 0.5, t: 0.5)
        XCTAssertEqual(sample.values[0], 15, accuracy: 1e-6)
        XCTAssertEqual(sample.values[1], 15, accuracy: 1e-6)
        XCTAssertEqual(sample.values[2], 15, accuracy: 1e-6)
    }

    func testMIPMapInvalidURLUsesFallback() {
        let mipmap = MIPMap<Float>(
            filename: "http://[not-a-valid-url",
            wrapMode: .clamp
        ) { spec in spec.values[0] }

        XCTAssertEqual(mipmap.lookup(s: 0.5, t: 0.5), 0, accuracy: 1e-6)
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

        // PBRT v4: amt = |n . dir|, result = amt * tex1 + (1 - amt) * tex2.
        XCTAssertEqual(texture.evaluate(si: makeSurfaceInteraction(u: 0, v: 0)), 0, accuracy: 1e-6)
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
        XCTAssertEqual(texture.evaluate(si: grazing), 10, accuracy: 1e-6)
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
        // Normal aligned with dir selects tex1 (PBRT v4).
        XCTAssertEqual(value.values[0], 0, accuracy: 1e-6)
        XCTAssertEqual(value.values[1], 0, accuracy: 1e-6)
        XCTAssertEqual(value.values[2], 1, accuracy: 1e-6)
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

    func testImagemapInvertTextureSemantics() {
        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        let floatInvert = InvertFloatTexture(tex: ConstantTexture(value: Float(0.25)))
        let spectrumInvert = InvertSpectrumTexture(tex: ConstantTexture(value: Spectrumf(values: [0.25, 0.5, 1.25, 1.0])))

        XCTAssertEqual(floatInvert.evaluate(si: si), 0.75, accuracy: 1e-6)
        let spectrum = spectrumInvert.evaluate(si: si)
        XCTAssertEqual(spectrum.values[0], 0.75, accuracy: 1e-6)
        XCTAssertEqual(spectrum.values[1], 0.5, accuracy: 1e-6)
        XCTAssertEqual(spectrum.values[2], 0.0, accuracy: 1e-6)
        XCTAssertEqual(spectrum.values[3], 1.0, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesInvertTextures() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.namedFloatTextures["floatInvert"] = InvertFloatTexture(tex: ConstantTexture(value: Float(0.25)))
        builder.namedSpectrumTextures["spectrumInvert"] = InvertSpectrumTexture(tex: ConstantTexture(value: Spectrumf(values: [0.2, 0.4, 0.6, 1.0])))

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()
        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)

        guard let floatTexture = result.builder.namedFloatTextures["floatInvert"],
              let spectrumTexture = result.builder.namedSpectrumTextures["spectrumInvert"] else {
            XCTFail("Expected invert textures to round-trip")
            return
        }

        XCTAssertEqual(floatTexture.evaluate(si: si), 0.75, accuracy: 1e-6)
        let spectrum = spectrumTexture.evaluate(si: si)
        XCTAssertEqual(spectrum.values[0], 0.8, accuracy: 1e-6)
        XCTAssertEqual(spectrum.values[1], 0.6, accuracy: 1e-6)
        XCTAssertEqual(spectrum.values[2], 0.4, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesImplementedTextureNodes() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)

        builder.namedFloatTextures["checker3d"] = Checkerboard3DTexture<Float>(
            textureToWorld: Transform(),
            tex1: ConstantTexture(value: Float(1)),
            tex2: ConstantTexture(value: Float(0))
        )
        builder.namedFloatTextures["dots"] = DotsTexture<Float>(
            mapping: UVMapping2D(su: 2, sv: 3, du: 0.25, dv: 0.5),
            inside: ConstantTexture(value: Float(0.75)),
            outside: ConstantTexture(value: Float(0.125))
        )
        builder.namedFloatTextures["bilerp"] = BilerpTexture<Float>(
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
        builder.namedFloatTextures["directionMix"] = DirectionMixTexture<Float>(
            tex1: ConstantTexture(value: Float(0)),
            tex2: ConstantTexture(value: Float(10)),
            dir: Vector3f(0, 0, 1)
        ) { t1, t2, a in
            t1 * (1.0 - a) + t2 * a
        }
        builder.namedFloatTextures["windy"] = WindyTexture(textureToWorld: Transform())

        builder.namedSpectrumTextures["checker3d"] = Checkerboard3DTexture<Spectrumf>(
            textureToWorld: Transform(),
            tex1: ConstantTexture(value: Spectrumf(values: [1, 0, 0, 1])),
            tex2: ConstantTexture(value: Spectrumf(values: [0, 1, 0, 1]))
        )
        builder.namedSpectrumTextures["dots"] = DotsTexture<Spectrumf>(
            mapping: UVMapping2D(),
            inside: ConstantTexture(value: Spectrumf(values: [1, 0, 0, 1])),
            outside: ConstantTexture(value: Spectrumf(values: [0, 0, 1, 1]))
        )
        builder.namedSpectrumTextures["bilerp"] = BilerpTexture<Spectrumf>(
            mapping: UVMapping2D(),
            v00: Spectrumf(values: [0, 0, 0, 1]),
            v01: Spectrumf(values: [0, 1, 0, 1]),
            v10: Spectrumf(values: [1, 0, 0, 1]),
            v11: Spectrumf(values: [1, 1, 0, 1])
        ) { v00, v01, v10, v11, s, t in
            v00 * ((1 - s) * (1 - t))
                + v10 * (s * (1 - t))
                + v01 * ((1 - s) * t)
                + v11 * (s * t)
        }
        builder.namedSpectrumTextures["directionMix"] = DirectionMixTexture<Spectrumf>(
            tex1: ConstantTexture(value: Spectrumf(values: [0, 0, 1, 1])),
            tex2: ConstantTexture(value: Spectrumf(values: [1, 0, 0, 1])),
            dir: Vector3f(0, 0, 1)
        ) { t1, t2, a in
            t1 * (1.0 - a) + t2 * a
        }
        builder.namedSpectrumTextures["marble"] = MarbleTexture(
            textureToWorld: Transform(),
            octaves: 4,
            omega: 0.45,
            scale: 1.25,
            variation: 0.3
        )
        builder.namedSpectrumTextures["floatToSpectrum"] = FloatToSpectrumTexture(
            tex: ConstantTexture(value: Float(0.375))
        )
        builder.namedSpectrumTextures["conductorK"] = ConductorKFromReflectanceTexture(
            reflectance: ConstantTexture(value: Spectrumf(values: [0.25, 0.36, 0.49, 1]))
        )

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()
        let si = makeSurfaceInteraction(u: 0.5, v: 0.5, p: Point3f(0.2, 0.4, 0.6))

        let checker3DFloat = try XCTUnwrap(result.builder.namedFloatTextures["checker3d"])
        let bilerpFloat = try XCTUnwrap(result.builder.namedFloatTextures["bilerp"])
        let directionMixFloat = try XCTUnwrap(result.builder.namedFloatTextures["directionMix"])
        let windyFloat = try XCTUnwrap(result.builder.namedFloatTextures["windy"])
        let dotsFloat = try XCTUnwrap(result.builder.namedFloatTextures["dots"])

        XCTAssertEqual(checker3DFloat.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(1.25, 0.25, 0.25))), 0, accuracy: 1e-6)
        XCTAssertEqual(bilerpFloat.evaluate(si: si), 15, accuracy: 1e-6)
        XCTAssertEqual(directionMixFloat.evaluate(si: si), 10, accuracy: 1e-6)
        XCTAssertEqual(windyFloat.evaluate(si: si), builder.namedFloatTextures["windy"]?.evaluate(si: si) ?? -1, accuracy: 1e-6)
        XCTAssertEqual(dotsFloat.evaluate(si: si), builder.namedFloatTextures["dots"]?.evaluate(si: si) ?? -1, accuracy: 1e-6)

        let checker = result.builder.namedSpectrumTextures["checker3d"]?.evaluate(si: makeSurfaceInteraction(u: 0, v: 0, p: Point3f(0.25, 0.25, 1.25)))
        XCTAssertEqual(checker?.values[0] ?? -1, 0, accuracy: 1e-6)
        XCTAssertEqual(checker?.values[1] ?? -1, 1, accuracy: 1e-6)

        let bilerp = result.builder.namedSpectrumTextures["bilerp"]?.evaluate(si: si)
        XCTAssertEqual(bilerp?.values[0] ?? -1, 0.5, accuracy: 1e-6)
        XCTAssertEqual(bilerp?.values[1] ?? -1, 0.5, accuracy: 1e-6)

        let floatToSpectrum = result.builder.namedSpectrumTextures["floatToSpectrum"]?.evaluate(si: si)
        XCTAssertEqual(floatToSpectrum?.values[0] ?? -1, 0.375, accuracy: 1e-6)
        XCTAssertEqual(floatToSpectrum?.values[1] ?? -1, 0.375, accuracy: 1e-6)

        let conductorK = result.builder.namedSpectrumTextures["conductorK"]?.evaluate(si: si)
        XCTAssertEqual(conductorK?.values[0] ?? -1, 1.1547005, accuracy: 1e-5)
        XCTAssertEqual(conductorK?.values[1] ?? -1, 1.5, accuracy: 1e-5)
        XCTAssertEqual(conductorK?.values[2] ?? -1, 1.960392, accuracy: 1e-5)

        let marble = result.builder.namedSpectrumTextures["marble"]?.evaluate(si: si)
        let originalMarble = builder.namedSpectrumTextures["marble"]?.evaluate(si: si)
        XCTAssertEqual(marble?.values[0] ?? -1, originalMarble?.values[0] ?? -2, accuracy: 1e-6)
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

    func testSobolPixelSampleDoesNotAdvanceRegularDimensions() {
        let pixelSampler = SobolSampler(samplesPerPixel: 4,
                                        fullResolution: (16, 16),
                                        randomization: .none,
                                        seed: 0)
        pixelSampler.startPixelSample(p: (2, 3), sampleIndex: 1, dimension: 0)
        let pixel = pixelSampler.getPixel2D()
        let afterPixel = pixelSampler.get1D()

        let regularSampler = SobolSampler(samplesPerPixel: 4,
                                          fullResolution: (16, 16),
                                          randomization: .none,
                                          seed: 0)
        regularSampler.startPixelSample(p: (2, 3), sampleIndex: 1, dimension: 0)
        let firstRegular = regularSampler.get1D()

        XCTAssertGreaterThanOrEqual(pixel.x, 0)
        XCTAssertLessThan(pixel.x, 1)
        XCTAssertGreaterThanOrEqual(pixel.y, 0)
        XCTAssertLessThan(pixel.y, 1)
        XCTAssertEqual(afterPixel, firstRegular, accuracy: 1e-6)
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

    func testZSobolSamplerUsesPowerOfTwoEffectiveSampleCount() {
        let sampler = ZSobolSampler(samplesPerPixel: 10,
                                    fullResolution: (16, 16),
                                    randomization: .none,
                                    seed: 0)

        XCTAssertEqual(sampler.samplesPerPixel, 8)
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

    func testPMJ02BNSamplerClampsToReferenceTableLimit() {
        let sampler = PMJ02BNSampler(samplesPerPixel: 100_000, seed: 7)

        XCTAssertEqual(sampler.samplesPerPixel, pbrtPMJ02BNMaxSamples)
    }

    func testSceneBuilderRegistersStratifiedSamplerSeed() {
        let builder = SceneBuilder(state: ParserState())
        builder.makeSampler(
            name: "stratified",
            params: [
                "xsamples": 2,
                "ysamples": 3,
                "jitter": true,
                "seed": 91
            ]
        )

        guard let sampler = builder.sampler as? StratifiedSampler else {
            XCTFail("Expected StratifiedSampler")
            return
        }
        XCTAssertEqual(sampler.samplesPerPixel, 6)
        XCTAssertEqual(sampler.xSamples, 2)
        XCTAssertEqual(sampler.ySamples, 3)
        XCTAssertTrue(sampler.jitter)
        XCTAssertEqual(sampler.seed, 91)
    }

    func testStratifiedSamplerIsDeterministicForSeed() {
        let a = StratifiedSampler(xSamples: 2, ySamples: 2, jitter: true, seed: 13)
        let b = StratifiedSampler(xSamples: 2, ySamples: 2, jitter: true, seed: 13)

        a.startPixel(p: (4, 5))
        b.startPixel(p: (4, 5))
        a.startNextSample(sampleIndex: 1)
        b.startNextSample(sampleIndex: 1)

        let a2 = a.get2D()
        let b2 = b.get2D()
        let a1 = a.get1D()
        let b1 = b.get1D()

        XCTAssertEqual(a2.x, b2.x)
        XCTAssertEqual(a2.y, b2.y)
        XCTAssertEqual(a1, b1)
    }

    func testStratifiedSamplerSeedChangesJitter() {
        let a = StratifiedSampler(xSamples: 2, ySamples: 2, jitter: true, seed: 13)
        let b = StratifiedSampler(xSamples: 2, ySamples: 2, jitter: true, seed: 14)

        a.startPixel(p: (4, 5))
        b.startPixel(p: (4, 5))
        a.startNextSample(sampleIndex: 1)
        b.startNextSample(sampleIndex: 1)

        let a2 = a.get2D()
        let b2 = b.get2D()

        XCTAssertNotEqual(a2.x, b2.x)
        XCTAssertNotEqual(a2.y, b2.y)
    }

    func testCPUCameraSampleHonorsDisablePixelJitter() {
        let sampler = IndependentSampler(samplesPerPixel: 1, seed: 123)
        sampler.startPixel(p: (12, 9))
        sampler.startNextSample(sampleIndex: 0)

        let sample = makeCPUCameraSample(pixelX: 2,
                                         pixelY: 3,
                                         rasterOffset: (x: 10, y: 6),
                                         sampler: sampler,
                                         renderOptions: RenderOptions(disablePixelJitter: true))

        XCTAssertEqual(sample.pFilm.x, 12.5, accuracy: 1e-6)
        XCTAssertEqual(sample.pFilm.y, 9.5, accuracy: 1e-6)
        XCTAssertEqual(sample.pLens.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(sample.pLens.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(sample.time, 0.5, accuracy: 1e-6)
    }

    func testCPUCameraSampleUsesPixelSamplerEntryPointBeforeTimeAndLensSamples() {
        let sampler = CameraSampleTrackingSampler()

        let sample = makeCPUCameraSample(pixelX: 4,
                                         pixelY: 6,
                                         rasterOffset: (x: 10, y: 20),
                                         sampler: sampler,
                                         renderOptions: RenderOptions())

        XCTAssertEqual(sample.pFilm.x, 14.2, accuracy: 1e-6)
        XCTAssertEqual(sample.pFilm.y, 26.3, accuracy: 1e-6)
        XCTAssertEqual(sample.time, 0.25, accuracy: 1e-6)
        XCTAssertEqual(sample.pLens.x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(sample.pLens.y, 0.125, accuracy: 1e-6)
        XCTAssertEqual(sampler.calls, ["getPixel2D", "get1D", "get2D"])
    }

    func testFilmPixelSampleBypassesFilterFootprintForDisabledJitterPath() {
        let film = Film(resolution: (3, 3),
                        diagonal: 35,
                        filename: "disabled-jitter.exr",
                        filter: TriangleFilter(radius: SIMD2<Float>(1.5, 1.5)))

        film.addPixelSample(pixelX: 1,
                            pixelY: 1,
                            L: Spectrumf(values: [1, 0, 0, 1]))

        XCTAssertEqual(film.getPixel(x: 1, y: 1).values[0], 1.0, accuracy: 1e-6)
        XCTAssertEqual(film.getPixel(x: 0, y: 1).values[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(film.getPixel(x: 1, y: 0).values[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(film.getPixel(x: 2, y: 1).values[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(film.getPixel(x: 1, y: 2).values[0], 0.0, accuracy: 1e-6)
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

    func testPMJ02BNPixelSampleDoesNotAdvanceRegularDimensions() {
        let pixelSampler = PMJ02BNSampler(samplesPerPixel: 4, seed: 7)
        pixelSampler.startPixelSample(p: (2, 3), sampleIndex: 1, dimension: 0)
        let pixel = pixelSampler.getPixel2D()
        let afterPixel = pixelSampler.get1D()

        let regularSampler = PMJ02BNSampler(samplesPerPixel: 4, seed: 7)
        regularSampler.startPixelSample(p: (2, 3), sampleIndex: 1, dimension: 0)
        let firstRegular = regularSampler.get1D()

        XCTAssertGreaterThanOrEqual(pixel.x, 0)
        XCTAssertLessThan(pixel.x, 1)
        XCTAssertGreaterThanOrEqual(pixel.y, 0)
        XCTAssertLessThan(pixel.y, 1)
        XCTAssertEqual(afterPixel, firstRegular, accuracy: 1e-6)
    }

    func testStartPixelSampleDimensionMatchesSkippedRegularDimensions() {
        func assertMatchesSkippedDimensions(
            _ name: String,
            dimension: Int,
            skippedSamples: Int,
            makeSampler: () -> Sampler,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            let pixel = (x: 2, y: 3)
            let sampleIndex = 1
            let direct = makeSampler()
            direct.startPixelSample(p: pixel, sampleIndex: sampleIndex, dimension: dimension)
            let directSample = direct.get1D()

            let skipped = makeSampler()
            skipped.startPixelSample(p: pixel, sampleIndex: sampleIndex, dimension: 0)
            for _ in 0..<skippedSamples {
                _ = skipped.get1D()
            }
            let skippedSample = skipped.get1D()

            XCTAssertEqual(directSample, skippedSample, accuracy: 1e-6, name, file: file, line: line)
        }

        assertMatchesSkippedDimensions(
            "Halton clamps regular dimensions to 2 like PBRT",
            dimension: 5,
            skippedSamples: 3
        ) {
            HaltonSampler(samplesPerPixel: 4,
                          fullResolution: simd_int2(16, 16),
                          randomization: .none,
                          seed: 0)
        }
        assertMatchesSkippedDimensions(
            "Sobol clamps regular dimensions to 2 like PBRT",
            dimension: 5,
            skippedSamples: 3
        ) {
            SobolSampler(samplesPerPixel: 4,
                         fullResolution: (16, 16),
                         randomization: .none,
                         seed: 0)
        }
        assertMatchesSkippedDimensions(
            "PMJ02BN clamps regular dimensions to 2 like PBRT",
            dimension: 5,
            skippedSamples: 3
        ) {
            PMJ02BNSampler(samplesPerPixel: 4, seed: 7)
        }
        assertMatchesSkippedDimensions(
            "Padded Sobol starts at the requested dimension like PBRT",
            dimension: 4,
            skippedSamples: 4
        ) {
            PaddedSobolSampler(samplesPerPixel: 4, randomization: .none, seed: 1)
        }
        assertMatchesSkippedDimensions(
            "Z-Sobol starts at the requested dimension like PBRT",
            dimension: 4,
            skippedSamples: 4
        ) {
            ZSobolSampler(samplesPerPixel: 4,
                          fullResolution: (16, 16),
                          randomization: .none,
                          seed: 1)
        }
        assertMatchesSkippedDimensions(
            "Stratified starts at the requested dimension like PBRT",
            dimension: 4,
            skippedSamples: 4
        ) {
            StratifiedSampler(xSamples: 2, ySamples: 2, jitter: false, seed: 3)
        }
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

    func testGaussianFilterPreservesPBRTSigmaParameter() {
        let scene = """
        Filter "gaussian" "float xradius" [2] "float yradius" [1] "float sigma" [0.25]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(),
              let filter = parsed.scene.pixelFilter as? GaussianFilter else {
            XCTFail("Expected GaussianFilter")
            return
        }

        XCTAssertEqual(filter.radius.x, 2, accuracy: 1e-5)
        XCTAssertEqual(filter.radius.y, 1, accuracy: 1e-5)
        XCTAssertEqual(filter.sigma, 0.25, accuracy: 1e-5)
        XCTAssertEqual(filter.alpha, 8.0, accuracy: 1e-5)
    }

    func testGaussianFilterEvaluationUsesPBRTNormalizedGaussian() {
        let sigma: Float = 0.5
        let filter = GaussianFilter(radius: SIMD2<Float>(1.5, 1.5), sigma: sigma)
        let norm = 1.0 / (sqrt(2.0 * Float.pi) * sigma)
        let edge = norm * exp(-filter.alpha * 1.5 * 1.5)
        let expected = (norm - edge) * (norm - edge)

        XCTAssertEqual(filter.evaluate(p: SIMD2<Float>(0, 0)), expected, accuracy: 1e-6)
    }

    func testBoxFilterEvaluateClipsToPBRTFilterRadius() {
        let filter = BoxFilter(radius: SIMD2<Float>(0.5, 0.25))

        XCTAssertEqual(filter.evaluate(p: SIMD2<Float>(0.5, 0.25)), 1.0)
        XCTAssertEqual(filter.evaluate(p: SIMD2<Float>(0.51, 0.0)), 0.0)
        XCTAssertEqual(filter.evaluate(p: SIMD2<Float>(0.0, -0.26)), 0.0)
    }

    func testFilterIntegralsUsePBRTAnalyticValues() {
        XCTAssertEqual(BoxFilter(radius: SIMD2<Float>(0.5, 0.25)).integral, 0.5, accuracy: 1e-6)
        XCTAssertEqual(TriangleFilter(radius: SIMD2<Float>(2.0, 3.0)).integral, 36.0, accuracy: 1e-6)
        XCTAssertEqual(MitchellFilter(radius: SIMD2<Float>(2.0, 2.0)).integral, 1.0, accuracy: 1e-6)
        XCTAssertEqual(GaussianFilter(radius: SIMD2<Float>(1.5, 1.5), sigma: 0.5).integral,
                       0.9422762,
                       accuracy: 1e-5)
    }

    func testGPUFilmFilterMetadataUsesPBRTFilterIntegral() {
        let metadata = makeGPUFilmFilterMetadata(MitchellFilter(radius: SIMD2<Float>(2.0, 2.0),
                                                                B: 1.0 / 3.0,
                                                                C: 1.0 / 3.0))

        XCTAssertEqual(metadata.type, 3)
        XCTAssertEqual(metadata.integral, 1.0, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesGaussianFilterSigma() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.pixelFilter = GaussianFilter(radius: SIMD2<Float>(2.0, 1.0), sigma: 0.25)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let filter = result.builder.pixelFilter as? GaussianFilter else {
            XCTFail("Expected GaussianFilter")
            return
        }
        XCTAssertEqual(filter.radius.x, 2.0, accuracy: 1e-5)
        XCTAssertEqual(filter.radius.y, 1.0, accuracy: 1e-5)
        XCTAssertEqual(filter.sigma, 0.25, accuracy: 1e-5)
        XCTAssertEqual(filter.alpha, 8.0, accuracy: 1e-5)
    }

    func testLoomRoundTripPreservesHaltonSamplerSettings() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.sampler = HaltonSampler(samplesPerPixel: 9,
                                        fullResolution: SIMD2<Int32>(64, 32),
                                        randomization: .owen,
                                        seed: 77)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let sampler = result.builder.sampler as? HaltonSampler else {
            XCTFail("Expected HaltonSampler")
            return
        }
        XCTAssertEqual(sampler.samplesPerPixel, 9)
        XCTAssertEqual(sampler.randomization, .owen)
        XCTAssertEqual(sampler.seed, 77)
    }

    func testLoomRoundTripPreservesSobolSamplerSettings() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.sampler = SobolSampler(samplesPerPixel: 8,
                                       fullResolution: (64, 32),
                                       randomization: .permuteDigits,
                                       seed: 88)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let sampler = result.builder.sampler as? SobolSampler else {
            XCTFail("Expected SobolSampler")
            return
        }
        XCTAssertEqual(sampler.samplesPerPixel, 8)
        XCTAssertEqual(sampler.randomization, .permuteDigits)
        XCTAssertEqual(sampler.seed, 88)
    }

    func testLoomRoundTripPreservesLightSamplerStrategy() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.makeIntegrator(name: "path", params: ["lightsampler": "power"])

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()
        let scene = result.builder.build()

        XCTAssertEqual(result.builder.lightSamplerStrategy, "power")
        XCTAssertEqual(scene.renderOptions.lightSamplerStrategy, "power")
    }

    func testLoomRoundTripPreservesSPPMIntegratorSettings() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.makeIntegrator(name: "sppm",
                               params: [
                                   "photonsperiteration": 1234,
                                   "radius": Float(0.125),
                                   "alpha": Float(0.45),
                                   "seed": 91
                               ])

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()
        let scene = result.builder.build()

        XCTAssertEqual(scene.integratorName, "sppm")
        XCTAssertEqual(scene.sppmSettings.photonsPerIteration, 1234)
        XCTAssertEqual(scene.sppmSettings.initialRadius, 0.125, accuracy: 1e-6)
        XCTAssertEqual(scene.sppmSettings.alpha, 0.45, accuracy: 1e-6)
        XCTAssertEqual(scene.sppmSettings.seed, 91)
    }

    func testLoomRoundTripPreservesFunctionIntegratorSettings() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.makeIntegrator(name: "function",
                               params: [
                                   "function": "rotatedcheckerboard",
                                   "filename": "mse.txt",
                                   "imagefilename": "reference.exr",
                                   "skipbad": false
                               ])

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()
        let scene = result.builder.build()

        XCTAssertEqual(scene.integratorName, "function")
        XCTAssertEqual(scene.functionSettings.functionName, "rotatedcheckerboard")
        XCTAssertEqual(scene.functionSettings.filename, "mse.txt")
        XCTAssertEqual(scene.functionSettings.imageFilename, "reference.exr")
        XCTAssertFalse(scene.functionSettings.skipBad)
    }

    func testLoomRoundTripPreservesPlasticRemapRoughness() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.namedMaterials["plasticNoRemap"] = PlasticMaterial(
            kd: ConstantTexture(value: Spectrumf(constant: 0.25)),
            ks: ConstantTexture(value: Spectrumf(constant: 0.5)),
            roughness: ConstantTexture(value: Float(0.3)),
            remapRoughness: false
        )

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let material = result.builder.namedMaterials["plasticNoRemap"] as? PlasticMaterial else {
            XCTFail("Expected plastic material to round-trip")
            return
        }

        XCTAssertFalse(material.remapRoughness)
    }

    func testLoomRoundTripPreservesSubsurfaceMaterialTextureDependencies() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let material = SubsurfaceMaterial(
            reflectance: ConstantTexture(value: Spectrumf(values: [0.2, 0.3, 0.4, 1])),
            mfp: ConstantTexture(value: Spectrumf(values: [1.1, 1.2, 1.3, 1])),
            eta: ConstantTexture(value: Float(1.35)),
            uRoughness: ConstantTexture(value: Float(0.25)),
            vRoughness: ConstantTexture(value: Float(0.5)),
            remapRoughness: false,
            scale: 2.5
        )
        material.displacement = ConstantTexture(value: Float(0.125))
        material.alphaTexture = ConstantTexture(value: Float(0.875))
        builder.namedMaterials["skinCache"] = material

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let roundTripped = result.builder.namedMaterials["skinCache"] as? SubsurfaceMaterial else {
            XCTFail("Expected subsurface material to round-trip")
            return
        }

        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        let reflectance = roundTripped.reflectance.evaluate(si: si)
        let mfp = roundTripped.mfp.evaluate(si: si)
        XCTAssertEqual(reflectance.values[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(reflectance.values[2], 0.4, accuracy: 1e-6)
        XCTAssertEqual(mfp.values[0], 1.1, accuracy: 1e-6)
        XCTAssertEqual(mfp.values[2], 1.3, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.eta.evaluate(si: si), 1.35, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.uRoughness.evaluate(si: si), 0.25, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.vRoughness.evaluate(si: si), 0.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(roundTripped.displacement).evaluate(si: si), 0.125, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(roundTripped.alphaTexture).evaluate(si: si), 0.875, accuracy: 1e-6)
        XCTAssertFalse(roundTripped.remapRoughness)
        XCTAssertEqual(roundTripped.scale, 2.5, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesDiffuseTransmissionMaterialTextureDependencies() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let material = DiffuseTransmissionMaterial(
            reflectance: ConstantTexture(value: Spectrumf(values: [0.15, 0.25, 0.35, 1])),
            transmittance: ConstantTexture(value: Spectrumf(values: [0.45, 0.55, 0.65, 1])),
            scale: ConstantTexture(value: Float(0.75))
        )
        material.displacement = ConstantTexture(value: Float(0.05))
        material.alphaTexture = ConstantTexture(value: Float(0.95))
        builder.namedMaterials["diffuseTransmissionCache"] = material

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let roundTripped = result.builder.namedMaterials["diffuseTransmissionCache"] as? DiffuseTransmissionMaterial else {
            XCTFail("Expected diffuse transmission material to round-trip")
            return
        }

        let si = makeSurfaceInteraction(u: 0.5, v: 0.5)
        let reflectance = roundTripped.reflectance.evaluate(si: si)
        let transmittance = roundTripped.transmittance.evaluate(si: si)
        XCTAssertEqual(reflectance.values[0], 0.15, accuracy: 1e-6)
        XCTAssertEqual(reflectance.values[2], 0.35, accuracy: 1e-6)
        XCTAssertEqual(transmittance.values[0], 0.45, accuracy: 1e-6)
        XCTAssertEqual(transmittance.values[2], 0.65, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.scale.evaluate(si: si), 0.75, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(roundTripped.displacement).evaluate(si: si), 0.05, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(roundTripped.alphaTexture).evaluate(si: si), 0.95, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesMaterialNormalMap() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let material = MatteMaterial(
            kd: ConstantTexture(value: Spectrumf(constant: 0.5)),
            sigma: ConstantTexture(value: Float(0.0))
        )
        MaterialNormalMapStore.set(
            ConstantTexture(value: Spectrumf(values: [0.5, 0.5, 1.0, 1.0])),
            for: material
        )
        builder.namedMaterials["normalMapped"] = material

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let roundTripped = result.builder.namedMaterials["normalMapped"],
              let normalMap = MaterialNormalMapStore.texture(for: roundTripped) else {
            XCTFail("Expected material normal map to round-trip")
            return
        }

        let value = normalMap.evaluate(si: makeSurfaceInteraction(u: 0, v: 0))
        XCTAssertEqual(value.values[0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(value.values[1], 0.5, accuracy: 1e-6)
        XCTAssertEqual(value.values[2], 1.0, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesGridMediumHomogeneousMajorant() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let identity = Transform().m.toSIMD4x4()
        builder.namedMedia["cloudLike"] = GridMedium(
            sigma_a: Spectrumf(values: [0.1, 0.2, 0.3, 1]),
            sigma_s: Spectrumf(values: [0.4, 0.5, 0.6, 1]),
            le: Spectrumf(values: [0.01, 0.02, 0.03, 1]),
            leScale: 1.25,
            leScaleGrid: [0.5, 0.75],
            temperatureGrid: [1200, 1600],
            temperatureUsesDensityGrid: true,
            temperatureScale: 0.8,
            temperatureOffset: 273,
            g: 0.35,
            densityGrid: [0.15, 0.4],
            nx: 2,
            ny: 1,
            nz: 1,
            mediumToWorld: identity,
            worldToMedium: identity,
            scale: 2.0,
            homogeneousMajorantDensity: 1.0
        )

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let medium = result.builder.namedMedia["cloudLike"] as? GridMedium else {
            XCTFail("Expected grid medium to round-trip")
            return
        }

        XCTAssertTrue(medium.usesHomogeneousMajorant)
        XCTAssertEqual(medium.maxDensity, 2.0, accuracy: 1e-6)
        XCTAssertTrue(medium.majorantGrid.allSatisfy { abs($0 - 2.0) < 1e-6 })
        XCTAssertEqual(medium.densityGrid, [0.15, 0.4])
        XCTAssertEqual(medium.leScaleGrid, [0.5, 0.75])
        XCTAssertEqual(medium.temperatureGrid, [1200, 1600])
        XCTAssertTrue(medium.temperatureUsesDensityGrid)
        XCTAssertEqual(medium.temperatureScale, 0.8, accuracy: 1e-6)
        XCTAssertEqual(medium.temperatureOffset, 273, accuracy: 1e-6)
        XCTAssertEqual(medium.g, 0.35, accuracy: 1e-6)
        XCTAssertEqual(medium.scale, 2.0, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesMeasuredMaterialData() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let brdfData = BSDFData(
            phiI: [0, Float.pi],
            thetaI: [0, 0.5],
            wavelengths: [460, 550, 610],
            ndf: [1, 2, 3, 4],
            sigma: [0.5, 0.75],
            ndfXSize: 2,
            ndfYSize: 2,
            vndf: [0.1, 0.2, 0.3, 0.4],
            vndfXSize: 2,
            vndfYSize: 1,
            luminance: [0.6, 0.7, 0.8, 0.9],
            lumXSize: 2,
            lumYSize: 1,
            rgb: [0.2, 0.3, 0.4, 0.5, 0.6, 0.7],
            rgbXSize: 1,
            rgbYSize: 2,
            spectra: [0.11, 0.22, 0.33],
            spectraXSize: 1,
            spectraYSize: 1
        )
        builder.namedMaterials["measuredCache"] = MeasuredMaterial(filename: "fabric_spec.bsdf", brdfData: brdfData)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let material = result.builder.namedMaterials["measuredCache"] as? MeasuredMaterial else {
            XCTFail("Expected measured material to round-trip")
            return
        }

        XCTAssertEqual(material.filename, "fabric_spec.bsdf")
        XCTAssertEqual(material.brdfData.phiI, brdfData.phiI)
        XCTAssertEqual(material.brdfData.thetaI, brdfData.thetaI)
        XCTAssertEqual(material.brdfData.wavelengths, brdfData.wavelengths)
        XCTAssertEqual(material.brdfData.ndf, brdfData.ndf)
        XCTAssertEqual(material.brdfData.sigma, brdfData.sigma)
        XCTAssertEqual(material.brdfData.vndf, brdfData.vndf)
        XCTAssertEqual(material.brdfData.luminance, brdfData.luminance)
        XCTAssertEqual(material.brdfData.rgb, brdfData.rgb)
        XCTAssertEqual(material.brdfData.spectra, brdfData.spectra)
        XCTAssertEqual(material.brdfData.ndfXSize, 2)
        XCTAssertEqual(material.brdfData.spectraYSize, 1)
    }

    func testMeasuredMaterialHasStableMetadataFingerprint() {
        let brdfData = BSDFData(
            phiI: [0, Float.pi],
            thetaI: [0, 0.5],
            wavelengths: [460, 550, 610],
            ndf: [1, 2, 3, 4],
            sigma: [0.5, 0.75],
            ndfXSize: 2,
            ndfYSize: 2,
            vndf: [0.1, 0.2],
            vndfXSize: 2,
            vndfYSize: 1,
            luminance: [0.6, 0.7],
            lumXSize: 2,
            lumYSize: 1,
            rgb: [0.2, 0.3, 0.4],
            rgbXSize: 1,
            rgbYSize: 1,
            spectra: [0.11, 0.22, 0.33],
            spectraXSize: 1,
            spectraYSize: 1
        )
        let material = MeasuredMaterial(filename: "fabric_spec.bsdf", brdfData: brdfData)

        XCTAssertEqual(materialTypeName(material), "measured")
        XCTAssertTrue(materialFingerprint(material).hasPrefix("measured(fabric_spec.bsdf"))

        let props = materialProperties(material, materialName: "fabric")
        XCTAssertTrue(props.contains { $0.key == "filename" && $0.value == "fabric_spec.bsdf" })
        XCTAssertTrue(props.contains { $0.key == "wavelengthSamples" && $0.value == "3" })
    }

    func testIncludeTrailingParamsPreserveGridMediumPayload() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac_pbrt_include_medium_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let includeURL = directory.appendingPathComponent("medium.pbrt")
        let sceneURL = directory.appendingPathComponent("scene.pbrt")
        try """
        MakeNamedMedium "smoke" "string type" "uniformgrid"
            "integer nx" [2] "integer ny" [1] "integer nz" [1]
            "float density" [0.25 0.75]
            "float Lescale" [0.5 0.75]
            "float temperature" [1200 1400]
            "float temperaturescale" [0.8]
            "float temperatureoffset" [273]
        """.write(to: includeURL, atomically: true, encoding: .utf8)
        try """
        WorldBegin
        Include "medium.pbrt" "rgb sigma_a" [0.01 0.02 0.03] "rgb sigma_s" [0.4 0.5 0.6] "float g" [0.25] "float scale" [2]
        WorldEnd
        """.write(to: sceneURL, atomically: true, encoding: .utf8)

        let parser = PBRTParser(lexer: try PBRTLexer(contentsOf: sceneURL))
        let parsed = try XCTUnwrap(parser.parse())
        let medium = try XCTUnwrap(parsed.scene.namedMedia["smoke"] as? GridMedium)

        XCTAssertEqual(medium.sigma_a.values[0], 0.01, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_a.values[2], 0.03, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_s.values[0], 0.4, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_s.values[2], 0.6, accuracy: 1e-6)
        XCTAssertEqual(medium.g, 0.25, accuracy: 1e-6)
        XCTAssertEqual(medium.scale, 2.0, accuracy: 1e-6)
        XCTAssertEqual(medium.leScaleGrid, [0.5, 0.75])
        XCTAssertEqual(medium.temperatureGrid, [1200, 1400])
        XCTAssertEqual(medium.temperatureScale, 0.8, accuracy: 1e-6)
        XCTAssertEqual(medium.temperatureOffset, 273, accuracy: 1e-6)
    }

    func testIncludeTrailingParamsPreserveHomogeneousMediumEmission() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac_pbrt_include_homogeneous_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let includeURL = directory.appendingPathComponent("medium.pbrt")
        let sceneURL = directory.appendingPathComponent("scene.pbrt")
        try """
        MakeNamedMedium "mist" "string type" "homogeneous"
            "rgb Le" [0.2 0.3 0.4]
            "float Lescale" [1.5]
        """.write(to: includeURL, atomically: true, encoding: .utf8)
        try """
        WorldBegin
        Include "medium.pbrt" "rgb sigma_a" [0.01 0.02 0.03] "rgb sigma_s" [0.4 0.5 0.6] "float g" [0.2]
        WorldEnd
        """.write(to: sceneURL, atomically: true, encoding: .utf8)

        let parser = PBRTParser(lexer: try PBRTLexer(contentsOf: sceneURL))
        let parsed = try XCTUnwrap(parser.parse())
        let medium = try XCTUnwrap(parsed.scene.namedMedia["mist"] as? HomogeneousMedium)

        XCTAssertEqual(medium.sigma_a.values[0], 0.01, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_a.values[2], 0.03, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_s.values[0], 0.4, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_s.values[2], 0.6, accuracy: 1e-6)
        XCTAssertEqual(medium.le.values[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(medium.le.values[2], 0.4, accuracy: 1e-6)
        XCTAssertEqual(medium.leScale, 1.5, accuracy: 1e-6)
        XCTAssertEqual(medium.g, 0.2, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesStandaloneLightBlackbodyMetadata() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.lights.append(PointLight(pLight: Point3f(1, 2, 3),
                                         i: Spectrumf(constant: 2.0),
                                         blackbodyTemperature: 3200,
                                         blackbodyScale: 0.75))

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let light = result.builder.lights.compactMap({ $0 as? PointLight }).first else {
            XCTFail("Expected point light to round-trip")
            return
        }

        XCTAssertEqual(light.blackbodyTemperature, 3200, accuracy: 1e-6)
        XCTAssertEqual(light.blackbodyScale, 0.75, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesMeshAreaLightBlackbodyMetadata() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let mesh = TriangleMesh(nTriangles: 1,
                                nVertices: 3,
                                vertexIndices: [0, 1, 2],
                                p: [Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(0, 1, 0)])
        builder.primitives.append(MeshPrimitive(mesh: mesh,
                                                material: nil,
                                                objectToWorld: Transform(),
                                                worldToObject: Transform(),
                                                areaLightEmission: Spectrumf(constant: 1.0),
                                                areaLightTwoSided: true,
                                                areaLightBlackbodyTemperature: 4500,
                                                areaLightBlackbodyScale: 1.25))

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let meshPrimitive = result.builder.primitives.compactMap({ $0 as? MeshPrimitive }).first else {
            XCTFail("Expected mesh primitive to round-trip")
            return
        }

        XCTAssertEqual(meshPrimitive.areaLightBlackbodyTemperature, 4500, accuracy: 1e-6)
        XCTAssertEqual(meshPrimitive.areaLightBlackbodyScale, 1.25, accuracy: 1e-6)
        guard let areaLight = result.builder.lights.compactMap({ $0 as? DiffuseAreaLight }).first else {
            XCTFail("Expected mesh area light to be registered")
            return
        }
        XCTAssertEqual(areaLight.blackbodyTemperature, 4500, accuracy: 1e-6)
        XCTAssertEqual(areaLight.blackbodyScale, 1.25, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesImageInfinitePortal() throws {
        let imageURL = try makeTestEnvironmentPNG()
        defer { try? FileManager.default.removeItem(at: imageURL) }

        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let light = ImageInfiniteLight(lightToWorld: Transform(),
                                       L: Spectrumf(constant: 1),
                                       filename: imageURL.path)
        let portal = [
            Point3f(0, 0, 0),
            Point3f(2, 0, 0),
            Point3f(2, 1, 0),
            Point3f(0, 1, 0)
        ]
        light.setPortal(vertices: portal)
        builder.lights.append(light)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let roundTripped = result.builder.lights.compactMap({ $0 as? ImageInfiniteLight }).first,
              let vertices = roundTripped.portalVertices,
              let normal = roundTripped.portalNormal,
              let area = roundTripped.portalArea else {
            XCTFail("Expected image infinite portal to round-trip")
            return
        }

        XCTAssertEqual(vertices.count, 4)
        for (actual, expected) in zip(vertices, portal) {
            XCTAssertEqual(actual.x, expected.x, accuracy: 1e-6)
            XCTAssertEqual(actual.y, expected.y, accuracy: 1e-6)
            XCTAssertEqual(actual.z, expected.z, accuracy: 1e-6)
        }
        XCTAssertEqual(normal.z, 1, accuracy: 1e-6)
        XCTAssertEqual(area, 2, accuracy: 1e-6)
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

    func testLoomRoundTripPreservesProjectiveCameraScreenWindow() throws {
        let state = ParserState()
        state.cameraType = "perspective"
        state.filmResolution = (x: 100, y: 100)
        state.screenWindow = Bounds3f(Point3f(-2, -1, 0), Point3f(2, 1, 0))
        let builder = SceneBuilder(state: state)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let camera = result.camera as? PerspectiveCamera else {
            XCTFail("Expected perspective camera")
            return
        }
        let left = camera.rasterToScreen.apply(Point3f(0, 50, 0))
        let right = camera.rasterToScreen.apply(Point3f(100, 50, 0))
        XCTAssertEqual(left.x, -2, accuracy: 1e-4)
        XCTAssertEqual(right.x, 2, accuracy: 1e-4)
    }

    func testLoomRoundTripPreservesProjectiveCameraFrameAspectRatio() throws {
        let state = ParserState()
        state.cameraType = "orthographic"
        state.filmResolution = (x: 50, y: 100)
        state.frameAspectRatio = 2
        let builder = SceneBuilder(state: state)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let camera = result.camera as? OrthographicCamera else {
            XCTFail("Expected orthographic camera")
            return
        }
        let left = camera.rasterToScreen.apply(Point3f(0, 50, 0))
        let right = camera.rasterToScreen.apply(Point3f(50, 50, 0))
        XCTAssertEqual(left.x, -2, accuracy: 1e-4)
        XCTAssertEqual(right.x, 2, accuracy: 1e-4)
    }

    func testLoomRoundTripPreservesCurveShape() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let transform = Transform.translate(Vector3f(1, 2, 3))
        let curve = Curve(objectToWorld: transform,
                          worldToObject: transform.inverse(),
                          reverseOrientation: true,
                          type: "cylinder",
                          basis: "bezier",
                          p: [
                              Point3f(0, 0, 0),
                              Point3f(0, 1, 0),
                              Point3f(1, 1, 0),
                              Point3f(1, 0, 0)
                          ],
                          width: [0.1, 0.2])
        builder.primitives.append(GeometricPrimitive(shape: curve))

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let primitive = result.builder.primitives.compactMap({ $0 as? GeometricPrimitive }).first,
              let roundTripped = primitive.shape as? Curve else {
            XCTFail("Expected curve shape to round-trip")
            return
        }

        XCTAssertEqual(roundTripped.type, "cylinder")
        XCTAssertEqual(roundTripped.basis, "bezier")
        XCTAssertTrue(roundTripped.reverseOrientation)
        XCTAssertEqual(roundTripped.p.count, 4)
        XCTAssertEqual(roundTripped.p[2].x, 1, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.width, [0.1, 0.2])
        XCTAssertEqual(roundTripped.objectToWorld.m.m[0][3], 1, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.objectToWorld.m.m[1][3], 2, accuracy: 1e-6)
        XCTAssertEqual(roundTripped.objectToWorld.m.m[2][3], 3, accuracy: 1e-6)
    }

    func testLoomRoundTripPreservesCompatibilityQuadrics() throws {
        let state = ParserState()
        let builder = SceneBuilder(state: state)
        let coneTransform = Transform.translate(Vector3f(-1, 0, 0))
        let paraboloidTransform = Transform.translate(Vector3f(1, 0, 0))
        let hyperboloidTransform = Transform.translate(Vector3f(0, 2, 0))
        builder.primitives.append(GeometricPrimitive(
            shape: Cone(objectToWorld: coneTransform,
                        worldToObject: coneTransform.inverse(),
                        reverseOrientation: true,
                        radius: 0.5,
                        height: 1.75,
                        phiMax: 225)
        ))
        builder.primitives.append(GeometricPrimitive(
            shape: Paraboloid(objectToWorld: paraboloidTransform,
                              worldToObject: paraboloidTransform.inverse(),
                              reverseOrientation: true,
                              radius: 0.75,
                              zMin: 0.25,
                              zMax: 2.5,
                              phiMax: 270)
        ))
        builder.primitives.append(GeometricPrimitive(
            shape: Hyperboloid(objectToWorld: hyperboloidTransform,
                               worldToObject: hyperboloidTransform.inverse(),
                               reverseOrientation: true,
                               p1: Point3f(0.2, 0.2, -1),
                               p2: Point3f(0.5, 0.5, 1),
                               phiMax: 180)
        ))

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        let shapes = result.builder.primitives.compactMap { ($0 as? GeometricPrimitive)?.shape }
        guard shapes.count == 3,
              let cone = shapes[0] as? Cone,
              let paraboloid = shapes[1] as? Paraboloid,
              let hyperboloid = shapes[2] as? Hyperboloid else {
            XCTFail("Expected cone, paraboloid, and hyperboloid shapes to round-trip")
            return
        }

        XCTAssertTrue(cone.reverseOrientation)
        XCTAssertEqual(cone.radius, 0.5, accuracy: 1e-6)
        XCTAssertEqual(cone.height, 1.75, accuracy: 1e-6)
        XCTAssertEqual(cone.phiMax * 180 / Float.pi, 225, accuracy: 1e-4)
        XCTAssertEqual(cone.objectToWorld.m.m[0][3], -1, accuracy: 1e-6)

        XCTAssertTrue(paraboloid.reverseOrientation)
        XCTAssertEqual(paraboloid.radius, 0.75, accuracy: 1e-6)
        XCTAssertEqual(paraboloid.zMin, 0.25, accuracy: 1e-6)
        XCTAssertEqual(paraboloid.zMax, 2.5, accuracy: 1e-6)
        XCTAssertEqual(paraboloid.phiMax * 180 / Float.pi, 270, accuracy: 1e-4)
        XCTAssertEqual(paraboloid.objectToWorld.m.m[0][3], 1, accuracy: 1e-6)

        XCTAssertTrue(hyperboloid.reverseOrientation)
        XCTAssertEqual(hyperboloid.p1.x, 0.2, accuracy: 1e-6)
        XCTAssertEqual(hyperboloid.p2.z, 1, accuracy: 1e-6)
        XCTAssertEqual(hyperboloid.phiMax * 180 / Float.pi, 180, accuracy: 1e-5)
        XCTAssertEqual(hyperboloid.objectToWorld.m.m[1][3], 2, accuracy: 1e-6)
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

    func testRealisticCameraUsesLensFileFocalLengthForGPUApproximation() {
        let scene = """
        Camera "realistic"
            "string lensfile" ["dgauss.50mm.dat"]
            "float aperturediameter" [8]
            "float focusdistance" [5]
        Film "rgb" "integer xresolution" [16] "integer yresolution" [16]
        WorldBegin
        """
        let parser = PBRTParser(lexer: PBRTLexer(string: scene))
        guard let parsed = parser.parse(), let camera = parsed.camera as? RealisticCamera else {
            XCTFail("Expected realistic camera when lens file is available")
            return
        }

        let expected = 2.0 * atan((35.0 / sqrt(2.0)) / (2.0 * 50.0)) * 180.0 / Float.pi
        XCTAssertEqual(camera.approximateFOV, expected, accuracy: 1e-4)
        XCTAssertEqual(camera.apertureDiameterMM, 8, accuracy: 1e-6)
        XCTAssertEqual(camera.focusDistance, 5, accuracy: 1e-6)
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

    func testPlasticMaterialPreservesRemapRoughnessParameter() {
        guard let material = SceneBuilder(state: ParserState()).makeMaterial(
            type: "plastic",
            params: ["roughness": Float(0.3), "remaproughness": false]
        ) as? PlasticMaterial else {
            XCTFail("Expected plastic material")
            return
        }

        XCTAssertFalse(material.remapRoughness)
        XCTAssertEqual(material.roughness.evaluate(si: makeSurfaceInteraction(u: 0, v: 0)), 0.3, accuracy: 1e-6)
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

    func testBSDFFilteredSamplingReturnsNilWhenNoBxDFMatches() {
        let si = makeSurfaceInteraction(u: 0, v: 0)
        let bsdf = BSDF(si: si)
        bsdf.add(SpecularReflection(r: Spectrumf(constant: 1.0)))

        XCTAssertNil(bsdf.sample_f(woW: Vector3f(0, 0, 1),
                                   u: (0.3, 0.7),
                                   type: .transmission))
        XCTAssertEqual(bsdf.pdf(woW: Vector3f(0, 0, 1),
                                wiW: Vector3f(0, 0, 1),
                                type: .transmission),
                       0)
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

    // pbrt-v4 reflectances are relative to the D65 white of the RGB colour space, so a
    // flat spectrum must become a neutral grey of the same value.
    func testFlatSpectrumReflectanceConvertsToNeutralGrey() {
        let rgb = Spectrumf.fromInterleavedSpectrum([300, 0.5, 800, 0.5])
        XCTAssertEqual(rgb.values[0], 0.5, accuracy: 0.01)
        XCTAssertEqual(rgb.values[1], 0.5, accuracy: 0.01)
        XCTAssertEqual(rgb.values[2], 0.5, accuracy: 0.01)
    }

    // pbrt-v4 divides a light's spectrum by its own photometric value, so only the
    // chromaticity survives: the RGB we hand to the GPU has unit luminance at any scale.
    func testSpectrumIlluminantHasUnitLuminanceRegardlessOfMagnitude() {
        let small = Spectrumf.illuminantFromInterleavedSpectrum([400, 0, 500, 8, 600, 15.6, 700, 18.4])
        let large = Spectrumf.illuminantFromInterleavedSpectrum([400, 0, 500, 800, 600, 1560, 700, 1840])
        func luminance(_ s: Spectrumf) -> Float {
            0.2126 * s.values[0] + 0.7152 * s.values[1] + 0.0722 * s.values[2]
        }
        XCTAssertEqual(luminance(small), 1.0, accuracy: 0.01)
        XCTAssertEqual(luminance(large), 1.0, accuracy: 0.01)
        XCTAssertEqual(small.values[0], large.values[0], accuracy: 1e-3)
        XCTAssertGreaterThan(small.values[0], small.values[2])

        guard let d65 = Spectrumf.getNamedIlluminant("stdillum-D65") else {
            XCTFail("stdillum-D65 should be a known illuminant")
            return
        }
        XCTAssertEqual(d65.values[0], 1.0, accuracy: 0.02)
        XCTAssertEqual(d65.values[1], 1.0, accuracy: 0.02)
        XCTAssertEqual(d65.values[2], 1.0, accuracy: 0.02)
    }
}
