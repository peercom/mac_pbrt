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

    private func writeASCIIPLY(vertices: [[Float]], faces: [[Int]]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ply")
        var text = "ply\nformat ascii 1.0\nelement vertex \(vertices.count)\n"
        text += "property float x\nproperty float y\nproperty float z\n"
        text += "element face \(faces.count)\nproperty list uchar int vertex_indices\nend_header\n"
        for v in vertices { text += v.map { String($0) }.joined(separator: " ") + "\n" }
        for f in faces { text += "\(f.count) " + f.map { String($0) }.joined(separator: " ") + "\n" }
        try Data(text.utf8).write(to: url)
        return url
    }

    /// pbrt-v4 turns a four-sided face into a bilinear patch: a twisted quad is a curved
    /// surface with its own normals and (u, v), not two flat triangles.
    func testTwistedQuadBecomesBilinearPatchGrid() throws {
        let url = try writeASCIIPLY(vertices: [[0, 0, 0], [1, 0, 0], [1, 1, 1], [0, 1, 0]],
                                    faces: [[0, 1, 2, 3]])
        defer { try? FileManager.default.removeItem(at: url) }
        let mesh = try XCTUnwrap(PLYParser.parse(url: url))
        XCTAssertGreaterThan(mesh.nTriangles, 2)
        let uv = try XCTUnwrap(mesh.uv)
        let n = try XCTUnwrap(mesh.n)
        XCTAssertEqual(uv.count, mesh.p.count)
        XCTAssertEqual(n.count, mesh.p.count)
        // Every generated vertex lies on p(u,v) = (u, v, u v) and carries the patch normal.
        for i in 4..<mesh.p.count {
            let (u, v) = (uv[i].u, uv[i].v)
            XCTAssertEqual(mesh.p[i].x, u, accuracy: 1e-5)
            XCTAssertEqual(mesh.p[i].y, v, accuracy: 1e-5)
            XCTAssertEqual(mesh.p[i].z, u * v, accuracy: 1e-5)
            let length = (v * v + u * u + 1).squareRoot()
            XCTAssertEqual(n[i].x, -v / length, accuracy: 1e-4)
            XCTAssertEqual(n[i].y, -u / length, accuracy: 1e-4)
            XCTAssertEqual(n[i].z, 1 / length, accuracy: 1e-4)
        }
        // A displaced mesh keeps pbrt's plain two-triangle split.
        let split = try XCTUnwrap(PLYParser.parse(url: url, quadsAsPatches: false))
        XCTAssertEqual(split.vertexIndices, [0, 1, 2, 0, 2, 3])
        XCTAssertNil(split.uv)
    }

    func testFlatQuadWithoutUVGetsPatchParameterisation() throws {
        let url = try writeASCIIPLY(vertices: [[0, 0, 0], [2, 0, 0], [2, 1, 0], [0, 1, 0], [5, 5, 5]],
                                    faces: [[0, 1, 2, 3], [0, 1, 4]])
        defer { try? FileManager.default.removeItem(at: url) }
        let mesh = try XCTUnwrap(PLYParser.parse(url: url))
        XCTAssertEqual(mesh.nTriangles, 3)
        let uv = try XCTUnwrap(mesh.uv)
        // The triangle keeps "no uv"; the quad's own corners carry (0,0), (1,0), (0,1), (1,1)
        // in pbrt's patch order (face corners 0, 1, 3, 2).
        XCTAssertLessThan(uv[0].u, -1.0e29)
        let corners = Array(uv[5..<9])
        XCTAssertEqual(corners.map { $0.u }, [0, 1, 0, 1])
        XCTAssertEqual(corners.map { $0.v }, [0, 0, 1, 1])
        XCTAssertEqual(mesh.p[7].x, 0)
        XCTAssertEqual(mesh.p[7].y, 1)
    }

    /// pbrt-v4 ignores faces that are neither triangles nor quads.
    func testFacesWithMoreThanFourVerticesAreIgnored() throws {
        let url = try writeASCIIPLY(vertices: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0.5, 1.5, 0], [0, 1, 0]],
                                    faces: [[0, 1, 2, 3, 4], [0, 1, 2]])
        defer { try? FileManager.default.removeItem(at: url) }
        let mesh = try XCTUnwrap(PLYParser.parse(url: url))
        XCTAssertEqual(mesh.vertexIndices, [0, 1, 2])
    }

    /// pbrt-v4 makes every face of the file a shape of its own; an area light's "power"
    /// is spread over each of them, so the parser reports which triangles form a face.
    func testTrianglesPerFaceFollowFileFaces() throws {
        let url = try writeASCIIPLY(vertices: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [2, 0, 0]],
                                    faces: [[0, 1, 2, 3], [1, 4, 2]])
        defer { try? FileManager.default.removeItem(at: url) }
        let parsed = try XCTUnwrap(PLYParser.parseWithFaces(url: url))
        XCTAssertEqual(parsed.trianglesPerFace.count, 2)
        XCTAssertEqual(parsed.trianglesPerFace.first, 1, "the triangle comes first")
        XCTAssertEqual(parsed.trianglesPerFace.reduce(0, +), parsed.mesh.nTriangles)

        let quad = parsed.mesh.subMesh(firstTriangle: 1, triangleCount: parsed.trianglesPerFace[1])
        XCTAssertEqual(quad.nTriangles, parsed.trianglesPerFace[1])
        XCTAssertEqual(quad.vertexIndices.max(), quad.p.count - 1)
        XCTAssertFalse(quad.p.contains { $0.x > 1 }, "the quad's piece holds none of the triangle's own vertices")
    }

    private func fixtureURL(_ filename: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ply")
            .appendingPathComponent(filename)
    }
}
