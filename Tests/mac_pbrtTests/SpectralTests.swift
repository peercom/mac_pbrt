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
}
