import Foundation

public protocol Integrator {
    func render(scene: PBRTScene)
}

public class SamplerIntegrator: Integrator {
    public let camera: Camera
    private let sampler: Sampler
    private let film: Film

    public init(camera: Camera, sampler: Sampler, film: Film) {
        self.camera = camera
        self.sampler = sampler
        self.film = film
    }

    public func render(scene: PBRTScene) {
        let resolution = film.fullResolution
        
        // Loop over all pixels
        for y in 0..<resolution.y {
            for x in 0..<resolution.x {
                sampler.startPixel(p: (x, y))
                
                // Loop over samples per pixel
                for _ in 0..<sampler.samplesPerPixel {
                    let u = sampler.get2D()
                    let pFilm = Point3f(Float(x) + u.x, Float(y) + u.y, 0)
                    let sample = CameraSample(pFilm: pFilm)
                    
                    let (ray, weight) = camera.generateRay(sample: sample)
                    
                    // Trace ray
                    let L = li(ray: ray, scene: scene)
                    
                    film.addSample(pFilm: pFilm, L: L, weight: weight)
                }
            }
        }
    }

    /// Estimate radiance along a ray (L_i)
    public func li(ray: Ray, scene: PBRTScene) -> Spectrumf {
        if let hit = scene.intersect(ray: ray) {
            // For now, return a visualization of the normal
            let n = hit.si.base.n
            return Spectrumf(values: [abs(n.x), abs(n.y), abs(n.z), 1.0])
        } else {
            // Background color (sky gradient)
            let t = 0.5 * (ray.d.y + 1.0)
            let r = (1.0 - t) * 1.0 + t * 0.5
            let g = (1.0 - t) * 1.0 + t * 0.7
            let b = (1.0 - t) * 1.0 + t * 1.0
            return Spectrumf(values: [r, g, b, 1.0])
        }
    }
}
