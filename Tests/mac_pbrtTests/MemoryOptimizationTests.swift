import XCTest
import Metal
import simd
import zlib
@testable import mac_pbrt

final class MemoryOptimizationTests: XCTestCase {
    func testSpectralTablesKeepEachFilmsSensorParametersPrivate() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        func buffer(limit: Float) throws -> MTLBuffer {
            try XCTUnwrap(WavefrontIntegrator.loadRGB2SpecBuffer(
                device: device, cameraExposureTime: nil,
                sensorSettings: FilmSensorSettings(maxComponentValue: limit), writeDiagnostics: false))
        }
        let first = try buffer(limit: 4)
        let second = try buffer(limit: 12)
        let index = WavefrontIntegrator.sensorParamBase + WavefrontIntegrator.sensorMaxComponentOffset
        XCTAssertEqual(first.contents().assumingMemoryBound(to: Float.self)[index], 4)
        XCTAssertEqual(second.contents().assumingMemoryBound(to: Float.self)[index], 12)
    }

    func testEnvironmentImagesKeepSeparateTexturesAndCDFs() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/environment")
        let scene = """
        Film "rgb" "integer xresolution" [4] "integer yresolution" [4]
        Camera "perspective"
        WorldBegin
        LightSource "infinite" "string filename" ["\(fixtures.appendingPathComponent("gradient-8.exr").path)"]
        LightSource "infinite" "rgb L" [1 1 1]
        LightSource "infinite" "string filename" ["\(fixtures.appendingPathComponent("gradient-32.exr").path)"]
        Shape "sphere"
        WorldEnd
        """
        let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: scene)).parse())
        let renderer = try WavefrontIntegrator(camera: parsed.camera, sampler: IndependentSampler(samplesPerPixel: 1),
                                               film: Film(resolution: (4, 4), diagonal: 35, filename: ""), maxDepth: 1)
        renderer.render(scene: parsed.scene, progress: nil, buildOnly: true)
        XCTAssertNil(renderer.lastRenderSetupFailure)
        let records = try XCTUnwrap(renderer.lightBuffer).contents().assumingMemoryBound(to: GPU_Light.self)
        XCTAssertEqual(MemoryLayout<GPU_Light>.stride, 256)
        XCTAssertEqual(MemoryLayout<GPU_EnvironmentImage>.stride, 16)
        XCTAssertEqual(records[0].environmentMapIndex, 1)
        XCTAssertEqual(records[1].environmentMapIndex, 0)
        XCTAssertGreaterThan(records[2].environmentMapIndex, 1)
        XCTAssertEqual(renderer.secondaryEnvironmentMaps.count, 1)
        XCTAssertEqual(renderer.environmentMap?.width, 8)
        XCTAssertEqual((renderer.secondaryEnvironmentMaps.first as? MTLTexture)?.width, 32)
        for index in [0, 2] {
            let image = try XCTUnwrap(parsed.scene.lights[index] as? ImageInfiniteLight)
            let slot = records[index].environmentMapIndex
            let table = try XCTUnwrap(renderer.lightBuffer).contents().assumingMemoryBound(to: GPU_EnvironmentImage.self)
            let marginalOffset: UInt32 = slot > 1 ? table[Int(slot)].marginalCDFOffset : 0
            let conditionalOffset: UInt32 = slot > 1 ? table[Int(slot)].conditionalCDFOffset : 0
            func check(_ buffer: MTLBuffer?, _ offset: UInt32, _ expected: [Float]) throws {
                let storage = try XCTUnwrap(buffer)
                XCTAssertGreaterThanOrEqual(storage.length, (Int(offset) + expected.count) * MemoryLayout<Float>.stride)
                guard storage.length >= (Int(offset) + expected.count) * MemoryLayout<Float>.stride else { return }
                let base = storage.contents().assumingMemoryBound(to: Float.self) + Int(offset)
                XCTAssertTrue(UnsafeBufferPointer(start: base, count: expected.count).elementsEqual(expected))
            }
            try check(renderer.envMapMarginalCDF, marginalOffset, image.gpuDistribution.pMarginal.cdf)
            try check(renderer.envMapConditionalCDF, conditionalOffset, image.gpuDistribution.flatConditionalCDF)
            try check(renderer.envMapCompensatedMarginalCDF, marginalOffset, image.gpuCompensatedDistribution.pMarginal.cdf)
            try check(renderer.envMapCompensatedConditionalCDF, conditionalOffset, image.gpuCompensatedDistribution.flatConditionalCDF)
        }
    }

    func testPackedFilmPreservesAllComponentsAndExplicitSpectralMetadata() {
        let film = Film(resolution: (1, 1), diagonal: 35, filename: "")
        var pixel = Spectrumf(values: [1,2,3,4])
        pixel.spectralPairs = [400, 2, 700, 1]
        film.setPixel(x: 0, y: 0, L: pixel)
        film.addPixelSample(pixelX: 0, pixelY: 0, L: Spectrumf(constant: 1), weight: 0.5)
        let result = film.getPixel(x: 0, y: 0)
        XCTAssertEqual(Array(result.values), [1.5, 2.5, 3.5, 4.5])
        XCTAssertEqual(result.spectralPairs, pixel.spectralPairs)
        film.setPixel(x: 0, y: 0, L: Spectrumf(constant: 1))
        XCTAssertNil(film.getPixel(x: 0, y: 0).spectralPairs)
        film.setPixel(x: 0, y: 0, L: pixel)
        film.clear()
        XCTAssertNil(film.getPixel(x: 0, y: 0).spectralPairs)
        XCTAssertEqual(Array(film.getPixel(x: 0, y: 0).values), [0,0,0,0])
    }

    func testDistinctSingleMeshDefinitionsRetainIdentityAcrossLoom() throws {
        let parser = PBRTParser(lexer: PBRTLexer(string: """
        WorldBegin
        ObjectBegin "left"
        Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [0 0 0 1 0 0 0 1 0]
        ObjectEnd
        ObjectBegin "right"
        Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [3 0 0 4 0 0 3 1 0]
        ObjectEnd
        ObjectInstance "left"
        ObjectInstance "right"
        ObjectInstance "left"
        WorldEnd
        """))
        _ = try XCTUnwrap(parser.parse())
        let restored = try LoomReader(data: LoomWriter(builder: parser.builder, state: parser.builder.state).write()).read()
        for builder in [parser.builder, restored.builder] {
            let instances = builder.primitives.compactMap { $0 as? InstancePrimitive }
            XCTAssertEqual(instances.count, 3)
            guard instances.count == 3 else { return }
            XCTAssertTrue(instances[0].definition === instances[2].definition)
            XCTAssertFalse(instances[0].definition === instances[1].definition)
            XCTAssertEqual(instances.map { $0.bounds().pMin.x }, [0, 3, 0])
        }
    }

    func testTransformedMeshBoundsEncloseVertices() {
        let mesh = TriangleMesh(nTriangles: 1, nVertices: 3, vertexIndices: [0,1,2],
                                p: [Point3f(-2,3,7), Point3f(4,1,-1), Point3f(0,-5,2)])
        let transform = Transform(Matrix4x4([[-1,2,0,9], [0,0,-1,2], [0,3,0,-1], [0,0,0,1]]))
        let primitive = MeshPrimitive(mesh: mesh, material: nil, objectToWorld: transform, worldToObject: transform.inverse())
        let bounds = primitive.bounds()
        for point in mesh.p { XCTAssertTrue(bounds.inside(transform.apply(point))) }
    }

    func testGzipRequiresCompleteTrailerAndAcceptsEmptyStream() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
        defer { try? FileManager.default.removeItem(at: url) }
        let empty = Data([31, 139, 8, 0, 0, 0, 0, 0, 0, 3, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        try empty.write(to: url)
        XCTAssertEqual(try decompressGZipFile(at: url), Data())
        try empty.dropLast(8).write(to: url)
        XCTAssertThrowsError(try decompressGZipFile(at: url))
    }

    func testBinaryPLYUnalignedScalarsInBothByteOrders() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ply")
        defer { try? FileManager.default.removeItem(at: url) }
        for little in [true, false] {
            let order = little ? "little" : "big"
            var data = Data("""
            ply
            format binary_\(order)_endian 1.0
            element vertex 3
            property uchar tag
            property float x
            property float y
            property float z
            element face 1
            property list uchar int vertex_indices
            end_header

            """.utf8)
            func append(_ value: UInt32) {
                var bits = little ? value.littleEndian : value.bigEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
            for point in [[Float(0),0,0], [1,0,0], [0,1,0]] {
                data.append(7)
                for value in point { append(value.bitPattern) }
            }
            data.append(3)
            for index in 0..<3 { append(UInt32(index)) }
            try data.write(to: url)
            let mesh = try XCTUnwrap(PLYParser.parse(url: url))
            XCTAssertEqual(mesh.p[1].x, 1)
            XCTAssertEqual(mesh.p[2].y, 1)
            XCTAssertEqual(mesh.vertexIndices, [0, 1, 2])
            try data.dropLast().write(to: url)
            XCTAssertNil(PLYParser.parse(url: url))
        }
    }

    func testDenseCoincidentPrimitivesFitBVHLeaves() {
        let mesh = TriangleMesh(nTriangles: 1, nVertices: 3, vertexIndices: [0, 1, 2],
                                p: [Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(0, 1, 0)])
        let primitive = MeshPrimitive(mesh: mesh, material: nil, objectToWorld: Transform(), worldToObject: Transform())
        let tree = BVHAccel(primitives: Array(repeating: primitive as Primitive, count: 65536))
        XCTAssertEqual(tree.primitives.count, 65536)
    }

    func testMeshTraversalMatchesTransformedTriangleAndCullsOtherFaces() throws {
        var points: [Point3f] = []
        for face in 0..<128 {
            let x = Float(face * 2)
            points += [Point3f(x, 0, 0), Point3f(x + 1, 0, 0), Point3f(x, 1, 0)]
        }
        let mesh = TriangleMesh(nTriangles: 128, nVertices: points.count, vertexIndices: Array(points.indices), p: points)
        let transform = Transform.translate(Vector3f(5, 0, 2)) * Transform.scale(2, 1, 3)
        let primitive = MeshPrimitive(mesh: mesh, material: nil, objectToWorld: transform, worldToObject: transform.inverse())
        let ray = Ray(o: Point3f(5.5, 0.25, 8), d: Vector3f(0, 0, -1))
        let hit = try XCTUnwrap(primitive.intersect(ray: ray))
        let triangle = Triangle(objectToWorld: transform, worldToObject: transform.inverse(),
                                reverseOrientation: false, mesh: mesh, triangleIndex: 0)
        let expected = try XCTUnwrap(triangle.intersect(ray: ray))
        XCTAssertEqual(hit.tHit, expected.tHit)
        XCTAssertEqual(hit.si.uv.u, expected.si.uv.u)
        var candidates = 0
        mesh.visitCandidateFaces(ray: transform.inverse().apply(ray)) { _ in candidates += 1 }
        XCTAssertLessThanOrEqual(candidates, 8)
    }

    func testSwiftAndMetalTransportLayoutsAgree() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var header = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/ShaderTypes.h")
        header = header.replacingOccurrences(of: "#include <simd/simd.h>", with: "#include <metal_stdlib>\nusing namespace metal;")
        header = header.replacingOccurrences(of: "simd_", with: "")
        var expressions: [String] = ["sizeof(GPU_Medium)", "__builtin_offsetof(GPU_Medium, mediumToTemperature)"]
        var expected: [Int] = [MemoryLayout<GPU_Medium>.stride, try XCTUnwrap(MemoryLayout<GPU_Medium>.offset(of: \.mediumToTemperature))]
        expressions.append("sizeof(GPU_Ray)")
        expected.append(MemoryLayout<GPU_Ray>.stride)
        expressions.append("__builtin_offsetof(GPU_Ray, origin)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.origin)))
        expressions.append("__builtin_offsetof(GPU_Ray, direction)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.direction)))
        expressions.append("__builtin_offsetof(GPU_Ray, prevSurfacePoint)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.prevSurfacePoint)))
        expressions.append("__builtin_offsetof(GPU_Ray, throughput)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.throughput)))
        expressions.append("__builtin_offsetof(GPU_Ray, prevSurfaceNormal)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.prevSurfaceNormal)))
        expressions.append("__builtin_offsetof(GPU_Ray, prevRU)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.prevRU)))
        expressions.append("__builtin_offsetof(GPU_Ray, prevRL)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.prevRL)))
        expressions.append("__builtin_offsetof(GPU_Ray, lambda)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.lambda)))
        expressions.append("__builtin_offsetof(GPU_Ray, tMax)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.tMax)))
        expressions.append("__builtin_offsetof(GPU_Ray, active)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.active)))
        expressions.append("__builtin_offsetof(GPU_Ray, anyNonSpecularBounces)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.anyNonSpecularBounces)))
        expressions.append("__builtin_offsetof(GPU_Ray, lastSpecularBounce)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.lastSpecularBounce)))
        expressions.append("__builtin_offsetof(GPU_Ray, mediumIndex)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.mediumIndex)))
        expressions.append("__builtin_offsetof(GPU_Ray, etaScale)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.etaScale)))
        expressions.append("__builtin_offsetof(GPU_Ray, renderOptions)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.renderOptions)))
        expressions.append("__builtin_offsetof(GPU_Ray, rngSeed)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_Ray>.offset(of: \.rngSeed)))
        expressions.append("sizeof(GPU_ShadowRay)")
        expected.append(MemoryLayout<GPU_ShadowRay>.stride)
        expressions.append("__builtin_offsetof(GPU_ShadowRay, origin)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.origin)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, direction)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.direction)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, contribution)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.contribution)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, r_u)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.r_u)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, r_l)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.r_l)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, lambda)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.lambda)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, maxDistance)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.maxDistance)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, pixelIndex)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.pixelIndex)))
        expressions.append("__builtin_offsetof(GPU_ShadowRay, mediumIndex)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_ShadowRay>.offset(of: \.mediumIndex)))
        expressions.append("sizeof(GPU_SPPMVisiblePoint)")
        expected.append(MemoryLayout<GPU_SPPMVisiblePoint>.stride)
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, position)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.position)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, normal)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.normal)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, geomNormal)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.geomNormal)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, wo)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.wo)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, throughput)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.throughput)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, lambda)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.lambda)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, tau)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.tau)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, searchRadius)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.searchRadius)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, N)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.N)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, geomPad)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.geomPad)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, M)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.M)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, materialIndex)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.materialIndex)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, valid)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.valid)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, uv)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.uv)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, phi_x)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.phi_x)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, phi_y)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.phi_y)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, phi_z)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.phi_z)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, phi_w)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.phi_w)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, mediumIndex)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.mediumIndex)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, cameraPdfFwd)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.cameraPdfFwd)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, cameraPdfRev)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.cameraPdfRev)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, cameraMisPrefix)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.cameraMisPrefix)))
        expressions.append("__builtin_offsetof(GPU_SPPMVisiblePoint, cameraDepth)")
        expected.append(try XCTUnwrap(MemoryLayout<GPU_SPPMVisiblePoint>.offset(of: \.cameraDepth)))
        let assignments = expressions.enumerated().map { "out[\($0.offset)] = \($0.element);" }.joined(separator: "\n")
        let source = header + "\nkernel void checkLayout(device uint *out [[buffer(0)]]) {\n" + assignments + "\n}"
        let library = try device.makeLibrary(source: source, options: nil)
        let pipeline = try device.makeComputePipelineState(function: XCTUnwrap(library.makeFunction(name: "checkLayout")))
        let output = try XCTUnwrap(device.makeBuffer(length: expected.count * 4, options: .storageModeShared))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(output, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        let actual = output.contents().assumingMemoryBound(to: UInt32.self)
        for i in expected.indices { XCTAssertEqual(Int(actual[i]), expected[i], expressions[i]) }
    }

    func testUnterminatedArraysAreRejected() {
        for parameter in ["integer indices", "float roughness", "point3 P", "normal N", "point2 uv", "rgb reflectance", "string filename", "spectrum eta", "blackbody L", "bool twosided"] {
            let parser = PBRTParser(lexer: PBRTLexer(string: "WorldBegin Material \"diffuse\" \"\(parameter)\" [1 2"))
            XCTAssertNil(parser.parse(), parameter)
            XCTAssertTrue(parser.hadParseError, parameter)
        }
    }

    func testMappedGzipSurvivesTemporaryFileRemoval() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
        let gz = try XCTUnwrap(gzopen(url.path, "wb"))
        original.withUnsafeBytes { bytes in
            XCTAssertEqual(gzwrite(gz, bytes.baseAddress!, UInt32(bytes.count)), Int32(bytes.count))
        }
        XCTAssertEqual(gzclose(gz), Z_OK)
        let mapped = try loadDataFromPossiblyGzippedFile(url)
        XCTAssertEqual(mapped, original)
    }

    func testVolumeSlabsPreserveEveryVoxelIncludingLastPartialSlab() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba32Float
        descriptor.width = 256
        descriptor.height = 128
        descriptor.depth = 11
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let count = descriptor.width * descriptor.height * descriptor.depth
        XCTAssertTrue(WavefrontIntegrator.uploadVolumeSlabs(to: texture, count: count) { i in
            SIMD4<Float>(Float(i), Float(i % 101), -Float(i), 0)
        })
        var values = [SIMD4<Float>](repeating: .zero, count: count)
        values.withUnsafeMutableBytes { bytes in
            texture.getBytes(bytes.baseAddress!, bytesPerRow: descriptor.width * 16,
                             bytesPerImage: descriptor.width * descriptor.height * 16,
                             from: MTLRegionMake3D(0, 0, 0, descriptor.width, descriptor.height, descriptor.depth),
                             mipmapLevel: 0, slice: 0)
        }
        for i in values.indices {
            if values[i] != SIMD4<Float>(Float(i), Float(i % 101), -Float(i), 0) {
                XCTFail("Voxel \(i) changed")
                break
            }
        }
    }

    func testTextureSizePolicyChangesWithinOneProcess() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("test_scenes/texture_profile_test/tex_blue_checker.png").path
        let text = """
        Film "rgb" "integer xresolution" [4] "integer yresolution" [4]
        Camera "perspective"
        WorldBegin
        Texture "paint" "spectrum" "imagemap" "string filename" ["\(path)"]
        Material "diffuse" "texture reflectance" ["paint"]
        Shape "sphere"
        WorldEnd
        """
        let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: text)).parse())
        let oldLimit = ProcessInfo.processInfo.environment["PBRT_MAX_TEXTURE_SIZE"]
        defer {
            if let oldLimit { setenv("PBRT_MAX_TEXTURE_SIZE", oldLimit, 1) }
            else { unsetenv("PBRT_MAX_TEXTURE_SIZE") }
        }
        for limit in [32, 64, 32] {
            setenv("PBRT_MAX_TEXTURE_SIZE", String(limit), 1)
            let renderer = try WavefrontIntegrator(camera: parsed.camera, sampler: IndependentSampler(samplesPerPixel: 1),
                                                   film: Film(resolution: (4, 4), diagonal: 35, filename: "unused.exr"),
                                                   maxDepth: 1)
            renderer.render(scene: parsed.scene, progress: nil, buildOnly: true)
            XCTAssertNil(renderer.lastRenderSetupFailure)
            XCTAssertEqual(renderer.textures.first?.width, limit)
        }
    }

    func testSharedMeshUploadsOnceAndKeepsInstanceTransforms() throws {
        let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: "Film \"rgb\" \"integer xresolution\" [4] \"integer yresolution\" [4] Camera \"perspective\" WorldBegin")).parse())
        let mesh = TriangleMesh(nTriangles: 1, nVertices: 3, vertexIndices: [0, 1, 2], p: [Point3f(0,0,0), Point3f(1,0,0), Point3f(0,1,0)])
        let t = Transform(Matrix4x4([[1,0,0,2],[0,1,0,0],[0,0,1,0],[0,0,0,1]]))
        let primitives: [Primitive] = [
            MeshPrimitive(mesh: mesh, material: nil, objectToWorld: Transform(), worldToObject: Transform()),
            MeshPrimitive(mesh: mesh, material: nil, objectToWorld: t, worldToObject: t.inverse())
        ]
        let scene = PBRTScene(aggregate: SimpleAggregate(primitives: primitives), lights: [])
        let film = Film(resolution: (4,4), diagonal: 35, filename: "unused.exr")
        let renderer = try WavefrontIntegrator(camera: parsed.camera, sampler: IndependentSampler(samplesPerPixel: 1), film: film, maxDepth: 1)
        renderer.render(scene: scene, progress: nil, buildOnly: true)
        XCTAssertNil(renderer.lastRenderSetupFailure)
        XCTAssertEqual(renderer.vertexBuffer?.length, 3 * MemoryLayout<Point3f>.stride)
        XCTAssertEqual(renderer.indexBuffer?.length, 3 * MemoryLayout<UInt32>.stride)
        XCTAssertEqual(renderer.primitiveAccelerationStructures.count, 2)
        XCTAssertTrue(renderer.primitiveAccelerationStructures[0] === renderer.primitiveAccelerationStructures[1])
        let instances = try XCTUnwrap(renderer.instanceDataBuffer).contents().assumingMemoryBound(to: GPU_InstanceData.self)
        XCTAssertEqual(instances[0].vertexOffset, instances[1].vertexOffset)
        XCTAssertEqual(instances[1].objectToWorld.columns.3.x, 2)

        // A shared mesh used by separate area lights needs separate triangle
        // ranges: emissive-hit MIS looks up the light by that range.
        let material = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: Float(0)))
        let emitterScene = PBRTScene(aggregate: SimpleAggregate(primitives: [
            MeshPrimitive(mesh: mesh, material: material, objectToWorld: Transform(), worldToObject: Transform(), areaLightEmission: Spectrumf(constant: 1)),
            MeshPrimitive(mesh: mesh, material: material, objectToWorld: t, worldToObject: t.inverse(), areaLightEmission: Spectrumf(constant: 2))
        ]), lights: [])
        let emitterRenderer = try WavefrontIntegrator(camera: parsed.camera, sampler: IndependentSampler(samplesPerPixel: 1), film: film, maxDepth: 1)
        emitterRenderer.render(scene: emitterScene, progress: nil, buildOnly: true)
        XCTAssertNil(emitterRenderer.lastRenderSetupFailure)
        XCTAssertEqual(emitterRenderer.vertexBuffer?.length, 6 * MemoryLayout<Point3f>.stride)
        XCTAssertEqual(emitterRenderer.emissiveTriangleCount, 2)
        let map = try XCTUnwrap(emitterRenderer.emissivePrimitiveToLightIndexBuffer).contents().assumingMemoryBound(to: Int32.self)
        XCTAssertNotEqual(map[0], map[1])
    }
}
