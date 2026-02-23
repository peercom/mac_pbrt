import Foundation

public struct Bounds3f {
    public var pMin: Point3f
    public var pMax: Point3f

    public init() {
        let inf = Float.infinity
        pMin = Point3f(inf, inf, inf)
        pMax = Point3f(-inf, -inf, -inf)
    }

    public init(_ p: Point3f) {
        pMin = p
        pMax = p
    }

    public init(_ p1: Point3f, _ p2: Point3f) {
        pMin = Point3f(min(p1.x, p2.x), min(p1.y, p2.y), min(p1.z, p2.z))
        pMax = Point3f(max(p1.x, p2.x), max(p1.y, p2.y), max(p1.z, p2.z))
    }

    public subscript(i: Int) -> Point3f {
        return (i == 0) ? pMin : pMax
    }

    public func corner(_ i: Int) -> Point3f {
        Point3f(self[i & 1].x,
                self[(i & 2) == 0 ? 0 : 1].y,
                self[(i & 4) == 0 ? 0 : 1].z)
    }

    public func union(_ b: Bounds3f) -> Bounds3f {
        var ret = Bounds3f()
        ret.pMin = Point3f(min(pMin.x, b.pMin.x), min(pMin.y, b.pMin.y), min(pMin.z, b.pMin.z))
        ret.pMax = Point3f(max(pMax.x, b.pMax.x), max(pMax.y, b.pMax.y), max(pMax.z, b.pMax.z))
        return ret
    }

    public func intersect(_ b: Bounds3f) -> Bounds3f {
        var ret = Bounds3f()
        ret.pMin = Point3f(max(pMin.x, b.pMin.x), max(pMin.y, b.pMin.y), max(pMin.z, b.pMin.z))
        ret.pMax = Point3f(min(pMax.x, b.pMax.x), min(pMax.y, b.pMax.y), min(pMax.z, b.pMax.z))
        return ret
    }

    public func overlaps(_ b: Bounds3f) -> Bool {
        let x = (pMax.x >= b.pMin.x) && (pMin.x <= b.pMax.x)
        let y = (pMax.y >= b.pMin.y) && (pMin.y <= b.pMax.y)
        let z = (pMax.z >= b.pMin.z) && (pMin.z <= b.pMax.z)
        return x && y && z
    }

    public func inside(_ p: Point3f) -> Bool {
        return (p.x >= pMin.x && p.x <= pMax.x &&
                p.y >= pMin.y && p.y <= pMax.y &&
                p.z >= pMin.z && p.z <= pMax.z)
    }

    public func union(_ p: Point3f) -> Bounds3f {
        var ret = Bounds3f()
        ret.pMin = Point3f(min(pMin.x, p.x), min(pMin.y, p.y), min(pMin.z, p.z))
        ret.pMax = Point3f(max(pMax.x, p.x), max(pMax.y, p.y), max(pMax.z, p.z))
        return ret
    }

    public func offset(_ p: Point3f) -> Vector3f {
        var o = p - pMin
        if pMax.x > pMin.x { o.x /= (pMax.x - pMin.x) }
        if pMax.y > pMin.y { o.y /= (pMax.y - pMin.y) }
        if pMax.z > pMin.z { o.z /= (pMax.z - pMin.z) }
        return o
    }

    public func maximumExtent() -> Int {
        let d = pMax - pMin
        if d.x > d.y && d.x > d.z {
            return 0
        } else if d.y > d.z {
            return 1
        } else {
            return 2
        }
    }

    public func surfaceArea() -> Float {
        let d = pMax - pMin
        return 2.0 * (d.x * d.y + d.x * d.z + d.y * d.z)
    }

    /// Optimized PBRT ray bounding box intersection
    public func intersectP(ray: Ray, invDir: Vector3f, dirIsNeg: [Int]) -> Bool {
        let bounds = [pMin, pMax]
        
        var tMin = DifferenceOfProducts(bounds[dirIsNeg[0]].x, invDir.x, ray.o.x, invDir.x)
        var tMax = DifferenceOfProducts(bounds[1 - dirIsNeg[0]].x, invDir.x, ray.o.x, invDir.x)
        if tMin.isNaN { tMin = -Float.infinity }
        if tMax.isNaN { tMax = Float.infinity }
        
        var tyMin = DifferenceOfProducts(bounds[dirIsNeg[1]].y, invDir.y, ray.o.y, invDir.y)
        var tyMax = DifferenceOfProducts(bounds[1 - dirIsNeg[1]].y, invDir.y, ray.o.y, invDir.y)
        if tyMin.isNaN { tyMin = -Float.infinity }
        if tyMax.isNaN { tyMax = Float.infinity }
        
        // Update tMax to ensure robustness
        tMax *= 1.0 + 2.0 * 1.19209290e-07 // gamma(3) bounding precision
        tyMax *= 1.0 + 2.0 * 1.19209290e-07
        
        if (tMin > tyMax) || (tyMin > tMax) { return false }
        if tyMin > tMin { tMin = tyMin }
        if tyMax < tMax { tMax = tyMax }
        
        var tzMin = DifferenceOfProducts(bounds[dirIsNeg[2]].z, invDir.z, ray.o.z, invDir.z)
        var tzMax = DifferenceOfProducts(bounds[1 - dirIsNeg[2]].z, invDir.z, ray.o.z, invDir.z)
        if tzMin.isNaN { tzMin = -Float.infinity }
        if tzMax.isNaN { tzMax = Float.infinity }
        
        tzMax *= 1.0 + 2.0 * 1.19209290e-07
        
        if (tMin > tzMax) || (tzMin > tMax) { return false }
        if tzMin > tMin { tMin = tzMin }
        if tzMax < tMax { tMax = tzMax }
        
        return (tMin < ray.tMax) && (tMax > 0.0)
    }
}
