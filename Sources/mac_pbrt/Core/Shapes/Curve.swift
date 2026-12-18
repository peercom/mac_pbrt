import Foundation
import simd

public struct Curve: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool

    public let type: String
    public let basis: String
    public let p: [Point3f]
    public let width: [Float]
    /// Normals of a "ribbon" curve at the ends of its cubic segments (one more than it
    /// has segments), in object space; empty for other curve types.
    public let n: [Normal3f]
    
    public init(objectToWorld: Transform, worldToObject: Transform, reverseOrientation: Bool, type: String, basis: String, p: [Point3f], width: [Float], n: [Normal3f] = []) {
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.reverseOrientation = reverseOrientation
        self.transformSwapsHandedness = objectToWorld.swapsHandedness
        self.type = type
        self.basis = basis
        self.p = p
        self.width = width
        self.n = n
    }
    
    public func area() -> Float {
        return tessellatedArea()
    }
    
    public func bounds() -> Bounds3f {
        var b = Bounds3f()
        for point in p {
            b = b.union(objectToWorld.apply(point))
        }
        let maxW = width.max() ?? 0.05
        b.pMin = b.pMin - Vector3f(maxW, maxW, maxW)
        b.pMax = b.pMax + Vector3f(maxW, maxW, maxW)
        return b
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let mesh = tesselate()
        var closest: (tHit: Float, si: SurfaceInteraction)? = nil
        for i in 0..<mesh.nTriangles {
            let tri = Triangle(objectToWorld: Transform(),
                               worldToObject: Transform(),
                               reverseOrientation: false,
                               mesh: mesh,
                               triangleIndex: i)
            guard let hit = tri.intersect(ray: ray) else { continue }
            if let current = closest {
                if hit.tHit < current.tHit {
                    closest = hit
                }
            } else {
                closest = hit
            }
        }
        return closest
    }

    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) {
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

    public func pdf(interaction: Interaction) -> Float {
        let area = tessellatedArea()
        return area > 0 ? 1.0 / area : 0
    }

    private func tessellatedArea() -> Float {
        let mesh = tesselate()
        var total: Float = 0
        for i in 0..<mesh.nTriangles {
            total += triangleArea(mesh: mesh, triangleIndex: i)
        }
        return total
    }

    private func triangleArea(mesh: TriangleMesh, triangleIndex: Int) -> Float {
        let i = triangleIndex * 3
        guard i + 2 < mesh.vertexIndices.count else { return 0 }
        let p0 = mesh.p[mesh.vertexIndices[i]]
        let p1 = mesh.p[mesh.vertexIndices[i + 1]]
        let p2 = mesh.p[mesh.vertexIndices[i + 2]]
        return 0.5 * (p1 - p0).cross(p2 - p0).length
    }
    
    // Evaluate Bezier curve
    private func evaluateBezier(p0: Point3f, p1: Point3f, p2: Point3f, p3: Point3f, t: Float) -> Point3f {
        let u = 1.0 - t
        let w0 = u * u * u
        let w1 = 3 * u * u * t
        let w2 = 3 * u * t * t
        let w3 = t * t * t
        let part0 = p0.toVector() * w0
        let part1 = p1.toVector() * w1
        let part2 = p2.toVector() * w2
        let part3 = p3.toVector() * w3
        let sum = part0 + part1 + part2 + part3
        return Point3f(sum.x, sum.y, sum.z)
    }
    
    private func evaluateBezierDerivative(p0: Point3f, p1: Point3f, p2: Point3f, p3: Point3f, t: Float) -> Vector3f {
        let u = 1.0 - t
        let w0 = -3 * u * u
        let w1 = 3 * u * (1 - 3 * t)
        let w2 = 3 * t * (2 - 3 * t)
        let w3 = 3 * t * t
        return (p0.toVector() * w0) + (p1.toVector() * w1) + (p2.toVector() * w2) + (p3.toVector() * w3)
    }
    
    public func tesselate() -> TriangleMesh {
        let segmentsPerCurve = 8
        let radialSegments = 4 // 4-sided prism to represent a cylinder efficiently
        
        let curveCount = max(0, (p.count - 1) / 3)
        if curveCount == 0 {
            return TriangleMesh(nTriangles: 0, nVertices: 0, vertexIndices: [], p: [], reverseOrientation: reverseOrientation)
        }
        
        var outP = [Point3f]()
        var outN = [Normal3f]()
        var outUV = [(u: Float, v: Float)]()
        var indices = [Int]()
        
        let w0 = width.first ?? 0.05
        let w1 = width.count > 1 ? (width.last ?? w0) : w0
        
        for c in 0..<curveCount {
            let p0 = p[c * 3]
            let p1 = p[c * 3 + 1]
            let p2 = p[c * 3 + 2]
            let p3 = p[c * 3 + 3]
            
            // Build framing
            var frameN = Normal3f(0, 1, 0)
            let T0 = evaluateBezierDerivative(p0: p0, p1: p1, p2: p2, p3: p3, t: 0.0).normalized()
            if abs(T0.y) > 0.99 {
                frameN = Normal3f(1, 0, 0)
            }
            let c0 = T0.cross(frameN.toVector()).normalized()
            frameN = Normal3f(c0.x, c0.y, c0.z)
            
            let startV = outP.count
            
            for i in 0...segmentsPerCurve {
                let t = Float(i) / Float(segmentsPerCurve)
                let pt = evaluateBezier(p0: p0, p1: p1, p2: p2, p3: p3, t: t)
                var deriv = evaluateBezierDerivative(p0: p0, p1: p1, p2: p2, p3: p3, t: t)
                if deriv.lengthSquared == 0 {
                    deriv = Vector3f(0, 1, 0)
                }
                let T = deriv.normalized()
                
                // Parallel transport frame
                let B = T.cross(frameN.toVector()).normalized()
                let cB = B.cross(T).normalized()
                frameN = Normal3f(cB.x, cB.y, cB.z)
                
                // Interpolate width
                let overall_t = (Float(c) + t) / Float(curveCount)
                let r = (w0 * (1.0 - overall_t) + w1 * overall_t) * 0.5
                
                for j in 0..<radialSegments {
                    let angle = Float(j) / Float(radialSegments) * 2.0 * Float.pi
                    let cosA = cos(angle)
                    let sinA = sin(angle)
                    
                    let offset = frameN.toVector() * (r * cosA) + B * (r * sinA)
                    let surfacePt = objectToWorld.apply(pt + offset)
                    let offsetN = offset.normalized()
                    let surfaceNorm = objectToWorld.apply(Normal3f(offsetN.x, offsetN.y, offsetN.z)) // Transform point, transform normal
                    
                    outP.append(surfacePt)
                    outN.append(surfaceNorm)
                    
                    // Keep v around the cross-section for the Marschner h parameter;
                    // u advances along the curve for texture lookup.
                    outUV.append((u: overall_t, v: Float(j) / Float(radialSegments)))
                }
            }
            
            // Generate triangles
            for i in 0..<segmentsPerCurve {
                for j in 0..<radialSegments {
                    let next_j = (j + 1) % radialSegments
                    
                    let v00 = startV + i * radialSegments + j
                    let v10 = startV + (i + 1) * radialSegments + j
                    let v01 = startV + i * radialSegments + next_j
                    let v11 = startV + (i + 1) * radialSegments + next_j
                    
                    // Triangle 1
                    indices.append(v00)
                    indices.append(v10)
                    indices.append(v11)
                    
                    // Triangle 2
                    indices.append(v00)
                    indices.append(v11)
                    indices.append(v01)
                }
            }
        }
        
        return TriangleMesh(
            nTriangles: indices.count / 3,
            nVertices: outP.count,
            vertexIndices: indices,
            p: outP,
            n: outN,
            uv: outUV,
            reverseOrientation: reverseOrientation
        )
    }
}
