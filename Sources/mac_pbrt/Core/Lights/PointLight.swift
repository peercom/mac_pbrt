import Foundation

public class PointLight: Light {
    public let flags: LightFlags = [.deltaPosition]
    public let nSamples: Int = 1
    
    public let pLight: Point3f
    public let i: Spectrumf // Intensity
    public let blackbodyTemperature: Float
    public let blackbodyScale: Float

    public init(pLight: Point3f, i: Spectrumf, blackbodyTemperature: Float = 0, blackbodyScale: Float = 0) {
        self.pLight = pLight
        self.i = i
        self.blackbodyTemperature = blackbodyTemperature
        self.blackbodyScale = blackbodyScale
    }

    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let wi = (pLight - si.p).normalized()
        let pdf: Float = 1.0
        let p1 = Interaction(p: pLight, time: si.time)
        let visibility = VisibilityTester(p0: si, p1: p1)
        
        // Intensity falls off with squared distance
        let distSq: Float = (pLight - si.p).lengthSquared
        let intensity = i / distSq
        
        return (intensity, wi, pdf, visibility)
    }
}
