import XCTest
@testable import mac_pbrt

final class CameraTests: XCTestCase {
    private func makePerspectiveCamera(lensRadius: Float = 0, shutterOpen: Float = 0, shutterClose: Float = 1) -> PerspectiveCamera {
        PerspectiveCamera(
            cameraToWorld: Transform(),
            screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
            shutterOpen: shutterOpen,
            shutterClose: shutterClose,
            lensRadius: lensRadius,
            focalDistance: 10,
            fov: 90,
            fullResolution: (x: 100, y: 100)
        )
    }

    func testPerspectiveCameraRayGeneration() {
        let camera = makePerspectiveCamera()
        
        // Ray through the center of the image
        let sample = CameraSample(pFilm: Point3f(50, 50, 0))
        let (ray, weight) = camera.generateRay(sample: sample)
        
        XCTAssertEqual(weight, 1.0)
        XCTAssertEqual(ray.o.x, 0, accuracy: 0.001)
        XCTAssertEqual(ray.o.y, 0, accuracy: 0.001)
        XCTAssertEqual(ray.o.z, 0, accuracy: 0.001)
        
        // At 90 deg FOV, center ray should point down +Z
        XCTAssertEqual(ray.d.x, 0, accuracy: 0.001)
        XCTAssertEqual(ray.d.y, 0, accuracy: 0.001)
        XCTAssertGreaterThan(ray.d.z, 0.9)
    }

    func testPerspectiveCameraRasterOrientationMatchesPBRT() {
        let camera = makePerspectiveCamera()

        let topLeft = camera.generateRay(sample: CameraSample(pFilm: Point3f(0.5, 0.5, 0))).ray
        let topRight = camera.generateRay(sample: CameraSample(pFilm: Point3f(99.5, 0.5, 0))).ray
        let bottomLeft = camera.generateRay(sample: CameraSample(pFilm: Point3f(0.5, 99.5, 0))).ray

        XCTAssertLessThan(topLeft.d.x, 0)
        XCTAssertGreaterThan(topRight.d.x, 0)
        XCTAssertGreaterThan(topLeft.d.y, 0)
        XCTAssertLessThan(bottomLeft.d.y, 0)
        XCTAssertGreaterThan(topLeft.d.z, 0)
    }

    func testOrthographicCameraRasterOrientationMatchesPBRT() {
        let camera = OrthographicCamera(
            cameraToWorld: Transform(),
            screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
            shutterOpen: 0,
            shutterClose: 1,
            lensRadius: 0,
            focalDistance: 10,
            fullResolution: (x: 100, y: 100)
        )

        let topLeft = camera.generateRay(sample: CameraSample(pFilm: Point3f(0.5, 0.5, 0))).ray
        let topRight = camera.generateRay(sample: CameraSample(pFilm: Point3f(99.5, 0.5, 0))).ray
        let bottomLeft = camera.generateRay(sample: CameraSample(pFilm: Point3f(0.5, 99.5, 0))).ray

        XCTAssertLessThan(topLeft.o.x, 0)
        XCTAssertGreaterThan(topRight.o.x, 0)
        XCTAssertGreaterThan(topLeft.o.y, 0)
        XCTAssertLessThan(bottomLeft.o.y, 0)
        XCTAssertEqual(topLeft.d.z, 1, accuracy: 1e-6)
    }

    func testPerspectiveCameraDepthOfFieldAndTimeMatchPBRT() {
        let camera = makePerspectiveCamera(lensRadius: 2, shutterOpen: 4, shutterClose: 8)
        let sample = CameraSample(
            pFilm: Point3f(50, 50, 0),
            pLens: Point3f(1, 0.5, 0),
            time: 0.25
        )

        let ray = camera.generateRay(sample: sample).ray

        XCTAssertEqual(ray.o.x, 2, accuracy: 1e-5)
        XCTAssertEqual(ray.o.y, 0, accuracy: 1e-5)
        XCTAssertEqual(ray.time, 5, accuracy: 1e-5)
        XCTAssertLessThan(ray.d.x, 0)
        XCTAssertGreaterThan(ray.d.z, 0)
    }

