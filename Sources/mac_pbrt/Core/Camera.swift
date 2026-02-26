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

public protocol ProjectiveCamera: Camera {
    var cameraToScreen: Transform { get }
    var rasterToScreen: Transform { get }
    var screenToRaster: Transform { get }
    var rasterToCamera: Transform { get }
    var lensRadius: Float { get }
    var focalDistance: Float { get }
}
