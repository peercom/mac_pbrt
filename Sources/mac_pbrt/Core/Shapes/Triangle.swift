import Foundation

public class TriangleMesh {
    public let nTriangles: Int
    public let nVertices: Int
    public let vertexIndices: [Int]
    let localBounds: Bounds3f
    public let p: [Point3f]
    public let n: [Normal3f]?
    public let uv: [(u: Float, v: Float)]?

    private let accelerationLock = NSLock()
    private var cpuAcceleration: MeshTriangleBVH?

    /// GPU-only meshes never build a CPU index. All instances share the same index.
    func visitCandidateFaces(ray: Ray, visit: (Int) -> Void) {
        guard nTriangles > 8 else {
            for face in 0..<nTriangles { visit(face) }
            return
        }
        let acceleration = accelerationLock.withLock {
            if let cpuAcceleration { return cpuAcceleration }
            let built = MeshTriangleBVH(mesh: self)
            cpuAcceleration = built
            return built
        }
        acceleration.visit(ray: ray, visit: visit)
    }

    public init(nTriangles: Int, nVertices: Int, vertexIndices: [Int], 
                p: [Point3f], n: [Normal3f]? = nil, uv: [(u: Float, v: Float)]? = nil, reverseOrientation: Bool = false) {
        self.nTriangles = nTriangles
        self.nVertices = nVertices
        
        var finalIndices = vertexIndices
        var finalNormals = n
        
        if reverseOrientation {
            if !finalIndices.isEmpty {
                for i in stride(from: 0, to: finalIndices.count, by: 3) {
                    finalIndices.swapAt(i + 1, i + 2)
                }
            }
            if let normals = n {
                finalNormals = normals.map { -$0 }
            }
        }
        
        self.vertexIndices = finalIndices
        self.localBounds = p.reduce(into: Bounds3f()) { $0 = $0.union($1) }
        self.p = p
        self.n = finalNormals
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
        self.transformSwapsHandedness = objectToWorld.swapsHandedness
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
    
    private func uniformSampleTriangle(u: (x: Float, y: Float)) -> (Float, Float) {
        let su0 = sqrt(u.x)
        return (1 - su0, u.y * su0)
    }

    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) {
        let b = uniformSampleTriangle(u: u)
        let b0 = b.0
        let b1 = b.1
        let b2 = 1.0 - b0 - b1
        let p0 = mesh.p[mesh.vertexIndices[vIndex]]
        let p1 = mesh.p[mesh.vertexIndices[vIndex + 1]]
        let p2 = mesh.p[mesh.vertexIndices[vIndex + 2]]
        
        // Break up expression to avoid type-check timeout
        let x = p0.x * b0 + p1.x * b1 + p2.x * b2
        let y = p0.y * b0 + p1.y * b1 + p2.y * b2
        let z = p0.z * b0 + p1.z * b1 + p2.z * b2
        let pObj = Point3f(x, y, z)
        
        var nObj: Normal3f
        if let normals = mesh.n {
            let n0 = normals[mesh.vertexIndices[vIndex]]
            let n1 = normals[mesh.vertexIndices[vIndex + 1]]
            let n2 = normals[mesh.vertexIndices[vIndex + 2]]
            let nx = n0.x * b0 + n1.x * b1 + n2.x * b2
            let ny = n0.y * b0 + n1.y * b1 + n2.y * b2
            let nz = n0.z * b0 + n1.z * b1 + n2.z * b2
            let nVec = Vector3f(nx, ny, nz).normalized()
            nObj = Normal3f(nVec.x, nVec.y, nVec.z)
        } else {
            let dp02 = p0 - p2
            let dp12 = p1 - p2
            var cross = dp02.cross(dp12).normalized()
            if reverseOrientation != transformSwapsHandedness { cross = -cross }
            nObj = Normal3f(cross.x, cross.y, cross.z)
        }
        
        // Ensure shading normals are also flipped if required
        if mesh.n != nil && reverseOrientation != transformSwapsHandedness {
            nObj = Normal3f(-nObj.x, -nObj.y, -nObj.z)
        }

        var hitUV = (u: b1, v: b2)
        if let uvs = mesh.uv {
            let uv0 = uvs[mesh.vertexIndices[vIndex]]
            let uv1 = uvs[mesh.vertexIndices[vIndex + 1]]
            let uv2 = uvs[mesh.vertexIndices[vIndex + 2]]
            hitUV.u = b0 * uv0.u + b1 * uv1.u + b2 * uv2.u
            hitUV.v = b0 * uv0.v + b1 * uv1.v + b2 * uv2.v
        }
        
        let pWorld = objectToWorld.apply(pObj)
        let nWorld = objectToWorld.apply(nObj).normalized()
        
        let it = Interaction(p: pWorld, n: nWorld, wo: Vector3f(0, 0, 0), time: 0, uv: hitUV)
        let pdfVal = 1.0 / area()
        return (it, pdfVal)
    }

