import XCTest
@testable import mac_pbrt

final class MeasuredBRDFDedupTests: XCTestCase {
    func testMeasuredBRDFCacheKeySeparatesSameShapeDifferentContent() {
        let first = MeasuredMaterial(
            filename: "fabric_a.bsdf",
            brdfData: makeMeasuredBRDFData(rgb: [0.2, 0.3, 0.4])
        )
        let second = MeasuredMaterial(
            filename: "fabric_b.bsdf",
            brdfData: makeMeasuredBRDFData(rgb: [0.7, 0.6, 0.5])
        )

        XCTAssertNotEqual(
            WavefrontIntegrator.measuredBRDFCacheKey(for: first),
            WavefrontIntegrator.measuredBRDFCacheKey(for: second)
        )
    }

    func testMeasuredBRDFCacheKeyIncludesSourceIdentityForSameContent() {
        let brdfData = makeMeasuredBRDFData(rgb: [0.2, 0.3, 0.4])
        let first = MeasuredMaterial(filename: "catalog/fabric_a.bsdf", brdfData: brdfData)
        let second = MeasuredMaterial(filename: "catalog/fabric_b.bsdf", brdfData: brdfData)

        XCTAssertNotEqual(
            WavefrontIntegrator.measuredBRDFCacheKey(for: first),
            WavefrontIntegrator.measuredBRDFCacheKey(for: second)
        )
    }

    func testMeasuredBRDFBuilderExpandsMinimalGridsInsteadOfTrapping() {
        let data = BSDFData(
            phiI: [0.0],
            thetaI: [0.0],
            wavelengths: [],
            ndf: [1.0],
            sigma: [1.0],
            ndfXSize: 1,
            ndfYSize: 1,
            vndf: [1.0],
            vndfXSize: 1,
            vndfYSize: 1,
            luminance: [1.0],
            lumXSize: 1,
            lumYSize: 1,
            rgb: [0.5],
            rgbXSize: 1,
            rgbYSize: 1,
            spectra: [],
            spectraXSize: 0,
            spectraYSize: 0
        )

        let gpuData = MeasuredBRDFBuilder.build(from: data)

        XCTAssertEqual(gpuData.header.ndfXSize, 2)
        XCTAssertEqual(gpuData.header.ndfYSize, 2)
        XCTAssertEqual(gpuData.header.rgbXSize, 2)
        XCTAssertEqual(gpuData.header.rgbYSize, 2)
        XCTAssertFalse(gpuData.floatData.isEmpty)
    }

    private func makeMeasuredBRDFData(rgb: [Float]) -> BSDFData {
        BSDFData(
            phiI: [0.0, Float.pi],
            thetaI: [0.0, 0.5],
            wavelengths: [460.0, 550.0, 610.0],
            ndf: [1.0, 2.0, 3.0, 4.0],
            sigma: [0.5, 0.75],
            ndfXSize: 2,
            ndfYSize: 2,
            vndf: [0.1, 0.2, 0.3, 0.4],
            vndfXSize: 2,
            vndfYSize: 2,
            luminance: [0.6, 0.7, 0.8, 0.9],
            lumXSize: 2,
            lumYSize: 2,
            rgb: rgb,
            rgbXSize: 1,
            rgbYSize: 1,
            spectra: [0.11, 0.22, 0.33],
            spectraXSize: 1,
            spectraYSize: 1
        )
    }
}
