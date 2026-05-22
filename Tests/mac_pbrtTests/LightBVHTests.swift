import simd
import XCTest
@testable import mac_pbrt

final class LightBVHTests: XCTestCase {
    func testFlattenBuildsTwoLightTree() {
        let primitives = [
            makePrimitive(index: 0, x: 0),
            makePrimitive(index: 1, x: 2)
        ]

        let (nodes, lightToNode) = LightBVH(primitives: primitives).flatten(lightCount: 2)

        XCTAssertEqual(nodes.count, 3)
        XCTAssertEqual(lightToNode.count, 2)
        XCTAssertNotEqual(lightToNode[0], 0xFFFF_FFFF)
        XCTAssertNotEqual(lightToNode[1], 0xFFFF_FFFF)
        XCTAssertEqual(nodes[0].coneAxisAndLeaf.w.bitPattern, UInt32(0))

        let leftIndex = nodes[0].boundsMinAndLeft.w.bitPattern
        let rightIndex = nodes[0].boundsMaxAndRight.w.bitPattern
        XCTAssertLessThan(Int(leftIndex), nodes.count)
        XCTAssertLessThan(Int(rightIndex), nodes.count)
        XCTAssertEqual(nodes[Int(leftIndex)].coneAxisAndLeaf.w.bitPattern, UInt32(1))
        XCTAssertEqual(nodes[Int(rightIndex)].coneAxisAndLeaf.w.bitPattern, UInt32(1))
    }

    func testEmptyLightBVHFlattensToEmptyArrays() {
        let (nodes, lightToNode) = LightBVH(primitives: []).flatten(lightCount: 0)

        XCTAssertTrue(nodes.isEmpty)
        XCTAssertTrue(lightToNode.isEmpty)
    }

    func testFlattenRejectsOutOfRangeLightIndex() {
        let (nodes, lightToNode) = LightBVH(primitives: [makePrimitive(index: 5, x: 0)]).flatten(lightCount: 1)

        XCTAssertTrue(nodes.isEmpty)
        XCTAssertEqual(lightToNode, [0xFFFF_FFFF])
    }

    private func makePrimitive(index: Int, x: Float) -> LightPrimitive {
        let center = simd_float3(x, 0, 0)
        return LightPrimitive(index: index,
                              bounds: LightBounds(min: center - simd_float3(repeating: 0.1),
                                                  max: center + simd_float3(repeating: 0.1)),
                              cone: .entireSphere,
                              flux: 1,
                              centroid: center)
    }
}
