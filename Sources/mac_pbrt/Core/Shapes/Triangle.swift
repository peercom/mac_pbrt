import Foundation
import simd

public class TriangleMesh {
    public let nTriangles: Int
    public let nVertices: Int
    public let vertexIndices: [Int]
    let localBounds: Bounds3f
    public let p: [Point3f]
    public let n: [Normal3f]?
    public let uv: [(u: Float, v: Float)]?
    /// True when ReverseOrientation swapped the last two vertices of every triangle.
    /// pbrt-v4 keeps the vertex order and flips only the normal, so whatever depends on
    /// that order (the default texture coordinates of a mesh without "uv") undoes the swap.
    public private(set) var windingReversed = false
    /// pbrt-v4 "S": per-vertex tangents in object space, used in place of dpdu as the
    /// shading tangent. One per vertex, or nil.
    public var s: [Vector3f]?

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
            windingReversed = true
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
        // A zero stored normal means "this face has none" (see BilinearPatchTessellation).
        var storedNormal: Vector3f? = nil
        if let normals = mesh.n {
            let n0 = normals[mesh.vertexIndices[vIndex]]
            let n1 = normals[mesh.vertexIndices[vIndex + 1]]
            let n2 = normals[mesh.vertexIndices[vIndex + 2]]
            let nx = n0.x * b0 + n1.x * b1 + n2.x * b2
            let ny = n0.y * b0 + n1.y * b1 + n2.y * b2
            let nz = n0.z * b0 + n1.z * b1 + n2.z * b2
            if nx * nx + ny * ny + nz * nz > 0 {
                storedNormal = Vector3f(nx, ny, nz).normalized()
            }
        }
        if let nVec = storedNormal {
            nObj = Normal3f(nVec.x, nVec.y, nVec.z)
        } else {
            let dp02 = p0 - p2
            let dp12 = p1 - p2
            var cross = dp02.cross(dp12).normalized()
            if reverseOrientation != transformSwapsHandedness { cross = -cross }
            nObj = Normal3f(cross.x, cross.y, cross.z)
        }
        
        // Ensure shading normals are also flipped if required
        if storedNormal != nil && reverseOrientation != transformSwapsHandedness {
            nObj = Normal3f(-nObj.x, -nObj.y, -nObj.z)
        }

