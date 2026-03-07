import Foundation

// MARK: - Loop Subdivision Data Structures

// SDVertex uses reference semantics for the pointer-heavy topology
private final class SDVertex {
    var p: Point3f
    var startFace: SDFace?
    var child: SDVertex?
    var regular = false
    var boundary = false

    init(_ p: Point3f) {
        self.p = p
    }

    func valence() -> Int {
        if !boundary {
            // Interior vertex: count faces in the one-ring
            var count = 1
            var f = startFace!.nextFace(vertex: self)
            while f !== startFace {
                count += 1
                f = f!.nextFace(vertex: self)
            }
            return count
        } else {
            // Boundary vertex: walk forward then count
            var count = 1
            var f: SDFace? = startFace
            while let face = f {
                count += 1
                f = face.nextFace(vertex: self)
            }
            // Walk backward
            f = startFace!.prevFace(vertex: self)
            while let face = f {
                count += 1
                f = face.prevFace(vertex: self)
            }
            return count
        }
    }

    func oneRing() -> [Point3f] {
        if !boundary {
            var ring = [Point3f]()
            var f: SDFace? = startFace
            repeat {
                ring.append(f!.nextVert(vertex: self).p)
                f = f!.nextFace(vertex: self)
            } while f !== startFace
            return ring
        } else {
            var ring = [Point3f]()
            // Walk forward to find the boundary edge
            var f: SDFace? = startFace
            while let face = f?.nextFace(vertex: self) {
                f = face
            }
            // Now f is the last face in the forward direction
            ring.append(f!.nextVert(vertex: self).p)
            // Walk backward collecting vertices
            while let face = f {
                ring.append(face.prevVert(vertex: self).p)
                f = face.prevFace(vertex: self)
            }
            return ring
        }
    }
}

private final class SDFace {
    var v = [SDVertex?](repeating: nil, count: 3)
    var f = [SDFace?](repeating: nil, count: 3)
    var children = [SDFace?](repeating: nil, count: 4)

    func vnum(_ vert: SDVertex) -> Int {
        for i in 0..<3 {
            if v[i] === vert { return i }
        }
        fatalError("SDFace.vnum: vertex not found in face")
    }

    func nextFace(vertex: SDVertex) -> SDFace? {
        return f[vnum(vertex)]
    }

    func prevFace(vertex: SDVertex) -> SDFace? {
        return f[(vnum(vertex) + 2) % 3]
    }

    func nextVert(vertex: SDVertex) -> SDVertex {
        return v[(vnum(vertex) + 1) % 3]!
    }

    func prevVert(vertex: SDVertex) -> SDVertex {
        return v[(vnum(vertex) + 2) % 3]!
    }

    func otherVert(v0: SDVertex, v1: SDVertex) -> SDVertex {
        for i in 0..<3 {
            if v[i] !== v0 && v[i] !== v1 { return v[i]! }
        }
        fatalError("SDFace.otherVert: couldn't find other vertex")
    }
}

// SDEdge for hashing edges during adjacency building
private struct SDEdge: Hashable {
    let v0: ObjectIdentifier
    let v1: ObjectIdentifier
    var f0: SDFace?
    var f0EdgeNum: Int

    init(v0: SDVertex, v1: SDVertex) {
        // Order by ObjectIdentifier to ensure consistent hashing
        let id0 = ObjectIdentifier(v0)
        let id1 = ObjectIdentifier(v1)
        if id0 < id1 {
            self.v0 = id0
            self.v1 = id1
        } else {
            self.v0 = id1
            self.v1 = id0
        }
        self.f0 = nil
        self.f0EdgeNum = 0
    }

    static func == (lhs: SDEdge, rhs: SDEdge) -> Bool {
        return lhs.v0 == rhs.v0 && lhs.v1 == rhs.v1
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(v0)
        hasher.combine(v1)
    }
}

// MARK: - Helper Functions

private func beta(_ valence: Int) -> Float {
    if valence == 3 {
        return 3.0 / 16.0
    } else {
        return 3.0 / (8.0 * Float(valence))
    }
}

