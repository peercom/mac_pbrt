import Foundation

public struct Sphere: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool
    public let radius: Float
    public let zMin, zMax: Float
    public let phiMax: Float

    public init(objectToWorld: Transform, worldToObject: Transform, 
                reverseOrientation: Bool, radius: Float, 
                zMin: Float, zMax: Float, phiMax: Float) {
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.reverseOrientation = reverseOrientation
        self.transformSwapsHandedness = objectToWorld.swapsHandedness
        self.radius = radius
        self.zMin = zMin
        self.zMax = zMax
        self.phiMax = phiMax
    }

    public func bounds() -> Bounds3f {
        let p1 = Point3f(-radius, -radius, zMin)
        let p2 = Point3f(radius, radius, zMax)
        return objectToWorld.apply(Bounds3f(p1, p2))
    }

    public func area() -> Float {
        phiMax * radius * (zMax - zMin)
    }
    
    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) {
        let z = 1.0 - 2.0 * u.x
        let r = sqrt(max(0, 1.0 - z * z))
        let phi = 2.0 * Float.pi * u.y
        let pObj = Point3f(radius * r * cos(phi), radius * r * sin(phi), radius * z)
        let nObj = Normal3f(pObj.x, pObj.y, pObj.z).normalized()
        let pWorld = objectToWorld.apply(pObj)
        var nWorld = objectToWorld.apply(nObj).normalized()
        if reverseOrientation != transformSwapsHandedness { nWorld = -nWorld }
        
        let it = Interaction(p: pWorld, n: nWorld, wo: Vector3f(0, 0, 0), time: 0)
        let pdfVal = 1.0 / area()
        return (it, pdfVal)
    }

    public func pdf(interaction: Interaction) -> Float {
        return 1.0 / area()
    }

    public func intersect(ray r: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        // Transform ray to object space
        let ray = worldToObject.apply(r)

        // Compute quadratic sphere coefficients
        let a = ray.d.x * ray.d.x + ray.d.y * ray.d.y + ray.d.z * ray.d.z
        let b = 2 * (ray.d.x * ray.o.x + ray.d.y * ray.o.y + ray.d.z * ray.o.z)
        let c = ray.o.x * ray.o.x + ray.o.y * ray.o.y + ray.o.z * ray.o.z - radius * radius

        // Solve quadratic equation for t
        var t0: Float = 0, t1: Float = 0
        if !solveQuadratic(a: a, b: b, c: c, t0: &t0, t1: &t1) { return nil }

        // Check quadric shape t0 and t1 for nearest intersection
        if t0 > ray.tMax || t1 <= 0 { return nil }
        var tShapeHit = t0
        if tShapeHit <= 0 {
            tShapeHit = t1
            if tShapeHit > ray.tMax { return nil }
        }

        // Compute sphere hit position and phi
        let pHit = ray.at(tShapeHit)
        
        // Compute (u, v) and partial derivatives
        let phi = atan2(pHit.y, pHit.x)
        let theta = acos(max(-1, min(1, pHit.z / radius)))
        let u = phi / phiMax
        let v = (theta - (acos(zMax / radius))) / (acos(zMin / radius) - acos(zMax / radius))
        
        // Compute surface normal in world space
        let n = Normal3f(pHit.x, pHit.y, pHit.z).normalized()
        var nWorld = objectToWorld.apply(n)
        if reverseOrientation != transformSwapsHandedness { nWorld = -nWorld }

        let si = SurfaceInteraction(
            p: objectToWorld.apply(pHit),
            n: nWorld,
            wo: -r.d,
            uv: (u, v),
            dpdu: Vector3f(-phiMax * pHit.y, phiMax * pHit.x, 0),
            dpdv: Vector3f(pHit.z * cos(phi), pHit.z * sin(phi), -radius * sin(theta)),
            dndu: Normal3f(0, 0, 0),
            dndv: Normal3f(0, 0, 0),
            time: r.time
        )
        
        return (tShapeHit, si)
    }

    private func solveQuadratic(a: Float, b: Float, c: Float, t0: inout Float, t1: inout Float) -> Bool {
        let discr = Double(b) * Double(b) - 4 * Double(a) * Double(c)
        if discr < 0 { return false }
        let rootDiscr = sqrt(discr)
        let q: Double = (b < 0) ? -0.5 * (Double(b) - rootDiscr) : -0.5 * (Double(b) + rootDiscr)
        t0 = Float(q / Double(a))
        t1 = Float(Double(c) / q)
        if t0 > t1 { swap(&t0, &t1) }
        return true
    }

    public func tesselate() -> TriangleMesh {
        // Use higher tessellation for large spheres (e.g. environment spheres)
        let base = radius > 10.0 ? 64 : 32
        let nPhi = base
        let nTheta = base
        var p: [Point3f] = []
        var n: [Normal3f] = []
        var uv: [(u: Float, v: Float)] = []
        
        for i in 0...nTheta {
            let theta = Float.pi * Float(i) / Float(nTheta)
            let cosTheta = cos(theta)
            let sinTheta = sin(theta)
            for j in 0...nPhi {
                let phi = 2.0 * Float.pi * Float(j) / Float(nPhi)
                let cosPhi = cos(phi)
                let sinPhi = sin(phi)
                
                let pos = Point3f(radius * sinTheta * cosPhi,
                                  radius * sinTheta * sinPhi,
                                  radius * cosTheta)
                p.append(pos)
                n.append(Normal3f(pos.x, pos.y, pos.z).normalized())
                uv.append((Float(j) / Float(nPhi), Float(i) / Float(nTheta)))
            }
        }
        
        var indices: [Int] = []
        for i in 0..<nTheta {
            for j in 0..<nPhi {
                let first = i * (nPhi + 1) + j
                let second = first + nPhi + 1
                
                indices.append(first)
                indices.append(second)
                indices.append(first + 1)
                
                indices.append(second)
                indices.append(second + 1)
                indices.append(first + 1)
            }
        }
        
        return TriangleMesh(nTriangles: indices.count / 3, nVertices: p.count, 
                            vertexIndices: indices, p: p, n: n, uv: uv, reverseOrientation: reverseOrientation)
    }
}

// Add transform helper to apply to Bounds
extension Transform {
    public func apply(_ b: Bounds3f) -> Bounds3f {
        var ret = Bounds3f(apply(b.corner(0)))
        for i in 1..<8 {
            ret = ret.union(Bounds3f(apply(b.corner(i))))
        }
        return ret
    }
}

// Add transform helper to apply to Ray
extension Transform {
    public func apply(_ r: Ray) -> Ray {
        let o = apply(r.o)
        let d = apply(r.d)
        return Ray(o: o, d: d, tMax: r.tMax, time: r.time)
    }
}
