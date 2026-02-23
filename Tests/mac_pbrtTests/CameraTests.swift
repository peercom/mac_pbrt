import XCTest
@testable import mac_pbrt

final class CameraTests: XCTestCase {
    func testPerspectiveCameraRayGeneration() {
        let identity = Transform()
        let screenWindow = Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0))
        let camera = PerspectiveCamera(
            cameraToWorld: identity,
            screenWindow: screenWindow,
            shutterOpen: 0,
            shutterClose: 1,
            lensRadius: 0,
            focalDistance: 10,
            fov: 90,
            fullResolution: (x: 100, y: 100)
        )
        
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
}