private func loopGamma(_ valence: Int) -> Float {
    return 1.0 / (Float(valence) + 3.0 / (8.0 * beta(valence)))
}

private func weightOneRing(_ vert: SDVertex, _ beta: Float) -> Point3f {
    let ring = vert.oneRing()
    let valence = ring.count
    // p = (1 - valence * beta) * vert.p + beta * sum(ring)
    let w0 = 1.0 - Float(valence) * beta
    var sx = w0 * vert.p.x
    var sy = w0 * vert.p.y
    var sz = w0 * vert.p.z
    for rp in ring {
        sx += beta * rp.x
        sy += beta * rp.y
        sz += beta * rp.z
    }
    return Point3f(sx, sy, sz)
}

private func weightBoundary(_ vert: SDVertex, _ beta: Float) -> Point3f {
    let ring = vert.oneRing()
    let valence = ring.count
    // For boundary: (1-2*beta)*vert.p + beta*(first + last)
    let w0 = 1.0 - 2.0 * beta
    let sx = w0 * vert.p.x + beta * (ring[0].x + ring[valence - 1].x)
    let sy = w0 * vert.p.y + beta * (ring[0].y + ring[valence - 1].y)
    let sz = w0 * vert.p.z + beta * (ring[0].z + ring[valence - 1].z)
    return Point3f(sx, sy, sz)
}

// MARK: - Main Loop Subdivision Function

