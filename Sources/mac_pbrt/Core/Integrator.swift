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

public final class SimplePathIntegrator: Integrator {
    private let camera: Camera
    private let sampler: Sampler
    private let film: Film
    private let maxDepth: Int
    private let sampleLights: Bool
    private let sampleBSDF: Bool
    private let cpuLightScale: Float = 10567.084

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                maxDepth: Int,
                sampleLights: Bool = true,
                sampleBSDF: Bool = true) {
        self.camera = camera
        self.sampler = sampler
        self.film = film
        self.maxDepth = max(1, maxDepth)
        self.sampleLights = sampleLights
        self.sampleBSDF = sampleBSDF
    }

    public func render(scene: PBRTScene,
                       progress: ((Double) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) {
        let width = film.fullResolution.x
        let height = film.fullResolution.y
        let rasterOffset = film.sampleBoundsMin
        let totalPixels = max(1, width * height)
        let spp = max(1, sampler.samplesPerPixel)

        for y in 0..<height {
            for x in 0..<width {
                if shouldCancel?() == true {
                    progress?(Double(y * width + x) / Double(totalPixels))
                    return
                }

                sampler.startPixel(p: (x + rasterOffset.x, y + rasterOffset.y))
                for sampleIndex in 0..<spp {
                    sampler.startNextSample(sampleIndex: sampleIndex)
                    let raster = sampler.get2D()
                    let cameraSample = CameraSample(
                        pFilm: Point3f(Float(x + rasterOffset.x) + raster.x,
                                       Float(y + rasterOffset.y) + raster.y,
                                       0),
                        pLens: Point3f(sampler.get1D(), sampler.get1D(), 0),
                        time: sampler.get1D()
                    )
                    let generated = camera.generateRay(sample: cameraSample)
                    if generated.weight == 0 { continue }

                    let L = li(scene: scene,
                               ray: generated.ray,
                               initialBeta: Spectrumf(constant: generated.weight))
                    film.addSample(pFilm: cameraSample.pFilm, L: L)
                }
            }
            progress?(Double((y + 1) * width) / Double(totalPixels))
        }
        progress?(1.0)
    }

    private func li(scene: PBRTScene, ray startRay: Ray, initialBeta: Spectrumf) -> Spectrumf {
        var ray = startRay
        var beta = initialBeta
        var L = Spectrumf(constant: 0)
        var specularBounce = true
        var depth = 0

        while !beta.isBlack() {
            guard let hit = scene.intersect(ray: ray) else {
                if !sampleLights || specularBounce {
                    for light in scene.lights {
                        if let env = light as? EnvironmentLight {
                            L = L + beta * compensateCPUEncodedLight(env.le(ray: ray))
                        }
                    }
                }
                break
            }

            let wo = -ray.d
            if (!sampleLights || specularBounce), let areaLight = hit.si.areaLight {
                L = L + beta * compensateCPUEncodedLight(areaLight.L(it: hit.si.base, w: wo))
            }

            if depth == maxDepth { break }
            depth += 1

            guard let bsdf = hit.si.bsdf else { break }

            if sampleLights {
                L = L + beta * sampleDirectLight(scene: scene, si: hit.si, bsdf: bsdf, wo: wo)
            }

            let next: (wi: Vector3f, f: Spectrumf, pdf: Float, specular: Bool)?
            if sampleBSDF {
                if let bs = bsdf.sample_f(woW: wo, u: sampler.get2D()) {
                    next = (bs.wiW, bs.f, bs.pdf, bs.sampledType.contains(.specular))
                } else {
                    next = nil
                }
            } else {
                next = sampleUniformDirection(si: hit.si, bsdf: bsdf, wo: wo)
            }

            guard let sample = next else { break }
            let cosTerm = abs(hit.si.base.n.toVector().dot(sample.wi))
            if sample.pdf <= 0 || cosTerm <= 0 || sample.f.isBlack() { break }

            beta = beta * sample.f * (cosTerm / sample.pdf)
            specularBounce = sample.specular
            ray = hit.si.base.spawnRay(d: sample.wi)
        }

        return L
    }

    private func sampleDirectLight(scene: PBRTScene,
                                   si: SurfaceInteraction,
                                   bsdf: BSDF,
                                   wo: Vector3f) -> Spectrumf {
        guard !scene.lights.isEmpty else { return Spectrumf(constant: 0) }
        let lightCount = scene.lights.count
        let lightIndex = min(Int(sampler.get1D() * Float(lightCount)), lightCount - 1)
        let lightPickPDF = 1.0 / Float(lightCount)
        let light = scene.lights[lightIndex]
        let sample = light.sampleLi(si: si.base, u: sampler.get2D())
        if sample.pdf <= 0 || sample.lightIntensity.isBlack() { return Spectrumf(constant: 0) }
        if !sample.visibility.unoccluded(scene: scene) { return Spectrumf(constant: 0) }

        let f = bsdf.f(woW: wo, wiW: sample.wi)
        if f.isBlack() { return Spectrumf(constant: 0) }
        let cosTerm = abs(si.base.n.toVector().dot(sample.wi))
        if cosTerm <= 0 { return Spectrumf(constant: 0) }

        return f * compensateCPUEncodedLight(sample.lightIntensity) * (cosTerm / (lightPickPDF * sample.pdf))
    }

    private func sampleUniformDirection(si: SurfaceInteraction,
                                        bsdf: BSDF,
                                        wo: Vector3f) -> (wi: Vector3f, f: Spectrumf, pdf: Float, specular: Bool)? {
        let reflective = bsdf.bxdfs.contains { $0.type.contains(.reflection) }
        let transmissive = bsdf.bxdfs.contains { $0.type.contains(.transmission) }
        let wi: Vector3f
        let pdf: Float

        if reflective && transmissive {
            wi = uniformSampleSphere(sampler.get2D())
            pdf = 1.0 / (4.0 * Float.pi)
        } else {
            let local = uniformSampleHemisphere(sampler.get2D())
            var world = localToWorld(local, normal: si.base.n.toVector().normalized()).normalized()
            let n = si.base.n.toVector()
            if reflective && wo.dot(n) * world.dot(n) < 0 {
                world = -world
            } else if transmissive && wo.dot(n) * world.dot(n) > 0 {
                world = -world
            }
            wi = world
            pdf = 1.0 / (2.0 * Float.pi)
        }

        let f = bsdf.f(woW: wo, wiW: wi)
        return f.isBlack() ? nil : (wi, f, pdf, false)
    }

    private func compensateCPUEncodedLight(_ s: Spectrumf) -> Spectrumf {
        s * cpuLightScale
    }

    private func uniformSampleSphere(_ u: (x: Float, y: Float)) -> Vector3f {
        let z = 1.0 - 2.0 * u.x
        let r = sqrt(max(0, 1.0 - z * z))
        let phi = 2.0 * Float.pi * u.y
        return Vector3f(r * cos(phi), r * sin(phi), z)
    }

    private func uniformSampleHemisphere(_ u: (x: Float, y: Float)) -> Vector3f {
        let z = u.x
        let r = sqrt(max(0, 1.0 - z * z))
        let phi = 2.0 * Float.pi * u.y
        return Vector3f(r * cos(phi), r * sin(phi), z)
    }

    private func coordinateSystem(_ v1: Vector3f) -> (Vector3f, Vector3f) {
        let v2: Vector3f
        if abs(v1.x) > abs(v1.y) {
            v2 = Vector3f(-v1.z, 0, v1.x).normalized()
        } else {
            v2 = Vector3f(0, v1.z, -v1.y).normalized()
        }
        return (v2, v1.cross(v2))
    }

    private func localToWorld(_ local: Vector3f, normal: Vector3f) -> Vector3f {
        let (s, t) = coordinateSystem(normal)
        return s * local.x + t * local.y + normal * local.z
    }
}

