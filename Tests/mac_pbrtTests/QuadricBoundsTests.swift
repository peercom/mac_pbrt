import XCTest
@testable import mac_pbrt

final class QuadricBoundsTests: XCTestCase {
    func testQuadricBounds() throws {
        let id = Transform()
        
        let cyl = Cylinder(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        assertBounds(cyl.bounds(), pMin: Point3f(-0.5, -0.5, -1.0), pMax: Point3f(0.5, 0.5, 1.0))
        
        let disk = Disk(objectToWorld: id, worldToObject: id, reverseOrientation: false, height: -1, radius: 10, innerRadius: 0, phiMax: 360)
        assertBounds(disk.bounds(), pMin: Point3f(-10.0, -10.0, -1.0), pMax: Point3f(10.0, 10.0, -1.0))
        
        let cone = Cone(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        assertBounds(cone.bounds(), pMin: Point3f(-0.5, -0.5, 0.0), pMax: Point3f(0.5, 0.5, 2.0))
        
        let paraboloid = Paraboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        assertBounds(paraboloid.bounds(), pMin: Point3f(-0.5, -0.5, 0.0), pMax: Point3f(0.5, 0.5, 2.0))
        
        let hyp = Hyperboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        assertBounds(hyp.bounds(), pMin: Point3f(-0.70710677, -0.70710677, -1.0), pMax: Point3f(0.70710677, 0.70710677, 1.0))
    }
    
    func testTransformedQuadricBounds() throws {
        let t = Transform.translate(Vector3f(5, 5, 5)) * Transform.scale(2, 2, 2)
        let inv = t.inverse()
        
        let cyl = Cylinder(objectToWorld: t, worldToObject: inv, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        assertBounds(cyl.bounds(), pMin: Point3f(4.0, 4.0, 3.0), pMax: Point3f(6.0, 6.0, 7.0))
        
        let disk = Disk(objectToWorld: t, worldToObject: inv, reverseOrientation: false, height: -1, radius: 10, innerRadius: 0, phiMax: 360)
        assertBounds(disk.bounds(), pMin: Point3f(-15.0, -15.0, 3.0), pMax: Point3f(25.0, 25.0, 3.0))
        
        let cone = Cone(objectToWorld: t, worldToObject: inv, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        assertBounds(cone.bounds(), pMin: Point3f(4.0, 4.0, 5.0), pMax: Point3f(6.0, 6.0, 9.0))
        
        let paraboloid = Paraboloid(objectToWorld: t, worldToObject: inv, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        assertBounds(paraboloid.bounds(), pMin: Point3f(4.0, 4.0, 5.0), pMax: Point3f(6.0, 6.0, 9.0))
        
        let hyp = Hyperboloid(objectToWorld: t, worldToObject: inv, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        assertBounds(hyp.bounds(), pMin: Point3f(3.5857863, 3.5857863, 3.0), pMax: Point3f(6.4142137, 6.4142137, 7.0))
    }

    private func assertBounds(
        _ actual: Bounds3f,
        pMin expectedMin: Point3f,
        pMax expectedMax: Point3f,
        accuracy: Float = 1e-5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.pMin.x, expectedMin.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.pMin.y, expectedMin.y, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.pMin.z, expectedMin.z, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.pMax.x, expectedMax.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.pMax.y, expectedMax.y, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.pMax.z, expectedMax.z, accuracy: accuracy, file: file, line: line)
    }
}
