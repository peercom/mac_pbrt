import Foundation

public struct Cylinder: Shape {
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
        self.zMin = min(zMin, zMax)
        self.zMax = max(zMin, zMax)
        self.phiMax = max(0, min(360, phiMax)) * .pi / 180.0
    }
    
    public func bounds() -> Bounds3f {
        let p1 = Point3f(-radius, -radius, zMin)
        let p2 = Point3f(radius, radius, zMax)
        return objectToWorld.apply(Bounds3f(p1, p2))
    }
    
    public func area() -> Float {
        return (zMax - zMin) * radius * phiMax
    }
    
    public func intersect(ray r: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let ray = worldToObject.apply(r)
        
        let a = ray.d.x * ray.d.x + ray.d.y * ray.d.y
        let b = 2 * (ray.d.x * ray.o.x + ray.d.y * ray.o.y)
        let c = ray.o.x * ray.o.x + ray.o.y * ray.o.y - radius * radius
        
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
        
        // Parametric coordinate mapping
        let u = phi / phiMax
        let v = (pHit.z - zMin) / (zMax - zMin)
        
        let dpdu = Vector3f(-phiMax * pHit.y, phiMax * pHit.x, 0)
        let dpdv = Vector3f(0, 0, zMax - zMin)
        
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
    
    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) {
        let phi = phiMax * max(0.0, min(1.0, u.x))
        let z = zMin + (zMax - zMin) * max(0.0, min(1.0, u.y))
        let pObj = Point3f(radius * cos(phi), radius * sin(phi), z)
        let nObj = Normal3f(cos(phi), sin(phi), 0).normalized()
        let pWorld = objectToWorld.apply(pObj)
        var nWorld = objectToWorld.apply(nObj).normalized()
        if reverseOrientation != transformSwapsHandedness { nWorld = -nWorld }
        let uv = (
            u: phiMax > 0 ? phi / phiMax : 0,
            v: zMax != zMin ? (z - zMin) / (zMax - zMin) : 0
        )
        return (Interaction(p: pWorld, n: nWorld, wo: Vector3f(0, 0, 0), time: 0, uv: uv), 1.0 / area())
    }

    public func pdf(interaction: Interaction) -> Float { return 1.0 / area() }
    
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
            
            for j in 0...nPhi {
                let phi = phiMax * Float(j) / Float(nPhi)
                let u = Float(j) / Float(nPhi)
                
                let cosPhi = cos(phi)
                let sinPhi = sin(phi)
                
                let pos = Point3f(radius * cosPhi, radius * sinPhi, z)
                let norm = Normal3f(pos.x, pos.y, 0).normalized()
                
                p.append(pos)
                n.append(norm)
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
