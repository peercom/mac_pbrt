import Foundation

public struct Cone: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool
    
    public let radius: Float
    public let height: Float
    public let phiMax: Float
    
    public init(objectToWorld: Transform, worldToObject: Transform,
                reverseOrientation: Bool, radius: Float, height: Float, phiMax: Float) {
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.reverseOrientation = reverseOrientation
        self.transformSwapsHandedness = objectToWorld.swapsHandedness
        self.radius = radius
        self.height = height
        self.phiMax = max(0, min(360, phiMax)) * .pi / 180.0
    }
    
    public func bounds() -> Bounds3f {
        let p1 = Point3f(-radius, -radius, 0)
        let p2 = Point3f(radius, radius, height)
        return objectToWorld.apply(Bounds3f(p1, p2))
    }
    
    public func area() -> Float {
        let area = tessellatedSurfaceArea()
        return area > 0 ? area : radius * sqrt(height * height + radius * radius) * phiMax / 2.0
    }
    
    public func intersect(ray r: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let ray = worldToObject.apply(r)
        
        let k = radius / height
        let k2 = k * k
        let a = ray.d.x * ray.d.x + ray.d.y * ray.d.y - k2 * ray.d.z * ray.d.z
        let b = 2 * (ray.d.x * ray.o.x + ray.d.y * ray.o.y - k2 * ray.d.z * (ray.o.z - height))
        let c = ray.o.x * ray.o.x + ray.o.y * ray.o.y - k2 * (ray.o.z - height) * (ray.o.z - height)
        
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
        
        if pHit.z < 0 || pHit.z > height || phi > phiMax {
            if tShapeHit == t1 { return nil }
            tShapeHit = t1
            if t1 > ray.tMax { return nil }
            
            pHit = ray.at(tShapeHit)
            phi = atan2(pHit.y, pHit.x)
            if phi < 0 { phi += 2 * .pi }
            if pHit.z < 0 || pHit.z > height || phi > phiMax { return nil }
        }
        
        let u = phi / phiMax
        let v = pHit.z / height
        
        let dpdu = Vector3f(-phiMax * pHit.y, phiMax * pHit.x, 0)
        let dpdv = Vector3f(-pHit.x / (1 - v), -pHit.y / (1 - v), height)
        
        let d2Pduu = Vector3f(pHit.x, pHit.y, 0) * (-phiMax * phiMax)
        let d2Pduv = Vector3f(pHit.y / (1 - v), -pHit.x / (1 - v), 0) * phiMax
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
        return sampleTessellatedSurface(u: u)
    }

    public func pdf(interaction: Interaction) -> Float {
        let area = tessellatedSurfaceArea()
        return area > 0 ? 1.0 / area : 0
    }
    
    public func tesselate() -> TriangleMesh {
        let nPhi = 32
        let nZ = 16
        
        var p: [Point3f] = []
        var n: [Normal3f] = []
        var uv: [(u: Float, v: Float)] = []
        var indices: [Int] = []
        
        for i in 0...nZ {
            let z = height * Float(i) / Float(nZ)
            let v = Float(i) / Float(nZ)
            let rHit = radius * (1 - v)
            
            for j in 0...nPhi {
                let phi = phiMax * Float(j) / Float(nPhi)
                let u = Float(j) / Float(nPhi)
                
                let cosPhi = cos(phi)
                let sinPhi = sin(phi)
                
                let pos = Point3f(rHit * cosPhi, rHit * sinPhi, z)
                let normObj = Vector3f(pos.x, pos.y, 0).cross(Vector3f(-pos.x / (1 - v + 1e-5), -pos.y / (1 - v + 1e-5), height)).normalized()
                let norm = Normal3f(normObj.x, normObj.y, normObj.z)
                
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
