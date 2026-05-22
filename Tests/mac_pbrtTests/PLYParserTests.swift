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

    func testMalformedAsciiScalarDoesNotTerminateParsing() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("malformed_ascii_scalar_\(UUID().uuidString).ply")
        let ply = """
        ply
        format ascii 1.0
        element vertex 3
        property float x
        property float y
        property float z
        element face 1
        property list uchar int vertex_indices
        end_header
        bad 0 0
        1 0 0
        0 1 0
        3 0 1 2
        """
        try ply.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let mesh = try XCTUnwrap(PLYParser.parse(url: url))

        XCTAssertEqual(mesh.nTriangles, 1)
        XCTAssertEqual(mesh.p[0].x, 0)
    }

    private func fixtureURL(_ filename: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ply")
            .appendingPathComponent(filename)
    }
}
