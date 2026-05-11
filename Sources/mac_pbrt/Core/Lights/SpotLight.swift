import Foundation
import simd

public class SpotLight: Light {
    public let flags: LightFlags = .deltaPosition
    public let nSamples: Int = 1
    
    public let I: Spectrumf
    public let pLight: Point3f
    public let wLight: Vector3f
    public let cosTotalWidth: Float
    public let cosFalloffStart: Float
    public let blackbodyTemperature: Float
    public let blackbodyScale: Float
    private let pObjToWorld: Transform
    public let pWorldToObj: Transform
    
    public init(pObjToWorld: Transform, I: Spectrumf, totalWidth: Float, falloffStart: Float, blackbodyTemperature: Float = 0, blackbodyScale: Float = 0) {
        self.pObjToWorld = pObjToWorld
        self.pWorldToObj = pObjToWorld.inverse()
        self.I = I
        self.blackbodyTemperature = blackbodyTemperature
        self.blackbodyScale = blackbodyScale
        self.pLight = pObjToWorld.apply(Point3f(0, 0, 0))
        self.wLight = pObjToWorld.apply(Vector3f(0, 0, 1)).normalized()
        self.cosTotalWidth = cos(totalWidth * Float.pi / 180.0)
        self.cosFalloffStart = cos(falloffStart * Float.pi / 180.0)
    }
    
    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let toLight = pLight - si.p
        let distSq = toLight.lengthSquared
        let wi = toLight.normalized()
        let pdf: Float = 1.0
        let vis = VisibilityTester(p0: si, p1: Interaction(p: pLight, time: si.time))
        
        // Compute Falloff
        let cosTheta = wLight.dot(-wi)
        let falloff: Float
        if cosTheta < cosTotalWidth {
            falloff = 0.0
        } else if cosTheta > cosFalloffStart {
            falloff = 1.0
        } else {
            let d = (cosTheta - cosTotalWidth) / (cosFalloffStart - cosTotalWidth)
            falloff = d * d * (3.0 - 2.0 * d)
        }
        
        let intensity = I * (falloff / distSq)
        return (intensity, wi, pdf, vis)
    }
}