    public func pdf(interaction: Interaction) -> Float {
        return 1.0 / area()
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        // Transform ray to object space
        let rayObj = worldToObject.apply(ray)
        
        let p0 = mesh.p[mesh.vertexIndices[vIndex]]
        let p1 = mesh.p[mesh.vertexIndices[vIndex + 1]]
        let p2 = mesh.p[mesh.vertexIndices[vIndex + 2]]
        
        let e1 = p1 - p0
        let e2 = p2 - p0
        
        // Möller–Trumbore ray-triangle intersection
        let s1 = rayObj.d.cross(e2)
        let divisor = s1.dot(e1)
        
        if divisor == 0.0 { return nil }
        let invDivisor = 1.0 / divisor
        
        let s = rayObj.o - p0
        let b1 = s.dot(s1) * invDivisor
        if b1 < 0.0 || b1 > 1.0 { return nil }
        
        let s2 = s.cross(e1)
        let b2 = rayObj.d.dot(s2) * invDivisor
        if b2 < 0.0 || b1 + b2 > 1.0 { return nil }
        
        let t = e2.dot(s2) * invDivisor
        if t <= 0.0 || t >= rayObj.tMax { return nil }
        
        // Compute triangle partial derivatives
        let dpdu = e1
        let dpdv = e2
        
        // Compute surface normal
        var n = e1.cross(e2).normalized()
        if reverseOrientation != transformSwapsHandedness { n = -n }
        
        // Shading normals (if available)
        // if let normals = mesh.n { ... Optionally override geometric normal }
        
        let pHit = rayObj.at(t)
        var hitUV = (u: b1, v: b2)
        let b0 = 1.0 - b1 - b2
        if let uvs = mesh.uv {
            let uv0 = uvs[mesh.vertexIndices[vIndex]]
            let uv1 = uvs[mesh.vertexIndices[vIndex + 1]]
            let uv2 = uvs[mesh.vertexIndices[vIndex + 2]]
            hitUV.u = b0 * uv0.u + b1 * uv1.u + b2 * uv2.u
            hitUV.v = b0 * uv0.v + b1 * uv1.v + b2 * uv2.v
        }

        let isectObj = SurfaceInteraction(
            p: pHit,
            n: Normal3f(n.x, n.y, n.z),
            wo: -rayObj.d,
            uv: hitUV,
            dpdu: dpdu,
            dpdv: dpdv,
            dndu: Normal3f(0, 0, 0), // Placeholder
            dndv: Normal3f(0, 0, 0),
            time: rayObj.time
        )
        
        // Add Normal mapping to Geometry
        isectObj.base.n = Normal3f(n.x, n.y, n.z)
        
        return (t, objectToWorld.apply(si: isectObj))
    }

