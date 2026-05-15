import XCTest
import AppKit
@testable import mac_pbrt

final class RenderConfigurationResolverTests: XCTestCase {
    func testIntegratorAliasesMatchGUIAndCLIPolicy() {
        let mlt = RenderConfigurationResolver.resolveIntegratorName(sceneName: "mlt")
        XCTAssertEqual(mlt.sceneName, "mlt")
        XCTAssertEqual(mlt.mappedName, "sppm")
        XCTAssertEqual(mlt.effectiveName, "sppm")
        XCTAssertTrue(mlt.wasMapped)

        let lightPath = RenderConfigurationResolver.resolveIntegratorName(sceneName: "lightpath")
        XCTAssertEqual(lightPath.mappedName, "bdpt")
        XCTAssertEqual(lightPath.effectiveName, "bdpt")
    }

    func testIntegratorOverrideWinsAfterSceneAliasMapping() {
        let resolved = RenderConfigurationResolver.resolveIntegratorName(sceneName: "mlt",
                                                                        overrideName: "simplepath")
        XCTAssertEqual(resolved.mappedName, "sppm")
        XCTAssertEqual(resolved.effectiveName, "simplepath")
        XCTAssertTrue(resolved.wasMapped)
    }

    func testGPUCameraApproximationPolicyIsCentralized() {
        XCTAssertFalse(RenderConfigurationResolver.usesGPUCameraApproximation(integratorName: "simplepath"))
        XCTAssertFalse(RenderConfigurationResolver.usesGPUCameraApproximation(integratorName: "ao"))
        XCTAssertTrue(RenderConfigurationResolver.usesGPUCameraApproximation(integratorName: "path"))
        XCTAssertTrue(RenderConfigurationResolver.usesGPUCameraApproximation(integratorName: "bdpt"))
    }

    func testRealisticCameraSetupWarningFollowsGPUApproximationPolicy() throws {
        let lensURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("test_scenes/full scenes/lenses/dgauss.50mm.dat")
        let camera = try XCTUnwrap(RealisticCamera(cameraToWorld: Transform(),
                                                   shutterOpen: 0,
                                                   shutterClose: 1,
                                                   fullResolution: (x: 64, y: 64),
                                                   filmDiagonalMM: 35,
                                                   lensFileURL: lensURL,
                                                   focusDistance: 10,
                                                   apertureDiameterMM: 12,
                                                   approximateFOV: 45))

        XCTAssertTrue(RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                integratorName: "simplepath").isEmpty)