    func testSphericalCameraSampleTimeMatchesPBRT() {
        let camera = SphericalCamera(
            cameraToWorld: Transform(),
            shutterOpen: 2,
            shutterClose: 6,
            fullResolution: (x: 100, y: 50),
            mapping: .equirectangular
        )

        let ray = camera.generateRay(sample: CameraSample(pFilm: Point3f(50, 25, 0), time: 0.75)).ray
        XCTAssertEqual(ray.time, 5, accuracy: 1e-5)
    }

    func testRealisticCameraLoadsLensAndGeneratesWeightedRay() throws {
        let lensURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("test_scenes/full scenes/lenses/dgauss.50mm.dat")

        let camera = try XCTUnwrap(RealisticCamera(
            cameraToWorld: Transform(),
            shutterOpen: 2,
            shutterClose: 6,
            fullResolution: (x: 128, y: 128),
            filmDiagonalMM: 35,
            lensFileURL: lensURL,
            focusDistance: 10,
            apertureDiameterMM: 12,
            approximateFOV: 39.6
        ))

        let result = camera.generateRay(sample: CameraSample(
            pFilm: Point3f(64, 64, 0),
            pLens: Point3f(0.5, 0.5, 0),
            time: 0.25
        ))

        XCTAssertGreaterThan(result.weight, 0)
        XCTAssertTrue(result.weight.isFinite)
        XCTAssertEqual(result.ray.time, 3, accuracy: 1e-5)
        XCTAssertEqual(result.ray.d.length, 1, accuracy: 1e-4)
        XCTAssertGreaterThan(result.ray.d.z, 0)
    }

