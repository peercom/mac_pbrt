import Foundation

public protocol Primitive {
    func bounds() -> Bounds3f
    func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)?
    // Add material and light properties later
}

public struct GeometricPrimitive: Primitive {
    public let shape: Shape
    public let material: Material?
    public let areaLight: AreaLight?

    public init(shape: Shape, material: Material? = nil, areaLight: AreaLight? = nil) {
        self.shape = shape
        self.material = material
        self.areaLight = areaLight
    }

    public func bounds() -> Bounds3f {
        shape.bounds()
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        guard var hit = shape.intersect(ray: ray) else { return nil }
        
        // Compute BSDF if material is present
        material?.computeBSDF(si: &hit.si)
        
        return (hit.tHit, hit.si)
    }
}

public struct SimpleAggregate: Primitive {
    public let primitives: [Primitive]

    public init(primitives: [Primitive]) {
        self.primitives = primitives
    }

    public func bounds() -> Bounds3f {
        var b = Bounds3f()
        for p in primitives { b = b.union(p.bounds()) }
        return b
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        var closestHit: (tHit: Float, si: SurfaceInteraction)? = nil
        var rayCopy = ray
        
        for p in primitives {
            if let hit = p.intersect(ray: rayCopy) {
                closestHit = hit
                rayCopy.tMax = hit.tHit
            }
        }
        return closestHit
    }
}
