import XCTest
import simd
@testable import mac_pbrt

final class SpectralTests: XCTestCase {
    
    func testRGBToSpectrumTableBounds() {
        let table = RGBToSpectrumTable.shared
        XCTAssertEqual(table.res, 64)
        
        // Test neutral grey
        let pNeutral = table(simd_float3(0.5, 0.5, 0.5))
        // Uniform color should have c0=0, c1=0, and c2=0.
        XCTAssertEqual(pNeutral.c0, 0.0, accuracy: 1e-5)
        XCTAssertEqual(pNeutral.c1, 0.0, accuracy: 1e-5)
        XCTAssertEqual(pNeutral.c2, 0.0, accuracy: 1e-5)
        let evalNeutral = pNeutral.evaluate(lambda: 500)
        XCTAssertEqual(evalNeutral, 0.5, accuracy: 1e-5)
        
        // Test pure white
        let pWhite = table(simd_float3(1.0, 1.0, 1.0))
        let evalWhite = pWhite.evaluate(lambda: 500)
        XCTAssertEqual(evalWhite, 1.0, accuracy: 1e-5) // c2 will be inf or very large
        
        // Test pure black
        let pBlack = table(simd_float3(0.0, 0.0, 0.0))
        let evalBlack = pBlack.evaluate(lambda: 500)
        XCTAssertEqual(evalBlack, 0.0, accuracy: 1e-5)
    }
    
    func testRGBSigmoidPolynomialPeak() {
        let table = RGBToSpectrumTable.shared
        
        // Test pure Red
        let pRed = table(simd_float3(1.0, 0.0, 0.0))
        
        // Red should have high energy at long wavelengths (700nm) and low at short (400nm)
        let redAt400 = pRed.evaluate(lambda: 400)
        let redAt700 = pRed.evaluate(lambda: 700)
        
        XCTAssertTrue(redAt700 > redAt400)
        XCTAssertTrue((0.0...1.0).contains(redAt400))
        XCTAssertTrue((0.0...1.0).contains(redAt700))
        
        // Test pure Blue
        let pBlue = table(simd_float3(0.0, 0.0, 1.0))
        let blueAt400 = pBlue.evaluate(lambda: 400)
        let blueAt700 = pBlue.evaluate(lambda: 700)
        
        XCTAssertTrue(blueAt400 > blueAt700)
        XCTAssertTrue((0.0...1.0).contains(blueAt400))
        XCTAssertTrue((0.0...1.0).contains(blueAt700))
    }

    func testRGBToSpectrumTableRejectsTruncatedPayload() {
        XCTAssertThrowsError(try RGBToSpectrumTable(data: Data([0x40, 0x00, 0x00])))
    }

    func testRGBToSpectrumTableRejectsInvalidResolution() {
        var invalidResolution = Int32(1)
        let payload = Data(bytes: &invalidResolution, count: MemoryLayout<Int32>.size)

        XCTAssertThrowsError(try RGBToSpectrumTable(data: payload)) { error in
            guard case RGBToSpectrumTable.LoadError.invalidResolution = error else {
                return XCTFail("Expected invalidResolution, got \(error)")
            }
        }
    }

    func testSampledValuesOutOfRangeAccessClampsInsteadOfTerminating() {
        var values = SampledValues<Float>([1, 2, 3, 4])

        XCTAssertEqual(values[-1], 1, accuracy: 1e-6)
        XCTAssertEqual(values[4], 4, accuracy: 1e-6)

        values[-20] = 10
        values[99] = 40

        XCTAssertEqual(values[0], 10, accuracy: 1e-6)
        XCTAssertEqual(values[3], 40, accuracy: 1e-6)
    }

