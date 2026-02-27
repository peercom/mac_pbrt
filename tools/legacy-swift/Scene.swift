import Foundation

public class PBRTScene {
    public let aggregate: Primitive
    // lights...

    public init(aggregate: Primitive) {
        self.aggregate = aggregate
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        aggregate.intersect(ray: ray)
    }

    public func worldBound() -> Bounds3f {
        aggregate.bounds()
    }
}
