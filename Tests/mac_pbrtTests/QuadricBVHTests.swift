import XCTest
@testable import mac_pbrt

final class QuadricBVHTests: XCTestCase {
    func testQuadricBVH() throws {
        let id = Transform()
        let m = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)),
                              sigma: ConstantTexture(value: 0.0))
        
        let cyl = Cylinder(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        let p1 = GeometricPrimitive(shape: cyl, material: m, areaLight: nil)
        
        let disk = Disk(objectToWorld: id, worldToObject: id, reverseOrientation: false, height: -1, radius: 10, innerRadius: 0, phiMax: 360)
        let p2 = GeometricPrimitive(shape: disk, material: m, areaLight: nil)
        
        let cone = Cone(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        let p3 = GeometricPrimitive(shape: cone, material: m, areaLight: nil)
        
        let paraboloid = Paraboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        let p4 = GeometricPrimitive(shape: paraboloid, material: m, areaLight: nil)
        
        let hyp = Hyperboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        let p5 = GeometricPrimitive(shape: hyp, material: m, areaLight: nil)
        
        let prims: [Primitive] = [p1, p2, p3, p4, p5]
        let bvh = BVHAccel(primitives: prims, maxPrimsInNode: 1, splitMethod: .equalCounts)
        let hit = bvh.intersect(ray: Ray(o: Point3f(-5, 0, 0), d: Vector3f(1, 0, 0), tMax: .infinity, time: 0))
        
        XCTAssertNotNil(bvh)
        guard let hit else {
            XCTFail("Expected BVH intersection hit.")
            return
        }
        XCTAssertEqual(hit.tHit, 4.5, accuracy: 1e-5)
    }
}
