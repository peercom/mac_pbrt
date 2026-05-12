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

    public var gpuApproximationWarning: String {
        "Camera \"realistic\" uses CPU lens tracing only; GPU render paths currently use a perspective approximation based on \(lensFileURL.lastPathComponent)."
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
                 mediumName: String = "") {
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

        self.exitPupilBounds = Self.computeExitPupilBounds(camera: self, samples: 64)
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
                          fov: approximateFOV,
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
        let weight: Float = 1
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
            if pHit.x * pHit.x + pHit.y * pHit.y > element.apertureRadius * element.apertureRadius {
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
