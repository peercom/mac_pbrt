import Foundation

public struct Ray {
    public var o: Point3f
    public var d: Vector3f
    public var tMax: Float
    public var time: Float
    // medium omitted for now

    public init(o: Point3f, d: Vector3f, tMax: Float = .infinity, time: Float = 0) {
        self.o = o
        self.d = d
        self.tMax = tMax
        self.time = time
    }

    public func at(_ t: Float) -> Point3f {
        o + d * t
    }
}

public struct RayDifferential {
    public var ray: Ray
    public var hasDifferentials: Bool = false
    public var rxOrigin: Point3f = Point3f(0, 0, 0)
    public var ryOrigin: Point3f = Point3f(0, 0, 0)
    public var rxDirection: Vector3f = Vector3f(0, 0, 0)
    public var ryDirection: Vector3f = Vector3f(0, 0, 0)

    public init(ray: Ray) {
        self.ray = ray
    }

    public mutating func scaleDifferentials(s: Float) {
        rxOrigin = ray.o + (rxOrigin - ray.o) * s
        ryOrigin = ray.o + (ryOrigin - ray.o) * s
        rxDirection = ray.d + (rxDirection - ray.d) * s
        ryDirection = ray.d + (ryDirection - ray.d) * s
    }
}
