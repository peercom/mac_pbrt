import Foundation

public protocol Integrator {
    func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)?)
}

public extension Integrator {
    func render(scene: PBRTScene, progress: ((Double) -> Void)? = nil) {
        render(scene: scene, progress: progress, shouldCancel: nil)
    }
}

public final class RenderCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func isCancelled() -> Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

public class SamplerIntegrator: Integrator {
    public let camera: Camera
    private let sampler: Sampler
    private let film: Film
    private let maxDepth: Int

    public init(camera: Camera, sampler: Sampler, film: Film, maxDepth: Int) {
        self.camera = camera
        self.sampler = sampler
        self.film = film
        self.maxDepth = maxDepth
    }

    public func render(scene: PBRTScene, progress: ((Double) -> Void)? = nil, shouldCancel: (() -> Bool)? = nil) {
        print("Total lights in scene: \(scene.lights.count)")
        let resolution = film.fullResolution
        
        // Loop over all pixels
        for y in 0..<resolution.y {
            if shouldCancel?() == true { return }
            // Report progress every scanline
            progress?(Double(y) / Double(resolution.y))
            
            for x in 0..<resolution.x {
                if shouldCancel?() == true { return }
                sampler.startPixel(p: (x, y))
                
                // Loop over samples per pixel
                for _ in 0..<sampler.samplesPerPixel {
                    if shouldCancel?() == true { return }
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
    public func li(ray: Ray, scene: PBRTScene, depth: Int = 0) -> Spectrumf {
        if let hit = scene.intersect(ray: ray) {
            let si = hit.si
            let wo = -ray.d
            
            var L = Spectrumf(constant: 0)
            
            if Int(ray.o.x) == 278 { print("Integrator center ray hit! si.bsdf is: \(String(describing: si.bsdf))") }
            
            // If the surface has a BSDF, perform direct lighting
            if let bsdf = si.bsdf {
                for light in scene.lights {
                    let (Li, wi, pdf, visibility) = light.sampleLi(si: si.base, u: sampler.get2D())
                    
                    if Int(ray.o.x) == 278 {
                        print("  Light Sample -> Li: \(Li), pdf: \(pdf), wi: \(wi)")
                    }
                    
                    if Li.isBlack() || pdf == 0 { continue }
                    
                    let f = bsdf.f(woW: wo, wiW: wi)
                    
                    if !f.isBlack() {
                        let unoccluded = visibility.unoccluded(scene: scene)
                        if unoccluded {
                            let cosTheta = max(0, si.base.n.toVector().dot(wi))
                            L = L + f * Li * cosTheta / pdf
                        }
                    }
                }
                
                // Specular reflection (Multi-bounce)
                if depth < scene.maxDepth {
                    if let specSample = bsdf.sample_f(woW: wo, u: sampler.get2D(), type: .specular) {
                        if specSample.pdf > 0 && !specSample.f.isBlack() {
                            let wiW = specSample.wiW
                            let n = si.base.n.toVector()
                            let offset = n * (n.dot(wiW) < 0 ? -1e-4 : 1e-4)
                            let r = Ray(o: si.base.p + offset, d: wiW)
                            let cosTheta = abs(n.dot(wiW))
                            let Lr = li(ray: r, scene: scene, depth: depth + 1)
                            L = L + specSample.f * Lr * cosTheta / specSample.pdf
                        }
                    }
                }
            }
            
            return L
        } else {
            // Background color from infinite area lights
            var L = Spectrumf(constant: 0)
            for light in scene.infiniteLights {
                L = L + light.le(ray: ray)
            }
            // If there's no infinite light, fallback to black (or keep the sky for debugging)
            if scene.infiniteLights.isEmpty {
                let t = 0.5 * (ray.d.y + 1.0)
                let r = (1.0 - t) * 1.0 + t * 0.5
                let g = (1.0 - t) * 1.0 + t * 0.7
                let b = (1.0 - t) * 1.0 + t * 1.0
                return Spectrumf(values: [r, g, b, 1.0])
            }
            return L
        }
    }
}
