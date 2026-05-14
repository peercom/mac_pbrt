import XCTest
@testable import mac_pbrt

final class MetalContextTests: XCTestCase {
    func testSharedReturnsCachedContextWhenMetalIsAvailable() throws {
        do {
            let first = try MetalContext.shared()
            let second = try MetalContext.shared()

            XCTAssertTrue(first === second)
        } catch MetalContext.Error.unsupportedGPU {
            throw XCTSkip("Metal is unavailable on this test host.")
        } catch MetalContext.Error.libraryUnavailable {
            throw XCTSkip("Metal shader library is unavailable in this test configuration.")
        }
    }
}
