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
    func tessellatedSurfaceArea() -> Float {
        let mesh = tesselate()
        var total: Float = 0
        for i in 0..<mesh.nTriangles {
            total += triangleArea(mesh: mesh, triangleIndex: i)
        }
        return total
    }

    func sampleTessellatedSurface(u: (x: Float, y: Float)) -> (Interaction, Float) {
        let mesh = tesselate()
        var triangleAreas = [Float]()
        triangleAreas.reserveCapacity(mesh.nTriangles)
        var totalArea: Float = 0
        for i in 0..<mesh.nTriangles {
            let area = triangleArea(mesh: mesh, triangleIndex: i)
            triangleAreas.append(area)
            totalArea += area
        }
        guard totalArea > 0 else {
            return (Interaction(p: Point3f(0, 0, 0), time: 0), 0)
        }

        var target = max(0.0, min(0.999999, u.x)) * totalArea
        var selected = 0
        for i in 0..<triangleAreas.count {
            let area = triangleAreas[i]
            if target <= area {
                selected = i
                break
            }
            target -= area
            selected = i
        }

        let selectedArea = max(triangleAreas[selected], 1e-20)
        let remappedU = (x: target / selectedArea, y: u.y)
        let tri = Triangle(objectToWorld: Transform(),
                           worldToObject: Transform(),
                           reverseOrientation: false,
                           mesh: mesh,
                           triangleIndex: selected)
        let (it, _) = tri.sample(u: remappedU)
        return (it, 1.0 / totalArea)
    }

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

    private func triangleArea(mesh: TriangleMesh, triangleIndex: Int) -> Float {
        let i = triangleIndex * 3
        guard i + 2 < mesh.vertexIndices.count else { return 0 }
        let p0 = mesh.p[mesh.vertexIndices[i]]
        let p1 = mesh.p[mesh.vertexIndices[i + 1]]
        let p2 = mesh.p[mesh.vertexIndices[i + 2]]
        return 0.5 * (p1 - p0).cross(p2 - p0).length
    }
}

public struct TransformedShape: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool

    private let shape: Shape
    private let transform: Transform
    private let inverseTransform: Transform

    public init(shape: Shape, transform: Transform) {
        self.shape = shape
        self.transform = transform
        self.inverseTransform = transform.inverse()
        self.objectToWorld = transform * shape.objectToWorld
        self.worldToObject = shape.worldToObject * inverseTransform
        self.reverseOrientation = shape.reverseOrientation
        self.transformSwapsHandedness = transform.swapsHandedness != shape.transformSwapsHandedness
    }

    public func area() -> Float {
        return tessellatedSurfaceArea()
    }

    public func bounds() -> Bounds3f {
        return transform.apply(bounds: shape.bounds())
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let localRay = inverseTransform.apply(ray: ray)
        guard let hit = shape.intersect(ray: localRay) else { return nil }
        let worldSi = transform.apply(si: hit.si)
        let dp = worldSi.base.p - ray.o
        let denom = ray.d.lengthSquared
        let worldTHit = denom > 0 ? dp.dot(ray.d) / denom : hit.tHit
        return (worldTHit, worldSi)
    }

    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) {
        return sampleTessellatedSurface(u: u)
    }

    public func pdf(interaction: Interaction) -> Float {
        let area = tessellatedSurfaceArea()
        return area > 0 ? 1.0 / area : 0
    }

    public func tesselate() -> TriangleMesh {
        let mesh = shape.tesselate()
        let points = mesh.p.map { transform.apply($0) }
        let normals = mesh.n?.map { transform.apply($0).normalized() }
        return TriangleMesh(nTriangles: mesh.nTriangles,
                            nVertices: mesh.nVertices,
                            vertexIndices: mesh.vertexIndices,
                            p: points,
                            n: normals,
                            uv: mesh.uv,
                            reverseOrientation: transform.swapsHandedness)
    }
}
