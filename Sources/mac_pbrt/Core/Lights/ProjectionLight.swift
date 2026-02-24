import Foundation
import simd

public class ProjectionLight: Light {
    public let flags: LightFlags = .deltaPosition
    public let nSamples: Int = 1
    
    public let I: Spectrumf
    public let pLight: Point3f
    public let texMapName: String
    private let wLight: Vector3f
    public let fov: Float
    private let pObjToWorld: Transform
    private let pWorldToObj: Transform
    
    public init(pObjToWorld: Transform, I: Spectrumf, texMapName: String, fov: Float) {
        self.pObjToWorld = pObjToWorld
        self.pWorldToObj = pObjToWorld.inverse()
        self.I = I
        self.pLight = pObjToWorld.apply(Point3f(0, 0, 0))
        self.texMapName = texMapName
        self.fov = fov
        self.wLight = pObjToWorld.apply(Vector3f(0, 0, 1)).normalized()
    }
    
    public func worldToLightMatrix() -> simd_float4x4 {
        return pWorldToObj.m.toSIMD4x4()
    }
    
    // CPU fallback simulation without live texture data
    private func fetchTextureFallbackIntensity(w: Vector3f) -> Spectrumf {
        return Spectrumf(constant: 1.0)
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let toLight = pLight - si.p
        let distSq = toLight.lengthSquared
        let wi = toLight.normalized()
        let pdf: Float = 1.0
        let vis = VisibilityTester(p0: si, p1: Interaction(p: pLight, time: si.time))
        
        let localDir = pWorldToObj.apply(-wi).normalized()
        
        // Frustum cull
        if localDir.z < 0 {
            return (Spectrumf(constant: 0), wi, 0, vis)
        }
        
        // Simple scale map across FOV
        let tanHalfFov = tan(fov * Float.pi / 180.0 * 0.5)
        let x = localDir.x / localDir.z
        let y = localDir.y / localDir.z
        
        if abs(x) > tanHalfFov || abs(y) > tanHalfFov {
            return (Spectrumf(constant: 0), wi, 0, vis)
        }
        
        let intensity = I * fetchTextureFallbackIntensity(w: localDir) * (1.0 / distSq)
        
        return (intensity, wi, pdf, vis)
    }
}
