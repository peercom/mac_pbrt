import Foundation

public protocol Camera {
    var cameraToWorld: Transform { get }
    var shutterOpen: Float { get }
    var shutterClose: Float { get }
    var mediumName: String { get }
    // film, medium...

    func generateRay(sample: CameraSample) -> (ray: Ray, weight: Float)
}

public extension Camera {
    var mediumName: String { "" }
}

public struct CameraSample {
    public var pFilm: Point3f
    public var pLens: Point3f
    public var time: Float

    public init(pFilm: Point3f, pLens: Point3f = Point3f(0, 0, 0), time: Float = 0) {
        self.pFilm = pFilm
        self.pLens = pLens
        self.time = time
    }
}

@inline(__always)
func sampleCameraTime(shutterOpen: Float, shutterClose: Float, u: Float) -> Float {
    shutterOpen + (shutterClose - shutterOpen) * u
}

@inline(__always)
func sampleUniformDiskConcentric(_ u: Point3f) -> (x: Float, y: Float) {
    let uOffsetX = 2.0 * u.x - 1.0
    let uOffsetY = 2.0 * u.y - 1.0
    if uOffsetX == 0.0 && uOffsetY == 0.0 { return (0.0, 0.0) }

    let r: Float
    let theta: Float
    if abs(uOffsetX) > abs(uOffsetY) {
        r = uOffsetX
        theta = (.pi / 4.0) * (uOffsetY / uOffsetX)
    } else {
        r = uOffsetY
        theta = (.pi / 2.0) - (.pi / 4.0) * (uOffsetX / uOffsetY)
    }
    return (r * cos(theta), r * sin(theta))
}

public protocol ProjectiveCamera: Camera {
    var cameraToScreen: Transform { get }
    var rasterToScreen: Transform { get }
    var screenToRaster: Transform { get }
    var rasterToCamera: Transform { get }
    var lensRadius: Float { get }
    var focalDistance: Float { get }
}
