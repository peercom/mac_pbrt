import Foundation

public struct SphericalCamera: Camera {
    public let cameraToWorld: Transform
    public let mediumName: String
    public let shutterOpen: Float
    public let shutterClose: Float
    
    // Additional camera properties
    public let fullResolution: (x: Int, y: Int)

    public init(cameraToWorld: Transform, shutterOpen: Float, shutterClose: Float,
                fullResolution: (x: Int, y: Int), mediumName: String = "") {
        self.cameraToWorld = cameraToWorld
        self.mediumName = mediumName
        self.shutterOpen = shutterOpen
        self.shutterClose = shutterClose
        self.fullResolution = fullResolution
    }

    public func generateRay(sample: CameraSample) -> (ray: Ray, weight: Float) {
        // Setup initial ray in camera space
        // PBRT v4 maps pFilm.y / yRes to theta [0, pi] and pFilm.x / xRes to phi [0, 2pi].
        // However, standard spherical mapping:
        let theta = .pi * sample.pFilm.y / Float(fullResolution.y)
        let phi = 2.0 * .pi * sample.pFilm.x / Float(fullResolution.x)
        
        let sinTheta = sin(theta)
        let cosTheta = cos(theta)
        let sinPhi = sin(phi)
        let cosPhi = cos(phi)
        
        let dir = Vector3f(sinTheta * cosPhi, cosTheta, sinTheta * sinPhi)
        
        var ray = Ray(o: Point3f(0, 0, 0), d: dir)
        ray = cameraToWorld.apply(ray)
        
        return (ray, 1.0)
    }
}
