import Foundation

private struct Point2f {
    var x: Float
    var y: Float

    init(_ x: Float, _ y: Float) {
        self.x = x
        self.y = y
    }
}

private struct Bounds2f {
    var pMin: Point2f
    var pMax: Point2f

    init() {
        pMin = Point2f(.infinity, .infinity)
        pMax = Point2f(-.infinity, -.infinity)
    }

    init(_ pMin: Point2f, _ pMax: Point2f) {
        self.pMin = pMin
        self.pMax = pMax
    }

    var isDegenerate: Bool {
        pMin.x >= pMax.x || pMin.y >= pMax.y
    }

    var area: Float {
        max(0, pMax.x - pMin.x) * max(0, pMax.y - pMin.y)
    }

    func lerp(_ u: Point2f) -> Point2f {
        Point2f(Lerp(u.x, pMin.x, pMax.x), Lerp(u.y, pMin.y, pMax.y))
    }

    func expanded(by delta: Float) -> Bounds2f {
        Bounds2f(Point2f(pMin.x - delta, pMin.y - delta),
                 Point2f(pMax.x + delta, pMax.y + delta))
    }

    func union(_ p: Point2f) -> Bounds2f {
        Bounds2f(Point2f(min(pMin.x, p.x), min(pMin.y, p.y)),
                 Point2f(max(pMax.x, p.x), max(pMax.y, p.y)))
    }

    func inside(_ p: Point2f) -> Bool {
        p.x >= pMin.x && p.x <= pMax.x && p.y >= pMin.y && p.y <= pMax.y
    }
}

public struct RealisticCamera: Camera {
    /// The shape of the diaphragm (pbrt-v4's "aperture" parameter): how much light
    /// passes at each point of the square around the aperture stop. Rows run from the
    /// bottom of the stop upwards, and the values average pi / 4 so that the image is as
    /// bright as with a round stop.
    public struct ApertureImage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let values: [Float]