    public func tesselate() -> TriangleMesh {
        let p0 = mesh.p[mesh.vertexIndices[vIndex]]
        let p1 = mesh.p[mesh.vertexIndices[vIndex + 1]]
        let p2 = mesh.p[mesh.vertexIndices[vIndex + 2]]
        
        let n0 = mesh.n?[mesh.vertexIndices[vIndex]]
        let n1 = mesh.n?[mesh.vertexIndices[vIndex + 1]]
        let n2 = mesh.n?[mesh.vertexIndices[vIndex + 2]]
        
        let uv0 = mesh.uv?[mesh.vertexIndices[vIndex]]
        let uv1 = mesh.uv?[mesh.vertexIndices[vIndex + 1]]
        let uv2 = mesh.uv?[mesh.vertexIndices[vIndex + 2]]

        let normals: [Normal3f]?
        if let n0, let n1, let n2 {
            normals = [n0, n1, n2]
        } else {
            normals = nil
        }
        let uvs: [(u: Float, v: Float)]?
        if let uv0, let uv1, let uv2 {
            uvs = [uv0, uv1, uv2]
        } else {
            uvs = nil
        }
        
        return TriangleMesh(nTriangles: 1, nVertices: 3, 
                            vertexIndices: [0, 1, 2], 
                            p: [p0, p1, p2], 
                            n: normals,
                            uv: uvs,
                            reverseOrientation: reverseOrientation)
    }
}

/// Object-space BVH containing face indices only. The mesh retains the index,
/// so nodes deliberately hold no references to triangle wrappers or the mesh.
private struct MeshTriangleBVH {
    struct Node {
        let bounds: Bounds3f
        var first: Int
        var count: Int
    }
    private var nodes: [Node] = []
    private var faces: [Int]

    init(mesh: TriangleMesh) {
        faces = Array(0..<mesh.nTriangles)
        build(mesh, range: faces.indices, depth: 0)
    }

    private mutating func build(_ mesh: TriangleMesh, range: Range<Int>, depth: Int) {
        var bounds = Bounds3f()
        for index in range {
            let base = 3 * faces[index]
            for corner in 0..<3 { bounds = bounds.union(mesh.p[mesh.vertexIndices[base + corner]]) }
        }
        let node = nodes.count
        nodes.append(Node(bounds: bounds, first: range.lowerBound, count: range.count))
        guard range.count > 8 else { return }
        let axis = bounds.maximumExtent()
        let midpoint = 0.5 * (bounds.pMin.toSIMD3()[axis] + bounds.pMax.toSIMD3()[axis])
        var split = range.lowerBound
        if depth < 32 {
            for index in range {
                let base = 3 * faces[index]
                let a = mesh.p[mesh.vertexIndices[base]].toSIMD3()[axis]
                let b = mesh.p[mesh.vertexIndices[base + 1]].toSIMD3()[axis]
                let c = mesh.p[mesh.vertexIndices[base + 2]].toSIMD3()[axis]
                if (a + b + c) / 3 < midpoint {
                    faces.swapAt(split, index)
                    split += 1
                }
            }
        }
        if split == range.lowerBound || split == range.upperBound {
            split = range.lowerBound + range.count / 2
        }
        build(mesh, range: range.lowerBound..<split, depth: depth + 1)
        nodes[node].first = nodes.count
        nodes[node].count = 0
        build(mesh, range: split..<range.upperBound, depth: depth + 1)
    }

    func visit(ray: Ray, visit: (Int) -> Void) {
        // Parallel slab rays need explicit containment, including origins on a face.
        let origin = ray.o.toSIMD3(), direction = ray.d.toSIMD3()
        let inverse = 1 / direction
        func intersects(_ bounds: Bounds3f) -> Bool {
            let lo = bounds.pMin.toSIMD3(), hi = bounds.pMax.toSIMD3()
            var near: Float = 0, far = ray.tMax
            for axis in 0..<3 {
                if direction[axis] == 0 {
                    if origin[axis] < lo[axis] || origin[axis] > hi[axis] { return false }
                } else {
                    let a = (lo[axis] - origin[axis]) * inverse[axis]
                    let b = (hi[axis] - origin[axis]) * inverse[axis]
                    near = max(near, min(a, b).nextDown)
                    far = min(far, max(a, b).nextUp)
                    if near > far { return false }
                }
            }
            return true
        }
        func traverse(_ index: Int) {
            let node = nodes[index]
            guard intersects(node.bounds) else { return }
            if node.count == 0 {
                traverse(index + 1)
                traverse(node.first)
            } else {
                for i in node.first..<(node.first + node.count) { visit(faces[i]) }
            }
        }
        traverse(0)
    }
}
