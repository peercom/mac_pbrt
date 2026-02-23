import Foundation

public class PointLight: Light {
    public let flags: LightFlags = [.deltaPosition]
    public let nSamples: Int = 1
    
    public let pLight: Point3f
    public let i: Spectrumf // Intensity

    public init(pLight: Point3f, i: Spectrumf) {
        self.pLight = pLight
        self.i = i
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
