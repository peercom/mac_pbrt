import Foundation
import simd

public class GoniometricLight: Light {
    public let flags: LightFlags = .deltaPosition
    public let nSamples: Int = 1
    
    public let I: Spectrumf
    public let pLight: Point3f
    public let texMapName: String
    private let wLight: Vector3f
    private let pObjToWorld: Transform
    public let pWorldToObj: Transform
    
    public init(pObjToWorld: Transform, I: Spectrumf, texMapName: String) {
        self.pObjToWorld = pObjToWorld
        self.pWorldToObj = pObjToWorld.inverse()
        self.I = I
        self.pLight = pObjToWorld.apply(Point3f(0, 0, 0))
        self.texMapName = texMapName
        self.wLight = pObjToWorld.apply(Vector3f(0, 0, 1)).normalized()
    }
    
    // CPU fallback simulation without live texture data
    private func fetchTextureFallbackIntensity(w: Vector3f) -> Spectrumf {
        // Since we defer true texture resolution and parsing to GPU / Metal in mac_pbrt architecture
        // Rather than duplicating MTKTextureLoader here, we return white and rely on WavefrontIntegrator
        // to pass `texMapName` to Kernels.metal.
        return Spectrumf(constant: 1.0)
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let toLight = pLight - si.p
        let distSq = toLight.lengthSquared
        let wi = toLight.normalized()
        let pdf: Float = 1.0
        let vis = VisibilityTester(p0: si, p1: Interaction(p: pLight, time: si.time))
        
        let localDir = pWorldToObj.apply(-wi).normalized()
        let intensity = I * fetchTextureFallbackIntensity(w: localDir) * (1.0 / distSq)
        
        return (intensity, wi, pdf, vis)
    }
}
