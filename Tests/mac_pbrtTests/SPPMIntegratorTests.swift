import XCTest
import Metal
import simd
@testable import mac_pbrt

final class SPPMIntegratorTests: XCTestCase {
    func testGridReductionMatchesCPUAcrossPartialBlocks() throws {
        let context = try MetalContext.shared()
        let reduce = try context.makeComputePipelineState(functionName: SPPMKernelNames.reduceBounds)
        let finalize = try context.makeComputePipelineState(functionName: SPPMKernelNames.finalizeBounds)
        let count: UInt32 = 777
        let blocks = (count + 255) / 256
        for stride in [0, 257, 1] {
            var points = [GPU_SPPMVisiblePoint](repeating: GPU_SPPMVisiblePoint(), count: Int(count))
            var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var radius: Float = 0
            for i in points.indices where stride > 0 && i % stride == 0 {
                points[i].valid = 1
                points[i].position = SIMD3(Float(i) - 25, -Float(i), Float(i % 11))
                points[i].searchRadius = 0.125 * Float(1 + i % 8)
                minimum = simd_min(minimum, points[i].position)
                radius = max(radius, points[i].searchRadius)
            }
            let input = try XCTUnwrap(context.device.makeBuffer(bytes: points, length: points.count * MemoryLayout<GPU_SPPMVisiblePoint>.stride))
            let partials = try XCTUnwrap(context.device.makeBuffer(length: Int(blocks) * 16))
            let initial: [Float] = [3, 5, 7, 0, 0.375, 0]
            let output = try XCTUnwrap(context.device.makeBuffer(bytes: initial, length: initial.count * 4))
            let command = try XCTUnwrap(context.commandQueue.makeCommandBuffer())
            for (pso, src, dst, groups, length) in [(reduce, input, partials, Int(blocks), count), (finalize, partials, output, 1, blocks)] {
                let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
                encoder.setComputePipelineState(pso)
                encoder.setBuffer(src, offset: 0, index: 0)
                encoder.setBuffer(dst, offset: 0, index: 1)
                var n = length
                encoder.setBytes(&n, length: 4, index: 2)
                encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1),
                                             threadsPerThreadgroup: MTLSize(width: pso.threadExecutionWidth, height: 1, depth: 1))
                encoder.endEncoding()
            }
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
            let result = output.contents().assumingMemoryBound(to: Float.self)
            let expected = radius == 0 ? initial : [minimum.x - radius, minimum.y - radius, minimum.z - radius, 0, 1 / radius, 1]
            for i in expected.indices { XCTAssertEqual(result[i], expected[i], accuracy: 1e-6) }
        }
    }

    func testVisiblePointTilesKeepDepthWithinBudget() {
        let bytes = SPPMIntegrator.bdptVisiblePointBufferBudgetBytes
        XCTAssertEqual(SPPMIntegrator.bdptTileHeight(width: 3840, height: 2160, depth: 5,
                                                      stride: 256, budgetBytes: bytes), 273)
        XCTAssertEqual(SPPMIntegrator.bdptTileHeight(width: 320, height: 180, depth: 6,
                                                      stride: 256, budgetBytes: bytes), 180)
        XCTAssertEqual(SPPMIntegrator.bdptTileHeight(width: 320, height: 180, depth: 6,
                                                      stride: 256, budgetBytes: 1), 0)
    }
}
