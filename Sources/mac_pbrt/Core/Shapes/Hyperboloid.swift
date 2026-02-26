import Foundation

public struct Hyperboloid: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool
    
    public let p1, p2: Point3f
    public let zMin, zMax: Float
    public let phiMax: Float
    public let rMax: Float
    public let ah, ch: Float
    
    public init(objectToWorld: Transform, worldToObject: Transform,
                reverseOrientation: Bool, p1: Point3f, p2: Point3f, phiMax: Float) {
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.reverseOrientation = reverseOrientation
        self.transformSwapsHandedness = objectToWorld.swapsHandedness
        self.p1 = p1
        self.p2 = p2
        self.phiMax = max(0, min(360, phiMax)) * .pi / 180.0
        
        let radA = sqrt(p1.x * p1.x + p1.y * p1.y)
        let radB = sqrt(p2.x * p2.x + p2.y * p2.y)
        self.rMax = max(radA, radB)
        self.zMin = min(p1.z, p2.z)
        self.zMax = max(p1.z, p2.z)
        
        if p1.z == 0 {
            ah = radA
            ch = radA * p2.z / sqrt(p2.x * p2.x + p2.y * p2.y - radA * radA)
        } else if p2.z == 0 {
            ah = radB
            ch = radB * p1.z / sqrt(p1.x * p1.x + p1.y * p1.y - radB * radB)
        } else {
            // Implicit equation is x^2/a^2 + y^2/a^2 - z^2/c^2 = 1
            var a2 = 0.0, c2 = 0.0
            
            // For standard hyperboloid of one sheet:
            let xy1 = p1.x * p1.x + p1.y * p1.y
            let xy2 = p2.x * p2.x + p2.y * p2.y
            let z12 = p1.z * p1.z
            let z22 = p2.z * p2.z
            
            if z12 != z22 {
                // (xy1 - a^2)/z1^2 = (xy2 - a^2)/z2^2
                // xy1*z2^2 - a^2*z2^2 = xy2*z1^2 - a^2*z1^2
                a2 = Double(xy1 * z22 - xy2 * z12) / Double(z22 - z12)
                c2 = Double(z12) / (Double(xy1) / a2 - 1.0)
            } else {
                a2 = Double(xy1)
                c2 = 1.0
            }
            ah = Float(sqrt(max(0, a2)))
            ch = Float(sqrt(max(1e-5, c2))) // Prevent division by zero
        }
    }
    
    public func bounds() -> Bounds3f {
        let pMin = Point3f(-rMax, -rMax, zMin)
        let pMax = Point3f(rMax, rMax, zMax)
        return objectToWorld.apply(Bounds3f(pMin, pMax))
    }
    
    public func area() -> Float {
        // Approximate area using integration over standard parameterization
        return phiMax / 6.0 * (2 * rMax * rMax + p1.x * p1.x + p1.y * p1.y + p2.x * p2.x + p2.y * p2.y)
    }
    
    public func intersect(ray r: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let ray = worldToObject.apply(r)
        
        let a = ch * ch * (ray.d.x * ray.d.x + ray.d.y * ray.d.y) - ah * ah * ray.d.z * ray.d.z
        let b = 2 * (ch * ch * (ray.d.x * ray.o.x + ray.d.y * ray.o.y) - ah * ah * ray.d.z * ray.o.z)
        let c = ch * ch * (ray.o.x * ray.o.x + ray.o.y * ray.o.y) - ah * ah * ray.o.z * ray.o.z - ah * ah * ch * ch
        
        var t0: Float = 0, t1: Float = 0
        let aDouble = Double(a)
        let bDouble = Double(b)
        let cDouble = Double(c)
        let discr = bDouble * bDouble - 4 * aDouble * cDouble
        if discr < 0 { return nil }
        
        let rootDiscr = sqrt(discr)
        let q: Double = (bDouble < 0) ? -0.5 * (bDouble - rootDiscr) : -0.5 * (bDouble + rootDiscr)
        t0 = Float(q / aDouble)
        t1 = Float(cDouble / q)
        if t0 > t1 { swap(&t0, &t1) }
        
        if t0 > ray.tMax || t1 <= 0 { return nil }
        var tShapeHit = t0
        if tShapeHit <= 0 {
            tShapeHit = t1
            if tShapeHit > ray.tMax { return nil }
        }
        
        var pHit = ray.at(tShapeHit)
        var phi = atan2(pHit.y, pHit.x)
        if phi < 0 { phi += 2 * .pi }
        
        if pHit.z < zMin || pHit.z > zMax || phi > phiMax {
            if tShapeHit == t1 { return nil }
            tShapeHit = t1
            if t1 > ray.tMax { return nil }
            
            pHit = ray.at(tShapeHit)
            phi = atan2(pHit.y, pHit.x)
            if phi < 0 { phi += 2 * .pi }
            if pHit.z < zMin || pHit.z > zMax || phi > phiMax { return nil }
        }
        
        let u = phi / phiMax
        let v = (pHit.z - p1.z) / (p2.z - p1.z)
        
        let dpdu = Vector3f(-phiMax * pHit.y, phiMax * pHit.x, 0)
        let dpdv = Vector3f((p2.x - p1.x), (p2.y - p1.y), (p2.z - p1.z))
        
        let d2Pduu = Vector3f(pHit.x, pHit.y, 0) * (-phiMax * phiMax)
        let d2Pduv = Vector3f(0, 0, 0)
        let d2Pdvv = Vector3f(0, 0, 0)
        
        let E = dpdu.dot(dpdu)
        let F = dpdu.dot(dpdv)
        let G = dpdv.dot(dpdv)
        let nObj = dpdu.cross(dpdv).normalized()
        let e = nObj.dot(d2Pduu)
        let f = nObj.dot(d2Pduv)
        let g = nObj.dot(d2Pdvv)
        let invEGF2 = 1.0 / (E * G - F * F)
        let dndu = Normal3f((f * F - e * G) * invEGF2 * dpdu.x + (e * F - f * E) * invEGF2 * dpdv.x,
                            (f * F - e * G) * invEGF2 * dpdu.y + (e * F - f * E) * invEGF2 * dpdv.y,
                            (f * F - e * G) * invEGF2 * dpdu.z + (e * F - f * E) * invEGF2 * dpdv.z)
        let dndv = Normal3f((g * F - f * G) * invEGF2 * dpdu.x + (f * F - g * E) * invEGF2 * dpdv.x,
                            (g * F - f * G) * invEGF2 * dpdu.y + (f * F - g * E) * invEGF2 * dpdv.y,
                            (g * F - f * G) * invEGF2 * dpdu.z + (f * F - g * E) * invEGF2 * dpdv.z)
        
        let n = Normal3f(nObj.x, nObj.y, nObj.z).normalized()
        var nWorld = objectToWorld.apply(n)
        if reverseOrientation != transformSwapsHandedness { nWorld = -nWorld }
        
        let si = SurfaceInteraction(
            p: objectToWorld.apply(pHit),
            n: nWorld,
            wo: -r.d,
            uv: (u, v),
            dpdu: objectToWorld.apply(dpdu),
            dpdv: objectToWorld.apply(dpdv),
            dndu: objectToWorld.apply(dndu),
            dndv: objectToWorld.apply(dndv),
            time: r.time
        )
        return (tShapeHit, si)
    }
    
    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) { return (Interaction(p: Point3f(0,0,0), n: Normal3f(0,0,0), wo: Vector3f(0,0,0), time: 0), 0) }
    public func pdf(interaction: Interaction) -> Float { return 0 }
    
    public func tesselate() -> TriangleMesh {
        let nPhi = 32
        let nZ = 16
        
        var p: [Point3f] = []
        var n: [Normal3f] = []
        var uv: [(u: Float, v: Float)] = []
        var indices: [Int] = []
        
        for i in 0...nZ {
            let z = zMin + (zMax - zMin) * Float(i) / Float(nZ)
            let v = Float(i) / Float(nZ)
            let rHit = ah * sqrt(1 + (z * z) / (ch * ch))
            
            for j in 0...nPhi {
                let phi = phiMax * Float(j) / Float(nPhi)
                let u = Float(j) / Float(nPhi)
                
                let cosPhi = cos(phi)
                let sinPhi = sin(phi)
                
                let pos = Point3f(rHit * cosPhi, rHit * sinPhi, z)
                let dpdv = Vector3f((p2.x - p1.x), (p2.y - p1.y), (p2.z - p1.z))
                let normObj = Vector3f(pos.x, pos.y, 0).cross(dpdv).normalized()
                p.append(pos)
                n.append(Normal3f(normObj.x, normObj.y, normObj.z))
                uv.append((u, v))
            }
        }
        
        for i in 0..<nZ {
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
        
        return TriangleMesh(nTriangles: indices.count / 3, nVertices: p.count, vertexIndices: indices, p: p, n: n, uv: uv, reverseOrientation: reverseOrientation)
    }
}
