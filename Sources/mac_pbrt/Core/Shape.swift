import Foundation

public protocol Shape {
    var objectToWorld: Transform { get }
    var worldToObject: Transform { get }
    var reverseOrientation: Bool { get }
    var transformSwapsHandedness: Bool { get }

    func area() -> Float
    func bounds() -> Bounds3f
    
    // intersect returns tHit and surface interaction
    func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)?
    func sample(u: (x: Float, y: Float)) -> (Interaction, Float)
    func pdf(interaction: Interaction) -> Float
    
    func sample(ref: Interaction, u: (x: Float, y: Float)) -> (Interaction, Float)
    func pdf(ref: Interaction, wi: Vector3f) -> Float
    
    func tesselate() -> TriangleMesh
}

public extension Shape {
    func sample(ref: Interaction, u: (x: Float, y: Float)) -> (Interaction, Float) {
        let (intr, pdfArea) = sample(u: u)
        var wi = intr.p - ref.p
        let distSquared = wi.lengthSquared
        if distSquared == 0 {
            return (intr, 0)
        }
        wi = wi / sqrt(distSquared)
        
        let cosTheta = abs(intr.n.toVector().dot(-wi))
        if cosTheta < 1e-4 {
            return (intr, 0)
        }
        let pdfSolidAngle = pdfArea * distSquared / cosTheta
        return (intr, pdfSolidAngle)
    }
    
    func pdf(ref: Interaction, wi: Vector3f) -> Float {
        let ray = ref.spawnRay(d: wi)
        guard let isect = intersect(ray: ray) else {
            return 0
        }
        let distSquared = (ref.p - isect.si.base.p).lengthSquared
        let cosTheta = abs(isect.si.base.n.toVector().dot(-wi))
        if cosTheta < 1e-4 { return 0 }
        return pdf(interaction: isect.si.base) * distSquared / cosTheta
    }
}
