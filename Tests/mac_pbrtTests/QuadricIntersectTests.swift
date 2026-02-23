import XCTest
@testable import mac_pbrt

final class QuadricIntersectTests: XCTestCase {
    func testQuadricIntersect() throws {
        let id = Transform()
        
        // Ray down Z axis
        let r1 = Ray(o: Point3f(0, 0, -5), d: Vector3f(0, 0, 1), tMax: .infinity, time: 0)
        
        let disk = Disk(objectToWorld: id, worldToObject: id, reverseOrientation: false, height: 0, radius: 10, innerRadius: 0, phiMax: 360)
        let hitDisk = disk.intersect(ray: r1)
        print("Disk Hit: \(String(describing: hitDisk))")
        
        let cone = Cone(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        let hitCone = cone.intersect(ray: r1)
        print("Cone Hit: \(String(describing: hitCone))")
        
        let paraboloid = Paraboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        let hitPara = paraboloid.intersect(ray: r1)
        print("Paraboloid Hit: \(String(describing: hitPara))")
        
        let hyp = Hyperboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        let hitHyp = hyp.intersect(ray: r1)
        print("Hyperboloid Hit: \(String(describing: hitHyp))")

        // Ray down X axis
        let rx = Ray(o: Point3f(-5, 0, 0), d: Vector3f(1, 0, 0), tMax: .infinity, time: 0)
        let cyl = Cylinder(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        let hitCyl = cyl.intersect(ray: rx)
        print("Cylinder Hit: \(String(describing: hitCyl))")
    }
}
