import XCTest
@testable import mac_pbrt

final class VectorTests: XCTestCase {
    func testVectorSubscriptReturnsExpectedComponents() {
        let v = Vector3f(10, 20, 30)

        XCTAssertEqual(v[0], 10)
        XCTAssertEqual(v[1], 20)
        XCTAssertEqual(v[2], 30)
    }

    func testVectorSubscriptClampsInvalidIndices() {
        let v = Vector3f(10, 20, 30)

        XCTAssertEqual(v[-1], 10)
        XCTAssertEqual(v[3], 30)
    }
}
