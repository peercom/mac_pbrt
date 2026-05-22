import XCTest
@testable import mac_pbrt

final class NanoVDBReaderTests: XCTestCase {
    func testDisneyCloudDensifiesActiveLeafTiles() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let url = root.appendingPathComponent("test_scenes/full scenes/disney-cloud/wdas_cloud_quarter.nvdb")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Disney cloud NanoVDB asset is not available in this checkout.")
        }

        let result = try XCTUnwrap(NanoVDBReader.readAndDensify(url: url, gridName: "density"))

        XCTAssertEqual(result.nx, 249)
        XCTAssertEqual(result.ny, 169)
        XCTAssertEqual(result.nz, 307)
        XCTAssertEqual(result.maxDensity, 1.0, accuracy: 0.0001)

        // PBRT/NanoVDB reports the first active leaf tile at index coordinate
        // (-144, -16, -24), with constant density 0.5. The dense import uses
        // PBRT's active bbox [-261, -81, -358] and 2x max-pooling.
        let gx = 58
        let gy = 32
        let gz = 167
        let value = result.densityGrid[gx + result.nx * (gy + result.ny * gz)]
        XCTAssertEqual(value, 0.5, accuracy: 0.0001)
    }
}
