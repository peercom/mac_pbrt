import XCTest
@testable import mac_pbrt

final class PLYParserTests: XCTestCase {
    func testParseCheckedInQuadFixture() throws {
        let mesh = try XCTUnwrap(PLYParser.parse(url: fixtureURL("simple_quad.ply")))

        XCTAssertEqual(mesh.nTriangles, 2)
        XCTAssertEqual(mesh.nVertices, 4)
        XCTAssertEqual(mesh.vertexIndices, [0, 1, 2, 0, 2, 3])
        XCTAssertEqual(mesh.p.count, 4)
        XCTAssertEqual(mesh.n?.count, 4)
        XCTAssertEqual(mesh.uv?.count, 4)
    }

    private func fixtureURL(_ filename: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ply")
            .appendingPathComponent(filename)
    }
}
