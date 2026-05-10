import Foundation
import simd

public class InfiniteAreaLight: EnvironmentLight {
    public let flags: LightFlags = [.infinite, .area]
    public let nSamples: Int = 1
    
    public let L: Spectrumf
    // World space bounding sphere of the entire scene
    public var worldCenter: Point3f = Point3f(0, 0, 0)
    public var worldRadius: Float = 1.0
    
    // Transform from light space to world space
    public let lightToWorld: Transform
    public var worldToLight: Transform { return lightToWorld.inverse() }
    
    // Optional environment map texture filename
    public let filename: String?
    public let blackbodyTemperature: Float
    public let blackbodyScale: Float
    
    public init(lightToWorld: Transform, L: Spectrumf, nSamples: Int = 1, filename: String? = nil, blackbodyTemperature: Float = 0, blackbodyScale: Float = 0) {
        self.lightToWorld = lightToWorld
        self.L = L
        self.filename = filename
        self.blackbodyTemperature = blackbodyTemperature
        self.blackbodyScale = blackbodyScale
    }
    
    public func unoccluded(scene: PBRTScene, p0: Interaction, p1: Interaction) -> Bool {
        return VisibilityTester(p0: p0, p1: p1).unoccluded(scene: scene)
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        // Simple uniform directional sampling for now (without environment map importance sampling)
        // Uniformly sample a direction over the sphere
        let z = 1.0 - 2.0 * u.x
        let r = sqrt(max(0.0, 1.0 - z*z))
        let phi = 2.0 * Float.pi * u.y
        let wi = Vector3f(r * cos(phi), r * sin(phi), z)
        
        let pdf: Float = 1.0 / (4.0 * Float.pi)
        
        // Define a point on the scene's bounding sphere along wi to test visibility
        let pOutside = si.p + wi * (2.0 * worldRadius)
        
        let p1 = Interaction(p: pOutside, time: si.time)
        let visibility = VisibilityTester(p0: si, p1: p1)
        
        return (L, wi, pdf, visibility)
    }
    
    public func power() -> Spectrumf {
        // Power is radiometric property integrated over sphere
        let area = Float.pi * worldRadius * worldRadius // Cross-sectional area of scene bounds
        return L * (area * Float.pi)
    }
    
    public func le(ray: Ray) -> Spectrumf {
        // Return radiance emitted by infinite light along the ray's direction
        return L
    }
}
