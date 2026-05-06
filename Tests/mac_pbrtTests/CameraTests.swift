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
}
