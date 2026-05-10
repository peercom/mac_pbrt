import Foundation

public class DistantLight: Light {
    public let flags: LightFlags = [.deltaDirection]
    public let nSamples: Int = 1
    
    public let l: Spectrumf // Radiance
    public let wLight: Vector3f // Light direction
    public let blackbodyTemperature: Float
    public let blackbodyScale: Float

    public init(wLight: Vector3f, l: Spectrumf, blackbodyTemperature: Float = 0, blackbodyScale: Float = 0) {
        self.wLight = wLight.normalized()
        self.l = l
        self.blackbodyTemperature = blackbodyTemperature
        self.blackbodyScale = blackbodyScale
    }

    public func sampleLi(si: Interaction, u: (x: Float, y: Float)) -> (lightIntensity: Spectrumf, wi: Vector3f, pdf: Float, visibility: VisibilityTester) {
        let wi = wLight
        let pdf: Float = 1.0
        
        // p1 is "infinity" in the light direction
        let p1 = Interaction(p: si.p + wi * 1e10, time: si.time)
        let visibility = VisibilityTester(p0: si, p1: p1)
        
        return (l, wi, pdf, visibility)
    }
}
