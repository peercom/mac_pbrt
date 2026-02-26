import Foundation

public struct Disk: Shape {
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let reverseOrientation: Bool
    public let transformSwapsHandedness: Bool
    
    public let height: Float
    public let radius: Float
    public let innerRadius: Float
    public let phiMax: Float
    
    public init(objectToWorld: Transform, worldToObject: Transform,
                reverseOrientation: Bool, height: Float,
                radius: Float, innerRadius: Float, phiMax: Float) {
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.reverseOrientation = reverseOrientation
        self.transformSwapsHandedness = objectToWorld.swapsHandedness
        self.height = height
        self.radius = radius
        self.innerRadius = innerRadius
        self.phiMax = max(0, min(360, phiMax)) * .pi / 180.0
    }
    
    public func bounds() -> Bounds3f {
        let p1 = Point3f(-radius, -radius, height)
        let p2 = Point3f(radius, radius, height)
        return objectToWorld.apply(Bounds3f(p1, p2))
    }
    
    public func area() -> Float {
        return phiMax * 0.5 * (radius * radius - innerRadius * innerRadius)
    }
    
    public func intersect(ray r: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let ray = worldToObject.apply(r)
        
        // Reject rays parallel to the disk plane
        if ray.d.z == 0 { return nil }
        
        // Compute plane intersection
        let tShapeHit = (height - ray.o.z) / ray.d.z
        if tShapeHit <= 0 || tShapeHit >= ray.tMax { return nil }
        
        let pHit = ray.at(tShapeHit)
        let dist2 = pHit.x * pHit.x + pHit.y * pHit.y
        if dist2 > radius * radius || dist2 < innerRadius * innerRadius { return nil }
        
        var phi = atan2(pHit.y, pHit.x)
        if phi < 0 { phi += 2 * .pi }
        if phi > phiMax { return nil }
        
        let u = phi / phiMax
        let rHit = sqrt(dist2)
        let v = (radius - rHit) / (radius - innerRadius)
        
        let dpdu = Vector3f(-phiMax * pHit.y, phiMax * pHit.x, 0)
        let dpdv = Vector3f(pHit.x, pHit.y, 0) * ((innerRadius - radius) / rHit)
        
        let nObj = Normal3f(0, 0, 1)
        var nWorld = objectToWorld.apply(nObj).normalized()
        if reverseOrientation != transformSwapsHandedness { nWorld = -nWorld }
        
        let si = SurfaceInteraction(
            p: objectToWorld.apply(pHit),
            n: nWorld,
            wo: -r.d,
            uv: (u, v),
            dpdu: objectToWorld.apply(dpdu),
            dpdv: objectToWorld.apply(dpdv),
            dndu: Normal3f(0,0,0),
            dndv: Normal3f(0,0,0),
            time: r.time
        )
        return (tShapeHit, si)
    }
    
    public func sample(u: (x: Float, y: Float)) -> (Interaction, Float) { return (Interaction(p: Point3f(0,0,0), n: Normal3f(0,0,0), wo: Vector3f(0,0,0), time: 0), 0) }
    public func pdf(interaction: Interaction) -> Float { return 0 }
    
    public func tesselate() -> TriangleMesh {
        let nPhi = 32
        let nR = max(1, Int((radius - innerRadius) / 0.1)) // Adapt rings to thickness
        
        var p: [Point3f] = []
        var n: [Normal3f] = []
        var uv: [(u: Float, v: Float)] = []
        var indices: [Int] = []
        
        for i in 0...nR {
            let rHit = innerRadius + (radius - innerRadius) * Float(i) / Float(nR)
            let v = (radius - rHit) / (radius - innerRadius)
            
            for j in 0...nPhi {
                let phi = phiMax * Float(j) / Float(nPhi)
                let u = Float(j) / Float(nPhi)
                
                let cosPhi = cos(phi)
                let sinPhi = sin(phi)
                
                let pos = Point3f(rHit * cosPhi, rHit * sinPhi, height)
                p.append(pos)
                n.append(Normal3f(0, 0, 1))
                uv.append((u, v))
            }
        }
        
        for i in 0..<nR {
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
