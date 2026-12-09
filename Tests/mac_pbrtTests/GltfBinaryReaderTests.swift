import XCTest
@testable import mac_pbrt

final class GltfBinaryReaderTests: XCTestCase {
    func testOnlyActiveTextureBindingsShareTheirEmbeddedSource() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/gltf/embedded-base-color.gltf")
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        // The second active binding uses a different sampler for the same image.
        document["textures"] = [["source": 0], ["source": 0, "sampler": 0], ["source": 0]]
        document["samplers"] = [["wrapS": 33071, "wrapT": 33071]]
        var materials = try XCTUnwrap(document["materials"] as? [[String: Any]])
        materials[0]["normalTexture"] = ["index": 1]
        materials.append(["emissiveTexture": ["index": 2]])
        document["materials"] = materials
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gltf")
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONSerialization.data(withJSONObject: document).write(to: file)
        let bindings = try GltfImporter(url: file, targetResolution: (16, 16)).load().rayLoomScene.textures
        XCTAssertEqual(bindings.count, 3)
        let first = try XCTUnwrap(bindings[0].embeddedImageData)
        let second = try XCTUnwrap(bindings[1].embeddedImageData)
        first.withUnsafeBytes { a in
            second.withUnsafeBytes { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }
        XCTAssertEqual(bindings[1].wrapS, 33071)
        XCTAssertNil(bindings[2].embeddedImageData)
    }

    func testEmbeddedBaseColorUsesLinearFactorAndAuthoredCoordinates() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/gltf/embedded-base-color.gltf")
        let scene = try GltfImporter(url: url, targetResolution: (16, 16)).load().pbrtScene
        let tree = try XCTUnwrap(scene.aggregate as? BVHAccel)
        let primitive = try XCTUnwrap(tree.primitives.first as? MeshPrimitive)
        let uv = try XCTUnwrap(primitive.mesh.uv)
        XCTAssertEqual(uv.map(\.u), [0.25, 0.75, 0.25])
        XCTAssertEqual(uv.map(\.v), [0.875, 0.875, 0.125])
        let material = try XCTUnwrap(primitive.material as? PlasticMaterial)
        let si = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(0,0,1),
                                    uv: uv[0], dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0),
                                    dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
        let rgb = material.kd.evaluate(si: si).toSIMD3()
        XCTAssertEqual(rgb.x, 0.25, accuracy: 1e-5)
        XCTAssertEqual(rgb.y, 0, accuracy: 1e-5)
        XCTAssertEqual(rgb.z, 0, accuracy: 1e-5)
    }

    func testOnlySelectedSceneContributesGeometryAndCamera() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gltf")
        defer { try? FileManager.default.removeItem(at: url) }
        let json = """
        {"asset":{"version":"2.0"},"scene":1,"scenes":[{"nodes":[0]},{"nodes":[1]}],
         "nodes":[{"mesh":1,"camera":0},{"children":[2],"translation":[20,0,0]},{"mesh":0,"camera":0}],
         "cameras":[{"type":"perspective","perspective":{"yfov":0.8,"znear":0.1}}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]},{"primitives":[{"attributes":{"POSITION":0}}]}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}],
         "bufferViews":[{"buffer":0,"byteLength":36}],
         "buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}]}
        """
        try json.write(to: url, atomically: true, encoding: .utf8)
        let result = try GltfImporter(url: url, targetResolution: (16, 16)).load()
        XCTAssertEqual(result.pbrtScene.worldBound().pMin.x, 20, accuracy: 1e-5)
        XCTAssertEqual(result.camera.cameraToWorld.m.m[0][3], 20, accuracy: 1e-5)
        XCTAssertTrue(result.rayLoomScene.meshes[1].primitives.isEmpty)
        let center = result.camera.generateRay(sample: CameraSample(pFilm: Point3f(8, 8, 0))).ray
        let right = result.camera.generateRay(sample: CameraSample(pFilm: Point3f(12, 8, 0))).ray
        XCTAssertEqual(center.d.z, -1, accuracy: 1e-5)
        XCTAssertGreaterThan(right.d.x, center.d.x)
    }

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