        // pbrt-v4 Triangle::GetUVs default: (0,0), (1,0), (1,1) in the file's vertex order.
        var hitUV = mesh.windingReversed ? (u: b1 + b2, v: b1) : (u: b1 + b2, v: b2)
        if let uvs = mesh.uv, uvs[mesh.vertexIndices[vIndex]].u > -1.0e29 {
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
        // pbrt-v4 Triangle::GetUVs default: (0,0), (1,0), (1,1) in the file's vertex order.
        var hitUV = mesh.windingReversed ? (u: b1 + b2, v: b1) : (u: b1 + b2, v: b2)
        let b0 = 1.0 - b1 - b2
        if let uvs = mesh.uv, uvs[mesh.vertexIndices[vIndex]].u > -1.0e29 {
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

/// pbrt-v4 BilinearPatch support for a triangle-only renderer.
///
/// A patch is the surface p(u,v) = lerp(u, lerp(v, p00, p01), lerp(v, p10, p11)). Splitting
/// it along one diagonal is exact only for a parallelogram with affine normals and uvs;
/// every other patch is drawn as a grid fine enough that the difference is not visible,
/// with the patch's own normal (or the interpolated "N") and uv at every grid vertex.
enum BilinearPatchTessellation {
    static let maxSegments = 16
    /// Triangles the grids may add on top of two per patch.
    static let extraTriangleBudget = 2_000_000
    /// Above this many patches, patches without "uv" keep shared vertices (and the
    /// per-triangle default uv) instead of getting four vertices of their own.
    static let ownVertexPatchLimit = 262_144
    /// Marks a vertex without uv (the value of WavefrontIntegrator.missingMeshUVSentinel).
    static let missingUV: (u: Float, v: Float) = (-1.0e30, -1.0e30)

    /// Appends triangles for the patches in `quadIndices` (four per patch, in pbrt's corner
    /// order p00, p10, p01, p11) to `triIndices`, adding vertices where a patch needs them.
    /// `n` and `uv` are created when a patch needs per-vertex values the mesh did not
    /// have; vertices of other faces then carry a zero normal (shade with the face normal)
    /// and `missingUV` (use the default triangle uv).
    /// Returns the number of triangles emitted for each patch, in order.
    @discardableResult
    static func append(quadIndices: [Int],
                       p: inout [Point3f],
                       n: inout [Normal3f]?,
                       uv: inout [(u: Float, v: Float)]?,
                       triIndices: inout [Int]) -> [Int] {
        let patchCount = quadIndices.count / 4
        guard patchCount > 0 else { return [] }
        var trianglesPerPatch = [Int](repeating: 2, count: patchCount)
        let sourceVertexCount = p.count
        let sourceNormals = (n?.count == sourceVertexCount) ? n : nil
        let sourceUVs = (uv?.count == sourceVertexCount) ? uv : nil
        let ownDefaultUV = sourceUVs == nil && patchCount <= ownVertexPatchLimit

        func lerp(_ t: Float, _ a: simd_float3, _ b: simd_float3) -> simd_float3 { a + (b - a) * t }
        func lerp2(_ t: Float, _ a: simd_float2, _ b: simd_float2) -> simd_float2 { a + (b - a) * t }
        func unit(_ v: simd_float3) -> simd_float3 {
            let l = simd_length(v)
            return l > 0 && l.isFinite ? v / l : .zero
        }

        // 1. Grid resolution per patch.
        var segments = [UInt8](repeating: 1, count: patchCount)
        for patch in 0..<patchCount {
            let i = patch * 4
            let p00 = p[quadIndices[i]].toSIMD3(), p10 = p[quadIndices[i + 1]].toSIMD3()
            let p01 = p[quadIndices[i + 2]].toSIMD3(), p11 = p[quadIndices[i + 3]].toSIMD3()
            let twist = p00 - p10 - p01 + p11
            let longest = max(max(simd_length(p10 - p00), simd_length(p11 - p01)),
                              max(simd_length(p01 - p00), simd_length(p11 - p10)))
            guard longest > 0, longest.isFinite else { continue }
            // The diagonal split is off by at most |twist| / (4 N^2).
            var need = 100 * simd_length(twist) / longest
            if let sourceNormals {
                let n00 = unit(sourceNormals[quadIndices[i]].toSIMD3()), n10 = unit(sourceNormals[quadIndices[i + 1]].toSIMD3())
                let n01 = unit(sourceNormals[quadIndices[i + 2]].toSIMD3()), n11 = unit(sourceNormals[quadIndices[i + 3]].toSIMD3())
                need = max(need, 25 * simd_length(n00 - n10 - n01 + n11))
            }
            if let sourceUVs {
                func st(_ k: Int) -> simd_float2 { simd_float2(sourceUVs[quadIndices[i + k]].u, sourceUVs[quadIndices[i + k]].v) }
                need = max(need, 100 * simd_length(st(0) - st(1) - st(2) + st(3)))
            } else if !ownDefaultUV {
                // Only the surface itself matters: ignore a twist within the patch's plane.
                let normal = unit(simd_cross(p10 - p00, p01 - p00) + simd_cross(p01 - p11, p10 - p11))
                need = 100 * abs(simd_dot(twist, normal)) / longest
                if let sourceNormals {
                    let n00 = unit(sourceNormals[quadIndices[i]].toSIMD3()), n10 = unit(sourceNormals[quadIndices[i + 1]].toSIMD3())
                    let n01 = unit(sourceNormals[quadIndices[i + 2]].toSIMD3()), n11 = unit(sourceNormals[quadIndices[i + 3]].toSIMD3())
                    need = max(need, 25 * simd_length(n00 - n10 - n01 + n11))
                }
            }
            if need.isFinite, need > 1 {
                segments[patch] = UInt8(min(maxSegments, Int(need.squareRoot().rounded(.up))))
            }
        }
        var cap = maxSegments
        while cap > 1 {
            var extra = 0
            for s in segments where s > 1 {
                let c = min(Int(s), cap)
                extra += 2 * c * c - 2
            }
            if extra <= extraTriangleBudget { break }
            cap /= 2
        }

        // 2. Emit triangles.
        var outN = sourceNormals
        var outUV = sourceUVs
        func ensureNormals() {
            if outN == nil { outN = [Normal3f](repeating: Normal3f(0, 0, 0), count: p.count) }
        }
        func ensureUVs() {
            if outUV == nil { outUV = [(u: Float, v: Float)](repeating: missingUV, count: p.count) }
        }
        func addVertex(_ position: simd_float3, _ normal: simd_float3, _ st: (u: Float, v: Float)) -> Int {
            p.append(Point3f(position.x, position.y, position.z))
            outN?.append(Normal3f(normal.x, normal.y, normal.z))
            outUV?.append(st)
            return p.count - 1
        }
        triIndices.reserveCapacity(triIndices.count + patchCount * 6)
        for patch in 0..<patchCount {
            let i = patch * 4
            let v00 = quadIndices[i], v10 = quadIndices[i + 1], v01 = quadIndices[i + 2], v11 = quadIndices[i + 3]
            let count = min(Int(segments[patch]), cap)
            if count <= 1 {
                if ownDefaultUV {
                    // Without "uv" the texture coordinates are the patch's own (u, v).
                    ensureUVs()
                    let corners: [(Int, Float, Float)] = [(v00, 0, 0), (v10, 1, 0), (v01, 0, 1), (v11, 1, 1)]
                    var own: [Int] = []
                    for (src, cu, cv) in corners {
                        let normal = sourceNormals?[src].toSIMD3() ?? .zero
                        own.append(addVertex(p[src].toSIMD3(), normal, (cu, cv)))
                    }
                    triIndices.append(contentsOf: [own[0], own[1], own[3], own[0], own[3], own[2]])
                } else {
                    triIndices.append(contentsOf: [v00, v10, v11, v00, v11, v01])
                }
                continue
            }

            let p00 = p[v00].toSIMD3(), p10 = p[v10].toSIMD3(), p01 = p[v01].toSIMD3(), p11 = p[v11].toSIMD3()
            var n00 = simd_float3.zero, n10 = simd_float3.zero, n01 = simd_float3.zero, n11 = simd_float3.zero
            if let sourceNormals {
                n00 = sourceNormals[v00].toSIMD3(); n10 = sourceNormals[v10].toSIMD3()
                n01 = sourceNormals[v01].toSIMD3(); n11 = sourceNormals[v11].toSIMD3()
            }
            var s00 = simd_float2(0, 0), s10 = simd_float2(1, 0), s01 = simd_float2(0, 1), s11 = simd_float2(1, 1)
            if let sourceUVs {
                s00 = simd_float2(sourceUVs[v00].u, sourceUVs[v00].v); s10 = simd_float2(sourceUVs[v10].u, sourceUVs[v10].v)
                s01 = simd_float2(sourceUVs[v01].u, sourceUVs[v01].v); s11 = simd_float2(sourceUVs[v11].u, sourceUVs[v11].v)
            }
            ensureNormals()
            ensureUVs()
            trianglesPerPatch[patch] = 2 * count * count
            let base = p.count
            let fallbackNormal = unit(simd_cross(p10 - p00, p01 - p00) + simd_cross(p01 - p11, p10 - p11))
            for row in 0...count {
                let v = Float(row) / Float(count)
                for column in 0...count {
                    let u = Float(column) / Float(count)
                    let position = lerp(u, lerp(v, p00, p01), lerp(v, p10, p11))
                    var normal: simd_float3
                    if sourceNormals != nil {
                        normal = unit(lerp(u, lerp(v, n00, n01), lerp(v, n10, n11)))
                    } else {
                        let dpdu = lerp(v, p10, p11) - lerp(v, p00, p01)
                        let dpdv = lerp(u, p01, p11) - lerp(u, p00, p10)
                        normal = unit(simd_cross(dpdu, dpdv))
                        if normal == .zero { normal = fallbackNormal }
                    }
                    let st = lerp2(u, lerp2(v, s00, s01), lerp2(v, s10, s11))
                    _ = addVertex(position, normal, (st.x, st.y))
                }
            }
            let stride = count + 1
            for row in 0..<count {
                for column in 0..<count {
                    let a = base + row * stride + column   // (u, v)
                    let b = a + 1                           // (u + du, v)
                    let c = a + stride                      // (u, v + dv)
                    let d = c + 1                           // (u + du, v + dv)
                    triIndices.append(contentsOf: [a, b, d, a, d, c])
                }
            }
        }
        if outN != nil { n = outN }
        if outUV != nil { uv = outUV }
        return trianglesPerPatch
    }
}

extension TriangleMesh {
    /// The triangles `firstTriangle ..< firstTriangle + triangleCount` as a mesh of their
    /// own, with only the vertices they use.
    func subMesh(firstTriangle: Int, triangleCount: Int) -> TriangleMesh {
        var remap: [Int: Int] = [:]
        var newIndices: [Int] = []
        var newP: [Point3f] = []
        var newN: [Normal3f] = []
        var newUV: [(u: Float, v: Float)] = []
        var newS: [Vector3f] = []
        let tangents = (s?.count == p.count) ? s : nil
        newIndices.reserveCapacity(triangleCount * 3)
        for i in (firstTriangle * 3)..<((firstTriangle + triangleCount) * 3) {
            let old = vertexIndices[i]
            if let mapped = remap[old] {
                newIndices.append(mapped)
            } else {
                remap[old] = newP.count
                newIndices.append(newP.count)
                newP.append(p[old])
                if let n { newN.append(n[old]) }
                if let uv { newUV.append(uv[old]) }
                if let tangents { newS.append(tangents[old]) }
            }
        }
        let piece = TriangleMesh(nTriangles: triangleCount, nVertices: newP.count, vertexIndices: newIndices,
                                 p: newP, n: n == nil ? nil : newN, uv: uv == nil ? nil : newUV)
        piece.windingReversed = windingReversed
        piece.s = tangents == nil ? nil : newS
        return piece
    }
}
