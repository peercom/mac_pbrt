import XCTest
@testable import mac_pbrt

final class GltfBinaryReaderTests: XCTestCase {
    func testGlbReaderRejectsMalformedChunkInsteadOfForceLoadingPointer() {
        var data = Data()
        appendLE(UInt32(0x46546C67), to: &data)
        appendLE(UInt32(2), to: &data)
        appendLE(UInt32(20), to: &data)
        appendLE(UInt32(128), to: &data)
        appendLE(UInt32(0x4E4F534A), to: &data)

        XCTAssertThrowsError(try GlbReader.read(data: data)) { error in
            XCTAssertTrue(error is GlbReaderError)
        }
    }

    func testBufferResolverRejectsAccessorPastBufferViewBounds() throws {
        let resolver = try makeResolver(buffer: Data([0, 1]), byteStride: nil, accessorCount: 2)

        XCTAssertThrowsError(try resolver.decodeIndices(accessorIndex: 0)) { error in
            XCTAssertTrue(error is GltfBufferResolverError)
        }
    }

    func testBufferResolverRejectsAccessorStrideOverflow() throws {
        let resolver = try makeResolver(buffer: Data([0, 1]), byteStride: Int.max, accessorCount: 2)

        XCTAssertThrowsError(try resolver.decodeIndices(accessorIndex: 0)) { error in
            XCTAssertTrue(error is GltfBufferResolverError)
        }
    }

    private func makeResolver(buffer: Data, byteStride: Int?, accessorCount: Int) throws -> GltfBufferResolver {
        let document = GltfDocument(
            asset: GltfAsset(version: "2.0", generator: nil),
            scene: nil,
            scenes: nil,
            nodes: nil,
            meshes: nil,
            materials: nil,
            textures: nil,
            images: nil,
            samplers: nil,
            accessors: [
                GltfAccessorDef(bufferView: 0,
                                byteOffset: 0,
                                componentType: 5123,
                                normalized: nil,
                                count: accessorCount,
                                type: "SCALAR",
                                max: nil,
                                min: nil,
                                sparse: nil)
            ],
            bufferViews: [
                GltfBufferViewDef(buffer: 0,
                                  byteOffset: 0,
                                  byteLength: buffer.count,
                                  byteStride: byteStride,
                                  target: nil,
                                  name: nil)
            ],
            buffers: [
                GltfBufferDef(byteLength: buffer.count,
                              uri: "data:application/octet-stream;base64,\(buffer.base64EncodedString())",
                              name: nil)
            ],
            cameras: nil,
            extensions: nil,
            extensionsUsed: nil,
            extensionsRequired: nil,
            animations: nil,
            skins: nil
        )
        let resolver = GltfBufferResolver(document: document,
                                          baseURL: FileManager.default.temporaryDirectory,
                                          glbBinChunk: nil)
        var report = ImportReport()
        try resolver.loadAllBuffers(report: &report, sourceURL: nil)
        return resolver
    }

    private func appendLE(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
