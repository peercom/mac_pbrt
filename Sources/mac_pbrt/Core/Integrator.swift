import Foundation
import simd
import Darwin
import CoreGraphics
import ImageIO

public protocol Integrator {
    func render(scene: PBRTScene, progress: ((Double) -> Void)?, shouldCancel: (() -> Bool)?)
}

public extension Integrator {
    func render(scene: PBRTScene, progress: ((Double) -> Void)? = nil) {
        render(scene: scene, progress: progress, shouldCancel: nil)
    }
}

private func addCPUCameraSample(to film: Film,
                                pixelX x: Int,
                                pixelY y: Int,
                                rasterOffset: (x: Int, y: Int),
                                cameraSample: CameraSample,
                                radiance L: Spectrumf,
                                renderOptions: RenderOptions) {
    if renderOptions.disablePixelJitter {
        film.addPixelSample(pixelX: x + rasterOffset.x,
                            pixelY: y + rasterOffset.y,
                            L: L)
    } else {
        film.addSample(pFilm: cameraSample.pFilm, L: L)
    }
}

func makeCPUCameraSample(pixelX x: Int,
                         pixelY y: Int,
                         rasterOffset: (x: Int, y: Int),
                         sampler: Sampler,
                         renderOptions: RenderOptions) -> CameraSample {
    let pixelOrigin = Point3f(Float(x + rasterOffset.x), Float(y + rasterOffset.y), 0)
    let raster = sampler.getPixel2D()
    let time = sampler.get1D()
    let lens = sampler.get2D()

    if renderOptions.disablePixelJitter {
        return CameraSample(
            pFilm: Point3f(pixelOrigin.x + 0.5, pixelOrigin.y + 0.5, 0),
            pLens: Point3f(0.5, 0.5, 0),
            time: 0.5
        )
    }

    return CameraSample(
        pFilm: Point3f(pixelOrigin.x + raster.x, pixelOrigin.y + raster.y, 0),
        pLens: Point3f(lens.x, lens.y, 0),
        time: time
    )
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

                for sampleIndex in 0..<spp {
                    sampler.startPixelSample(p: (x + rasterOffset.x, y + rasterOffset.y),
                                             sampleIndex: sampleIndex,
                                             dimension: 0)
                    let cameraSample = makeCPUCameraSample(pixelX: x,
                                                           pixelY: y,
                                                           rasterOffset: rasterOffset,
                                                           sampler: sampler,
                                                           renderOptions: scene.renderOptions)
                    let generated = camera.generateRay(sample: cameraSample)
                    if generated.weight == 0 { continue }

                    let L = li(scene: scene,
                               ray: generated.ray,
                               initialBeta: Spectrumf(constant: generated.weight))
                    addCPUCameraSample(to: film,
                                       pixelX: x,
                                       pixelY: y,
                                       rasterOffset: rasterOffset,
                                       cameraSample: cameraSample,
                                       radiance: L,
                                       renderOptions: scene.renderOptions)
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

            guard let bsdf = hit.si.bsdf else {
                specularBounce = true
                ray = hit.si.base.spawnRay(d: ray.d)
                continue
            }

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

public final class RandomWalkIntegrator: Integrator {
    private let delegate: SimplePathIntegrator

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                maxDepth: Int) {
        // PBRT's randomwalk estimator follows BSDF/phase samples recursively and
        // does not estimate direct lighting with next-event sampling.  Reuse the
        // existing CPU BSDF walk with explicit light sampling disabled so scenes
        // requesting Integrator "randomwalk" no longer silently route to GPU
        // wavefront direct-light estimators.
        self.delegate = SimplePathIntegrator(camera: camera,
                                             sampler: sampler,
                                             film: film,
                                             maxDepth: maxDepth,
                                             sampleLights: false,
                                             sampleBSDF: true)
    }

    public func render(scene: PBRTScene,
                       progress: ((Double) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) {
        delegate.render(scene: scene, progress: progress, shouldCancel: shouldCancel)
    }
}

public final class FunctionIntegrator: Integrator {
    private let sampler: Sampler
    private let film: Film
    private let settings: FunctionIntegratorSettings
    private let defaultOutputFilename: String?
    private var evaluatedFunctionName: String {
        let normalized = settings.functionName.lowercased()
        return FunctionIntegratorSettings.supportedFunctionNames.contains(normalized) ? normalized : "step"
    }

    public init(sampler: Sampler,
                film: Film,
                settings: FunctionIntegratorSettings,
                defaultOutputFilename: String? = nil) {
        self.sampler = sampler
        self.film = film
        self.settings = settings
        self.defaultOutputFilename = defaultOutputFilename
    }

    public func render(scene: PBRTScene,
                       progress: ((Double) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) {
        if sampler is SobolSampler {
            DiagnosticsLogger().log("Warning: \"sobol\" sampler should be replaced with \"paddedsobol\" for the \"function\" integrator; continuing without terminating.")
        }
        if evaluatedFunctionName != settings.functionName.lowercased() {
            DiagnosticsLogger().log("Warning: \(settings.functionName): function for FunctionIntegrator unknown; using \"step\".")
        }

        let width = film.fullResolution.x
        let height = film.fullResolution.y
        let rasterOffset = film.sampleBoundsMin
        let totalPixels = max(1, width * height)
        let spp = max(1, sampler.samplesPerPixel)
        var sums = [Double](repeating: 0.0, count: totalPixels)
        var takenSamples = 0
        var report = ""
        let reportsEverySample = !(sampler is PaddedSobolSampler) &&
                                 !(sampler is SobolSampler) &&
                                 !(sampler is ZSobolSampler) &&
                                 !(sampler is HaltonSampler)

        writeReferenceImageIfRequested(width: width, height: height)

        for sampleIndex in 0..<spp {
            if shouldCancel?() == true {
                progress?(Double(sampleIndex) / Double(spp))
                return
            }

            let currentSampleCount = sampleIndex + 1
            let shouldTakeSample = shouldSampleFunctionAt(sampleCount: currentSampleCount)
            if !shouldTakeSample {
                progress?(Double(currentSampleCount) / Double(spp))
                continue
            }

            takenSamples += 1
            if sampler is StratifiedSampler {
                for y in 0..<height {
                    if shouldCancel?() == true {
                        progress?(Double(sampleIndex) / Double(spp))
                        return
                    }
                    for x in 0..<width {
                        sums[y * width + x] = stratifiedFunctionEstimate(pixelX: x + rasterOffset.x,
                                                                          pixelY: y + rasterOffset.y,
                                                                          sampleCount: currentSampleCount,
                                                                          takenSamples: takenSamples)
                    }
                }
            } else {
                for y in 0..<height {
                    if shouldCancel?() == true {
                        progress?(Double(sampleIndex) / Double(spp))
                        return
                    }

                    for x in 0..<width {
                        let u: (x: Float, y: Float)
                        if sampler is HaltonSampler {
                            // PBRT's FunctionIntegrator bypasses the generic
                            // Halton pixel sampler and evaluates dimensions 0/1
                            // directly for its diagnostic MSE sequence.
                            u = (x: functionRadicalInverse(base: 2, index: UInt64(sampleIndex)),
                                 y: functionRadicalInverse(base: 3, index: UInt64(sampleIndex)))
                        } else {
                            sampler.startPixelSample(p: (x + rasterOffset.x, y + rasterOffset.y),
                                                     sampleIndex: sampleIndex,
                                                     dimension: 0)
                            u = sampler.get2D()
                        }
                        let value = evaluateFunction(evaluatedFunctionName, u)
                        sums[y * width + x] += Double(value)
                    }
                }
            }

            let shouldReport = reportsEverySample || shouldReportFunctionSample(sampleCount: currentSampleCount)
            if shouldReport {
                let mse = functionMSE(sums: sums, takenSamples: takenSamples)
                report += "\(currentSampleCount) \(String(format: "%.6f", mse))\n"
            }
            progress?(Double(currentSampleCount) / Double(spp))
        }

        let divisor = Double(max(1, takenSamples))
        for y in 0..<height {
            for x in 0..<width {
                let estimate = Float(sums[y * width + x] / divisor)
                film.setPixel(x: x, y: y, L: Spectrumf(constant: estimate))
            }
        }

        writeMSEReport(report)
        progress?(1.0)
    }

    private func evaluateFunction(_ name: String, _ p: (x: Float, y: Float)) -> Float {
        switch name.lowercased() {
        case "diagonal":
            return (p.x + p.y < 1.0) ? 2.0 : 0.0
        case "disk":
            let dx = p.x - 0.5
            let dy = p.y - 0.5
            return dx * dx + dy * dy < 0.25 ? Float(4.0 / Double.pi) : 0.0
        case "checkerboard":
            let ix = Int(floor(p.x * 10.0))
            let iy = Int(floor(p.y * 10.0))
            return ((ix & 1) ^ (iy & 1)) != 0 ? 2.0 : 0.0
        case "rotatedcheckerboard":
            let angle = Float.pi / 4.0
            let ca = cos(angle)
            let sa = sin(angle)
            let qx = 10.0 + p.x * ca - p.y * sa
            let qy = 10.0 + p.x * sa + p.y * ca
            return evaluateFunction("checkerboard", (x: qx, y: qy)) / 1.0000687
        case "gaussian":
            let mu = 0.5
            let sigma = 0.25
            let nrm = gaussianIntegral(0.0, 1.0, mu, sigma)
            let denom = max(1e-12, nrm * nrm)
            return Float(gaussian(Double(p.x), mu, sigma) * gaussian(Double(p.y), mu, sigma) / denom)
        case "step":
            return p.x < 0.5 ? 2.0 : 0.0
        default:
            return evaluateFunction("step", p)
        }
    }

    private func gaussian(_ x: Double, _ mu: Double, _ sigma: Double) -> Double {
        1.0 / sqrt(2.0 * Double.pi * sigma * sigma) *
        exp(-((x - mu) * (x - mu)) / (2.0 * sigma * sigma))
    }

    private func gaussianIntegral(_ x0: Double, _ x1: Double, _ mu: Double, _ sigma: Double) -> Double {
        let sigmaRoot2 = sigma * sqrt(2.0)
        return 0.5 * (Darwin.erf((mu - x0) / sigmaRoot2) - Darwin.erf((mu - x1) / sigmaRoot2))
    }

    private func stratifiedFunctionEstimate(pixelX: Int,
                                            pixelY: Int,
                                            sampleCount: Int,
                                            takenSamples: Int) -> Double {
        var factor = max(1, Int(Double(sampleCount).squareRoot()))
        while factor > 1 && sampleCount % factor != 0 {
            factor -= 1
        }
        let nx = factor
        let ny = max(1, sampleCount / factor)
        var rng = FunctionImageRNG(seed: UInt64(UInt32(truncatingIfNeeded: pixelX)) << 32 ^
                                         UInt64(UInt32(truncatingIfNeeded: pixelY)) ^
                                         UInt64(UInt32(truncatingIfNeeded: sampleCount)) &* 0x9e3779b97f4a7c15)
        var value: Float = 0
        for ix in 0..<nx {
            for iy in 0..<ny {
                let u = (Float(ix) + rng.uniform()) / Float(nx)
                let v = (Float(iy) + rng.uniform()) / Float(ny)
                value += evaluateFunction(evaluatedFunctionName, (x: u, y: v))
            }
        }
        return Double(value) * Double(max(1, takenSamples)) / Double(max(1, nx * ny))
    }

    private func shouldSampleFunctionAt(sampleCount: Int) -> Bool {
        guard settings.skipBad, sampler is StratifiedSampler else { return true }
        let root = Int(Double(sampleCount).squareRoot())
        return root * root == sampleCount
    }

    private func shouldReportFunctionSample(sampleCount: Int) -> Bool {
        guard settings.skipBad else { return true }
        if sampler is PaddedSobolSampler || sampler is SobolSampler || sampler is ZSobolSampler {
            return sampleCount > 0 && (sampleCount & (sampleCount - 1)) == 0
        }
        if sampler is HaltonSampler {
            var n = sampleCount
            var twos = 0
            var threes = 0
            while n % 2 == 0 {
                n /= 2
                twos += 1
            }
            while n % 3 == 0 {
                n /= 3
                threes += 1
            }
            return n == 1 && twos == threes
        }
        return true
    }

    private func functionRadicalInverse(base: UInt64, index: UInt64) -> Float {
        guard base > 1 else { return 0 }
        let invBase = Float(1.0) / Float(base)
        var invBaseM = Float(1.0)
        var reversedDigits: UInt64 = 0
        var value = index
        let limit = UInt64.max / base - base
        while value > 0 && reversedDigits < limit {
            let next = value / base
            let digit = value - next * base
            reversedDigits = reversedDigits * base + digit
            invBaseM *= invBase
            value = next
        }
        return min(Float(reversedDigits) * invBaseM, 0.99999994)
    }

    private func functionMSE(sums: [Double], takenSamples: Int) -> Double {
        let divisor = Double(max(1, takenSamples))
        var sumSE = 0.0
        for v in sums {
            let estimate = v / divisor
            sumSE += (estimate - 1.0) * (estimate - 1.0)
        }
        return sumSE / Double(max(1, sums.count))
    }

    private func writeMSEReport(_ text: String) {
        let filename = !settings.filename.isEmpty ? settings.filename :
                       defaultOutputFilename.flatMap { $0.isEmpty ? nil : $0 } ?? "\(evaluatedFunctionName)-mse.txt"
        try? text.write(to: URL(fileURLWithPath: filename), atomically: true, encoding: .utf8)
    }

    private func writeReferenceImageIfRequested(width: Int, height: Int) {
        guard !settings.imageFilename.isEmpty, width > 0, height > 0 else { return }
        var rng = FunctionImageRNG(seed: 0x1234abcd)
        let nSamples = 256
        var pixelData = Data(capacity: width * height * 4 * MemoryLayout<Float32>.size)

        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for _ in 0..<nSamples {
                    let u = (Float(x) + rng.uniform()) / Float(width)
                    let v = (Float(y) + rng.uniform()) / Float(height)
                    sum += evaluateFunction(evaluatedFunctionName, (x: u, y: v))
                }
                let value = sum / Float(nSamples)
                var r = value
                var g = value
                var b = value
                var a: Float32 = 1.0
                withUnsafeBytes(of: &r) { pixelData.append(contentsOf: $0) }
                withUnsafeBytes(of: &g) { pixelData.append(contentsOf: $0) }
                withUnsafeBytes(of: &b) { pixelData.append(contentsOf: $0) }
                withUnsafeBytes(of: &a) { pixelData.append(contentsOf: $0) }
            }
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.floatComponents.rawValue |
                         CGImageAlphaInfo.premultipliedLast.rawValue |
                         CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: pixelData as CFData),
              let image = CGImage(width: width,
                                  height: height,
                                  bitsPerComponent: 32,
                                  bitsPerPixel: 128,
                                  bytesPerRow: width * 16,
                                  space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                  provider: provider,
                                  decode: nil,
                                  shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            return
        }

        let url = URL(fileURLWithPath: settings.imageFilename)
        let ext = url.pathExtension.lowercased()
        let type: CFString = ext == "exr" ? "com.ilm.openexr-image" as CFString :
                             ext == "hdr" ? "com.radiance" as CFString :
                             "public.png" as CFString
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

private struct FunctionImageRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = FunctionImageRNG.mix(seed)
    }

    mutating func uniform() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let bits = UInt32(truncatingIfNeeded: state >> 32)
        return min(Float(bits) / 4_294_967_296.0, 0.99999994)
    }

    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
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

                for sampleIndex in 0..<spp {
                    sampler.startPixelSample(p: (x + rasterOffset.x, y + rasterOffset.y),
                                             sampleIndex: sampleIndex,
                                             dimension: 0)
                    let cameraSample = makeCPUCameraSample(pixelX: x,
                                                           pixelY: y,
                                                           rasterOffset: rasterOffset,
                                                           sampler: sampler,
                                                           renderOptions: scene.renderOptions)
                    let generated = camera.generateRay(sample: cameraSample)
                    if generated.weight == 0 { continue }

                    let L = li(scene: scene, ray: generated.ray) * generated.weight
                    addCPUCameraSample(to: film,
                                       pixelX: x,
                                       pixelY: y,
                                       rasterOffset: rasterOffset,
                                       cameraSample: cameraSample,
                                       radiance: L,
                                       renderOptions: scene.renderOptions)
                }
            }
            progress?(Double((y + 1) * width) / Double(totalPixels))
        }
        progress?(1.0)
    }

    private func li(scene: PBRTScene, ray startRay: Ray) -> Spectrumf {
        var ray = startRay
        var hit: (tHit: Float, si: SurfaceInteraction)?
        for _ in 0..<64 {
            guard let candidate = scene.intersect(ray: ray) else {
                return Spectrumf(constant: 0)
            }
            if candidate.si.bsdf != nil {
                hit = candidate
                break
            }
            ray = candidate.si.base.spawnRay(d: ray.d)
        }
        guard let hit else { return Spectrumf(constant: 0) }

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

        var shadowRay = hit.si.base.spawnRay(d: wi)
        shadowRay.tMax = maxDistance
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
        var interaction: Interaction
        var beta: Spectrumf
        var wo: Vector3f
        var depth: Int
        var pdfFwd: Float
        var pdfRev: Float
        var delta: Bool
        var mediumName: String
        var sigmaS: Spectrumf
        var phaseG: Float
        var isMedium: Bool

        var isConnectible: Bool {
            !delta && (isMedium || si.bsdf != nil)
        }

        init(si: SurfaceInteraction,
             beta: Spectrumf,
             wo: Vector3f,
             depth: Int,
             pdfFwd: Float,
             pdfRev: Float,
             delta: Bool,
             mediumName: String) {
            self.si = si
            self.interaction = si.base
            self.beta = beta
            self.wo = wo
            self.depth = depth
            self.pdfFwd = pdfFwd
            self.pdfRev = pdfRev
            self.delta = delta
            self.mediumName = mediumName
            self.sigmaS = Spectrumf(constant: 0)
            self.phaseG = 0
            self.isMedium = false
        }

        init(mediumInteraction: Interaction,
             beta: Spectrumf,
             wo: Vector3f,
             depth: Int,
             pdfFwd: Float,
             pdfRev: Float,
             mediumName: String,
             sigmaS: Spectrumf,
             phaseG: Float) {
            self.si = SurfaceInteraction(p: mediumInteraction.p,
                                         n: Normal3f(0, 0, 0),
                                         wo: wo,
                                         uv: (0, 0),
                                         dpdu: Vector3f(0, 0, 0),
                                         dpdv: Vector3f(0, 0, 0),
                                         dndu: Normal3f(0, 0, 0),
                                         dndv: Normal3f(0, 0, 0),
                                         time: mediumInteraction.time)
            self.interaction = mediumInteraction
            self.beta = beta
            self.wo = wo
            self.depth = depth
            self.pdfFwd = pdfFwd
            self.pdfRev = pdfRev
            self.delta = false
            self.mediumName = mediumName
            self.sigmaS = sigmaS
            self.phaseG = phaseG
            self.isMedium = true
        }
    }

    private struct MediumSample {
        var interaction: Interaction
        var beta: Spectrumf
        var sigmaS: Spectrumf
        var sigmaT: Spectrumf
        var phaseG: Float
        var distancePDF: Float
        var transmittance: Spectrumf
        var distance: Float
    }

    private struct LightEmissionSample {
        var ray: Ray
        var beta: Spectrumf
        var pdfPos: Float
        var pdfDir: Float
        var isDelta: Bool
        var mediumName: String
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

                for sampleIndex in 0..<spp {
                    sampler.startPixelSample(p: (x + rasterOffset.x, y + rasterOffset.y),
                                             sampleIndex: sampleIndex,
                                             dimension: 0)
                    let cameraSample = makeCPUCameraSample(pixelX: x,
                                                           pixelY: y,
                                                           rasterOffset: rasterOffset,
                                                           sampler: sampler,
                                                           renderOptions: scene.renderOptions)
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

                    addCPUCameraSample(to: film,
                                       pixelX: x,
                                       pixelY: y,
                                       rasterOffset: rasterOffset,
                                       cameraSample: cameraSample,
                                       radiance: L,
                                       renderOptions: scene.renderOptions)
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
        var currentMediumName = camera.mediumName

        for depth in 0..<maxDepth {
            let hit = scene.intersect(ray: ray)
            let segmentDistance = hit?.tHit ?? finiteEnvironmentDistance(scene: scene, ray: ray)
            if let mediumSample = sampleMediumEvent(scene: scene,
                                                    ray: ray,
                                                    maxDistance: segmentDistance,
                                                    beta: beta,
                                                    mediumName: currentMediumName) {
                radiance = radiance + mediumEmissionContribution(properties: (mediumSample.sigmaS,
                                                                               mediumSample.sigmaT,
                                                                               mediumProperties(scene: scene,
                                                                                                mediumName: currentMediumName,
                                                                                                point: mediumSample.interaction.p).le,
                                                                               mediumSample.phaseG),
                                                                 beta: beta * mediumSample.transmittance,
                                                                 distance: mediumSample.distance)
                beta = mediumSample.beta
                if beta.isBlack() { break }

                let vertexPdfFwd: Float
                if let prev = previousInteraction {
                    vertexPdfFwd = convertDensity(pdfFwd, from: prev, to: mediumSample.interaction)
                } else {
                    vertexPdfFwd = pdfFwd
                }
                vertices.append(Vertex(mediumInteraction: mediumSample.interaction,
                                       beta: beta,
                                       wo: -ray.d,
                                       depth: depth,
                                       pdfFwd: max(vertexPdfFwd, mediumSample.distancePDF),
                                       pdfRev: 0,
                                       mediumName: currentMediumName,
                                       sigmaS: mediumSample.sigmaS,
                                       phaseG: mediumSample.phaseG))

                let wi = sampleHenyeyGreenstein(wo: -ray.d, g: mediumSample.phaseG, u: sampler.get2D())
                if wi.pdf <= 0 { break }
                beta = beta * (wi.phase / wi.pdf)
                vertices[vertices.count - 1].pdfRev = mediumSample.distancePDF * wi.pdf
                pdfFwd = wi.pdf
                previousInteraction = mediumSample.interaction
                ray = mediumSample.interaction.spawnRay(d: wi.wi)
                continue
            }

            guard let hit else {
                let distance = finiteEnvironmentDistance(scene: scene, ray: ray)
                radiance = radiance + sampleMediumSegmentEmission(scene: scene,
                                                                  ray: ray,
                                                                  distance: distance,
                                                                  beta: beta,
                                                                  mediumName: currentMediumName)
                beta = beta * mediumTransmittance(scene: scene,
                                                  mediumName: currentMediumName,
                                                  ray: ray,
                                                  distance: distance)
                for light in scene.lights {
                    if let env = light as? EnvironmentLight {
                        radiance = radiance + beta * compensateCPUEncodedLight(env.le(ray: ray))
                    }
                }
                break
            }

            radiance = radiance + sampleMediumSegmentEmission(scene: scene,
                                                              ray: ray,
                                                              distance: hit.tHit,
                                                              beta: beta,
                                                              mediumName: currentMediumName)
            beta = beta * mediumTransmittance(scene: scene,
                                              mediumName: currentMediumName,
                                              ray: ray,
                                              distance: hit.tHit)
            if beta.isBlack() { break }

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
                                   delta: false,
                                   mediumName: currentMediumName))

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
            currentMediumName = mediumAfterSurface(si: hit.si,
                                                   rayDirection: ray.d,
                                                   currentMediumName: currentMediumName)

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
        var currentMediumName = emission.mediumName

        for depth in 0..<maxDepth {
            let hit = scene.intersect(ray: ray)
            let segmentDistance = hit?.tHit ?? finiteEnvironmentDistance(scene: scene, ray: ray)
            if let mediumSample = sampleMediumEvent(scene: scene,
                                                    ray: ray,
                                                    maxDistance: segmentDistance,
                                                    beta: beta,
                                                    mediumName: currentMediumName) {
                beta = mediumSample.beta
                if beta.isBlack() { break }

                let vertexPdfFwd = convertDensity(pdfFwd, from: previousInteraction, to: mediumSample.interaction)
                vertices.append(Vertex(mediumInteraction: mediumSample.interaction,
                                       beta: beta,
                                       wo: -ray.d,
                                       depth: depth,
                                       pdfFwd: max(vertexPdfFwd, mediumSample.distancePDF),
                                       pdfRev: 0,
                                       mediumName: currentMediumName,
                                       sigmaS: mediumSample.sigmaS,
                                       phaseG: mediumSample.phaseG))

                let wi = sampleHenyeyGreenstein(wo: -ray.d, g: mediumSample.phaseG, u: sampler.get2D())
                if wi.pdf <= 0 { break }
                beta = beta * (wi.phase / wi.pdf)
                vertices[vertices.count - 1].pdfRev = mediumSample.distancePDF * wi.pdf
                pdfFwd = wi.pdf
                previousInteraction = mediumSample.interaction
                ray = mediumSample.interaction.spawnRay(d: wi.wi)
                continue
            }

            guard let hit,
                  let bsdf = hit.si.bsdf else {
                break
            }

            beta = beta * mediumTransmittance(scene: scene,
                                              mediumName: currentMediumName,
                                              ray: ray,
                                              distance: hit.tHit)
            if beta.isBlack() { break }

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
                                   delta: false,
                                   mediumName: currentMediumName))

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
            currentMediumName = mediumAfterSurface(si: hit.si,
                                                   rayDirection: ray.d,
                                                   currentMediumName: currentMediumName)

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
                                       isDelta: false,
                                       mediumName: "")
        }

        if let point = light as? PointLight {
            let direction = uniformSampleSphere(sampler.get2D())
            let ray = Ray(o: point.pLight, d: direction)
            let pdfDir = 1.0 / (4.0 * Float.pi)
            return LightEmissionSample(ray: ray,
                                       beta: compensateCPUEncodedLight(point.i) / (lightPickPDF * pdfDir),
                                       pdfPos: lightPickPDF,
                                       pdfDir: pdfDir,
                                       isDelta: true,
                                       mediumName: "")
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
                                       isDelta: true,
                                       mediumName: "")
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
                                       isDelta: false,
                                       mediumName: camera.mediumName)
        }

        return nil
    }

    private func connectSubpaths(scene: PBRTScene,
                                 cameraPath: [Vertex],
                                 lightPath: [Vertex]) -> Spectrumf {
        var L = Spectrumf(constant: 0)
        guard !cameraPath.isEmpty, !lightPath.isEmpty else { return L }

        for t in 1..<(cameraPath.count + 1) {
            let depthLimit = maxDepth + 2 - t
            if depthLimit < 0 { continue }
            let maxLightVertices = min(lightPath.count, depthLimit)
            if maxLightVertices < 0 { continue }
            for s in 0..<(maxLightVertices + 1) {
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

    private func finiteEnvironmentDistance(scene: PBRTScene, ray: Ray) -> Float {
        let bounds = scene.worldBound()
        let diagonal = bounds.pMax - bounds.pMin
        let fallback = max(1.0, diagonal.length * 2.0)
        if ray.tMax.isFinite {
            return max(0.0, min(ray.tMax, fallback))
        }
        return fallback
    }

    private func sampleMediumEvent(scene: PBRTScene,
                                   ray: Ray,
                                   maxDistance: Float,
                                   beta: Spectrumf,
                                   mediumName: String) -> MediumSample? {
        guard maxDistance > 1e-4,
              !mediumName.isEmpty,
              let medium = scene.namedMedia[mediumName] else {
            return nil
        }

        let majorant = max(1e-6, mediumMajorant(medium))
        if majorant <= 1e-6 { return nil }

        let u = max(1e-6, min(0.999999, sampler.get1D()))
        let t = -log(1.0 - u) / majorant
        guard t < maxDistance else { return nil }

        let p = ray.at(t)
        let properties = mediumProperties(medium: medium, point: p)
        if properties.sigmaS.isBlack() { return nil }

        let tr = expSpectrum(properties.sigmaT * (-t))
        let pdfDistance = max(1e-8, majorant * exp(-majorant * t))
        let interaction = Interaction(p: p,
                                      n: Normal3f(0, 0, 0),
                                      wo: -ray.d,
                                      time: ray.time)
        return MediumSample(interaction: interaction,
                            beta: beta * tr * properties.sigmaS / pdfDistance,
                            sigmaS: properties.sigmaS,
                            sigmaT: properties.sigmaT,
                            phaseG: properties.g,
                            distancePDF: pdfDistance,
                            transmittance: tr,
                            distance: t)
    }

    private func sampleMediumSegmentEmission(scene: PBRTScene,
                                             ray: Ray,
                                             distance: Float,
                                             beta: Spectrumf,
                                             mediumName: String) -> Spectrumf {
        guard distance > 1e-4,
              !mediumName.isEmpty,
              let medium = scene.namedMedia[mediumName] else {
            return Spectrumf(constant: 0)
        }

        let u = max(1e-4, min(0.9999, sampler.get1D()))
        let t = distance * u
        let p = ray.at(t)
        let properties = mediumProperties(medium: medium, point: p)
        if properties.sigmaT.isBlack() {
            return mediumEmissionContribution(properties: properties,
                                              beta: beta,
                                              distance: distance)
        }

        let tr = expSpectrum(properties.sigmaT * (-t))
        return mediumEmissionContribution(properties: properties,
                                          beta: beta * tr,
                                          distance: distance)
    }

    private func mediumProperties(scene: PBRTScene,
                                  mediumName: String,
                                  point: Point3f) -> (sigmaS: Spectrumf, sigmaT: Spectrumf, le: Spectrumf, g: Float) {
        guard !mediumName.isEmpty,
              let medium = scene.namedMedia[mediumName] else {
            return (Spectrumf(constant: 0), Spectrumf(constant: 0), Spectrumf(constant: 0), 0)
        }
        return mediumProperties(medium: medium, point: point)
    }

    private func sampleMediumDirectLight(scene: PBRTScene,
                                         p: Point3f,
                                         wo: Vector3f,
                                         g: Float) -> Spectrumf {
        guard !scene.lights.isEmpty else { return Spectrumf(constant: 0) }
        let lightCount = scene.lights.count
        let lightIndex = min(Int(sampler.get1D() * Float(lightCount)), lightCount - 1)
        let lightPickPDF = 1.0 / Float(lightCount)
        let light = scene.lights[lightIndex]
        let interaction = Interaction(p: p, n: Normal3f(0, 0, 0), wo: wo, time: 0)
        let sample = light.sampleLi(si: interaction, u: sampler.get2D())
        if sample.pdf <= 0 || sample.lightIntensity.isBlack() { return Spectrumf(constant: 0) }
        if !sample.visibility.unoccluded(scene: scene) { return Spectrumf(constant: 0) }
        let phase = henyeyGreenstein(cosTheta: wo.normalized().dot(sample.wi.normalized()), g: g)
        return compensateCPUEncodedLight(sample.lightIntensity) * (phase / (lightPickPDF * sample.pdf))
    }

    private func mediumEmissionContribution(properties: (sigmaS: Spectrumf, sigmaT: Spectrumf, le: Spectrumf, g: Float),
                                            beta: Spectrumf,
                                            distance: Float) -> Spectrumf {
        guard !properties.le.isBlack(), distance > 0 else { return Spectrumf(constant: 0) }
        return beta * properties.le * distance
    }

    private func mediumTransmittance(scene: PBRTScene,
                                     mediumName: String,
                                     ray: Ray,
                                     distance: Float) -> Spectrumf {
        guard distance > 0,
              !mediumName.isEmpty,
              let medium = scene.namedMedia[mediumName] else {
            return Spectrumf(constant: 1)
        }
        let p = ray.at(distance * 0.5)
        let sigmaT = mediumProperties(medium: medium, point: p).sigmaT
        if sigmaT.isBlack() { return Spectrumf(constant: 1) }
        return expSpectrum(sigmaT * (-distance))
    }

    private func mediumProperties(medium: Medium,
                                  point: Point3f) -> (sigmaS: Spectrumf, sigmaT: Spectrumf, le: Spectrumf, g: Float) {
        if let h = medium as? HomogeneousMedium {
            return (h.sigma_s, h.sigma_t, h.le * h.leScale, h.g)
        }
        if let g = medium as? GridMedium {
            let density = sampleGridDensity(g, point: point) * g.scale
            let sigmaS = g.sigma_s * density
            let sigmaT = (g.sigma_a + g.sigma_s) * density
            let leScale = sampleGridLeScale(g, point: point)
            return (sigmaS, sigmaT, g.le * (g.leScale * leScale), g.g)
        }
        if let g = medium as? RGBGridMedium {
            let (sigmaA, sigmaS, le) = sampleRGBGrid(g, point: point)
            return (sigmaS * g.scale, (sigmaA + sigmaS) * g.scale, le * g.leScale, g.g)
        }
        return (Spectrumf(constant: 0), Spectrumf(constant: 0), Spectrumf(constant: 0), 0)
    }

    private func mediumMajorant(_ medium: Medium) -> Float {
        if let h = medium as? HomogeneousMedium {
            return betaMax(h.sigma_t)
        }
        if let g = medium as? GridMedium {
            return max(g.maxDensity * betaMax(g.sigma_a + g.sigma_s), betaMax(g.sigma_a + g.sigma_s))
        }
        if let g = medium as? RGBGridMedium {
            return g.maxSigmaT
        }
        return 0
    }

    private func sampleGridDensity(_ medium: GridMedium, point: Point3f) -> Float {
        let uvw = mediumUVW(medium.worldToMedium, point)
        guard insideUnitCube(uvw), !medium.densityGrid.isEmpty else { return 0 }
        let ix = min(max(Int(uvw.x * Float(medium.nx)), 0), medium.nx - 1)
        let iy = min(max(Int(uvw.y * Float(medium.ny)), 0), medium.ny - 1)
        let iz = min(max(Int(uvw.z * Float(medium.nz)), 0), medium.nz - 1)
        return max(0, medium.densityGrid[ix + medium.nx * (iy + medium.ny * iz)])
    }

    private func sampleGridLeScale(_ medium: GridMedium, point: Point3f) -> Float {
        guard !medium.leScaleGrid.isEmpty else { return 1 }
        let uvw = mediumUVW(medium.worldToMedium, point)
        guard insideUnitCube(uvw) else { return 0 }
        if medium.leScaleGrid.count == 1 {
            // Single-voxel Lescale grid: trilinear lookup with zero outside.
            let fx = max(0, 1 - abs(uvw.x - 0.5))
            let fy = max(0, 1 - abs(uvw.y - 0.5))
            let fz = max(0, 1 - abs(uvw.z - 0.5))
            return max(0, medium.leScaleGrid[0]) * fx * fy * fz
        }
        let ix = min(max(Int(uvw.x * Float(medium.nx)), 0), medium.nx - 1)
        let iy = min(max(Int(uvw.y * Float(medium.ny)), 0), medium.ny - 1)
        let iz = min(max(Int(uvw.z * Float(medium.nz)), 0), medium.nz - 1)
        return max(0, medium.leScaleGrid[ix + medium.nx * (iy + medium.ny * iz)])
    }

    private func sampleRGBGrid(_ medium: RGBGridMedium,
                               point: Point3f) -> (sigmaA: Spectrumf, sigmaS: Spectrumf, le: Spectrumf) {
        let uvw = mediumUVW(medium.worldToMedium, point)
        guard insideUnitCube(uvw),
              !medium.sigmaAGrid.isEmpty,
              !medium.sigmaSGrid.isEmpty else {
            return (Spectrumf(constant: 0), Spectrumf(constant: 0), Spectrumf(constant: 0))
        }
        let ix = min(max(Int(uvw.x * Float(medium.nx)), 0), medium.nx - 1)
        let iy = min(max(Int(uvw.y * Float(medium.ny)), 0), medium.ny - 1)
        let iz = min(max(Int(uvw.z * Float(medium.nz)), 0), medium.nz - 1)
        let i = ix + medium.nx * (iy + medium.ny * iz)
        let le = i < medium.leGrid.count ? medium.leGrid[i] : Spectrumf(constant: 0)
        return (medium.sigmaAGrid[i], medium.sigmaSGrid[i], le)
    }

    private func mediumUVW(_ worldToMedium: simd_float4x4, _ point: Point3f) -> simd_float3 {
        let p = worldToMedium * simd_float4(point.x, point.y, point.z, 1)
        return simd_float3(p.x, p.y, p.z)
    }

    private func insideUnitCube(_ p: simd_float3) -> Bool {
        p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1 && p.z >= 0 && p.z <= 1
    }

    private func expSpectrum(_ s: Spectrumf) -> Spectrumf {
        Spectrumf(values: [exp(s.values[0]), exp(s.values[1]), exp(s.values[2]), exp(s.values[3])])
    }

    private func henyeyGreenstein(cosTheta: Float, g: Float) -> Float {
        let gg = max(-0.99, min(0.99, g))
        let denom = max(1e-6, 1 + gg * gg + 2 * gg * cosTheta)
        return (1 - gg * gg) / (4 * Float.pi * denom * sqrt(denom))
    }

    private func sampleHenyeyGreenstein(wo: Vector3f,
                                        g: Float,
                                        u: (x: Float, y: Float)) -> (wi: Vector3f, phase: Float, pdf: Float) {
        let gg = max(-0.99, min(0.99, g))
        let cosTheta: Float
        if abs(gg) < 1e-3 {
            cosTheta = 1.0 - 2.0 * u.x
        } else {
            let sqrTerm = (1.0 - gg * gg) / max(1e-6, 1.0 + gg - 2.0 * gg * u.x)
            cosTheta = -(1.0 + gg * gg - sqrTerm * sqrTerm) / (2.0 * gg)
        }
        let sinTheta = sqrt(max(0, 1 - cosTheta * cosTheta))
        let phi = 2.0 * Float.pi * u.y
        let local = Vector3f(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta)
        let w = wo.normalized()
        let (vx, vy) = coordinateSystem(w)
        let wi = (vx * local.x + vy * local.y + w * local.z).normalized()
        let phase = henyeyGreenstein(cosTheta: wo.normalized().dot(wi), g: gg)
        return (wi, phase, phase)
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
        guard vertex.isConnectible else {
            return Spectrumf(constant: 0)
        }

        let lightCount = scene.lights.count
        let lightIndex = min(Int(sampler.get1D() * Float(lightCount)), lightCount - 1)
        let lightPickPDF = 1.0 / Float(lightCount)
        let light = scene.lights[lightIndex]
        let sample = light.sampleLi(si: vertex.si.base, u: sampler.get2D())
        if sample.pdf <= 0 || sample.lightIntensity.isBlack() { return Spectrumf(constant: 0) }
        if !sample.visibility.unoccluded(scene: scene) { return Spectrumf(constant: 0) }
        let distanceToLight = (sample.visibility.p1.p - vertex.interaction.p).length
        let mediumName = vertex.isMedium ? vertex.mediumName : mediumForSurfaceSegment(vertex: vertex, direction: sample.wi)
        let tr = mediumTransmittance(scene: scene,
                                     mediumName: mediumName,
                                     ray: Ray(o: vertex.interaction.p, d: sample.wi, tMax: distanceToLight),
                                     distance: distanceToLight)

        let f: Spectrumf
        let geometryFactor: Float
        let scatteringPdf: Float
        if vertex.isMedium {
            let phase = henyeyGreenstein(cosTheta: vertex.wo.normalized().dot(sample.wi.normalized()),
                                         g: vertex.phaseG)
            f = Spectrumf(constant: phase)
            geometryFactor = 1.0
            scatteringPdf = phase
        } else {
            guard let bsdf = vertex.si.bsdf else { return Spectrumf(constant: 0) }
            f = bsdf.f(woW: vertex.wo, wiW: sample.wi)
            if f.isBlack() { return Spectrumf(constant: 0) }
            let cosTerm = abs(vertex.si.base.n.toVector().dot(sample.wi))
            if cosTerm <= 0 { return Spectrumf(constant: 0) }
            geometryFactor = cosTerm
            scatteringPdf = bsdf.pdf(woW: vertex.wo, wiW: sample.wi)
        }

        let lightPdf = sample.pdf * lightPickPDF
        var weight: Float = 1.0
        if !light.flags.contains(.deltaPosition) && !light.flags.contains(.deltaDirection) {
            weight = powerHeuristic(1, lightPdf, 1, scatteringPdf)
        }

        return vertex.beta * f * compensateCPUEncodedLight(sample.lightIntensity) * tr * (geometryFactor * weight / lightPdf)
    }

    private func connectVertices(scene: PBRTScene,
                                 lightVertex: Vertex,
                                 cameraVertex: Vertex) -> Spectrumf {
        guard lightVertex.isConnectible,
              cameraVertex.isConnectible else {
            return Spectrumf(constant: 0)
        }

        let d = lightVertex.interaction.p - cameraVertex.interaction.p
        let dist2 = d.lengthSquared
        if dist2 <= 1e-8 { return Spectrumf(constant: 0) }
        let wiCamera = d / sqrt(dist2)
        let wiLight = -wiCamera

        let cameraEval = scatteringEval(vertex: cameraVertex, wi: wiCamera)
        let lightEval = scatteringEval(vertex: lightVertex, wi: wiLight)
        if cameraEval.geometry <= 0 || lightEval.geometry <= 0 { return Spectrumf(constant: 0) }
        let cameraF = cameraEval.f
        let lightF = lightEval.f
        if cameraF.isBlack() || lightF.isBlack() { return Spectrumf(constant: 0) }

        let vis = VisibilityTester(p0: cameraVertex.interaction, p1: lightVertex.interaction)
        if !vis.unoccluded(scene: scene) { return Spectrumf(constant: 0) }

        let tr = connectionTransmittance(scene: scene,
                                         from: cameraVertex,
                                         to: lightVertex,
                                         direction: wiCamera,
                                         distance: sqrt(dist2))
        let g = cameraEval.geometry * lightEval.geometry / dist2
        return cameraVertex.beta * cameraF * lightVertex.beta * lightF * tr * g
    }

    private func scatteringEval(vertex: Vertex,
                                wi: Vector3f) -> (f: Spectrumf, geometry: Float, pdf: Float) {
        if vertex.isMedium {
            let phase = henyeyGreenstein(cosTheta: vertex.wo.normalized().dot(wi.normalized()),
                                         g: vertex.phaseG)
            return (Spectrumf(constant: phase), 1.0, phase)
        }

        guard let bsdf = vertex.si.bsdf else {
            return (Spectrumf(constant: 0), 0, 0)
        }
        let cosTerm = abs(vertex.si.base.n.toVector().dot(wi))
        if cosTerm <= 0 { return (Spectrumf(constant: 0), 0, 0) }
        return (bsdf.f(woW: vertex.wo, wiW: wi),
                cosTerm,
                bsdf.pdf(woW: vertex.wo, wiW: wi))
    }

    private func connectionTransmittance(scene: PBRTScene,
                                         from: Vertex,
                                         to: Vertex,
                                         direction: Vector3f,
                                         distance: Float) -> Spectrumf {
        let mediumName: String
        if from.isMedium {
            mediumName = from.mediumName
        } else if to.isMedium {
            mediumName = to.mediumName
        } else {
            mediumName = mediumForSurfaceSegment(vertex: from, direction: direction)
        }
        let ray = Ray(o: from.interaction.p, d: direction, tMax: distance)
        return mediumTransmittance(scene: scene,
                                   mediumName: mediumName,
                                   ray: ray,
                                   distance: distance)
    }

    private func mediumForSurfaceSegment(vertex: Vertex, direction: Vector3f) -> String {
        guard !vertex.isMedium else { return vertex.mediumName }
        let n = vertex.si.base.n.toVector()
        let entering = direction.dot(n) < 0
        let candidate = entering ? vertex.si.insideMedium : vertex.si.outsideMedium
        return candidate.isEmpty ? vertex.mediumName : candidate
    }

    private func mediumAfterSurface(si: SurfaceInteraction,
                                    rayDirection: Vector3f,
                                    currentMediumName: String) -> String {
        let entering = rayDirection.dot(si.base.n.toVector()) < 0
        let next = entering ? si.insideMedium : si.outsideMedium
        return next.isEmpty ? "" : next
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
