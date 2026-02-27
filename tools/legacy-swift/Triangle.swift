import Foundation

public class TriangleMesh {
    public let nTriangles: Int
    public let nVertices: Int
    public let vertexIndices: [Int]
    public let p: [Point3f]
    public let n: [Normal3f]?
    public let uv: [(u: Float, v: Float)]?

    public init(nTriangles: Int, nVertices: Int, vertexIndices: [Int], 
                p: [Point3f], n: [Normal3f]? = nil, uv: [(u: Float, v: Float)]? = nil) {
        self.nTriangles = nTriangles
        self.nVertices = nVertices
        self.vertexIndices = vertexIndices
        self.p = p
        self.n = n
        self.uv = uv
    }
}

public struct Triangle: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool
    
    public let mesh: TriangleMesh
    public let triangleIndex: Int
    private let vIndex: Int

    public init(objectToWorld: Transform, worldToObject: Transform, 
                reverseOrientation: Bool, mesh: TriangleMesh, triangleIndex: Int) {
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.reverseOrientation = reverseOrientation
        self.transformSwapsHandedness = false
        self.mesh = mesh
        self.triangleIndex = triangleIndex
        self.vIndex = 3 * triangleIndex
    }

    public func bounds() -> Bounds3f {
        let p0 = mesh.p[mesh.vertexIndices[vIndex]]
        let p1 = mesh.p[mesh.vertexIndices[vIndex + 1]]
        let p2 = mesh.p[mesh.vertexIndices[vIndex + 2]]
        return objectToWorld.apply(Bounds3f(p0, p1).union(Bounds3f(p2)))
    }

    public func area() -> Float {
        let p0 = mesh.p[mesh.vertexIndices[vIndex]]
        let p1 = mesh.p[mesh.vertexIndices[vIndex + 1]]
        let p2 = mesh.p[mesh.vertexIndices[vIndex + 2]]
        return 0.5 * (p1 - p0).cross(p2 - p0).length
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        // CPU Intersection omitted for now, focusing on GPU
        return nil
    }
}
