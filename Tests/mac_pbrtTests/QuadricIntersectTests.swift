import XCTest
@testable import mac_pbrt

final class QuadricIntersectTests: XCTestCase {
    func testQuadricIntersect() throws {
        let id = Transform()
        
        // Ray down Z axis
        let r1 = Ray(o: Point3f(0, 0, -5), d: Vector3f(0, 0, 1), tMax: .infinity, time: 0)
        
        let disk = Disk(objectToWorld: id, worldToObject: id, reverseOrientation: false, height: 0, radius: 10, innerRadius: 0, phiMax: 360)
        let hitDisk = disk.intersect(ray: r1)
        assertHit(hitDisk, tHit: 5.0)
        
        let cone = Cone(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        let hitCone = cone.intersect(ray: r1)
        assertHit(hitCone, tHit: 7.0)
        
        let paraboloid = Paraboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        let hitPara = paraboloid.intersect(ray: r1)
        assertHit(hitPara, tHit: 5.0)
        
        let hyp = Hyperboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        let hitHyp = hyp.intersect(ray: r1)
        XCTAssertNil(hitHyp)

        // Ray down X axis
        let rx = Ray(o: Point3f(-5, 0, 0), d: Vector3f(1, 0, 0), tMax: .infinity, time: 0)
        let cyl = Cylinder(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        let hitCyl = cyl.intersect(ray: rx)
        assertHit(hitCyl, tHit: 4.5)
    }

    private func assertHit(
        _ hit: (tHit: Float, si: SurfaceInteraction)?,
        tHit expected: Float,
        accuracy: Float = 1e-5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let hit else {
            XCTFail("Expected intersection hit.", file: file, line: line)
            return
        }
        XCTAssertEqual(hit.tHit, expected, accuracy: accuracy, file: file, line: line)
    }
}