        /// From an image as stored (first row at the top), flipped and normalised the way
        /// pbrt-v4's RealisticCamera::Create does. Nil when the image is empty or black.
        public init?(width: Int, height: Int, topDownValues: [Float]) {
            guard width > 0, height > 0, topDownValues.count == width * height else { return nil }
            let sum = topDownValues.reduce(0, +)
            let average = sum / Float(width * height)
            guard average.isFinite, average > 0 else { return nil }
            let scale = (Float.pi / 4) / average
            var flipped = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    flipped[(height - 1 - y) * width + x] = topDownValues[y * width + x] * scale
                }
            }
            self.width = width
            self.height = height
            self.values = flipped
        }

        /// Bilinear lookup at `uv` in [0, 1]^2, black outside the image (pbrt-v4
        /// Image::BilerpChannel with WrapMode::Black).
        public func bilerp(u: Float, v: Float) -> Float {
            let x = u * Float(width) - 0.5
            let y = v * Float(height) - 0.5
            guard x.isFinite, y.isFinite else { return 0 }
            let xf = x.rounded(.down), yf = y.rounded(.down)
            guard xf >= -1, yf >= -1, xf <= Float(width), yf <= Float(height) else { return 0 }
            let xi = Int(xf), yi = Int(yf)
            let dx = x - xf, dy = y - yf
            func at(_ px: Int, _ py: Int) -> Float {
                (px >= 0 && py >= 0 && px < width && py < height) ? values[py * width + px] : 0
            }
            return (1 - dx) * (1 - dy) * at(xi, yi) + dx * (1 - dy) * at(xi + 1, yi)
                + (1 - dx) * dy * at(xi, yi + 1) + dx * dy * at(xi + 1, yi + 1)
        }

        /// pbrt-v4's built-in diaphragm shapes "gaussian", "square", "pentagon" and
        /// "star"; nil for any other name.
        public static func builtin(named name: String) -> ApertureImage? {
            let res = 256
            var image = [Float](repeating: 0, count: res * res)
            func coordinate(_ i: Int) -> Float { -1 + 2 * (Float(i) + 0.5) / Float(res) }
            func rasterize(_ vertices: [(x: Float, y: Float)]) {
                for y in 0..<res {
                    for x in 0..<res {
                        let px = coordinate(x), py = coordinate(y)
                        var winding = 0
                        for i in 0..<vertices.count {
                            let a = vertices[i], b = vertices[(i + 1) % vertices.count]
                            let e = (px - a.x) * (b.y - a.y) - (py - a.y) * (b.x - a.x)
                            if a.y <= py {
                                if b.y > py && e > 0 { winding += 1 }
                            } else if b.y <= py && e < 0 {
                                winding -= 1
                            }
                        }
                        image[y * res + x] = winding == 0 ? 0 : 1
                    }
                }
            }
            switch name {
            case "gaussian":
                for y in 0..<res {
                    for x in 0..<res {
                        let r2 = coordinate(x) * coordinate(x) + coordinate(y) * coordinate(y)
                        image[y * res + x] = max(0, exp(-r2) - exp(-1))
                    }
                }
            case "square":
                for y in (res / 4)..<(3 * res / 4) {
                    for x in (res / 4)..<(3 * res / 4) {
                        image[y * res + x] = 4
                    }
                }
            case "pentagon":
                let c1 = (Float(5).squareRoot() - 1) / 4
                let c2 = (Float(5).squareRoot() + 1) / 4
                let s1 = (10 + 2 * Float(5).squareRoot()).squareRoot() / 4
                let s2 = (10 - 2 * Float(5).squareRoot()).squareRoot() / 4
                let vertices: [(x: Float, y: Float)] = [(0, 1), (s1, c1), (s2, -c2), (-s2, -c2), (-s1, c1)]
                rasterize(vertices.map { (x: $0.x * 0.8, y: $0.y * 0.8) })
            case "star":
                let inner = cos(72 * Float.pi / 180) / cos(36 * Float.pi / 180)
                var vertices: [(x: Float, y: Float)] = []
                for i in 0..<10 {
                    let r: Float = (i & 1) != 0 ? 1 : inner
                    let angle = Float.pi * Float(i) / 5
                    vertices.append((x: r * cos(angle), y: r * sin(angle)))
                }
                rasterize(vertices.reversed())
            default:
                return nil
            }
            return ApertureImage(width: res, height: res, topDownValues: image)
        }

        /// The average of an image file's colour channels, decoded from sRGB.
        public static func fromImage(at url: URL) -> ApertureImage? {
            func linear(_ v: Float) -> Float {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            if let raw = decodeImageRawSamples(url: url) {
                let colours = raw.channels >= 3 ? 3 : 1
                var mono = [Float](repeating: 0, count: raw.width * raw.height)
                for i in 0..<(raw.width * raw.height) {
                    var sum: Float = 0
                    for c in 0..<colours { sum += linear(raw.samples[i * raw.channels + c]) }
                    mono[i] = sum / Float(colours)
                }
                return ApertureImage(width: raw.width, height: raw.height, topDownValues: mono)
            }
            guard let rgba = decodeImageRGBA(url: url) else { return nil }
            var mono = [Float](repeating: 0, count: rgba.width * rgba.height)
            for y in 0..<rgba.height {
                for x in 0..<rgba.width {
                    let o = y * rgba.bytesPerRow + x * 4
                    let sum = linear(Float(rgba.data[o]) / 255) + linear(Float(rgba.data[o + 1]) / 255)
                        + linear(Float(rgba.data[o + 2]) / 255)
                    mono[y * rgba.width + x] = sum / 3
                }
            }
            return ApertureImage(width: rgba.width, height: rgba.height, topDownValues: mono)
        }
    }

    private struct LensElementInterface {
        var curvatureRadius: Float
        var thickness: Float
        var eta: Float
        var apertureRadius: Float
    }

    public let cameraToWorld: Transform
    public let mediumName: String
    public let shutterOpen: Float
    public let shutterClose: Float
    public let fullResolution: (x: Int, y: Int)
    public let filmDiagonalMM: Float
    public let lensFileURL: URL
    public let focusDistance: Float
    public let apertureDiameterMM: Float
    public let approximateFOV: Float
    /// The diaphragm's shape; nil for a round one.
    public let aperture: ApertureImage?

    public var gpuApproximationWarning: String {
        "Camera \"realistic\": this integrator connects paths to the camera, which pbrt's realistic camera does not support either; it uses a perspective camera matched to \(lensFileURL.lastPathComponent) (same field of view and on-axis exposure, no vignetting or lens distortion)."
    }

    /// Lens description for the GPU ray generator (`realistic_camera_generate_ray`):
    /// an 8-float header, the interfaces from the scene side to the film side, the exit
    /// pupil bounds, then the aperture image: its width and height (0 0 for a round stop)
    /// and its values row by row.
    public func gpuLensData() -> [Float] {
        var data: [Float] = [
            Float(elementInterfaces.count),
            physicalExtent.pMin.x, physicalExtent.pMin.y, physicalExtent.pMax.x, physicalExtent.pMax.y,
            filmDiagonalMM / 1000.0,
            Float(exitPupilBounds.count),
            lensRearZ
        ]
        data.reserveCapacity(8 + 4 * (elementInterfaces.count + exitPupilBounds.count))
        for element in elementInterfaces {
            data.append(contentsOf: [element.curvatureRadius, element.thickness, element.eta, element.apertureRadius])
        }
        for bounds in exitPupilBounds {
            data.append(contentsOf: [bounds.pMin.x, bounds.pMin.y, bounds.pMax.x, bounds.pMax.y])
        }
        if let aperture {
            data.append(contentsOf: [Float(aperture.width), Float(aperture.height)])
            data.append(contentsOf: aperture.values)
        } else {
            data.append(contentsOf: [0, 0])
        }
        return data
    }

    /// Field of view (degrees, across the shorter film axis) and ray weight of the
    /// perspective camera that best stands in for this lens: where the lens sends rays
    /// from the edge of the film, and the average weight of rays from its centre.
    public func perspectiveMatch() -> (fov: Float, weight: Float) {
        let pixelSamples = 32
        var weightSum: Float = 0
        var tanSum: Float = 0
        var tanCount = 0
        let shortAxisIsY = fullResolution.y <= fullResolution.x
        let edge = Point2f(shortAxisIsY ? Float(fullResolution.x) / 2 : 0,
                           shortAxisIsY ? 0 : Float(fullResolution.y) / 2)
        let centre = Point2f(Float(fullResolution.x) / 2, Float(fullResolution.y) / 2)
        let toCamera = cameraToWorld.inverse()
        for i in 0..<(pixelSamples * pixelSamples) {
            let lens = (radicalInverse(base: 2, index: UInt64(i)), radicalInverse(base: 3, index: UInt64(i)))
            let pLens = Point3f(lens.0, lens.1, 0)
            let atCentre = generateRay(sample: CameraSample(pFilm: Point3f(centre.x, centre.y, 0), pLens: pLens, time: 0))
            weightSum += atCentre.weight
            let atEdge = generateRay(sample: CameraSample(pFilm: Point3f(edge.x, edge.y, 0), pLens: pLens, time: 0))
            if atEdge.weight > 0 {
                let d = toCamera.apply(atEdge.ray.d)
                let lateral = shortAxisIsY ? d.y : d.x
                if d.z > 1e-6 {
                    tanSum += abs(lateral) / d.z
                    tanCount += 1
                }
            }
        }
        let weight = weightSum / Float(pixelSamples * pixelSamples)
        let fov = tanCount > 0 ? 2 * atan(tanSum / Float(tanCount)) * 180 / Float.pi : approximateFOV
        return (fov.isFinite && fov > 0 && fov < 179 ? fov : approximateFOV,
                weight.isFinite && weight > 0 ? weight : 1)
    }

    private var physicalExtent: Bounds2f
    private var elementInterfaces: [LensElementInterface]
    private var exitPupilBounds: [Bounds2f]

    public init?(cameraToWorld: Transform,
                 shutterOpen: Float,
                 shutterClose: Float,
                 fullResolution: (x: Int, y: Int),
                 filmDiagonalMM: Float,
                 lensFileURL: URL,
                 focusDistance: Float,
                 apertureDiameterMM: Float,
                 approximateFOV: Float,
                 mediumName: String = "",
                 aperture: ApertureImage? = nil) {
        guard let lensParameters = Self.readLensParameters(from: lensFileURL),
              lensParameters.count >= 4,
              lensParameters.count % 4 == 0 else {
            return nil
        }

        self.cameraToWorld = cameraToWorld
        self.mediumName = mediumName
        self.shutterOpen = shutterOpen
        self.shutterClose = shutterClose
        self.fullResolution = fullResolution
        self.filmDiagonalMM = filmDiagonalMM
        self.lensFileURL = lensFileURL
        self.focusDistance = focusDistance
        self.apertureDiameterMM = apertureDiameterMM
        self.approximateFOV = approximateFOV
        self.aperture = aperture

        let aspect = Float(max(1, fullResolution.y)) / Float(max(1, fullResolution.x))
        let diagonal = max(1e-6, filmDiagonalMM / 1000.0)
        let x = sqrt((diagonal * diagonal) / (1.0 + aspect * aspect))
        let y = aspect * x
        self.physicalExtent = Bounds2f(Point2f(-x / 2.0, -y / 2.0), Point2f(x / 2.0, y / 2.0))

        var elements: [LensElementInterface] = []
        var requestedApertureDiameter = apertureDiameterMM / 1000.0
        for i in stride(from: 0, to: lensParameters.count, by: 4) {
            let curvatureRadius = lensParameters[i] / 1000.0
            let thickness = lensParameters[i + 1] / 1000.0
            let eta = lensParameters[i + 2]
            var apertureDiameter = lensParameters[i + 3] / 1000.0
            if curvatureRadius == 0.0 {
                requestedApertureDiameter = max(0.0, requestedApertureDiameter)
                apertureDiameter = min(requestedApertureDiameter, apertureDiameter)
            }
            elements.append(LensElementInterface(curvatureRadius: curvatureRadius,
                                                 thickness: thickness,
                                                 eta: eta,
                                                 apertureRadius: apertureDiameter / 2.0))
        }
        guard !elements.isEmpty else { return nil }
        self.elementInterfaces = elements
        self.exitPupilBounds = []

        let focusedThickness = focusThickLens(focusDistance)
        guard focusedThickness.isFinite, focusedThickness > 0 else { return nil }
        self.elementInterfaces[self.elementInterfaces.count - 1].thickness = focusedThickness

        // pbrt-v4 uses 1024 x 1024 samples per bound. Fewer are enough here because the
        // bound is widened by the sample spacing, but too few make it so loose that most
        // rays miss the pupil.
        self.exitPupilBounds = Self.computeExitPupilBounds(camera: self, samples: 16_384)
    }

    public func generateRay(sample: CameraSample) -> (ray: Ray, weight: Float) {
        let sx = sample.pFilm.x / Float(max(1, fullResolution.x))
        let sy = sample.pFilm.y / Float(max(1, fullResolution.y))
        let pFilm2 = physicalExtent.lerp(Point2f(sx, sy))
        let pFilm = Point3f(-pFilm2.x, pFilm2.y, 0)

        guard let eps = sampleExitPupil(pFilm: Point2f(pFilm.x, pFilm.y),
                                        uLens: Point2f(sample.pLens.x, sample.pLens.y)) else {
            return (Ray(o: Point3f(0, 0, 0), d: Vector3f(0, 0, 1)), 0.0)
        }

        let rFilm = Ray(o: pFilm, d: eps.pPupil - pFilm)
        guard let traced = traceLensesFromFilm(rFilm) else {
            return (Ray(o: Point3f(0, 0, 0), d: Vector3f(0, 0, 1)), 0.0)
        }

        var ray = traced.ray
        ray.time = sampleCameraTime(shutterOpen: shutterOpen, shutterClose: shutterClose, u: sample.time)
        ray.d = ray.d.normalized()
        ray = cameraToWorld.apply(ray: ray)

        let cosTheta = rFilm.d.normalized().z
        let lensRearZ = max(abs(lensRearZ), 1e-8)
        let weight = traced.weight * pow(max(0, cosTheta), 4.0) / max(eps.pdf * lensRearZ * lensRearZ, 1e-12)
        return (ray, weight.isFinite ? weight : 0.0)
    }

    public func perspectiveApproximation(screenWindow: Bounds3f) -> PerspectiveCamera {
        PerspectiveCamera(cameraToWorld: cameraToWorld,
                          screenWindow: screenWindow,
                          shutterOpen: shutterOpen,
                          shutterClose: shutterClose,
                          lensRadius: max(0, apertureDiameterMM / 2000.0),
                          focalDistance: focusDistance,
                          fov: perspectiveMatch().fov,
                          fullResolution: fullResolution,
                          mediumName: mediumName)
    }

    private var lensRearZ: Float {
        elementInterfaces.last?.thickness ?? 0
    }

    private var lensFrontZ: Float {
        elementInterfaces.reduce(Float(0)) { $0 + $1.thickness }
    }

    private var rearElementRadius: Float {
        elementInterfaces.last?.apertureRadius ?? 0
    }

    private func traceLensesFromFilm(_ rCamera: Ray) -> (ray: Ray, weight: Float)? {
        var elementZ: Float = 0
        var weight: Float = 1
        var rLens = Ray(o: Point3f(rCamera.o.x, rCamera.o.y, -rCamera.o.z),
                        d: Vector3f(rCamera.d.x, rCamera.d.y, -rCamera.d.z),
                        time: rCamera.time)

        for i in stride(from: elementInterfaces.count - 1, through: 0, by: -1) {
            let element = elementInterfaces[i]
            elementZ -= element.thickness
            let isStop = element.curvatureRadius == 0
            let t: Float
            let n: Normal3f
            if isStop {
                guard abs(rLens.d.z) > 1e-12 else { return nil }
                t = (elementZ - rLens.o.z) / rLens.d.z
                n = Normal3f(0, 0, 1)
                if t < 0 { return nil }
            } else {
                guard let hit = intersectSphericalElement(radius: element.curvatureRadius,
                                                          zCenter: elementZ + element.curvatureRadius,
                                                          ray: rLens) else { return nil }
                t = hit.t
                n = hit.n
            }

            let pHit = rLens.at(t)
            if isStop, let aperture {
                // The aperture image covers the square around the stop.
                weight = aperture.bilerp(u: (pHit.x / element.apertureRadius + 1) / 2,
                                         v: (pHit.y / element.apertureRadius + 1) / 2)
                if !(weight > 0) { return nil }
            } else if pHit.x * pHit.x + pHit.y * pHit.y > element.apertureRadius * element.apertureRadius {
                return nil
            }
            rLens.o = pHit

            if !isStop {
                let etaI = element.eta
                let etaT = (i > 0 && elementInterfaces[i - 1].eta != 0) ? elementInterfaces[i - 1].eta : 1
                guard let wt = refract(wo: (-rLens.d).normalized(), n: n.toVector(), eta: etaT / etaI) else {
                    return nil
                }
                rLens.d = wt
            }
        }

        let out = Ray(o: Point3f(rLens.o.x, rLens.o.y, -rLens.o.z),
                      d: Vector3f(rLens.d.x, rLens.d.y, -rLens.d.z),
                      time: rLens.time)
        return (out, weight)
    }

    private func traceLensesFromScene(_ rCamera: Ray) -> Ray? {
        var elementZ = -lensFrontZ
        var rLens = Ray(o: Point3f(rCamera.o.x, rCamera.o.y, -rCamera.o.z),
                        d: Vector3f(rCamera.d.x, rCamera.d.y, -rCamera.d.z),
                        time: rCamera.time)

        for i in elementInterfaces.indices {
            let element = elementInterfaces[i]
            let isStop = element.curvatureRadius == 0
            let t: Float
            let n: Normal3f
            if isStop {
                guard abs(rLens.d.z) > 1e-12 else { return nil }
                t = (elementZ - rLens.o.z) / rLens.d.z
                n = Normal3f(0, 0, 1)
                if t < 0 { return nil }
            } else {
                guard let hit = intersectSphericalElement(radius: element.curvatureRadius,
                                                          zCenter: elementZ + element.curvatureRadius,
                                                          ray: rLens) else { return nil }
                t = hit.t
                n = hit.n
            }

            let pHit = rLens.at(t)
            if pHit.x * pHit.x + pHit.y * pHit.y > element.apertureRadius * element.apertureRadius {
                return nil
            }
            rLens.o = pHit

            if !isStop {
                let etaI = (i == 0 || elementInterfaces[i - 1].eta == 0) ? 1 : elementInterfaces[i - 1].eta
                let etaT = element.eta != 0 ? element.eta : 1
                guard let wt = refract(wo: (-rLens.d).normalized(), n: n.toVector(), eta: etaT / etaI) else {
                    return nil
                }
                rLens.d = wt
            }
            elementZ += element.thickness
        }

        return Ray(o: Point3f(rLens.o.x, rLens.o.y, -rLens.o.z),
                   d: Vector3f(rLens.d.x, rLens.d.y, -rLens.d.z),
                   time: rLens.time)
    }

    private func focusThickLens(_ focusDistance: Float) -> Float {
        guard let points = computeThickLensApproximation() else {
            return elementInterfaces.last?.thickness ?? 0
        }
        let pz = points.pz
        let fz = points.fz
        let f = fz.0 - pz.0
        let z = -focusDistance
        let c = (pz.1 - z - pz.0) * (pz.1 - z - 4 * f - pz.0)
        guard c > 0 else {
            return elementInterfaces.last?.thickness ?? 0
        }
        let delta = (pz.1 - z + pz.0 - sqrt(c)) / 2.0
        return (elementInterfaces.last?.thickness ?? 0) + delta
    }

    private func computeThickLensApproximation() -> (pz: (Float, Float), fz: (Float, Float))? {
        let x = 0.001 * (filmDiagonalMM / 1000.0)
        let rScene = Ray(o: Point3f(x, 0, lensFrontZ + 1), d: Vector3f(0, 0, -1))
        guard let rFilm = traceLensesFromScene(rScene) else { return nil }
        let filmSide = Self.computeCardinalPoints(rIn: rScene, rOut: rFilm)

        let rFilm2 = Ray(o: Point3f(x, 0, lensRearZ - 1), d: Vector3f(0, 0, 1))
        guard let rScene2 = traceLensesFromFilm(rFilm2)?.ray else { return nil }
        let sceneSide = Self.computeCardinalPoints(rIn: rFilm2, rOut: rScene2)
        return (pz: (filmSide.pz, sceneSide.pz), fz: (filmSide.fz, sceneSide.fz))
    }

    private static func computeCardinalPoints(rIn: Ray, rOut: Ray) -> (pz: Float, fz: Float) {
        let tf = -rOut.o.x / rOut.d.x
        let fz = -rOut.at(tf).z
        let tp = (rIn.o.x - rOut.o.x) / rOut.d.x
        let pz = -rOut.at(tp).z
        return (pz, fz)
    }

    private func sampleExitPupil(pFilm: Point2f, uLens: Point2f) -> (pPupil: Point3f, pdf: Float)? {
        let rFilm = sqrt(pFilm.x * pFilm.x + pFilm.y * pFilm.y)
        let diagonal = max(1e-8, filmDiagonalMM / 1000.0)
        var rIndex = Int(rFilm / (diagonal / 2.0) * Float(exitPupilBounds.count))
        rIndex = min(max(0, rIndex), max(0, exitPupilBounds.count - 1))
        let pupilBounds = exitPupilBounds[rIndex]
        guard !pupilBounds.isDegenerate, pupilBounds.area > 0 else { return nil }

        let pLens = pupilBounds.lerp(uLens)
        let pdf = 1.0 / pupilBounds.area
        let sinTheta = rFilm != 0 ? pFilm.y / rFilm : 0
        let cosTheta = rFilm != 0 ? pFilm.x / rFilm : 1
        let pPupil = Point3f(cosTheta * pLens.x - sinTheta * pLens.y,
                             sinTheta * pLens.x + cosTheta * pLens.y,
                             lensRearZ)
        return (pPupil, pdf)
    }

    private func boundExitPupil(filmX0: Float, filmX1: Float, samples: Int) -> Bounds2f {
        var pupilBounds = Bounds2f()
        let rearRadius = rearElementRadius
        let projRearBounds = Bounds2f(Point2f(-1.5 * rearRadius, -1.5 * rearRadius),
                                      Point2f(1.5 * rearRadius, 1.5 * rearRadius))

        for i in 0..<samples {
            let pFilm = Point3f(Lerp((Float(i) + 0.5) / Float(samples), filmX0, filmX1), 0, 0)
            let u0 = radicalInverse(base: 2, index: UInt64(i))
            let u1 = radicalInverse(base: 3, index: UInt64(i))
            let pRear = Point3f(Lerp(u0, projRearBounds.pMin.x, projRearBounds.pMax.x),
                                Lerp(u1, projRearBounds.pMin.y, projRearBounds.pMax.y),
                                lensRearZ)
            let pRear2 = Point2f(pRear.x, pRear.y)
            if !pupilBounds.inside(pRear2),
               traceLensesFromFilm(Ray(o: pFilm, d: pRear - pFilm)) != nil {
                pupilBounds = pupilBounds.union(pRear2)
            }
        }

        if pupilBounds.isDegenerate {
            return pupilBounds
        }
        let dx = projRearBounds.pMax.x - projRearBounds.pMin.x
        let dy = projRearBounds.pMax.y - projRearBounds.pMin.y
        return pupilBounds.expanded(by: 2.0 * sqrt(dx * dx + dy * dy) / sqrt(Float(samples)))
    }

    private static func computeExitPupilBounds(camera: RealisticCamera, samples: Int) -> [Bounds2f] {
        let nSamples = 64
        let diagonal = camera.filmDiagonalMM / 1000.0
        return (0..<nSamples).map { i in
            let r0 = Float(i) / Float(nSamples) * diagonal / 2.0
            let r1 = Float(i + 1) / Float(nSamples) * diagonal / 2.0
            return camera.boundExitPupil(filmX0: r0, filmX1: r1, samples: samples)
        }
    }

    private func intersectSphericalElement(radius: Float, zCenter: Float, ray: Ray) -> (t: Float, n: Normal3f)? {
        let o = ray.o - Point3f(0, 0, zCenter)
        let a = ray.d.dot(ray.d)
        let b = 2.0 * ray.d.dot(o)
        let c = o.dot(o) - radius * radius
        guard let roots = quadratic(a: a, b: b, c: c) else { return nil }
        let useCloserT = (ray.d.z > 0) != (radius < 0)
        let t = useCloserT ? min(roots.0, roots.1) : max(roots.0, roots.1)
        if t < 0 { return nil }
        let normal = Normal3f(o.x + t * ray.d.x, o.y + t * ray.d.y, o.z + t * ray.d.z).normalized()
        return (t, faceForward(normal, -ray.d))
    }

    private func refract(wo: Vector3f, n normal: Vector3f, eta: Float) -> Vector3f? {
        var eta = eta
        var n = normal
        var cosThetaI = wo.dot(n)
        if cosThetaI < 0 {
            eta = 1.0 / eta
            cosThetaI = -cosThetaI
            n = -n
        }
        let sin2ThetaI = max(0.0, 1.0 - cosThetaI * cosThetaI)
        let sin2ThetaT = sin2ThetaI / (eta * eta)
        if sin2ThetaT >= 1.0 { return nil }
        let cosThetaT = sqrt(1.0 - sin2ThetaT)
        return (-wo / eta + n * (cosThetaI / eta - cosThetaT)).normalized()
    }

    private func faceForward(_ n: Normal3f, _ v: Vector3f) -> Normal3f {
        n.toVector().dot(v) < 0 ? -n : n
    }

    private func quadratic(a: Float, b: Float, c: Float) -> (Float, Float)? {
        let discr = Double(b) * Double(b) - 4.0 * Double(a) * Double(c)
        if discr < 0 { return nil }
        let rootDiscr = sqrt(discr)
        let q = b < 0 ? -0.5 * (Double(b) - rootDiscr) : -0.5 * (Double(b) + rootDiscr)
        if q == 0 { return nil }
        var t0 = Float(q / Double(a))
        var t1 = Float(Double(c) / q)
        if t0 > t1 { swap(&t0, &t1) }
        return (t0, t1)
    }

    private func radicalInverse(base: UInt64, index: UInt64) -> Float {
        var reversedDigits: UInt64 = 0
        var invBaseN: UInt64 = 1
        var n = index
        while n > 0 {
            let next = n / base
            let digit = n - next * base
            reversedDigits = reversedDigits * base + digit
            invBaseN *= base
            n = next
        }
        return min(Float(reversedDigits) / Float(invBaseN), 0x1.fffffep-1)
    }

    private static func readLensParameters(from url: URL) -> [Float]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var values: [Float] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }) {
                if let value = Float(token) {
                    values.append(value)
                }
            }
        }
        return values
    }
}
