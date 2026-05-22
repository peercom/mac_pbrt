import XCTest
@testable import mac_pbrt

final class GltfBinaryReaderTests: XCTestCase {
    func testImporterReportsInvalidOptionalReferencesWithoutForceUnwraps() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid_optional_refs_\(UUID().uuidString).gltf")
        let json = """
        {
          "asset": { "version": "2.0" },
          "scene": 0,
          "scenes": [{ "nodes": [0] }],
          "nodes": [{
            "extensions": {
              "KHR_lights_punctual": { "light": 3 }
            }
          }],
          "textures": [{ "sampler": 2 }]
        }
        """
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try GltfImporter(url: url, targetResolution: (x: 16, y: 16)).load()
        let warningMessages = result.report.warnings.map(\.message)

        XCTAssertTrue(warningMessages.contains("Node 0 references invalid KHR_lights_punctual light index 3."))
        XCTAssertTrue(warningMessages.contains("Texture 0 references missing sampler 2."))
        XCTAssertTrue(warningMessages.contains("glTF scene had no renderable primitives; inserted fallback sphere."))
    }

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

    func testBufferResolverRejectsNegativeAccessorCount() throws {
        let resolver = try makeResolver(buffer: Data([0, 1]), byteStride: nil, accessorCount: -1)

        XCTAssertThrowsError(try resolver.decodeIndices(accessorIndex: 0)) { error in
            XCTAssertTrue(error is GltfBufferResolverError)
        }
    }

    func testBufferResolverAppliesSparseVec3AccessorWithoutBaseBufferView() throws {
        let resolver = try makeSparseVec3Resolver(sparseIndex: 1)

        let values = try resolver.decodeVec3(accessorIndex: 0)

        XCTAssertEqual(values.count, 3)
        XCTAssertEqual(values[0], .zero)
        XCTAssertEqual(values[1], SIMD3<Float>(1, 2, 3))
        XCTAssertEqual(values[2], .zero)
    }

    func testBufferResolverRejectsSparseIndexOutsideAccessorCount() throws {
        let resolver = try makeSparseVec3Resolver(sparseIndex: 3)

        XCTAssertThrowsError(try resolver.decodeVec3(accessorIndex: 0)) { error in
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

    private func makeSparseVec3Resolver(sparseIndex: UInt16) throws -> GltfBufferResolver {
        var buffer = Data()
        appendLE(sparseIndex, to: &buffer)
        appendLE(Float(1), to: &buffer)
        appendLE(Float(2), to: &buffer)
        appendLE(Float(3), to: &buffer)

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
                GltfAccessorDef(bufferView: nil,
                                byteOffset: nil,
                                componentType: 5126,
                                normalized: nil,
                                count: 3,
                                type: "VEC3",
                                max: nil,
                                min: nil,
                                sparse: GltfAccessorSparseDef(
                                    count: 1,
                                    indices: GltfAccessorSparseIndicesDef(bufferView: 0,
                                                                          byteOffset: nil,
                                                                          componentType: 5123),
                                    values: GltfAccessorSparseValuesDef(bufferView: 1,
                                                                        byteOffset: nil)))
            ],
            bufferViews: [
                GltfBufferViewDef(buffer: 0,
                                  byteOffset: 0,
                                  byteLength: 2,
                                  byteStride: nil,
                                  target: nil,
                                  name: nil),
                GltfBufferViewDef(buffer: 0,
                                  byteOffset: 2,
                                  byteLength: 3 * MemoryLayout<Float>.stride,
                                  byteStride: nil,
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

    private func appendLE(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private func appendLE(_ value: Float, to data: inout Data) {
        var little = value.bitPattern.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
