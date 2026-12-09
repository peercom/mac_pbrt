import Foundation

public protocol Primitive {
    func bounds() -> Bounds3f
    func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)?
    // Add material and light properties later
}

public struct GeometricPrimitive: Primitive {
    public let shape: Shape
    public let material: Material?
    public let areaLight: AreaLight?
    public let insideMedium: String
    public let outsideMedium: String

    public init(shape: Shape, material: Material? = nil, areaLight: AreaLight? = nil, insideMedium: String = "", outsideMedium: String = "") {
        self.shape = shape
        self.material = material
        self.areaLight = areaLight
        self.insideMedium = insideMedium
        self.outsideMedium = outsideMedium
    }

    public func bounds() -> Bounds3f {
        shape.bounds()
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        guard var hit = shape.intersect(ray: ray) else { return nil }
        
        // Compute BSDF if material is present
        material?.computeBSDF(si: &hit.si)
        hit.si.areaLight = areaLight
        hit.si.insideMedium = insideMedium
        hit.si.outsideMedium = outsideMedium
        
        return (hit.tHit, hit.si)
    }
}

public struct SimpleAggregate: Primitive {
    public let primitives: [Primitive]

    public init(primitives: [Primitive]) {
        self.primitives = primitives
    }

    public func bounds() -> Bounds3f {
        var b = Bounds3f()
        for p in primitives { b = b.union(p.bounds()) }
        return b
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        var closestHit: (tHit: Float, si: SurfaceInteraction)? = nil
        var rayCopy = ray
        
        for p in primitives {
            if let hit = p.intersect(ray: rayCopy) {
                closestHit = hit
                rayCopy.tMax = hit.tHit
            }
        }
        return closestHit
    }
}

public struct MeshPrimitive: Primitive {
    public let mesh: TriangleMesh
    public let material: Material?
    public let objectToWorld: Transform
    public let worldToObject: Transform
    public let insideMedium: String
    public let outsideMedium: String
    public let areaLightEmission: Spectrumf?
    public let areaLightTwoSided: Bool
    public let areaLightEmissionImage: DiffuseAreaLightImage?
    public let areaLightImageScale: Spectrumf?
    public let areaLightBlackbodyTemperature: Float
    public let areaLightBlackbodyScale: Float
    
    public init(mesh: TriangleMesh,
                material: Material?,
                objectToWorld: Transform,
                worldToObject: Transform,
                insideMedium: String = "",
                outsideMedium: String = "",
                areaLightEmission: Spectrumf? = nil,
                areaLightTwoSided: Bool = false,
                areaLightEmissionImage: DiffuseAreaLightImage? = nil,
                areaLightImageScale: Spectrumf? = nil,
                areaLightBlackbodyTemperature: Float = 0,
                areaLightBlackbodyScale: Float = 0) {
        self.mesh = mesh
        self.material = material
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.insideMedium = insideMedium
        self.outsideMedium = outsideMedium
        self.areaLightEmission = areaLightEmission
        self.areaLightTwoSided = areaLightTwoSided
        self.areaLightEmissionImage = areaLightEmissionImage
        self.areaLightImageScale = areaLightImageScale
        self.areaLightBlackbodyTemperature = areaLightBlackbodyTemperature
        self.areaLightBlackbodyScale = areaLightBlackbodyScale
    }
    
    public func bounds() -> Bounds3f {
        guard !mesh.p.isEmpty else { return Bounds3f() }
        return objectToWorld.apply(bounds: mesh.localBounds)
    }
    
    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        var closestHit: (tHit: Float, si: SurfaceInteraction)?
        var closestFace = Int.max
        var rayCopy = ray
        mesh.visitCandidateFaces(ray: worldToObject.apply(ray)) { i in
            let tri = Triangle(objectToWorld: objectToWorld, worldToObject: worldToObject,
                               reverseOrientation: false, mesh: mesh, triangleIndex: i)
            guard let hit = tri.intersect(ray: rayCopy) else { return }
            if let previous = closestHit, hit.tHit == previous.tHit && i >= closestFace { return }
            closestHit = hit
            closestFace = i
            rayCopy.tMax = min(ray.tMax, hit.tHit.nextUp)
        }
        if var hit = closestHit {
            material?.computeBSDF(si: &hit.si)
            if let areaLightEmission, !areaLightEmission.isBlack() {
                let tri = Triangle(objectToWorld: objectToWorld, worldToObject: worldToObject,
                                   reverseOrientation: false, mesh: mesh, triangleIndex: closestFace)
                hit.si.areaLight = DiffuseAreaLight(Lemit: areaLightEmission, shape: tri,
                                                    twoSided: areaLightTwoSided, emissionImage: areaLightEmissionImage,
                                                    imageScale: areaLightImageScale, blackbodyTemperature: areaLightBlackbodyTemperature,
                                                    blackbodyScale: areaLightBlackbodyScale)
            }
            hit.si.insideMedium = insideMedium
            hit.si.outsideMedium = outsideMedium
            return hit
        }
        return nil
    }
}

final class InstanceDefinition {
    let name: String?
    let primitive: Primitive

    init(_ primitive: Primitive, name: String? = nil) {
        self.name = name
        self.primitive = primitive
    }
}

public struct InstancePrimitive: Primitive {
    let definition: InstanceDefinition
    public var prototype: Primitive { definition.primitive }
    public let instanceToWorld: Transform
    public let worldToInstance: Transform
    
    public init(prototype: Primitive, instanceToWorld: Transform) {
        self.init(definition: InstanceDefinition(prototype), instanceToWorld: instanceToWorld)
    }

    init(definition: InstanceDefinition, instanceToWorld: Transform) {
        self.definition = definition
        self.instanceToWorld = instanceToWorld
        self.worldToInstance = instanceToWorld.inverse()
    }
    
    public func bounds() -> Bounds3f {
        return instanceToWorld.apply(bounds: prototype.bounds())
    }
    
    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        let instanceRay: Ray = worldToInstance.apply(ray: ray)
        
        guard let hit = prototype.intersect(ray: instanceRay) else {
            return nil
        }

        let worldSi = instanceToWorld.apply(si: hit.si)
        let dp = worldSi.base.p - ray.o
        let denom = ray.d.lengthSquared
        let worldTHit = denom > 0 ? dp.dot(ray.d) / denom : hit.tHit
        return (worldTHit, worldSi)
    }
}