        let warnings = RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                 integratorName: "path")
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.kind, .cameraApproximation)
        XCTAssertTrue(warnings.first?.logMessage.contains("[Camera Warning]") == true)
    }

    func testIntegratorDisplayNamePolicyIsCentralized() {
        XCTAssertEqual(RenderConfigurationResolver.integratorDisplayName(for: "bdpt"), "GPU BDPT")
        XCTAssertEqual(RenderConfigurationResolver.integratorDisplayName(for: "ao"), "Ambient Occlusion")
        XCTAssertEqual(RenderConfigurationResolver.integratorDisplayName(for: "sppm"), "SPPM")
        XCTAssertNil(RenderConfigurationResolver.integratorDisplayName(for: "volpath"))
    }

    func testIntegratorFactoryBuildsCPUIntegratorsWithoutDuplicatedCallers() throws {
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: []))
        let camera = PerspectiveCamera(cameraToWorld: Transform(),
                                       screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
                                       shutterOpen: 0,
                                       shutterClose: 1,
                                       lensRadius: 0,
                                       focalDistance: 10,
                                       fov: 45,
                                       fullResolution: (8, 8))
        let film = Film(resolution: (x: 8, y: 8),
                        diagonal: 35,
                        filename: "test.png")
        let sampler = IndependentSampler(samplesPerPixel: 1, seed: 1)

        let simplePath = try RenderConfigurationResolver.makeIntegrator(effectiveIntegratorName: "simplepath",
                                                                        scene: scene,
                                                                        camera: camera,
                                                                        sampler: sampler,
                                                                        film: film,
                                                                        maxDepth: 5,
                                                                        diagnosticsOptions: .off)
        XCTAssertTrue(simplePath is SimplePathIntegrator)

        let ao = try RenderConfigurationResolver.makeIntegrator(effectiveIntegratorName: "ao",
                                                                scene: scene,
                                                                camera: camera,
                                                                sampler: sampler,
                                                                film: film,
                                                                maxDepth: 5,
                                                                diagnosticsOptions: .off)
        XCTAssertTrue(ao is AmbientOcclusionIntegrator)
    }

    func testCompletionReportCombinesSetupWarningsAndFinishedStatus() throws {
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: []))
        let camera = PerspectiveCamera(cameraToWorld: Transform(),
                                       screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
                                       shutterOpen: 0,
                                       shutterClose: 1,
                                       lensRadius: 0,
                                       focalDistance: 10,
                                       fov: 45,
                                       fullResolution: (8, 8))
        let film = Film(resolution: (x: 8, y: 8),
                        diagonal: 35,
                        filename: "test.png")
        let sampler = IndependentSampler(samplesPerPixel: 1, seed: 1)
        let integrator = try RenderConfigurationResolver.makeIntegrator(effectiveIntegratorName: "simplepath",
                                                                        scene: scene,
                                                                        camera: camera,
                                                                        sampler: sampler,
                                                                        film: film,
                                                                        maxDepth: 5,
                                                                        diagnosticsOptions: .off)

        let report = RenderConfigurationResolver.completionReport(
            for: integrator,
            setupWarnings: [RenderSetupWarning(kind: .cameraApproximation, message: "Camera approximation")]
        )

        XCTAssertNil(report.failureMessage)
        XCTAssertFalse(report.hasFailure)
        XCTAssertEqual(report.warningMessages, ["Camera approximation"])
        XCTAssertEqual(report.finishedStatusMessage, "Finished with 1 warning")
    }

    func testMaxDepthOverrideIsClamped() {
        XCTAssertEqual(RenderConfigurationResolver.resolveMaxDepth(sceneMaxDepth: 7), 7)
        XCTAssertEqual(RenderConfigurationResolver.resolveMaxDepth(sceneMaxDepth: 7, overrideDepth: -4), 1)
        XCTAssertEqual(RenderConfigurationResolver.resolveMaxDepth(sceneMaxDepth: 7, overrideDepth: 3), 3)
    }

    func testMakeFilmPreservesSceneFilmSettingsAndCropOffset() {
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: []),
                              filmSettings: FilmSettings(typeName: "rgb",
                                                         filename: "crop-test.exr",
                                                         diagonal: 42),
                              filmSensorSettings: FilmSensorSettings(outputColorSpaceName: "rec2020"),
                              filmCropWindow: FilmCropWindow(xMin: 0.25,
                                                            xMax: 0.75,
                                                            yMin: 0.5,
                                                            yMax: 1.0))
        let camera = PerspectiveCamera(cameraToWorld: Transform(),
                                       screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
                                       shutterOpen: 0,
                                       shutterClose: 1,
                                       lensRadius: 0,
                                       focalDistance: 10,
                                       fov: 45,
                                       fullResolution: (400, 200))

        let film = RenderConfigurationResolver.makeFilm(scene: scene,
                                                        camera: camera,
                                                        resolution: (200, 100))

        XCTAssertEqual(film.fullResolution.x, 200)
        XCTAssertEqual(film.fullResolution.y, 100)
        XCTAssertEqual(film.filename, "crop-test.exr")
        XCTAssertEqual(film.diagonal, 42)
        XCTAssertEqual(film.outputColorSpaceName, "rec2020")
        XCTAssertEqual(film.sampleBoundsMin.x, 100)
        XCTAssertEqual(film.sampleBoundsMin.y, 100)
    }

    func testSamplerOverrideCreatesRequestedSampler() {
        let sampler = RenderConfigurationResolver.makeSampler(sceneSampler: nil,
                                                              samplesPerPixel: 8,
                                                              fullResolution: (64, 32),
                                                              samplerOverrideName: "independent",
                                                              preserveSceneStratifiedShape: false,
                                                              defaultSeed: 42)
        let independent = sampler as? IndependentSampler
        XCTAssertNotNil(independent)
        XCTAssertEqual(independent?.samplesPerPixel, 8)
        XCTAssertEqual(independent?.seed, 42)
    }

    func testSceneSamplerPreservesStratifiedShapeWhenRequested() {
        let sceneSampler = StratifiedSampler(xSamples: 3, ySamples: 5, jitter: false, seed: 9)
        let sampler = RenderConfigurationResolver.makeSampler(sceneSampler: sceneSampler,
                                                              samplesPerPixel: 15,
                                                              fullResolution: (64, 64),
                                                              samplerOverrideName: "scene",
                                                              preserveSceneStratifiedShape: true,
                                                              defaultSeed: 1)

        let stratified = sampler as? StratifiedSampler
        XCTAssertNotNil(stratified)
        XCTAssertEqual(stratified?.xSamples, 3)
        XCTAssertEqual(stratified?.ySamples, 5)
        XCTAssertEqual(stratified?.jitter, false)
        XCTAssertEqual(stratified?.seed, 9)
    }

    func testRenderOutputWriterResolvesDefaultFormat() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rayloom-output")
        XCTAssertEqual(RenderOutputWriter.resolvedFormat(for: url), "png")
        XCTAssertEqual(RenderOutputWriter.resolvedFormat(for: url, defaultFormat: "hdr"), "hdr")
        XCTAssertEqual(RenderOutputWriter.resolvedFormat(for: url.appendingPathExtension("TIFF")), "tiff")
    }

    func testRenderOutputWriterDefaultOutputUsesTemporaryDirectory() {
        XCTAssertEqual(RenderOutputWriter.defaultOutputURL.lastPathComponent, "rayloom-output.png")
        XCTAssertTrue(RenderOutputWriter.defaultOutputURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    func testRenderOutputWriterWritesPNGFromFallbackImage() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rayloom-output-writer-\(UUID().uuidString)")
            .appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: url) }

        guard let image = makeTestImage() else {
            return XCTFail("Expected test CGImage")
        }

        try RenderOutputWriter.writeRenderOutput(to: url,
                                                 film: nil,
                                                 fallbackImage: image,
                                                 exposure: 1,
                                                 useACES: false)

        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.prefix(8), Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
    }

    func testRenderOutputWriterRequiresFilmForHDR() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rayloom-output-writer-\(UUID().uuidString)")
            .appendingPathExtension("hdr")

        XCTAssertThrowsError(try RenderOutputWriter.writeRenderOutput(to: url,
                                                                      film: nil,
                                                                      fallbackImage: makeTestImage(),
                                                                      exposure: 1,
                                                                      useACES: false)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Radiance HDR"))
        }
    }

    private func makeTestImage() -> CGImage? {
        let width = 2
        let height = 2
        let bytesPerPixel = 4
        var pixels: [UInt8] = [
            255, 0, 0, 255,   0, 255, 0, 255,
            0, 0, 255, 255,   255, 255, 255, 255
        ]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &pixels,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width * bytesPerPixel,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        return context.makeImage()
    }
}
