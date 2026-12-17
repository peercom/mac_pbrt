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

    func testRenderDisplayNameFollowsEffectiveIntegrator() {
        let experimental = RenderConfigurationResolver.resolveIntegratorName(sceneName: "volpath", overrideName: "gpubdpt")
        XCTAssertEqual(experimental.displayName, "GPU BDPT (Experimental)")
        XCTAssertEqual(RenderConfigurationResolver.resolveIntegratorName(sceneName: "volpath").displayName, "volpath")
        XCTAssertEqual(RenderConfigurationResolver.resolveIntegratorName(sceneName: "lightpath").displayName, "Wavefront (BDPT fallback)")
    }

    func testIntegratorOverrideOptionsAreSharedWithSettingsUI() {
        XCTAssertEqual(RenderIntegratorOverride.allCases.map(\.rawValue), [
            "scene",
            "path",
            "bdpt",
            "gpubdpt",
            "simplepath",
            "ambientocclusion",
            "sppm",
        ])
        XCTAssertEqual(RenderIntegratorOverride.allCases.map(\.displayName), [
            "Use Scene Default",
            "Path Tracer (GPU)",
            "Wavefront (BDPT fallback)",
            "GPU BDPT (Experimental)",
            "SimplePath (CPU)",
            "Ambient Occlusion (CPU)",
            "SPPM (GPU)",
        ])
        XCTAssertNil(RenderIntegratorOverride.effectiveName(from: nil))
        XCTAssertNil(RenderIntegratorOverride.effectiveName(from: " scene "))
        XCTAssertEqual(RenderIntegratorOverride.effectiveName(from: " BDPT "), "bdpt")
        XCTAssertEqual(RenderIntegratorOverride.effectiveName(from: " GPUBDPT "), "gpubdpt")
        XCTAssertEqual(RenderIntegratorOverride.effectiveName(from: "randomwalk"), "randomwalk")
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
        // The path tracers trace the lens on the GPU.
        XCTAssertTrue(RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                integratorName: "path").isEmpty)

        let warnings = RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                 integratorName: "bdpt")
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.kind, .cameraApproximation)
        XCTAssertTrue(warnings.first?.logMessage.contains("[Camera Warning]") == true)
    }

    func testIntegratorDisplayNamePolicyIsCentralized() {
        XCTAssertEqual(RenderConfigurationResolver.integratorDisplayName(for: "bdpt"), "Wavefront (BDPT fallback)")
        XCTAssertEqual(RenderConfigurationResolver.integratorDisplayName(for: "gpubdpt"), "GPU BDPT (Experimental)")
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
        XCTAssertEqual(report.warnings, [
            RenderCompletionReport.Warning(kind: .camera, message: "Camera approximation")
        ])
        XCTAssertEqual(report.warningMessages, ["Camera approximation"])
        XCTAssertEqual(report.warningSummary, "1 camera warning")
        XCTAssertEqual(report.finishedStatusMessage, "Finished with 1 camera warning")
    }

    func testTextureUploadWarningsAreTyped() {
        let warnings = RenderConfigurationResolver.textureUploadWarnings(from: [
            "Failed to load image texture albedo.png: missing.",
            "Skipped mipmap generation for roughness.png.",
        ])

        XCTAssertEqual(warnings.map(\.kind), [.texture, .texture])
        XCTAssertEqual(warnings.map(\.message), [
            "Failed to load image texture albedo.png: missing.",
            "Skipped mipmap generation for roughness.png.",
        ])
    }

    func testCompletionReportSummarizesWarningsByKind() {
        let report = RenderCompletionReport(
            failureMessage: nil,
            warnings: [
                RenderCompletionReport.Warning(kind: .texture, message: "Texture A"),
                RenderCompletionReport.Warning(kind: .film, message: "Film A"),
                RenderCompletionReport.Warning(kind: .texture, message: "Texture B"),
            ]
        )

        XCTAssertEqual(report.warningSummary, "1 film warning, 2 texture warnings")
        XCTAssertEqual(report.finishedStatusMessage, "Finished with 1 film warning, 2 texture warnings")
    }

    func testWarningKindDisplayPolicyIsCentralized() {
        XCTAssertEqual(RenderCompletionReport.Warning.Kind.displayOrder, [.camera, .film, .sampler, .texture])
        XCTAssertEqual(RenderCompletionReport.Warning.Kind.displayOrder.map(\.singularTitle),
                       ["Camera", "Film", "Sampler", "Texture"])
        XCTAssertEqual(RenderCompletionReport.Warning.Kind.displayOrder.map(\.summaryName),
                       ["camera", "film", "sampler", "texture"])
    }

    func testFilmFallbackWarningUsesSharedSetupWarningPath() {
        let camera = PerspectiveCamera(cameraToWorld: Transform(),
                                       screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
                                       shutterOpen: 0,
                                       shutterClose: 1,
                                       lensRadius: 0,
                                       focalDistance: 10,
                                       fov: 45,
                                       fullResolution: (8, 8))
        let filmSettings = FilmSettings(typeName: "gbuffer",
                                        filename: "aovs.exr",
                                        diagonal: 35)

        let warnings = RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                 filmSettings: filmSettings,
                                                                 integratorName: "simplepath")

        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.kind, .filmOutputFallback)
        XCTAssertTrue(warnings.first?.message.contains("RGB film output") == true)
        XCTAssertTrue(warnings.first?.logMessage.contains("[Film Warning]") == true)
    }

    func testGPUSamplerApproximationWarningUsesSharedSetupWarningPath() {
        let camera = PerspectiveCamera(cameraToWorld: Transform(),
                                       screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
                                       shutterOpen: 0,
                                       shutterClose: 1,
                                       lensRadius: 0,
                                       focalDistance: 10,
                                       fov: 45,
                                       fullResolution: (8, 8))
        let sobol = SobolSampler(samplesPerPixel: 16, fullResolution: (8, 8))

        let gpuWarnings = RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                    sampler: sobol,
                                                                    integratorName: "volpath")
        XCTAssertEqual(gpuWarnings.count, 1)
        XCTAssertEqual(gpuWarnings.first?.kind, .samplerApproximation)
        XCTAssertTrue(gpuWarnings.first?.message.contains("Sobol sampler is approximated") == true)
        XCTAssertTrue(gpuWarnings.first?.message.contains("surface BSDF/direct-light sampling") == true)
        XCTAssertTrue(gpuWarnings.first?.logMessage.contains("[Sampler Warning]") == true)

        XCTAssertTrue(RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                sampler: sobol,
                                                                integratorName: "simplepath").isEmpty)
        XCTAssertTrue(RenderConfigurationResolver.setupWarnings(camera: camera,
                                                                sampler: IndependentSampler(samplesPerPixel: 16),
                                                                integratorName: "volpath").isEmpty)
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

    func testResolvedSetupBundlesSharedGUIAndCLIRenderPolicy() {
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: []),
                              integratorName: "mlt",
                              maxDepth: 9,
                              filmSettings: FilmSettings(typeName: "rgb",
                                                         filename: "setup.exr",
                                                         diagonal: 36),
                              filmSensorSettings: FilmSensorSettings(outputColorSpaceName: "rec2020"),
                              filmCropWindow: FilmCropWindow(xMin: 0.25,
                                                            xMax: 0.75,
                                                            yMin: 0.0,
                                                            yMax: 0.5),
                              renderOptions: RenderOptions(seed: 17))
        let camera = PerspectiveCamera(cameraToWorld: Transform(),
                                       screenWindow: Bounds3f(Point3f(-1, -1, 0), Point3f(1, 1, 0)),
                                       shutterOpen: 0,
                                       shutterClose: 1,
                                       lensRadius: 0,
                                       focalDistance: 10,
                                       fov: 45,
                                       fullResolution: (400, 200))

        let setup = RenderConfigurationResolver.resolveSetup(scene: scene,
                                                             camera: camera,
                                                             resolution: (200, 100),
                                                             samplesPerPixel: 12,
                                                             samplerOverrideName: "independent",
                                                             preserveSceneStratifiedShape: false,
                                                             integratorOverrideName: "scene",
                                                             maxDepthOverride: 3)

        XCTAssertEqual(setup.fullCameraResolution.x, 400)
        XCTAssertEqual(setup.fullCameraResolution.y, 200)
        XCTAssertEqual(setup.resolution.x, 200)
        XCTAssertEqual(setup.resolution.y, 100)
        XCTAssertEqual(setup.samplesPerPixel, 12)
        XCTAssertEqual(setup.film.filename, "setup.exr")
        XCTAssertEqual(setup.film.outputColorSpaceName, "rec2020")
        XCTAssertEqual(setup.film.sampleBoundsMin.x, 100)
        XCTAssertEqual(setup.integratorConfiguration.mappedName, "sppm")
        XCTAssertEqual(setup.integratorConfiguration.effectiveName, "sppm")
        XCTAssertEqual(setup.effectiveMaxDepth, 3)
        XCTAssertTrue(setup.sampler is IndependentSampler)
        XCTAssertTrue(setup.setupWarnings.isEmpty)
    }

    func testSamplerOverrideCreatesRequestedSampler() {
        let cases: [(RenderSamplerOverride, Sampler.Type)] = [
            (.independent, IndependentSampler.self),
            (.halton, HaltonSampler.self),
            (.sobol, SobolSampler.self),
            (.paddedSobol, PaddedSobolSampler.self),
            (.zSobol, ZSobolSampler.self),
            (.pmj02bn, PMJ02BNSampler.self),
            (.stratified, StratifiedSampler.self),
        ]

        for (override, expectedType) in cases {
            let sampler = RenderConfigurationResolver.makeSampler(sceneSampler: nil,
                                                                  samplesPerPixel: 8,
                                                                  fullResolution: (64, 32),
                                                                  samplerOverrideName: override.rawValue,
                                                                  preserveSceneStratifiedShape: false,
                                                                  defaultSeed: 42)
            XCTAssertTrue(type(of: sampler) == expectedType,
                          "\(override.rawValue) produced \(type(of: sampler)), not \(expectedType)")
            XCTAssertEqual(sampler.samplesPerPixel, 8)
        }

        let independent = RenderConfigurationResolver.makeSampler(sceneSampler: nil,
                                                                  samplesPerPixel: 8,
                                                                  fullResolution: (64, 32),
                                                                  samplerOverrideName: "independent",
                                                                  preserveSceneStratifiedShape: false,
                                                                  defaultSeed: 42) as? IndependentSampler
        XCTAssertEqual(independent?.seed, 42)

        let halton = RenderConfigurationResolver.makeSampler(sceneSampler: nil,
                                                             samplesPerPixel: 8,
                                                             fullResolution: (64, 32),
                                                             samplerOverrideName: "halton",
                                                             preserveSceneStratifiedShape: false,
                                                             defaultSeed: 42) as? HaltonSampler
        XCTAssertEqual(halton?.seed, 42)

        let sobol = RenderConfigurationResolver.makeSampler(sceneSampler: nil,
                                                            samplesPerPixel: 8,
                                                            fullResolution: (64, 32),
                                                            samplerOverrideName: "sobol",
                                                            preserveSceneStratifiedShape: false,
                                                            defaultSeed: 42) as? SobolSampler
        XCTAssertEqual(sobol?.seed, 42)

        let pmj = RenderConfigurationResolver.makeSampler(sceneSampler: nil,
                                                          samplesPerPixel: pbrtPMJ02BNMaxSamples + 1,
                                                          fullResolution: (64, 32),
                                                          samplerOverrideName: "pmj02bn",
                                                          preserveSceneStratifiedShape: false,
                                                          defaultSeed: 42) as? PMJ02BNSampler
        XCTAssertEqual(pmj?.samplesPerPixel, pbrtPMJ02BNMaxSamples)
    }

    func testSamplerOverrideOptionsAreSharedWithSettingsUI() {
        XCTAssertEqual(RenderSamplerOverride.allCases.map(\.rawValue), [
            "scene",
            "independent",
            "halton",
            "sobol",
            "paddedsobol",
            "zsobol",
            "pmj02bn",
            "stratified",
        ])
        XCTAssertEqual(RenderSamplerOverride.allCases.map(\.displayName), [
            "Use Scene Default",
            "Independent",
            "Halton",
            "Sobol",
            "Padded Sobol",
            "z-Sobol",
            "PMJ02BN",
            "Stratified",
        ])
        XCTAssertEqual(RenderSamplerOverride.fromOverrideName(nil), .scene)
        XCTAssertEqual(RenderSamplerOverride.fromOverrideName("  PMJ02BN  "), .pmj02bn)
        XCTAssertNil(RenderSamplerOverride.fromOverrideName("unknown"))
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
