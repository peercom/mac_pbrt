import XCTest
@testable import mac_pbrt

final class SphereTests: XCTestCase {
    func testSphereIntersection() {
        let identity = Transform()
        let sphere = Sphere(objectToWorld: identity, worldToObject: identity, 
                            reverseOrientation: false, radius: 1.0, 
                            zMin: -1.0, zMax: 1.0, phiMax: 360.0)
        
        let ray = Ray(o: Point3f(0, 0, -5), d: Vector3f(0, 0, 1))
        
        if let hit = sphere.intersect(ray: ray) {
            XCTAssertEqual(hit.tHit, 4.0, accuracy: 0.001)
            XCTAssertEqual(hit.si.base.p.z, -1.0, accuracy: 0.001)
        } else {
            XCTFail("Ray should hit sphere")
        }
    }

    func testSphereMiss() {
        let identity = Transform()
        let sphere = Sphere(objectToWorld: identity, worldToObject: identity, 
                            reverseOrientation: false, radius: 1.0, 
                            zMin: -1.0, zMax: 1.0, phiMax: 360.0)
        
        let ray = Ray(o: Point3f(0, 2, -5), d: Vector3f(0, 0, 1))
        
        XCTAssertNil(sphere.intersect(ray: ray))
    }
}
