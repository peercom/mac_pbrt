import Foundation

public struct OrthographicCamera: ProjectiveCamera {
    let screenWindow: Bounds3f
    let usesFilmAspect: Bool
    public let cameraToWorld: Transform
    public let mediumName: String
    public let cameraToScreen: Transform
    public let rasterToScreen: Transform
    public let screenToRaster: Transform
    public let rasterToCamera: Transform
    public let shutterOpen: Float
    public let shutterClose: Float
    public let lensRadius: Float
    public let focalDistance: Float
    
    // Additional camera properties
    public let dx, dy: Vector3f
    public let fullResolution: (x: Int, y: Int)

    public init(cameraToWorld: Transform, screenWindow: Bounds3f, usesFilmAspect: Bool = false,
                shutterOpen: Float, shutterClose: Float,
                lensRadius: Float, focalDistance: Float,
                fullResolution: (x: Int, y: Int), mediumName: String = "") {
        self.screenWindow = screenWindow
        self.usesFilmAspect = usesFilmAspect
        self.cameraToWorld = cameraToWorld
        self.mediumName = mediumName
        self.shutterOpen = shutterOpen
        self.shutterClose = shutterClose
        self.lensRadius = lensRadius
        self.focalDistance = focalDistance
        self.fullResolution = fullResolution

        // Compute projective camera transformations
        // 1. Camera to Screen (Orthographic projection)
        self.cameraToScreen = Transform(Matrix4x4([
            [1, 0, 0, 0],
            [0, 1, 0, 0],
            [0, 0, 1, 0],
            [0, 0, 0, 1]
        ]))

        // 2. Screen to Raster
        let screenToRaster = Transform(Matrix4x4([
            [Float(fullResolution.x), 0, 0, 0],
            [0, Float(fullResolution.y), 0, 0],
            [0, 0, 1, 0],
            [0, 0, 0, 1]
        ])) * Transform(Matrix4x4([
            [1 / (screenWindow.pMax.x - screenWindow.pMin.x), 0, 0, 0],
            [0, 1 / (screenWindow.pMin.y - screenWindow.pMax.y), 0, 0], // Flip y
            [0, 0, 1, 0],
            [0, 0, 0, 1]
        ])) * Transform(Matrix4x4([
            [1, 0, 0, -screenWindow.pMin.x],
            [0, 1, 0, -screenWindow.pMax.y],
            [0, 0, 1, 0],
            [0, 0, 0, 1]
        ]))
        
        self.screenToRaster = screenToRaster
        self.rasterToScreen = screenToRaster.inverse()
        self.rasterToCamera = cameraToScreen.inverse() * rasterToScreen
        
        // Precompute differential vectors for ray differentials (simplified)
        self.dx = rasterToCamera.apply(Vector3f(1, 0, 0))
        self.dy = rasterToCamera.apply(Vector3f(0, 1, 0))
    }

    public func generateRay(sample: CameraSample) -> (ray: Ray, weight: Float) {
        // Setup initial ray in camera space
        let pFilm = sample.pFilm
        let pCamera = rasterToCamera.apply(pFilm)
        
        var ray = Ray(
            o: pCamera,
            d: Vector3f(0, 0, 1),
            time: sampleCameraTime(shutterOpen: shutterOpen, shutterClose: shutterClose, u: sample.time)
        )

        if lensRadius > 0 {
            let pLens = sampleUniformDiskConcentric(sample.pLens)
            let lensOrigin = Point3f(lensRadius * pLens.x, lensRadius * pLens.y, 0)
            let ft = focalDistance / ray.d.z
            let pFocus = ray.at(ft)
            ray.o = lensOrigin
            ray.d = (pFocus - lensOrigin).normalized()
        }
        
        // Transform ray to world space
        ray = cameraToWorld.apply(ray)
        
        return (ray, 1.0)
    }
}
