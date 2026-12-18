import Foundation
import simd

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
    private func offsetOrigin(for d: Vector3f) -> Point3f {
        let nVec = n.toVector()
        let normal = nVec.dot(d) < 0 ? -nVec : nVec
        let sceneScale = max(max(abs(p.x), abs(p.y)), abs(p.z))
        let offset = max(1e-5, sceneScale * 1e-6)
        return p + normal * offset
    }

    public func spawnRay(to p2: Interaction) -> Ray {
        let d = p2.p - p
        return Ray(o: offsetOrigin(for: d), d: d, tMax: 0.999, time: time)
    }
    
    public func spawnRay(d: Vector3f) -> Ray {
        return Ray(o: offsetOrigin(for: d), d: d, time: time)
    }
}

public protocol AreaLight: Light {
    func L(it: Interaction, w: Vector3f) -> Spectrumf
}

public struct DiffuseAreaLightImage {
    public let width: Int
    public let height: Int
    public let pixels: [simd_float3]

    public init(width: Int, height: Int, pixels: [simd_float3]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public func sample(uv: (u: Float, v: Float)) -> Spectrumf {
        guard width > 0, height > 0, pixels.count >= width * height else {
            return Spectrumf(constant: 0)
        }
        let u = max(0.0, min(1.0, uv.u))
        let v = max(0.0, min(1.0, 1.0 - uv.v))
        let fx = u * Float(width - 1)
        let fy = v * Float(height - 1)
        let x0 = max(0, min(width - 1, Int(floor(fx))))
        let y0 = max(0, min(height - 1, Int(floor(fy))))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let tx = fx - Float(x0)
        let ty = fy - Float(y0)
        let c00 = pixels[y0 * width + x0]
        let c10 = pixels[y0 * width + x1]
        let c01 = pixels[y1 * width + x0]
        let c11 = pixels[y1 * width + x1]
        let c0 = c00 * (1.0 - tx) + c10 * tx
        let c1 = c01 * (1.0 - tx) + c11 * tx
        let c = c0 * (1.0 - ty) + c1 * ty
        return Spectrumf(values: [c.x, c.y, c.z, 1.0])
    }
}

public class DiffuseAreaLight: AreaLight {
    public let flags: LightFlags = .area
    public let nSamples: Int = 1
    
    public let Lemit: Spectrumf
    public let shape: Shape
    private let area: Float
    public let twoSided: Bool
    public let emissionImage: DiffuseAreaLightImage?
    public let imageScale: Spectrumf?
    public let blackbodyTemperature: Float
    public let blackbodyScale: Float
    /// Constant "alpha" of the emitting shape (1 when it has none or a textured one).
    /// pbrt-v4 DiffuseAreaLight masks its own points with the shape's alpha.
    public var shapeAlpha: Float = 1
    /// True when the shape's alpha is a texture that varies over the surface.
    public var hasTexturedAlpha = false
    
    public init(Lemit: Spectrumf, shape: Shape, twoSided: Bool = false, emissionImage: DiffuseAreaLightImage? = nil, imageScale: Spectrumf? = nil, blackbodyTemperature: Float = 0, blackbodyScale: Float = 0) {
        self.Lemit = Lemit
        self.shape = shape
        self.twoSided = twoSided
        self.emissionImage = emissionImage
        self.imageScale = imageScale
        self.blackbodyTemperature = blackbodyTemperature
        self.blackbodyScale = blackbodyScale
        self.area = shape.area()
    }
    
    public func L(it: Interaction, w: Vector3f) -> Spectrumf {
        if !twoSided && it.n.toVector().dot(w) < 0 {
            return Spectrumf(constant: 0)
        }
        if let emissionImage, let imageScale {
            return emissionImage.sample(uv: it.uv) * imageScale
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

public extension Light {
    var isGeneratedTriangleAreaLight: Bool {
        guard let area = self as? DiffuseAreaLight else { return false }
        return area.shape is Triangle
    }
}
