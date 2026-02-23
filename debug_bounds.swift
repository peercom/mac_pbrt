import Foundation

public let Pi: Float = 3.14159265358979323846
public func FMA(_ a: Float, _ b: Float, _ c: Float) -> Float {
    return a.addingProduct(b, c)
}
public func DifferenceOfProducts(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
    let cd = c * d
    let differenceOfProducts = FMA(a, b, -cd)
    let error = FMA(-c, d, cd)
    return differenceOfProducts + error
}

struct Point3f { var x, y, z: Float }
struct Vector3f { var x, y, z: Float }
struct Ray { var o: Point3f, d: Vector3f, tMax: Float }
struct Bounds3f { 
    var pMin: Point3f, pMax: Point3f 
    subscript(i: Int) -> Point3f { return i == 0 ? pMin : pMax }
}

func intersectP(bounds: Bounds3f, ray: Ray, invDir: Vector3f, dirIsNeg: [Int]) -> Bool {
    var tMin = DifferenceOfProducts(bounds[dirIsNeg[0]].x, invDir.x, ray.o.x, invDir.x)
    var tMax = DifferenceOfProducts(bounds[1 - dirIsNeg[0]].x, invDir.x, ray.o.x, invDir.x)
    print("X: tMin=\(tMin), tMax=\(tMax)")
    
    var tyMin = DifferenceOfProducts(bounds[dirIsNeg[1]].y, invDir.y, ray.o.y, invDir.y)
    var tyMax = DifferenceOfProducts(bounds[1 - dirIsNeg[1]].y, invDir.y, ray.o.y, invDir.y)
    print("Y: tyMin=\(tyMin), tyMax=\(tyMax)")

    tMax *= 1.0 + 2.0 * 1.19209290e-07
    tyMax *= 1.0 + 2.0 * 1.19209290e-07
    
    if (tMin > tyMax) || (tyMin > tMax) { print("Fail at Y"); return false }
    if tyMin > tMin { tMin = tyMin }
    if tyMax < tMax { tMax = tyMax }
    print("After Y: tMin=\(tMin), tMax=\(tMax)")
    
    var tzMin = DifferenceOfProducts(bounds[dirIsNeg[2]].z, invDir.z, ray.o.z, invDir.z)
    var tzMax = DifferenceOfProducts(bounds[1 - dirIsNeg[2]].z, invDir.z, ray.o.z, invDir.z)
    print("Z: tzMin=\(tzMin), tzMax=\(tzMax)")
    
    tzMax *= 1.0 + 2.0 * 1.19209290e-07
    
    if (tMin > tzMax) || (tzMin > tMax) { print("Fail at Z"); return false }
    if tzMin > tMin { tMin = tzMin }
    if tzMax < tMax { tMax = tzMax }
    
    let result = (tMin < ray.tMax) && (tMax > 0.0)
    print("Final: tMin=\(tMin), tMax=\(tMax), Returns: \(result)")
    return result
}

// Emulate Node 0
let bounds = Bounds3f(pMin: Point3f(x: -2.5, y: -0.5, z: -101.0), pMax: Point3f(x: 2.5, y: 1.0, z: 1.0))
let ray = Ray(o: Point3f(x: 278.0, y: 273.0, z: -800.0), d: Vector3f(x: -0.24918571, y: 0.26674545, z: 0.93099594), tMax: Float.infinity)
let invDir = Vector3f(x: 1.0 / ray.d.x, y: 1.0 / ray.d.y, z: 1.0 / ray.d.z)
let dirIsNeg = [invDir.x < 0 ? 1 : 0, invDir.y < 0 ? 1 : 0, invDir.z < 0 ? 1 : 0]

print("invDir: \(invDir)")
print("dirIsNeg: \(dirIsNeg)")
_ = intersectP(bounds: bounds, ray: ray, invDir: invDir, dirIsNeg: dirIsNeg)
