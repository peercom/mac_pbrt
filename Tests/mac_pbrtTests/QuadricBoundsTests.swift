import XCTest
@testable import mac_pbrt

final class QuadricBoundsTests: XCTestCase {
    func testQuadricBounds() throws {
        let id = Transform()
        
        let cyl = Cylinder(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        print("Cylinder bounds: \(cyl.bounds())")
        
        let disk = Disk(objectToWorld: id, worldToObject: id, reverseOrientation: false, height: -1, radius: 10, innerRadius: 0, phiMax: 360)
        print("Disk bounds: \(disk.bounds())")
        
        let cone = Cone(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        print("Cone bounds: \(cone.bounds())")
        
        let paraboloid = Paraboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        print("Paraboloid bounds: \(paraboloid.bounds())")
        
        let hyp = Hyperboloid(objectToWorld: id, worldToObject: id, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        print("Hyperboloid bounds: \(hyp.bounds())")
    }
    
    func testTransformedQuadricBounds() throws {
        let t = Transform.translate(Vector3f(5, 5, 5)) * Transform.scale(2, 2, 2)
        let inv = t.inverse()
        
        let cyl = Cylinder(objectToWorld: t, worldToObject: inv, reverseOrientation: false, radius: 0.5, zMin: -1.0, zMax: 1.0, phiMax: 360)
        print("Scaled Cylinder bounds: \(cyl.bounds())")
        
        let disk = Disk(objectToWorld: t, worldToObject: inv, reverseOrientation: false, height: -1, radius: 10, innerRadius: 0, phiMax: 360)
        print("Scaled Disk bounds: \(disk.bounds())")
        
        let cone = Cone(objectToWorld: t, worldToObject: inv, reverseOrientation: false, radius: 0.5, height: 2.0, phiMax: 360)
        print("Scaled Cone bounds: \(cone.bounds())")
        
        let paraboloid = Paraboloid(objectToWorld: t, worldToObject: inv, reverseOrientation: false, radius: 0.5, zMin: 0.0, zMax: 2.0, phiMax: 360)
        print("Scaled Paraboloid bounds: \(paraboloid.bounds())")
        
        let hyp = Hyperboloid(objectToWorld: t, worldToObject: inv, reverseOrientation: false, p1: Point3f(0.2, 0.2, -1.0), p2: Point3f(0.5, 0.5, 1.0), phiMax: 360)
        print("Scaled Hyperboloid bounds: \(hyp.bounds())")
    }
}