func loopSubdivide(nLevels: Int, indices: [Int], points: [Point3f],
                   objectToWorld: Transform, reverseOrientation: Bool) -> TriangleMesh {
    // 1. Build initial mesh topology
    let nVertices = points.count
    let nFaces = indices.count / 3

    var vertices = [SDVertex]()
    vertices.reserveCapacity(nVertices)
    for i in 0..<nVertices {
        vertices.append(SDVertex(points[i]))
    }

    var faces = [SDFace]()
    faces.reserveCapacity(nFaces)
    for _ in 0..<nFaces {
        faces.append(SDFace())
    }

    // Set face-vertex pointers
    for i in 0..<nFaces {
        let f = faces[i]
        for j in 0..<3 {
            let vIdx = indices[3 * i + j]
            f.v[j] = vertices[vIdx]
            vertices[vIdx].startFace = f
        }
    }

    // Set face neighbor pointers using edge dictionary
    var edgeDict = [SDEdge: (face: SDFace, edgeNum: Int)]()
    for i in 0..<nFaces {
        let f = faces[i]
        for edgeNum in 0..<3 {
            let v0 = f.v[edgeNum]!
            let v1 = f.v[(edgeNum + 1) % 3]!
            let edge = SDEdge(v0: v0, v1: v1)
            if let existing = edgeDict[edge] {
                // Found matching edge — set neighbors
                existing.face.f[existing.edgeNum] = f
                f.f[edgeNum] = existing.face
                edgeDict.removeValue(forKey: edge)
            } else {
                edgeDict[edge] = (face: f, edgeNum: edgeNum)
            }
        }
    }

    // 2. Classify vertices as boundary/regular
    for v in vertices {
        // Boundary if any adjacent face has a nil neighbor
        var f: SDFace? = v.startFace
        var isBoundary = false
        repeat {
            let i = f!.vnum(v)
            if f!.f[i] == nil {
                isBoundary = true
                break
            }
            f = f!.nextFace(vertex: v)
        } while f !== v.startFace && f != nil
        if f == nil { isBoundary = true }

        v.boundary = isBoundary
        if !isBoundary {
            v.regular = (v.valence() == 6)
        } else {
            v.regular = (v.valence() == 4)
        }
    }

    // 3. Refine mesh for each level
    var currentVertices = vertices
    var currentFaces = faces

    for _ in 0..<nLevels {
        // Allocate new child faces (4 per old face)
        var newFaces = [SDFace]()
        newFaces.reserveCapacity(currentFaces.count * 4)
        for f in currentFaces {
            for j in 0..<4 {
                let child = SDFace()
                f.children[j] = child
                newFaces.append(child)
            }
        }

        // Allocate child vertices for even (existing) vertices
        var newVertices = [SDVertex]()
        for v in currentVertices {
            let child = SDVertex(v.p)
            child.regular = v.regular
            child.boundary = v.boundary
            v.child = child
            newVertices.append(child)
        }

        // Compute new even vertex positions
        for v in currentVertices {
            if !v.boundary {
                if v.regular {
                    v.child!.p = weightOneRing(v, 1.0 / 16.0)
                } else {
                    v.child!.p = weightOneRing(v, beta(v.valence()))
                }
            } else {
                v.child!.p = weightBoundary(v, 1.0 / 8.0)
            }
        }

        // Create odd (edge) vertices — one per edge
        var edgeVerts = [SDEdge: SDVertex]()
        for f in currentFaces {
            for k in 0..<3 {
                let v0 = f.v[k]!
                let v1 = f.v[(k + 1) % 3]!
                let edge = SDEdge(v0: v0, v1: v1)
                if edgeVerts[edge] == nil {
                    let vert = SDVertex(Point3f(0, 0, 0))
                    newVertices.append(vert)

                    let isBoundary = (f.f[k] == nil)
                    vert.boundary = isBoundary
                    vert.regular = true
                    vert.startFace = f.children[3]

                    if isBoundary {
                        // Boundary edge: midpoint
                        vert.p = Point3f(
                            0.5 * (v0.p.x + v1.p.x),
                            0.5 * (v0.p.y + v1.p.y),
                            0.5 * (v0.p.z + v1.p.z)
                        )
                    } else {
                        // Interior edge: 3/8 * (v0+v1) + 1/8 * (v2+v3)
                        let v2 = f.otherVert(v0: v0, v1: v1)
                        let v3 = f.f[k]!.otherVert(v0: v0, v1: v1)
                        vert.p = Point3f(
                            3.0/8.0 * (v0.p.x + v1.p.x) + 1.0/8.0 * (v2.p.x + v3.p.x),
                            3.0/8.0 * (v0.p.y + v1.p.y) + 1.0/8.0 * (v2.p.y + v3.p.y),
                            3.0/8.0 * (v0.p.z + v1.p.z) + 1.0/8.0 * (v2.p.z + v3.p.z)
                        )
                    }
                    edgeVerts[edge] = vert
                }
            }
        }

        // Update new face topology
        for f in currentFaces {
            for j in 0..<3 {
                // Set child vertex pointers
                // Child face j gets: even vertex j, odd edge j, odd edge (j+2)%3
                f.children[j]!.v[j] = f.v[j]!.child
                let edge0 = SDEdge(v0: f.v[j]!, v1: f.v[(j + 1) % 3]!)
                f.children[j]!.v[(j + 1) % 3] = edgeVerts[edge0]
                let edge1 = SDEdge(v0: f.v[j]!, v1: f.v[(j + 2) % 3]!)
                f.children[j]!.v[(j + 2) % 3] = edgeVerts[edge1]

                // Center child (child[3]) gets the 3 odd vertices
                let edgeCenter = SDEdge(v0: f.v[j]!, v1: f.v[(j + 1) % 3]!)
                f.children[3]!.v[j] = edgeVerts[edgeCenter]
            }
        }

        // Set neighbor pointers for children
        for f in currentFaces {
            for j in 0..<3 {
                // Child j's neighbor across edge j is in the neighbor face's children
                if let neighbor = f.f[j] {
                    // Find which edge of the neighbor this corresponds to
                    f.children[j]!.f[j] = neighbor.children[neighbor.vnum(f.v[j]!)]
                }
                // Child j's neighbor across edge (j+1)%3 is center child
                f.children[j]!.f[(j + 1) % 3] = f.children[3]
                // Child j's neighbor across edge (j+2)%3 — check prev face
                if let prevNeighbor = f.f[(j + 2) % 3] {
                    f.children[j]!.f[(j + 2) % 3] = prevNeighbor.children[prevNeighbor.vnum(f.v[j]!)]
                }
                // Center child's neighbors (edge j of center goes from edgeVert(j) to
                // edgeVert((j+1)%3), shared with corner child (j+1)%3)
                f.children[3]!.f[j] = f.children[(j + 1) % 3]
            }
        }

        // Update vertex startFace pointers
        for v in currentVertices {
            let faceIdx = v.startFace!.vnum(v)
            v.child!.startFace = v.startFace!.children[faceIdx]
        }

        currentVertices = newVertices
        currentFaces = newFaces
    }

    // 4. Push vertices to limit surface
    var pLimit = [Point3f]()
    pLimit.reserveCapacity(currentVertices.count)
    for v in currentVertices {
        if v.boundary {
            pLimit.append(weightBoundary(v, 1.0 / 5.0))
        } else {
            pLimit.append(weightOneRing(v, loopGamma(v.valence())))
        }
    }

    // 5. Compute normals from tangent vectors
    var ns = [Normal3f]()
    ns.reserveCapacity(currentVertices.count)
    for (idx, v) in currentVertices.enumerated() {
        let valence = v.valence()
        let ring = v.oneRing()

        var s = Vector3f(0, 0, 0)
        var t = Vector3f(0, 0, 0)

        if !v.boundary {
            for j in 0..<valence {
                let angle = 2.0 * Float.pi * Float(j) / Float(valence)
                s = s + Vector3f(cosf(angle) * ring[j].x,
                                 cosf(angle) * ring[j].y,
                                 cosf(angle) * ring[j].z)
                t = t + Vector3f(sinf(angle) * ring[j].x,
                                 sinf(angle) * ring[j].y,
                                 sinf(angle) * ring[j].z)
            }
        } else {
            // Boundary normals
            s = Vector3f(ring[valence - 1].x - ring[0].x,
                         ring[valence - 1].y - ring[0].y,
                         ring[valence - 1].z - ring[0].z)
            if valence == 2 {
                // t = center vertex - midpoint of ring
                t = Vector3f(ring[0].x + ring[1].x - 2.0 * pLimit[idx].x,
                             ring[0].y + ring[1].y - 2.0 * pLimit[idx].y,
                             ring[0].z + ring[1].z - 2.0 * pLimit[idx].z)
            } else if valence == 3 {
                t = Vector3f(ring[1].x - pLimit[idx].x,
                             ring[1].y - pLimit[idx].y,
                             ring[1].z - pLimit[idx].z)
            } else {
                // General boundary case with sin weights
                let theta = Float.pi / Float(valence - 1)
                for j in 0..<valence {
                    let w = sinf(Float(j) * theta)
                    t = t + Vector3f(w * ring[j].x, w * ring[j].y, w * ring[j].z)
                }
                let wCenter = sinf(0) + sinf(Float(valence - 1) * theta)
                t = t + Vector3f(-wCenter * pLimit[idx].x,
                                 -wCenter * pLimit[idx].y,
                                 -wCenter * pLimit[idx].z)
            }
        }

        let cross = s.cross(t)
        let len = cross.length
        if len > 0 {
            ns.append(Normal3f(cross.x / len, cross.y / len, cross.z / len))
        } else {
            ns.append(Normal3f(0, 0, 1))
        }
    }

    // 6. Apply objectToWorld transform
    for i in 0..<pLimit.count {
        pLimit[i] = objectToWorld.apply(pLimit[i])
        ns[i] = objectToWorld.apply(ns[i]).normalized()
    }

    // 7. Build triangle index array
    let nTris = currentFaces.count
    var triIndices = [Int]()
    triIndices.reserveCapacity(nTris * 3)

    // Build vertex-to-index map
    var vertexIndex = [ObjectIdentifier: Int]()
    for (i, v) in currentVertices.enumerated() {
        vertexIndex[ObjectIdentifier(v)] = i
    }

    for f in currentFaces {
        for j in 0..<3 {
            triIndices.append(vertexIndex[ObjectIdentifier(f.v[j]!)]!)
        }
    }

    return TriangleMesh(
        nTriangles: nTris,
        nVertices: pLimit.count,
        vertexIndices: triIndices,
        p: pLimit,
        n: ns,
        reverseOrientation: reverseOrientation
    )
}