public final class AmbientOcclusionIntegrator: Integrator {
    private let camera: Camera
    private let sampler: Sampler
    private let film: Film
    private let cosSample: Bool
    private let maxDistance: Float

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                cosSample: Bool = true,
                maxDistance: Float = .infinity) {
        self.camera = camera
        self.sampler = sampler
        self.film = film
        self.cosSample = cosSample
        self.maxDistance = maxDistance
    }

    public func render(scene: PBRTScene,
                       progress: ((Double) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) {
        let width = film.fullResolution.x
        let height = film.fullResolution.y
        let rasterOffset = film.sampleBoundsMin
        let totalPixels = max(1, width * height)
        let spp = max(1, sampler.samplesPerPixel)

        for y in 0..<height {
            for x in 0..<width {
                if shouldCancel?() == true {
                    progress?(Double(y * width + x) / Double(totalPixels))
                    return
                }

                sampler.startPixel(p: (x + rasterOffset.x, y + rasterOffset.y))
                for sampleIndex in 0..<spp {
                    sampler.startNextSample(sampleIndex: sampleIndex)
                    let raster = sampler.get2D()
                    let cameraSample = CameraSample(
                        pFilm: Point3f(Float(x + rasterOffset.x) + raster.x,
                                       Float(y + rasterOffset.y) + raster.y,
                                       0),
                        pLens: Point3f(sampler.get1D(), sampler.get1D(), 0),
                        time: sampler.get1D()
                    )
                    let generated = camera.generateRay(sample: cameraSample)
                    if generated.weight == 0 { continue }

                    let L = li(scene: scene, ray: generated.ray) * generated.weight
                    film.addSample(pFilm: cameraSample.pFilm, L: L)
                }
            }
            progress?(Double((y + 1) * width) / Double(totalPixels))
        }
        progress?(1.0)
    }

    private func li(scene: PBRTScene, ray: Ray) -> Spectrumf {
        guard let hit = scene.intersect(ray: ray), hit.si.bsdf != nil else {
            return Spectrumf(constant: 0)
        }

        let n = faceForward(hit.si.base.n.toVector().normalized(), -ray.d)
        let u = sampler.get2D()
        let localWi: Vector3f
        let pdf: Float
        if cosSample {
            localWi = cosineSampleHemisphere(u)
            pdf = max(0, localWi.z) / Float.pi
        } else {
            localWi = uniformSampleHemisphere(u)
            pdf = 1.0 / (2.0 * Float.pi)
        }
        if pdf <= 0 { return Spectrumf(constant: 0) }

        let wi = localToWorld(localWi, normal: n).normalized()
        let cosTerm = max(0, wi.dot(n))
        if cosTerm <= 0 { return Spectrumf(constant: 0) }

        let shadowOrigin = hit.si.base.p + n * 0.5
        let shadowRay = Ray(o: shadowOrigin, d: wi, tMax: maxDistance, time: hit.si.base.time)
        if scene.intersect(ray: shadowRay) != nil {
            return Spectrumf(constant: 0)
        }

        return Spectrumf(constant: cosTerm / (Float.pi * pdf))
    }

    private func faceForward(_ n: Vector3f, _ v: Vector3f) -> Vector3f {
        n.dot(v) < 0 ? -n : n
    }

    private func uniformSampleHemisphere(_ u: (x: Float, y: Float)) -> Vector3f {
        let z = u.x
        let r = sqrt(max(0, 1.0 - z * z))
        let phi = 2.0 * Float.pi * u.y
        return Vector3f(r * cos(phi), r * sin(phi), z)
    }

    private func coordinateSystem(_ v1: Vector3f) -> (Vector3f, Vector3f) {
        let v2: Vector3f
        if abs(v1.x) > abs(v1.y) {
            v2 = Vector3f(-v1.z, 0, v1.x).normalized()
        } else {
            v2 = Vector3f(0, v1.z, -v1.y).normalized()
        }
        return (v2, v1.cross(v2))
    }

    private func localToWorld(_ local: Vector3f, normal: Vector3f) -> Vector3f {
        let (s, t) = coordinateSystem(normal)
        return s * local.x + t * local.y + normal * local.z
    }
}

