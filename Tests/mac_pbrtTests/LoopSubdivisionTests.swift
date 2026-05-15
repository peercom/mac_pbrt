import XCTest
@testable import mac_pbrt

final class LoopSubdivisionTests: XCTestCase {
    func testRejectsOutOfRangeIndices() {
        let mesh = loopSubdivide(
            nLevels: 1,
            indices: [0, 1, 3],
            points: [
                Point3f(0, 0, 0),
                Point3f(1, 0, 0),
                Point3f(0, 1, 0)
            ],
            reverseOrientation: false
        )

        XCTAssertEqual(mesh.nTriangles, 0)
        XCTAssertTrue(mesh.vertexIndices.isEmpty)
        XCTAssertTrue(mesh.p.isEmpty)
    }

    func testRejectsDegenerateFaces() {
        let mesh = loopSubdivide(
            nLevels: 1,
            indices: [0, 1, 1],
            points: [
                Point3f(0, 0, 0),
                Point3f(1, 0, 0)
            ],
            reverseOrientation: false
        )

        XCTAssertEqual(mesh.nTriangles, 0)
    }

    func testRejectsNonManifoldEdges() {
        let mesh = loopSubdivide(
            nLevels: 1,
            indices: [
                0, 1, 2,
                1, 0, 3,
                0, 1, 4
            ],
            points: [
                Point3f(0, 0, 0),
                Point3f(1, 0, 0),
                Point3f(0, 1, 0),
                Point3f(0, -1, 0),
                Point3f(0.5, 0, 1)
            ],
            reverseOrientation: false
        )

        XCTAssertEqual(mesh.nTriangles, 0)
    }

    func testUnusedVerticesDoNotCrashSubdivision() {
        let mesh = loopSubdivide(
            nLevels: 1,
            indices: [0, 1, 2],
            points: [
                Point3f(0, 0, 0),
                Point3f(1, 0, 0),
                Point3f(0, 1, 0),
                Point3f(100, 100, 100)
            ],
            reverseOrientation: false
        )

        XCTAssertEqual(mesh.nTriangles, 4)
        XCTAssertEqual(mesh.vertexIndices.count, 12)
        XCTAssertFalse(mesh.p.contains { $0.x == 100 && $0.y == 100 && $0.z == 100 })
    }
}
