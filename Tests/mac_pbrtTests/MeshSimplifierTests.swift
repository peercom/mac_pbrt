import XCTest
@testable import mac_pbrt

final class MeshSimplifierTests: XCTestCase {
    func testSimplifySkipsMalformedIndexBufferWithoutCrashing() {
        let mesh = TriangleMesh(nTriangles: 2,
                                nVertices: 4,
                                vertexIndices: [0, 1, 2, 0, 1, 99],
                                p: [
                                    Point3f(0, 0, 0),
                                    Point3f(1, 0, 0),
                                    Point3f(0, 1, 0),
                                    Point3f(1, 1, 0)
                                ])

        let simplified = simplifyMesh(mesh, targetTriangles: 1)

        XCTAssertTrue(simplified === mesh)
    }

    func testSimplifyTreatsShortAttributeArraysAsAbsent() {
        let mesh = TriangleMesh(nTriangles: 2,
                                nVertices: 4,
                                vertexIndices: [0, 1, 2, 1, 3, 2],
                                p: [
                                    Point3f(0, 0, 0),
                                    Point3f(1, 0, 0),
                                    Point3f(0, 1, 0),
                                    Point3f(1, 1, 0)
                                ],
                                n: [Normal3f(0, 1, 0)],
                                uv: [(u: 0, v: 0)])

        let simplified = simplifyMesh(mesh, targetTriangles: 1)

        XCTAssertNil(simplified.n)
        XCTAssertNil(simplified.uv)
    }
}