public final class BDPTIntegrator: Integrator {
    private struct Vertex {
        var si: SurfaceInteraction
        var beta: Spectrumf
        var wo: Vector3f
        var depth: Int
        var pdfFwd: Float
        var pdfRev: Float
        var delta: Bool

        var isConnectible: Bool {
            !delta && si.bsdf != nil
        }
    }

    private struct LightEmissionSample {
        var ray: Ray
        var beta: Spectrumf
        var pdfPos: Float
        var pdfDir: Float
        var isDelta: Bool
    }

    private let camera: Camera
    private let sampler: Sampler
    private let film: Film
    private let maxDepth: Int
    private let cpuLightScale: Float = 10567.084

    public init(camera: Camera, sampler: Sampler, film: Film, maxDepth: Int) {
        self.camera = camera
        self.sampler = sampler
        self.film = film
        self.maxDepth = max(1, maxDepth)
    }

    public func render(scene: PBRTScene,
                       progress: ((Double) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) {
        let width = film.fullResolution.x
        let height = film.fullResolution.y
        let rasterOffset = film.sampleBoundsMin
        let totalPixels = max(1, width * height)
        let spp = max(1, sampler.samplesPerPixel)

        for y in 0..<height {
            for x in 0..<width {
                if shouldCancel?() == true {
                    progress?(Double(y * width + x) / Double(totalPixels))
                    return
                }

                sampler.startPixel(p: (x + rasterOffset.x, y + rasterOffset.y))
                for sampleIndex in 0..<spp {
                    sampler.startNextSample(sampleIndex: sampleIndex)
                    let raster = sampler.get2D()
                    let cameraSample = CameraSample(
                        pFilm: Point3f(Float(x + rasterOffset.x) + raster.x,
                                       Float(y + rasterOffset.y) + raster.y,
                                       0),
                        pLens: Point3f(sampler.get1D(), sampler.get1D(), 0),
                        time: sampler.get1D()
                    )
                    let generated = camera.generateRay(sample: cameraSample)
                    if generated.weight == 0 { continue }

                    let cameraPath = traceCameraPath(
                        scene: scene,
                        ray: generated.ray,
                        initialBeta: Spectrumf(constant: generated.weight)
                    )
                    var L = cameraPath.escapedRadiance
                    L = L + connectDirectLightStrategies(scene: scene,
                                                          cameraPath: cameraPath.vertices)

                    if let lightPath = traceLightPath(scene: scene) {
                        let connected = connectSubpaths(scene: scene,
                                                        cameraPath: cameraPath.vertices,
                                                        lightPath: lightPath.vertices)
                        L = L + connected
                    }

                    film.addSample(pFilm: cameraSample.pFilm, L: L)
                }
            }
            progress?(Double((y + 1) * width) / Double(totalPixels))
        }
        progress?(1.0)
    }

    private func traceCameraPath(scene: PBRTScene,
                                 ray startRay: Ray,
                                 initialBeta: Spectrumf) -> (vertices: [Vertex], escapedRadiance: Spectrumf) {
        var ray = startRay
        var beta = initialBeta
        var vertices: [Vertex] = []
        var radiance = Spectrumf(constant: 0)
        var pdfFwd: Float = 1.0
        var previousInteraction: Interaction?

        for depth in 0..<maxDepth {
            guard let hit = scene.intersect(ray: ray) else {
                for light in scene.lights {
                    if let env = light as? EnvironmentLight {
                        radiance = radiance + beta * compensateCPUEncodedLight(env.le(ray: ray))
                    }
                }
                break
            }

            guard let bsdf = hit.si.bsdf else { break }
            let wo = -ray.d
            if let areaLight = hit.si.areaLight {
                radiance = radiance + beta * compensateCPUEncodedLight(areaLight.L(it: hit.si.base, w: wo))
            }
            let vertexPdfFwd: Float
            if let prev = previousInteraction {
                vertexPdfFwd = convertDensity(pdfFwd, from: prev, to: hit.si.base)
            } else {
                vertexPdfFwd = pdfFwd
            }
            vertices.append(Vertex(si: hit.si,
                                   beta: beta,
                                   wo: wo,
                                   depth: depth,
                                   pdfFwd: vertexPdfFwd,
                                   pdfRev: 0,
                                   delta: false))

            guard let sample = bsdf.sample_f(woW: wo, u: sampler.get2D()) else { break }
            let cosTerm = abs(hit.si.base.n.toVector().dot(sample.wiW))
            if sample.pdf <= 0 || cosTerm <= 0 { break }

            beta = beta * sample.f * (cosTerm / sample.pdf)
            if beta.isBlack() { break }

            let reversePDF = bsdf.pdf(woW: sample.wiW, wiW: wo)
            vertices[vertices.count - 1].delta = sample.sampledType.contains(.specular)
            if let prev = previousInteraction {
                vertices[vertices.count - 1].pdfRev = vertices[vertices.count - 1].delta ? 0 : convertDensity(reversePDF, from: hit.si.base, to: prev)
            } else {
                vertices[vertices.count - 1].pdfRev = vertices[vertices.count - 1].delta ? 0 : reversePDF
            }
            pdfFwd = vertices[vertices.count - 1].delta ? 0 : sample.pdf
            previousInteraction = hit.si.base

            if depth >= 3 {
                let q = max(0.05, 1.0 - betaMax(beta))
                if sampler.get1D() < q { break }
                beta = beta / (1.0 - q)
            }

            ray = hit.si.base.spawnRay(d: sample.wiW)
        }

        return (vertices, radiance)
    }

    private func traceLightPath(scene: PBRTScene) -> (vertices: [Vertex], emission: LightEmissionSample)? {
        guard !scene.lights.isEmpty,
              let emission = sampleLightEmission(scene: scene) else {
            return nil
        }

        var ray = emission.ray
        var beta = emission.beta
        var vertices: [Vertex] = []
        var pdfFwd = emission.pdfDir
        var previousInteraction = Interaction(p: emission.ray.o, time: emission.ray.time)

        for depth in 0..<maxDepth {
            guard let hit = scene.intersect(ray: ray),
                  let bsdf = hit.si.bsdf else {
                break
            }

            let wo = -ray.d
            var vertexPdfFwd = convertDensity(pdfFwd, from: previousInteraction, to: hit.si.base)
            if depth == 0 {
                vertexPdfFwd *= emission.pdfPos
            }
            vertices.append(Vertex(si: hit.si,
                                   beta: beta,
                                   wo: wo,
                                   depth: depth,
                                   pdfFwd: vertexPdfFwd,
                                   pdfRev: 0,
                                   delta: false))

            guard let sample = bsdf.sample_f(woW: wo, u: sampler.get2D()) else { break }
            let cosTerm = abs(hit.si.base.n.toVector().dot(sample.wiW))
            if sample.pdf <= 0 || cosTerm <= 0 { break }

            beta = beta * sample.f * (cosTerm / sample.pdf)
            if beta.isBlack() { break }

            let reversePDF = bsdf.pdf(woW: sample.wiW, wiW: wo)
            vertices[vertices.count - 1].delta = vertices[vertices.count - 1].delta || sample.sampledType.contains(.specular)
            vertices[vertices.count - 1].pdfRev = vertices[vertices.count - 1].delta ? 0 : convertDensity(reversePDF, from: hit.si.base, to: previousInteraction)
            pdfFwd = vertices[vertices.count - 1].delta ? 0 : sample.pdf
            previousInteraction = hit.si.base

            if depth >= 3 {
                let q = max(0.05, 1.0 - betaMax(beta))
                if sampler.get1D() < q { break }
                beta = beta / (1.0 - q)
            }

            ray = hit.si.base.spawnRay(d: sample.wiW)
        }

        return vertices.isEmpty ? nil : (vertices, emission)
    }

    private func sampleLightEmission(scene: PBRTScene) -> LightEmissionSample? {
        let lightCount = scene.lights.count
        let lightIndex = min(Int(sampler.get1D() * Float(lightCount)), lightCount - 1)
        let lightPickPDF = 1.0 / Float(lightCount)
        let light = scene.lights[lightIndex]

        if let area = light as? DiffuseAreaLight {
            let (interaction, pdfPos) = area.shape.sample(u: sampler.get2D())
            if pdfPos <= 0 { return nil }
            let normal = interaction.n.toVector().normalized()
            let localDirection = cosineSampleHemisphere(sampler.get2D())
            let direction = localToWorld(localDirection, normal: normal).normalized()
            let pdfDir = max(1e-6, abs(normal.dot(direction)) * (1.0 / Float.pi))
            let Le = compensateCPUEncodedLight(area.L(it: interaction, w: direction))
            if Le.isBlack() { return nil }

            let beta = Le * (abs(normal.dot(direction)) / (lightPickPDF * pdfPos * pdfDir))
            let ray = interaction.spawnRay(d: direction)
            return LightEmissionSample(ray: ray,
                                       beta: beta,
                                       pdfPos: pdfPos * lightPickPDF,
                                       pdfDir: pdfDir,
                                       isDelta: false)
        }

        if let point = light as? PointLight {
            let direction = uniformSampleSphere(sampler.get2D())
            let ray = Ray(o: point.pLight, d: direction)
            let pdfDir = 1.0 / (4.0 * Float.pi)
            return LightEmissionSample(ray: ray,
                                       beta: compensateCPUEncodedLight(point.i) / (lightPickPDF * pdfDir),
                                       pdfPos: lightPickPDF,
                                       pdfDir: pdfDir,
                                       isDelta: true)
        }

        if let distant = light as? DistantLight {
            let bounds = scene.worldBound()
            let center = (bounds.pMin + (bounds.pMax - bounds.pMin) * 0.5)
            let radius = max((bounds.pMax - bounds.pMin).length * 0.5, 1.0)
            let disk = concentricSampleDisk(sampler.get2D())
            let (vx, vy) = coordinateSystem(distant.wLight)
            let origin = center - distant.wLight * (2.0 * radius) + vx * (disk.x * radius) + vy * (disk.y * radius)
            let pdfPos = 1.0 / max(Float.pi * radius * radius, 1e-6)
            return LightEmissionSample(ray: Ray(o: origin, d: distant.wLight),
                                       beta: compensateCPUEncodedLight(distant.l) / (lightPickPDF * pdfPos),
                                       pdfPos: pdfPos * lightPickPDF,
                                       pdfDir: 1.0,
                                       isDelta: true)
        }

        if let env = light as? EnvironmentLight {
            let bounds = scene.worldBound()
            let center = (bounds.pMin + (bounds.pMax - bounds.pMin) * 0.5)
            let radius = max((bounds.pMax - bounds.pMin).length * 0.5, 1.0)
            let direction = uniformSampleSphere(sampler.get2D())
            let disk = concentricSampleDisk(sampler.get2D())
            let (vx, vy) = coordinateSystem(direction)
            let origin = center - direction * (2.0 * radius) + vx * (disk.x * radius) + vy * (disk.y * radius)
            let pdfDir = 1.0 / (4.0 * Float.pi)
            let pdfPos = 1.0 / max(Float.pi * radius * radius, 1e-6)
            let le = compensateCPUEncodedLight(env.le(ray: Ray(o: origin, d: direction)))
            return LightEmissionSample(ray: Ray(o: origin, d: direction),
                                       beta: le / (lightPickPDF * pdfDir * pdfPos),
                                       pdfPos: pdfPos * lightPickPDF,
                                       pdfDir: pdfDir,
                                       isDelta: false)
        }

        return nil
    }

    private func connectSubpaths(scene: PBRTScene,
                                 cameraPath: [Vertex],
                                 lightPath: [Vertex]) -> Spectrumf {
        var L = Spectrumf(constant: 0)

        for t in 1...cameraPath.count {
            let depthLimit = maxDepth + 2 - t
            if depthLimit < 0 { continue }
            for s in 0...min(lightPath.count, depthLimit) {
                if s == 1 && t == 1 { continue }

                if s == 0 {
                    continue
                }

                if s == 1 {
                    continue
                }

                if t == 1 {
                    continue
                }

                let contribution = connectVertices(scene: scene,
                                                   lightVertex: lightPath[s - 1],
                                                   cameraVertex: cameraPath[t - 1])
                if !contribution.isBlack() {
                    L = L + contribution * misWeight(lightPath: lightPath,
                                                     cameraPath: cameraPath,
                                                     s: s,
                                                     t: t)
                }
            }
        }
        return L
    }

    private func connectDirectLightStrategies(scene: PBRTScene,
                                              cameraPath: [Vertex]) -> Spectrumf {
        var L = Spectrumf(constant: 0)
        guard !cameraPath.isEmpty else { return L }

        for t in 1...cameraPath.count {
            let direct = connectSampledLight(scene: scene, cameraPath: cameraPath, t: t)
            L = L + direct
        }

        return L
    }

    private func connectSampledLight(scene: PBRTScene,
                                     cameraPath: [Vertex],
                                     t: Int) -> Spectrumf {
        guard !scene.lights.isEmpty,
              t > 0,
              cameraPath.indices.contains(t - 1) else {
            return Spectrumf(constant: 0)
        }
        let vertex = cameraPath[t - 1]
        guard vertex.isConnectible,
              let bsdf = vertex.si.bsdf else {
            return Spectrumf(constant: 0)
        }

        let lightCount = scene.lights.count
        let lightIndex = min(Int(sampler.get1D() * Float(lightCount)), lightCount - 1)
        let lightPickPDF = 1.0 / Float(lightCount)
        let light = scene.lights[lightIndex]
        let sample = light.sampleLi(si: vertex.si.base, u: sampler.get2D())
        if sample.pdf <= 0 || sample.lightIntensity.isBlack() { return Spectrumf(constant: 0) }
        if !sample.visibility.unoccluded(scene: scene) { return Spectrumf(constant: 0) }

        let f = bsdf.f(woW: vertex.wo, wiW: sample.wi)
        if f.isBlack() { return Spectrumf(constant: 0) }
        let cosTerm = abs(vertex.si.base.n.toVector().dot(sample.wi))
        if cosTerm <= 0 { return Spectrumf(constant: 0) }

        let lightPdf = sample.pdf * lightPickPDF
        var weight: Float = 1.0
        if !light.flags.contains(.deltaPosition) && !light.flags.contains(.deltaDirection) {
            let scatteringPdf = bsdf.pdf(woW: vertex.wo, wiW: sample.wi)
            weight = powerHeuristic(1, lightPdf, 1, scatteringPdf)
        }

        return vertex.beta * f * compensateCPUEncodedLight(sample.lightIntensity) * (cosTerm * weight / lightPdf)
    }

    private func connectVertices(scene: PBRTScene,
                                 lightVertex: Vertex,
                                 cameraVertex: Vertex) -> Spectrumf {
        guard lightVertex.isConnectible,
              cameraVertex.isConnectible,
              let lightBSDF = lightVertex.si.bsdf,
              let cameraBSDF = cameraVertex.si.bsdf else {
            return Spectrumf(constant: 0)
        }

        let d = lightVertex.si.base.p - cameraVertex.si.base.p
        let dist2 = d.lengthSquared
        if dist2 <= 1e-8 { return Spectrumf(constant: 0) }
        let wiCamera = d / sqrt(dist2)
        let wiLight = -wiCamera
        let cosCamera = abs(cameraVertex.si.base.n.toVector().dot(wiCamera))
        let cosLight = abs(lightVertex.si.base.n.toVector().dot(wiLight))
        if cosCamera <= 0 || cosLight <= 0 { return Spectrumf(constant: 0) }

        let cameraF = cameraBSDF.f(woW: cameraVertex.wo, wiW: wiCamera)
        let lightF = lightBSDF.f(woW: lightVertex.wo, wiW: wiLight)
        if cameraF.isBlack() || lightF.isBlack() { return Spectrumf(constant: 0) }

        let vis = VisibilityTester(p0: cameraVertex.si.base, p1: lightVertex.si.base)
        if !vis.unoccluded(scene: scene) { return Spectrumf(constant: 0) }

        let g = cosCamera * cosLight / dist2
        return cameraVertex.beta * cameraF * lightVertex.beta * lightF * g
    }

    private func misWeight(lightPath: [Vertex],
                           cameraPath: [Vertex],
                           s: Int,
                           t: Int) -> Float {
        if s + t == 2 { return 1.0 }

        func remap0(_ v: Float) -> Float { v != 0 ? v : 1.0 }
        var sumRi: Float = 0
        var ri: Float = 1

        if t > 1 {
            var i = t - 1
            while i > 0 {
                guard cameraPath.indices.contains(i) else { break }
                ri *= remap0(cameraPath[i].pdfRev) / remap0(cameraPath[i].pdfFwd)
                if !cameraPath[i].delta && !cameraPath[i - 1].delta {
                    sumRi += ri
                }
                i -= 1
            }
        }

        ri = 1
        if s > 0 {
            var i = s - 1
            while i >= 0 {
                guard lightPath.indices.contains(i) else { break }
                ri *= remap0(lightPath[i].pdfRev) / remap0(lightPath[i].pdfFwd)
                let prevDelta = i > 0 ? lightPath[i - 1].delta : false
                if !lightPath[i].delta && !prevDelta {
                    sumRi += ri
                }
                if i == 0 { break }
                i -= 1
            }
        }

        return 1.0 / (1.0 + sumRi)
    }

    private func convertDensity(_ pdf: Float, from: Interaction, to: Interaction) -> Float {
        if pdf == 0 { return 0 }
        let d = to.p - from.p
        let dist2 = d.lengthSquared
        if dist2 <= 1e-8 { return 0 }
        let wi = d / sqrt(dist2)
        let n = to.n.toVector()
        let cosTerm = n.lengthSquared > 0 ? abs(n.dot(-wi)) : 1.0
        return pdf * cosTerm / dist2
    }

    private func powerHeuristic(_ nf: Int, _ fPdf: Float, _ ng: Int, _ gPdf: Float) -> Float {
        let f = Float(nf) * fPdf
        let g = Float(ng) * gPdf
        let f2 = f * f
        return f2 / max(f2 + g * g, 1e-20)
    }

    private func compensateCPUEncodedLight(_ s: Spectrumf) -> Spectrumf {
        // SceneBuilder stores PBRT light values divided by SpectrumToPhotometric(D65)
        // for the GPU spectral path; CPU RGB integrators must undo that encoding.
        s * cpuLightScale
    }

    private func betaMax(_ s: Spectrumf) -> Float {
        max(s.values[0], max(s.values[1], max(s.values[2], s.values[3])))
    }

    private func uniformSampleSphere(_ u: (x: Float, y: Float)) -> Vector3f {
        let z = 1.0 - 2.0 * u.x
        let r = sqrt(max(0, 1.0 - z * z))
        let phi = 2.0 * Float.pi * u.y
        return Vector3f(r * cos(phi), r * sin(phi), z)
    }

    private func concentricSampleDisk(_ u: (x: Float, y: Float)) -> (x: Float, y: Float) {
        let uOffsetX = 2.0 * u.x - 1.0
        let uOffsetY = 2.0 * u.y - 1.0
        if uOffsetX == 0 && uOffsetY == 0 { return (0, 0) }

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

    private func coordinateSystem(_ v1: Vector3f) -> (Vector3f, Vector3f) {
        let v2: Vector3f
        if abs(v1.x) > abs(v1.y) {
            v2 = Vector3f(-v1.z, 0, v1.x).normalized()
        } else {
            v2 = Vector3f(0, v1.z, -v1.y).normalized()
        }
        return (v2, v1.cross(v2))
    }

    private func localToWorld(_ local: Vector3f, normal: Vector3f) -> Vector3f {
        let (s, t) = coordinateSystem(normal)
        return s * local.x + t * local.y + normal * local.z
    }
}
