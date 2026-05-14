import Metal
import simd

extension WavefrontIntegrator {
    func threadgroupSize(for pipeline: MTLComputePipelineState) -> MTLSize {
        let width = max(1, pipeline.threadExecutionWidth)
        let maxThreads = max(width, pipeline.maxTotalThreadsPerThreadgroup)
        let height = max(1, min(8, maxThreads / width))
        return MTLSize(width: width, height: height, depth: 1)
    }

    func threadgroupWidth1D(for pipeline: MTLComputePipelineState) -> Int {
        let width = max(1, pipeline.threadExecutionWidth)
        return max(1, min(pipeline.maxTotalThreadsPerThreadgroup, width * 4))
    }

    static func lightSamplerModeBits(_ strategy: String) -> UInt32 {
        switch strategy.lowercased() {
        case "uniform":
            return 1
        case "power":
            return 2
        case "bvh", "exhaustive":
            return 0
        default:
            return 0
        }
    }

    static func defaultScreenWindow(for resolution: (x: Int, y: Int)) -> Bounds3f {
        let aspect = Float(max(1, resolution.x)) / Float(max(1, resolution.y))
        if aspect > 1.0 {
            return Bounds3f(Point3f(-aspect, -1, 0), Point3f(aspect, 1, 0))
        }
        let invAspect = 1.0 / max(1e-6, aspect)
        return Bounds3f(Point3f(-1, -invAspect, 0), Point3f(1, invAspect, 0))
    }
}
