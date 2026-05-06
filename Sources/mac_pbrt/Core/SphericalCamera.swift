import Foundation

public struct SphericalCamera: Camera {
    public enum Mapping: String {
        case equirectangular
        case equalarea
    }

    public let cameraToWorld: Transform
    public let mediumName: String
    public let shutterOpen: Float
    public let shutterClose: Float
    public let mapping: Mapping
    
    // Additional camera properties
    public let fullResolution: (x: Int, y: Int)

    public init(cameraToWorld: Transform, shutterOpen: Float, shutterClose: Float,
                fullResolution: (x: Int, y: Int), mapping: Mapping = .equalarea, mediumName: String = "") {
        self.cameraToWorld = cameraToWorld
        self.mediumName = mediumName
        self.shutterOpen = shutterOpen
        self.shutterClose = shutterClose
        self.mapping = mapping
        self.fullResolution = fullResolution
    }

    public func generateRay(sample: CameraSample) -> (ray: Ray, weight: Float) {
        let uv = (x: sample.pFilm.x / Float(fullResolution.x),
                  y: sample.pFilm.y / Float(fullResolution.y))
        let dir: Vector3f
        switch mapping {
        case .equirectangular:
            let theta = .pi * uv.y
            let phi = 2.0 * .pi * uv.x
            let sinTheta = sin(theta)
            let cosTheta = cos(theta)
            let sinPhi = sin(phi)
            let cosPhi = cos(phi)
            dir = Vector3f(sinTheta * cosPhi, cosTheta, sinTheta * sinPhi)
        case .equalarea:
            let equalAreaDir = SphericalCamera.equalAreaSquareToSphere(u: uv.x, v: uv.y)
            dir = Vector3f(equalAreaDir.x, equalAreaDir.z, equalAreaDir.y)
        }
        
        var ray = Ray(
            o: Point3f(0, 0, 0),
            d: dir,
            time: sampleCameraTime(shutterOpen: shutterOpen, shutterClose: shutterClose, u: sample.time)
        )
        ray = cameraToWorld.apply(ray)
        
        return (ray, 1.0)
    }

    private static func equalAreaSquareToSphere(u rawU: Float, v rawV: Float) -> Vector3f {
        let wrapped = wrapEqualAreaSquare(u: rawU, v: rawV)
        let u = 2.0 * wrapped.x - 1.0
        let v = 2.0 * wrapped.y - 1.0
        let up = abs(u)
        let vp = abs(v)
        let signedDistance = 1.0 - (up + vp)
        let d = abs(signedDistance)
        let r = 1.0 - d
        let phi = (r == 0.0 ? 1.0 : (vp - up) / r + 1.0) * .pi / 4.0
        let z = copysign(1.0 - r * r, signedDistance)
        let radial = r * sqrt(max(0.0, 2.0 - r * r))
        let cosPhi = copysign(cos(phi), u)
        let sinPhi = copysign(sin(phi), v)
        return Vector3f(cosPhi * radial, sinPhi * radial, z)
    }

    private static func wrapEqualAreaSquare(u rawU: Float, v rawV: Float) -> (x: Float, y: Float) {
        var u = rawU
        var v = rawV
        if u < 0.0 {
            u = -u
            v = 1.0 - v
        } else if u > 1.0 {
            u = 2.0 - u
            v = 1.0 - v
        }
        if v < 0.0 {
            u = 1.0 - u
            v = -v
        } else if v > 1.0 {
            u = 1.0 - u
            v = 2.0 - v
        }
        return (u, v)
    }
}
