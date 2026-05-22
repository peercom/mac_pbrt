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
