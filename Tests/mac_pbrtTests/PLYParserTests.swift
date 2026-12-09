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

    func testFaceConnectivityUsesTheNamedListInEitherOrder() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ply")
        defer { try? FileManager.default.removeItem(at: url) }
        for binary in [false, true] {
            for connectivityFirst in [false, true] {
                let properties = ["property list uchar uchar vertex_index", "property list uchar float texcoord"]
                let ordered = connectivityFirst ? properties : Array(properties.reversed())
                let format = binary ? "binary_little_endian" : "ascii"
                var data = Data("""
                ply
                format \(format) 1.0
                element vertex 3
                property uchar x
                property uchar y
                property uchar z
                element face 1
                \(ordered.joined(separator: "\n"))
                end_header

                """.utf8)
                if binary {
                    data.append(contentsOf: [0,0,0, 1,0,0, 0,1,0])
                    let face = Data([3,0,1,2])
                    let other = Data([3]) + Data(repeating: 0, count: 12)
                    data += connectivityFirst ? face + other : other + face
                } else {
                    data += Data("0 0 0\n1 0 0\n0 1 0\n".utf8)
                    data += Data((connectivityFirst ? "3 0 1 2 3 0.1 0.2 0.3\n" : "3 0.1 0.2 0.3 3 0 1 2\n").utf8)
                }
                try data.write(to: url)
                XCTAssertEqual(try XCTUnwrap(PLYParser.parse(url: url)).vertexIndices, [0, 1, 2])
            }
        }
    }

    func testPackedFloatVerticesPreserveNormalsAndUVsAndRejectTruncation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ply")
        defer { try? FileManager.default.removeItem(at: url) }
        let fields = ["x", "y", "z", "nx", "ny", "nz", "s", "t"]
        var data = Data("""
        ply
        format binary_little_endian 1.0
        element vertex 3
        \(fields.map { "property float " + $0 }.joined(separator: "\n"))
        element face 1
        property list uchar uchar vertex_indices
        end_header

        """.utf8)
        let headerSize = data.count
        for i in 0..<3 {
            for value: Float in [Float(i), -2, 0.125, 0, 1, 0, 0.25, 0.75] {
                withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        data.append(contentsOf: [3, 0, 1, 2])
        try data.write(to: url)
        let mesh = try XCTUnwrap(PLYParser.parse(url: url))
        XCTAssertEqual(mesh.p[2].x, 2)
        XCTAssertEqual(mesh.p[2].y, -2)
        XCTAssertEqual(mesh.p[2].z, 0.125)
        XCTAssertEqual(mesh.n?[2].y, 1)
        XCTAssertEqual(mesh.uv?[2].u, 0.25)
        XCTAssertEqual(mesh.uv?[2].v, 0.75)
        XCTAssertEqual(mesh.vertexIndices, [0, 1, 2])
        try data.prefix(headerSize + 3 * 32 - 1).write(to: url)
        XCTAssertNil(PLYParser.parse(url: url))
    }

    private func fixtureURL(_ filename: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ply")
            .appendingPathComponent(filename)
    }
}
