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

        XCTAssertTrue(source.contains("gpu_compact_path_light_sample_base_dim(pathDepth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_medium_light_sample_base_dim(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_phase_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_phase_sample_dim_y(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_camera_surface_light_sample_base_dim(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_medium_phase_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_medium_phase_sample_dim_y(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_medium_camera_lens_sample_dim_x(depth)"))
        XCTAssertTrue(source.contains("gpu_sppm_light_surface_camera_lens_sample_dim_x(depth)"))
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
}