    func testParserCreatesRealisticCameraWhenLensFileIsAvailable() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lensURL = root.appendingPathComponent("test_scenes/full scenes/lenses/dgauss.50mm.dat")
        let sceneURL = root.appendingPathComponent("tmp/realistic_camera_parse_test.pbrt")
        let scene = """
        Film "rgb" "integer xresolution" [64] "integer yresolution" [64] "float diagonal" [35]
        Camera "realistic" "string lensfile" ["\(lensURL.path)"] "float aperturediameter" [12] "float focusdistance" [10]
        WorldBegin
        WorldEnd
        """
        try scene.write(to: sceneURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: sceneURL) }

        let parser = PBRTParser(lexer: try PBRTLexer(contentsOf: sceneURL))
        let parsed = try XCTUnwrap(parser.parse())

        XCTAssertTrue(parsed.camera is RealisticCamera)
    }

    func testLoomRoundTripPreservesRealisticCameraLensMetadata() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let lensURL = root.appendingPathComponent("test_scenes/full scenes/lenses/dgauss.50mm.dat")
        let state = ParserState()
        state.cameraType = "realistic"
        state.filmResolution = (x: 64, y: 64)
        state.filmSettings.diagonal = 35
        state.realisticLensFileURL = lensURL
        state.realisticApertureDiameterMM = 12
        state.realisticFocusDistance = 10
        state.realisticFallbackFocalLengthMM = 50
        state.lensRadius = 0.006
        state.focalDistance = 10
        let builder = SceneBuilder(state: state)

        let data = LoomWriter(builder: builder, state: state).write()
        let result = try LoomReader(data: data).read()

        guard let camera = result.camera as? RealisticCamera else {
            XCTFail("Expected realistic camera to round-trip")
            return
        }
        XCTAssertEqual(camera.lensFileURL.path, lensURL.path)
        XCTAssertEqual(camera.apertureDiameterMM, 12, accuracy: 1e-6)
        XCTAssertEqual(camera.focusDistance, 10, accuracy: 1e-6)
        XCTAssertEqual(camera.filmDiagonalMM, 35, accuracy: 1e-6)
    }

    func testRealisticCameraApertureShapesMatchPBRT() throws {
        typealias Aperture = RealisticCamera.ApertureImage
        XCTAssertNil(Aperture.builtin(named: "hexagon"))
        for name in ["gaussian", "square", "pentagon", "star"] {
            let aperture = try XCTUnwrap(Aperture.builtin(named: name), name)
            XCTAssertEqual(aperture.width, 256)
            XCTAssertEqual(aperture.height, 256)
            // Normalised to be as bright as a round stop.
            let average = aperture.values.reduce(0, +) / Float(aperture.values.count)
            XCTAssertEqual(average, Float.pi / 4, accuracy: 1e-3, name)
            XCTAssertGreaterThan(aperture.bilerp(u: 0.5, v: 0.5), 0, name)
            XCTAssertEqual(aperture.bilerp(u: 1.2, v: 0.5), 0, name)
            XCTAssertEqual(aperture.bilerp(u: 0.5, v: -0.2), 0, name)
        }
        // The square covers the middle half of each axis with one value.
        let square = try XCTUnwrap(Aperture.builtin(named: "square"))
        XCTAssertEqual(square.bilerp(u: 0.5, v: 0.5), Float.pi, accuracy: 1e-4)
        XCTAssertEqual(square.bilerp(u: 0.1, v: 0.5), 0)
        // Stored bottom row first: an image bright only in its top rows is bright at v near 1.
        let topBright = try XCTUnwrap(Aperture(width: 2, height: 4, topDownValues: [1, 1, 0, 0, 0, 0, 0, 0]))
        XCTAssertGreaterThan(topBright.bilerp(u: 0.5, v: 0.875), 0)
        XCTAssertEqual(topBright.bilerp(u: 0.5, v: 0.125), 0)
        XCTAssertNil(Aperture(width: 2, height: 2, topDownValues: [0, 0, 0, 0]))
    }

    func testParserGivesRealisticCameraItsApertureShape() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lensURL = root.appendingPathComponent("test_scenes/full scenes/lenses/dgauss.50mm.dat")
        func camera(_ extra: String) throws -> RealisticCamera {
            let scene = """
            Film "rgb" "integer xresolution" [64] "integer yresolution" [64] "float diagonal" [35]
            Camera "realistic" "string lensfile" ["\(lensURL.path)"] "float aperturediameter" [12] "float focusdistance" [10] \(extra)
            WorldBegin
            WorldEnd
            """
            let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: scene)).parse())
            return try XCTUnwrap(parsed.camera as? RealisticCamera)
        }
        let round = try camera("")
        XCTAssertNil(round.aperture)
        // Without a shape the lens data ends with an empty aperture image.
        XCTAssertEqual(Array(round.gpuLensData().suffix(2)), [0, 0])

        let star = try camera("\"string aperture\" \"star\"")
        let aperture = try XCTUnwrap(star.aperture)
        XCTAssertEqual(aperture, RealisticCamera.ApertureImage.builtin(named: "star"))
        let data = star.gpuLensData()
        XCTAssertEqual(data.count, round.gpuLensData().count + aperture.values.count)
        XCTAssertEqual(Array(data.suffix(aperture.values.count)), aperture.values)

        // The shape decides which rays pass: the centre of the star is open, and a ray
        // through the stop carries the image's value as its weight.
        let centre = star.generateRay(sample: CameraSample(pFilm: Point3f(32, 32, 0), pLens: Point3f(0.5, 0.5, 0), time: 0))
        let roundCentre = round.generateRay(sample: CameraSample(pFilm: Point3f(32, 32, 0), pLens: Point3f(0.5, 0.5, 0), time: 0))
        XCTAssertGreaterThan(centre.weight, 0)
        XCTAssertGreaterThan(roundCentre.weight, 0)
        XCTAssertNotEqual(centre.weight, roundCentre.weight)
    }
}