    func testEmissionSpectrumRegistryTabulatesPerNanometre() throws {
        // A blue step: 1 up to 500 nm, 0 from 510 nm on.
        let step: [Float] = [300, 1, 500, 1, 510, 0, 800, 0]
        let first = try XCTUnwrap(Spectrumf.registerEmissionSpectrum(pairs: step))
        let again = try XCTUnwrap(Spectrumf.registerEmissionSpectrum(pairs: step))
        XCTAssertLessThanOrEqual(first.code, -1)
        XCTAssertEqual(first.code, again.code)

        let table = try XCTUnwrap(Spectrumf.emissionSpectrumTable(forCode: first.code))
        XCTAssertEqual(table.count, Spectrumf.emissionTableSampleCount)
        XCTAssertEqual(table[0], 1, accuracy: 1e-6)          // 360 nm
        XCTAssertEqual(table[505 - 360], 0.5, accuracy: 1e-4)
        XCTAssertEqual(table[600 - 360], 0, accuracy: 1e-6)
        XCTAssertEqual(table[830 - 360], 0, accuracy: 1e-6)  // beyond the tabulated range

        // pbrt-v4 SpectrumToPhotometric: the sum of Y(lambda) * s(lambda) per nanometre.
        let cie = try XCTUnwrap(Spectrumf.cieTables)
        var expected: Float = 0
        for i in 0..<table.count { expected += table[i] * cie.y[i] }
        XCTAssertEqual(first.photometric, expected, accuracy: expected * 1e-5)

        XCTAssertNil(Spectrumf.registerEmissionSpectrum(pairs: [300, 0, 800, 0]))
        XCTAssertNil(Spectrumf.emissionSpectrumTable(forCode: 6500))
    }

    func testLightAndCameraEdgeCasesFollowPBRT() throws {
        let scene = """
        Film "rgb" "integer xresolution" [32] "integer yresolution" [32]
        Camera "perspective" "float fov" [40] "float screenwindow" [1 -1 -1 1]
        WorldBegin
        LightSource "infinite" "rgb L" [6 5 4] "point3 portal" [-1 4 0  1 4 0  1 4 2  -1 4 2]
        LightSource "point" "rgb I" [2 2 2] "float power" [0]
        LightSource "spot" "spectrum I" [300 1 500 1 510 0 800 0] "float scale" [3]
        WorldEnd
        """
        let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: scene)).parse())

        // A reversed screen window mirrors the image; its corners stay as written.
        let camera = try XCTUnwrap(parsed.camera as? PerspectiveCamera)
        XCTAssertEqual(camera.screenWindow.pMin.x, 1, accuracy: 1e-6)
        XCTAssertEqual(camera.screenWindow.pMax.x, -1, accuracy: 1e-6)

        // "L" with a portal is a one-colour image light seen through the portal.
        let portalLight = try XCTUnwrap(parsed.scene.lights.compactMap { $0 as? ImageInfiniteLight }.first)
        XCTAssertEqual(portalLight.portalVertices?.count, 4)
        XCTAssertEqual(portalLight.resolution.x, 1)
        XCTAssertEqual(portalLight.imagePixels.first?.x ?? 0, 6, accuracy: 1e-5)
        XCTAssertEqual(portalLight.imagePixels.first?.z ?? 0, 4, accuracy: 1e-5)

        // A power of zero is ignored, leaving the intensity as written.
        let point = try XCTUnwrap(parsed.scene.lights.compactMap { $0 as? PointLight }.first)
        XCTAssertEqual(point.i.values[0], 2 / 10567.084, accuracy: 1e-8)

        // A tabulated spectrum is emitted per wavelength, scaled by its own photometric integral.
        let spot = try XCTUnwrap(parsed.scene.lights.compactMap { $0 as? SpotLight }.first)
        let table = try XCTUnwrap(Spectrumf.registerEmissionSpectrum(pairs: [300, 1, 500, 1, 510, 0, 800, 0]))
        XCTAssertEqual(spot.blackbodyTemperature, table.code)
        XCTAssertEqual(spot.blackbodyScale, 3 / table.photometric, accuracy: 3 / table.photometric * 1e-5)
    }
}
