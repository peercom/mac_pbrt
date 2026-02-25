import Foundation

public protocol EnvironmentLight: Light, AnyObject {
    var worldCenter: Point3f { get set }
    var worldRadius: Float { get set }
    var worldToLight: Transform { get }
    func le(ray: Ray) -> Spectrumf
}

public protocol Light {
    var flags: LightFlags { get }
    var nSamples: Int { get }
    
    func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester)
}

public struct LightFlags: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    
    public static let deltaPosition = LightFlags(rawValue: 1 << 0)
    public static let deltaDirection = LightFlags(rawValue: 1 << 1)
    public static let area = LightFlags(rawValue: 1 << 2)
    public static let infinite = LightFlags(rawValue: 1 << 3)
}

public struct VisibilityTester {
    public let p0: Interaction
    public let p1: Interaction

    public func unoccluded(scene: PBRTScene) -> Bool {
        let ray = p0.spawnRay(to: p1)
        if scene.intersect(ray: ray) != nil {
            return false
        }
        return true
    }
}

extension Interaction {
    public func spawnRay(to p2: Interaction) -> Ray {
        let d = p2.p - p
        // Offset origin aggressively to avoid self-intersection in 500+ scale scenes
        let origin = p + n.toVector() * 0.5
        // Reduce parameter clamp epsilon so we don't accidentally stop 0.5 units away from the light and miss it, wait...
        // Actually, if we hit the light itself, tMax prevents that. Let's just use 0.999
        return Ray(o: origin, d: d, tMax: 0.999, time: time)
    }
    
    public func spawnRay(d: Vector3f) -> Ray {
        let origin = p + n.toVector() * 0.5
        return Ray(o: origin, d: d, time: time)
    }
}

public protocol AreaLight: Light {
    func L(it: Interaction, w: Vector3f) -> Spectrumf
}

public class DiffuseAreaLight: AreaLight {
    public let flags: LightFlags = .area
    public let nSamples: Int = 1
    
    public let Lemit: Spectrumf
    public let shape: Shape
    private let area: Float
    private let twoSided: Bool
    
    public init(Lemit: Spectrumf, shape: Shape, twoSided: Bool = false) {
        self.Lemit = Lemit
        self.shape = shape
        self.twoSided = twoSided
        self.area = shape.area()
    }
    
    public func L(it: Interaction, w: Vector3f) -> Spectrumf {
        if !twoSided && it.n.toVector().dot(w) > 0 {
            return Spectrumf(constant: 0)
        }
        return Lemit
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let (pShape, pdf) = shape.sample(ref: si, u: u)
        if pdf == 0 || (pShape.p - si.p).lengthSquared == 0 {
            return (Spectrumf(constant: 0), Vector3f(0, 0, 0), 0, VisibilityTester(p0: si, p1: pShape))
        }
        let wi = (pShape.p - si.p).normalized()
        let vis = VisibilityTester(p0: si, p1: pShape)
        return (L(it: pShape, w: -wi), wi, pdf, vis)
    }
}
