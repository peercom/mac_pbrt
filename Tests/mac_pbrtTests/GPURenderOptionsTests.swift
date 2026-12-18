import XCTest
@testable import mac_pbrt

final class GPURenderOptionsTests: XCTestCase {
    func testRenderOptionBitsMatchMetalConstants() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsCore.metalh")

        XCTAssertEqual(GPURenderOptions.disablePixelJitter,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_DISABLE_PIXEL_JITTER", in: source))
        XCTAssertEqual(GPURenderOptions.disableWavelengthJitter,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_DISABLE_WAVELENGTH_JITTER", in: source))
        XCTAssertEqual(GPURenderOptions.regularizePathBSDFs,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_REGULARIZE_PATH_BSDFS", in: source))
        XCTAssertEqual(GPURenderOptions.lightSamplerShift,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_LIGHT_SAMPLER_SHIFT", in: source))
        XCTAssertEqual(GPURenderOptions.lightSamplerMask,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_LIGHT_SAMPLER_MASK", in: source))
        XCTAssertEqual(GPURenderOptions.independentSampler,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_INDEPENDENT_SAMPLER", in: source))
        XCTAssertEqual(GPURenderOptions.gpuDiagnostics,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_GPU_DIAGNOSTICS", in: source))
    }

    func testCameraSampleDimensionConstantsAreStable() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsCore.metalh")

        XCTAssertEqual(0, try ShaderSourceTestSupport.uintConstant(named: "GPU_CAMERA_WAVELENGTH_SAMPLE_DIM", in: source))
        XCTAssertEqual(1, try ShaderSourceTestSupport.uintConstant(named: "GPU_CAMERA_FILTER_SAMPLE_DIM_X", in: source))
        XCTAssertEqual(2, try ShaderSourceTestSupport.uintConstant(named: "GPU_CAMERA_FILTER_SAMPLE_DIM_Y", in: source))
        XCTAssertEqual(3, try ShaderSourceTestSupport.uintConstant(named: "GPU_CAMERA_LENS_SAMPLE_DIM_X", in: source))
        XCTAssertEqual(4, try ShaderSourceTestSupport.uintConstant(named: "GPU_CAMERA_LENS_SAMPLE_DIM_Y", in: source))
    }

    func testCompactWavefrontSampleDimensionHelpersAreStable() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsCore.metalh")

        XCTAssertEqual("8u + depth * 8u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_light_sample_base_dim", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth)",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_direct_light_select_dim", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 1u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_direct_light_sample_dim_x", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 2u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_direct_light_sample_dim_y", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 7u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_direct_infinite_select_dim", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 3u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_indirect_bsdf_select_dim", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 4u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_indirect_bsdf_sample_dim_x", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 5u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_indirect_bsdf_sample_dim_y", in: source))
        XCTAssertEqual("gpu_compact_path_light_sample_base_dim(depth) + 6u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_compact_path_surface_indirect_rr_dim", in: source))
        XCTAssertEqual("8u + depth * 8u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_sppm_camera_surface_light_sample_base_dim", in: source))
        XCTAssertEqual("16u + depth * 8u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_sppm_camera_medium_light_sample_base_dim", in: source))
        XCTAssertEqual("24u + depth * 8u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_sppm_camera_phase_sample_dim_x", in: source))
        XCTAssertEqual("26u + depth * 8u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_sppm_light_medium_phase_sample_dim_x", in: source))
        XCTAssertEqual("29u + depth * 4u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_sppm_light_medium_camera_lens_sample_dim_x", in: source))
        XCTAssertEqual("9u + depth * 4u",
                       try ShaderSourceTestSupport.inlineUIntFunctionReturnExpression(named: "gpu_sppm_light_surface_camera_lens_sample_dim_x", in: source))
    }

    func testWavefrontShaderUsesNamedSampleDimensionHelpers() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")

        // The medium kernel masks the final-segment flag out of pathDepth first.
        XCTAssertTrue(source.contains("gpu_compact_path_light_sample_base_dim(segmentDepth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_medium_light_sample_base_dim(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_phase_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_phase_sample_dim_y(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_surface_light_sample_base_dim(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_medium_phase_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_medium_phase_sample_dim_y(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_medium_camera_lens_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_surface_camera_lens_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_compact_path_surface_direct_light_select_dim(pathDepth)"))
        XCTAssertTrue(source.contains("gpu_compact_path_surface_direct_infinite_select_dim(pathDepth)"))
        XCTAssertTrue(source.contains("gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth)"))
        XCTAssertTrue(source.contains("gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth)"))
        XCTAssertTrue(source.contains("gpu_compact_path_surface_indirect_rr_dim(pathDepth)"))
        XCTAssertFalse(source.contains("8u + pathDepth * 8u"))
        XCTAssertFalse(source.contains("16u + depth * 8u"))
        XCTAssertFalse(source.contains("24u + depth * 8u"))
        XCTAssertFalse(source.contains("25u + depth * 8u"))
        XCTAssertFalse(source.contains("26u + depth * 8u"))
        XCTAssertFalse(source.contains("27u + depth * 8u"))
        XCTAssertFalse(source.contains("29u + depth * 4u"))
        XCTAssertFalse(source.contains("30u + depth * 4u"))
        XCTAssertFalse(source.contains("9u + depth * 4u"))
        XCTAssertFalse(source.contains("10u + depth * 4u"))
    }

    func testWavefrontRayGenerationUsesSamplerHelperForCameraSamples() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let body = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.generateRays, in: source)

        XCTAssertTrue(body.contains("GPU_CAMERA_WAVELENGTH_SAMPLE_DIM"))
        XCTAssertTrue(body.contains("GPU_CAMERA_FILTER_SAMPLE_DIM_X"))
        XCTAssertTrue(body.contains("GPU_CAMERA_FILTER_SAMPLE_DIM_Y"))
        XCTAssertTrue(body.contains("GPU_CAMERA_LENS_SAMPLE_DIM_X"))
        XCTAssertTrue(body.contains("GPU_CAMERA_LENS_SAMPLE_DIM_Y"))
        XCTAssertFalse(body.contains("bdpt_ld_sample(sampleIndex, index, 0u"))
        XCTAssertFalse(body.contains("float2 uLens = float2(rand_float(&rng), rand_float(&rng))"))
    }

    func testSPPMVisiblePointCameraGenerationUsesSamplerHelper() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let body = try ShaderSourceTestSupport.kernelBody(named: SPPMKernelNames.generateVisiblePoints, in: source)
        guard let start = body.range(of: "// Generate camera ray"),
              let end = body.range(of: "} else if (camera.type == 1)", range: start.lowerBound..<body.endIndex) else {
            throw XCTSkip("Could not isolate SPPM camera generation block")
        }
        let cameraBlock = String(body[start.lowerBound..<end.lowerBound])

        XCTAssertTrue(cameraBlock.contains("GPU_CAMERA_FILTER_SAMPLE_DIM_X"))
        XCTAssertTrue(cameraBlock.contains("GPU_CAMERA_FILTER_SAMPLE_DIM_Y"))
        XCTAssertTrue(cameraBlock.contains("GPU_CAMERA_LENS_SAMPLE_DIM_X"))
        XCTAssertTrue(cameraBlock.contains("GPU_CAMERA_LENS_SAMPLE_DIM_Y"))
        XCTAssertFalse(cameraBlock.contains("rand_float(&rng)"))
    }

    func testWavefrontRayPayloadCarriesSamplerSeedIntoSurfaceShading() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let generateRays = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.generateRays, in: source)
        let matte = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.shadeSurfaceMatte, in: source)
        let glass = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.shadeSurfaceGlass, in: source)
        let metal = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.shadeSurfaceMetal, in: source)
        let hair = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.shadeSurfaceHair, in: source)
        let plasticMarker = try XCTUnwrap(source.range(of: "CoatedDiffuse/CoatedConductor payload:"))
        let plasticStart = try XCTUnwrap(source.range(of: "// Direct Lighting", range: plasticMarker.lowerBound..<source.endIndex))
        let plasticEnd = try XCTUnwrap(source.range(of: "kernel void \(WavefrontKernelNames.shadeSurfaceHair)(", range: plasticStart.lowerBound..<source.endIndex))
        let plasticCoated = String(source[plasticStart.lowerBound..<plasticEnd.lowerBound])

        XCTAssertTrue(generateRays.contains("rays[index].rngSeed = camera.rngSeed"))
        XCTAssertTrue(source.contains("static_assert(sizeof(GPU_Ray) == 192"))
        XCTAssertTrue(matte.contains("ray.rngSeed"))
        XCTAssertTrue(matte.contains("apply_russian_roulette_sample"))
        XCTAssertTrue(matte.contains("sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX)"))
        XCTAssertTrue(glass.contains("ray.rngSeed"))
        XCTAssertTrue(glass.contains("gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth)"))
        XCTAssertTrue(glass.contains("gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth)"))
        XCTAssertTrue(glass.contains("gpu_compact_path_surface_direct_light_select_dim(pathDepth)"))
        XCTAssertTrue(glass.contains("sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX)"))
        XCTAssertTrue(glass.contains("apply_russian_roulette_sample"))
        XCTAssertTrue(metal.contains("ray.rngSeed"))
        XCTAssertTrue(metal.contains("gpu_compact_path_surface_direct_light_select_dim(pathDepth)"))
        XCTAssertTrue(metal.contains("gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth)"))
        XCTAssertTrue(metal.contains("sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX)"))
        XCTAssertTrue(metal.contains("gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth)"))
        XCTAssertTrue(metal.contains("gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth)"))
        XCTAssertTrue(metal.contains("gpu_compact_path_surface_indirect_rr_dim(pathDepth)"))
        XCTAssertTrue(metal.contains("apply_russian_roulette_sample"))
        XCTAssertFalse(metal.contains("sample_infinite_light(lights, &rng_dl"))
        XCTAssertFalse(metal.contains("sample_area_light(&rng_dl"))
        XCTAssertFalse(metal.contains("apply_russian_roulette(&"))
        for shaderBody in [plasticCoated, hair] {
            XCTAssertTrue(shaderBody.contains("gpu_compact_path_surface_direct_light_select_dim(pathDepth)"))
            XCTAssertTrue(shaderBody.contains("gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth)"))
            XCTAssertTrue(shaderBody.contains("sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX)"))
            XCTAssertFalse(shaderBody.contains("sample_infinite_light(lights, &rng_dl"))
            XCTAssertFalse(shaderBody.contains("sample_area_light(&rng_dl"))
        }
        XCTAssertTrue(plasticCoated.contains("gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth)"))
        XCTAssertTrue(plasticCoated.contains("gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth)"))
        XCTAssertTrue(plasticCoated.contains("layered_bxdf_sample_f_conductor(wo_l, &wi_l, &pdf"))
        XCTAssertTrue(plasticCoated.contains("alphax, alphay, rnd0, float2(rnd1, rnd2), &rng)"))
        XCTAssertTrue(plasticCoated.contains("layered_bxdf_sample_f_spectral(wo_l, &wi_l, &pdf"))
        XCTAssertFalse(plasticCoated.contains("float rnd0 = rand_float(&rng)"))
        XCTAssertTrue(hair.contains("float indirectSelectSample = bdpt_sampler_1d"))
        XCTAssertTrue(hair.contains("float uTheta = indirectSampleX"))
        XCTAssertTrue(hair.contains("SampleTrimmedLogistic(remappedP"))
        XCTAssertFalse(hair.contains("float rnd1 = rand_float(&rng)"))
        XCTAssertFalse(hair.contains("float uTheta = rand_float(&rng)"))
        XCTAssertFalse(source.contains("apply_russian_roulette(&"))
    }

    func testQueuedShadowTracerCommitsIntersectionsBeforeVisibilityDecision() throws {
        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let body = try ShaderSourceTestSupport.kernelBody(named: WavefrontKernelNames.traceShadowRaysQueued, in: source)

        XCTAssertTrue(body.contains("q.commit_triangle_intersection()"))
        XCTAssertTrue(body.contains("q.commit_bounding_box_intersection(tHit)"))
        XCTAssertTrue(body.contains("q.get_committed_intersection_type() != raytracing::intersection_type::none"))
        XCTAssertFalse(body.contains("blocked = true;"))
    }

    func testPackRenderOptions() {
        let options = RenderOptions(disablePixelJitter: true,
                                    disableWavelengthJitter: true,
                                    regularizePathBSDFs: true,
                                    lightSamplerStrategy: "power")

        let bits = GPURenderOptions.pack(options,
                                         usesIndependentSampler: true,
                                         enableGPUDiagnostics: true)

        XCTAssertNotEqual(bits & GPURenderOptions.disablePixelJitter, 0)
        XCTAssertNotEqual(bits & GPURenderOptions.disableWavelengthJitter, 0)
        XCTAssertNotEqual(bits & GPURenderOptions.regularizePathBSDFs, 0)
        XCTAssertNotEqual(bits & GPURenderOptions.independentSampler, 0)
        XCTAssertNotEqual(bits & GPURenderOptions.gpuDiagnostics, 0)
        XCTAssertEqual((bits >> GPURenderOptions.lightSamplerShift) & GPURenderOptions.lightSamplerMask, 2)
    }

    func testLightSamplerModes() {
        XCTAssertEqual(GPURenderOptions.lightSamplerModeBits("bvh"), 0)
        XCTAssertEqual(GPURenderOptions.lightSamplerModeBits("exhaustive"), 0)
        XCTAssertEqual(GPURenderOptions.lightSamplerModeBits("uniform"), 1)
        XCTAssertEqual(GPURenderOptions.lightSamplerModeBits("power"), 2)
        XCTAssertEqual(GPURenderOptions.lightSamplerModeBits("unknown"), 0)
    }

    func testRayEpsilonExponentFollowsSceneExtent() throws {
        // Scenes a unit or more across keep the shaders' offsets as they are.
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 1000), 0)
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 1), 0)
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 0), 0)
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: .nan), 0)
        // Smaller scenes: n with 2^-n <= extent.
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 0.25), 2)
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 0.2), 3)
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 1e-4), 14)
        XCTAssertEqual(GPURenderOptions.rayEpsilonExponent(sceneExtent: 1e-30), 40)

        let source = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsCore.metalh")
        XCTAssertEqual(GPURenderOptions.rayEpsilonShift,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_RAY_EPSILON_SHIFT", in: source))
        XCTAssertEqual(GPURenderOptions.rayEpsilonMask,
                       try ShaderSourceTestSupport.uintConstant(named: "GPU_RENDER_OPTION_RAY_EPSILON_MASK", in: source))

        let plain = GPURenderOptions.pack(RenderOptions(), usesIndependentSampler: false)
        let small = GPURenderOptions.pack(RenderOptions(), usesIndependentSampler: false, rayEpsilonExponent: 14)
        XCTAssertEqual(small & ~(GPURenderOptions.rayEpsilonMask << GPURenderOptions.rayEpsilonShift), plain)
        XCTAssertEqual((small >> GPURenderOptions.rayEpsilonShift) & GPURenderOptions.rayEpsilonMask, 14)
        XCTAssertEqual((plain >> GPURenderOptions.rayEpsilonShift) & GPURenderOptions.rayEpsilonMask, 0)
    }
}
