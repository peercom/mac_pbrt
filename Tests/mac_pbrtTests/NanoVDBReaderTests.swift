import XCTest
import simd
@testable import mac_pbrt

final class NanoVDBReaderTests: XCTestCase {
    func testSparseLeafOriginsInsidePositiveAndNegativeBlocks() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/volume")
        // The reference writer placed adjacent values of 1 and 2 inside one
        // positive leaf and across the -9/-8 boundary in two negative leaves.
        for file in ["sparse-pair.nvdb", "sparse-negative.nvdb"] {
            let grids = NanoVDBReader.readGrids(url: fixtures.appendingPathComponent(file), names: ["density"])
            let density = try XCTUnwrap(grids["density"])
            XCTAssertEqual(density.densityGrid, [1, 2], file)
        }
    }

    func testMultiGridSegmentWithShiftedTemperatureField() throws {
        // Written by NanoVDB io::writeGrids with ZIP and two GridBuilder float grids.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/volume/two-grids.nvdb")
        let grids = NanoVDBReader.readGrids(url: url, names: ["density", "temperature"])
        let density = try XCTUnwrap(grids["density"])
        let temperature = try XCTUnwrap(grids["temperature"])
        XCTAssertEqual([density.nx, density.ny, density.nz], [4, 4, 4])
        XCTAssertEqual(density.densityGrid, (0..<64).map { Float(1 + $0 % 4) })
        XCTAssertEqual(density.maxDensity, 4)
        XCTAssertEqual(temperature.densityGrid, density.densityGrid)

        let state = ParserState()
        let builder = SceneBuilder(state: state)
        builder.makeNamedMedium(name: "smoke", params: ["type": "nanovdb", "filename": url.path])
        let smoke = try XCTUnwrap(builder.namedMedia["smoke"] as? GridMedium)
        let mapping = try XCTUnwrap(smoke.temperatureMapping)
        // The temperature lattice starts one voxel to the right of density.
        let uvw = mapping.mediumToTexture * SIMD4<Float>(0, 0, 0, 1)
        XCTAssertEqual(uvw.x, -0.5 / Float(temperature.nx), accuracy: 1e-6)
        XCTAssertEqual(uvw.y, 0.5 / Float(temperature.ny), accuracy: 1e-6)

        let saved = LoomWriter(builder: builder, state: state).write()
        let decoded = try LoomReader(data: saved).read()
        let restored = try XCTUnwrap(decoded.builder.namedMedia["smoke"] as? GridMedium)
        let restoredMapping = try XCTUnwrap(restored.temperatureMapping)
        XCTAssertEqual(restoredMapping.dimensions, mapping.dimensions)
        XCTAssertTrue(simd_equal(restoredMapping.mediumToTexture, mapping.mediumToTexture))
        XCTAssertEqual(restored.temperatureGrid, smoke.temperatureGrid)

        builder.makeNamedMedium(name: "cold", params: [
            "type": "nanovdb", "filename": url.path, "temperaturename": "absent", "temperaturescale": Float(5500)
        ])
        let cold = try XCTUnwrap(builder.namedMedia["cold"] as? GridMedium)
        XCTAssertTrue(cold.temperatureGrid.isEmpty)
        XCTAssertFalse(cold.temperatureUsesDensityGrid)
    }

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

    func testMatchbulbNanoVDBStoresDensityAndTemperatureGridStreams() throws {
        let url = URL(fileURLWithPath: "/Users/holgervonameln/Downloads/pbrt-v4-volumes-main/scenes/matchbulb/geometry/flame-RENDER-0.64.nvdb")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Matchbulb NanoVDB asset is not available on this machine.")
        }

        let density = try XCTUnwrap(NanoVDBReader.readAndDensify(url: url, gridName: "density"))
        let temperature = try XCTUnwrap(NanoVDBReader.readAndDensify(url: url, gridName: "temperature"))

        XCTAssertGreaterThan(density.maxDensity, 0.01)
        XCTAssertTrue(density.densityGrid.contains { $0 > 0.01 })
        // PBRT/NanoVDB samples stored leaf values via getValue(), even when
        // the active mask bit is off. Matchbulb uses that representation for
        // part of the flame/smoke density field; gating by the active mask
        // dropped this voxel and made the smoke visibly under-defined.
        let inactivePositiveDensityIndex = 85 + density.nx * (37 + density.ny * 105)
        XCTAssertEqual(density.densityGrid[inactivePositiveDensityIndex], 5.0, accuracy: 0.0001)
        XCTAssertEqual(temperature.nx, density.nx)
        XCTAssertEqual(temperature.ny, density.ny)
        XCTAssertEqual(temperature.nz, density.nz)
        XCTAssertGreaterThan(temperature.maxDensity, 0.9)
        XCTAssertLessThan(temperature.maxDensity, 1.0)
    }

    func testSceneBuilderPreservesNanoVDBTemperatureEmissionParameters() throws {
        let url = URL(fileURLWithPath: "/Users/holgervonameln/Downloads/pbrt-v4-volumes-main/scenes/matchbulb/geometry/flame-RENDER-0.64.nvdb")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Matchbulb NanoVDB asset is not available on this machine.")
        }

        let builder = SceneBuilder(state: ParserState())
        builder.makeNamedMedium(name: "flame", params: [
            "type": "nanovdb",
            "filename": url.path,
            "sigma_a": Spectrumf(values: [0.05, 0.05, 0.05, 1]),
            "sigma_s": Spectrumf(values: [2, 2, 2, 1]),
            "Lescale": Float(1.25),
            "temperaturescale": Float(5500),
            "temperatureoffset": Float(0.01)
        ])

        let medium = try XCTUnwrap(builder.namedMedia["flame"] as? GridMedium)
        XCTAssertEqual(medium.temperatureGrid.count, medium.densityGrid.count)
        XCTAssertFalse(medium.temperatureUsesDensityGrid)
        XCTAssertGreaterThan(medium.temperatureGrid.max() ?? 0, 0.9)
        XCTAssertLessThan(medium.temperatureGrid.max() ?? 0, 1.0)
        XCTAssertEqual(medium.leScale, 1.25, accuracy: 1e-6)
        XCTAssertEqual(medium.temperatureScale, 5500, accuracy: 1e-6)
        XCTAssertEqual(medium.temperatureOffset, 0.01, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_a.values[0], 0.05, accuracy: 1e-6)
        XCTAssertEqual(medium.sigma_s.values[0], 2.0, accuracy: 1e-6)
    }
}
