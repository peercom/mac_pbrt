import XCTest
@testable import mac_pbrt

final class PLYParserTests: XCTestCase {
    func testParseBMWMesh() throws {
        let url = URL(fileURLWithPath: "/Users/holgervonameln/Downloads/pbrt-v4-scenes-master/bmw-m6/geometry/mesh_00095.ply")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("External PLY fixture not available at \(url.path)")
        }
        let mesh = PLYParser.parse(url: url)
        XCTAssertNotNil(mesh)
        
        if let m = mesh {
            print("Successfully parsed mesh! Triangles: \(m.nTriangles), Vertices: \(m.nVertices)")
            XCTAssertGreaterThan(m.nTriangles, 0)
            XCTAssertGreaterThan(m.nVertices, 0)
        }
    }
}
