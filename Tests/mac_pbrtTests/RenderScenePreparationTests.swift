import XCTest
@testable import mac_pbrt

@MainActor
final class RenderScenePreparationTests: XCTestCase {
    func testFallbackPreparationBuildsDemoSceneAndClearsImportMetadata() async throws {
        var statuses: [String] = []
        let request = RenderScenePreparationRequest(
            requestedResolution: (x: 12, y: 8),
            usesResolutionOverride: false,
            sceneURL: nil,
            cachedParse: nil,
            editedCamera: nil
        )

        let prepared = try await RenderScenePreparation.prepare(request: request) { status in
            statuses.append(status)
        }

        XCTAssertEqual(statuses, ["Parsing scene..."])
        XCTAssertEqual(prepared.resolution.x, 12)
        XCTAssertEqual(prepared.resolution.y, 8)
        XCTAssertNil(prepared.importReport)
        XCTAssertNil(prepared.importSummary)
        let stats = buildSceneStats(scene: prepared.scene, sceneName: "Demo Scene")
        XCTAssertGreaterThan(stats.objectCount, 0)
    }

    func testCachedPreparationUsesEditedCameraWithoutReparsing() async throws {
        var statuses: [String] = []
        let cachedCamera = makePerspectiveCamera(resolution: (x: 8, y: 8))
        let editedCamera = makePerspectiveCamera(resolution: (x: 10, y: 11))
        let cached = CachedParseResult(
            scene: PBRTScene(aggregate: SimpleAggregate(primitives: [])),
            camera: cachedCamera,
            resolution: (x: 8, y: 8),
            importReport: nil,
            importSummary: nil
        )
        let request = RenderScenePreparationRequest(
            requestedResolution: (x: 8, y: 8),
            usesResolutionOverride: true,
            sceneURL: URL(fileURLWithPath: "/tmp/should-not-be-parsed.pbrt"),
            cachedParse: cached,
            editedCamera: SendableCameraBox(camera: editedCamera)
        )

        let prepared = try await RenderScenePreparation.prepare(request: request) { status in
            statuses.append(status)
        }

        XCTAssertEqual(statuses, ["Building acceleration structures..."])
        XCTAssertEqual(prepared.resolution.x, 8)
        XCTAssertEqual(prepared.resolution.y, 8)
        let perspective = try XCTUnwrap(prepared.camera as? PerspectiveCamera)
        XCTAssertEqual(perspective.fullResolution.x, 10)
        XCTAssertEqual(perspective.fullResolution.y, 11)
    }

    func testResolutionOverrideRetainsEditedSceneAndCamera() async throws {
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: []))
        let camera = makePerspectiveCamera(resolution: (8, 8))
        let cached = CachedParseResult(scene: scene, camera: camera, resolution: (8, 8),
                                       importReport: nil, importSummary: nil)
        let moved = Transform.translate(Vector3f(2, 3, 4))
        let edited = PerspectiveCamera(cameraToWorld: moved, screenWindow: camera.screenWindow,
                                       usesFilmAspect: true, shutterOpen: 0, shutterClose: 1,
                                       lensRadius: 0.25, focalDistance: 12, fov: 50, fullResolution: (8, 8))
        let request = RenderScenePreparationRequest(requestedResolution: (16, 8), usesResolutionOverride: true,
                                                    sceneURL: nil, cachedParse: cached, editedCamera: SendableCameraBox(camera: edited))
        let prepared = try await RenderScenePreparation.prepare(request: request) { _ in }
        XCTAssertTrue(prepared.scene === scene)
        let result = try XCTUnwrap(prepared.camera as? PerspectiveCamera)
        XCTAssertEqual(result.fullResolution.x, 16)
        XCTAssertEqual(result.screenWindow.pMax.x, 2)
        XCTAssertEqual(result.cameraToWorld.m.m[0][3], 2)
        XCTAssertEqual(result.lensRadius, 0.25)
    }

    private func makePerspectiveCamera(resolution: (x: Int, y: Int)) -> PerspectiveCamera {
        PerspectiveCamera(
            cameraToWorld: Transform(),
            screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
            shutterOpen: 0,
            shutterClose: 1,
            lensRadius: 0,
            focalDistance: 10,
            fov: 45,
            fullResolution: resolution
        )
    }
}
