import XCTest
import Foundation
@testable import mac_pbrt

final class RenderTests: XCTestCase {
    func testGPUBDPTDiffuseReflectanceUnderUniformSky() throws {
        // A Lambertian surface with no other geometry reflects rho * sky radiance.
        // Depth one exercises the terminal light sample, depth two the BSDF escape.
        let scene = """
        Film "rgb" "integer xresolution" [16] "integer yresolution" [16]
        LookAt 0 0 4  0 0 0  0 1 0
        Camera "perspective" "float fov" [30]
        WorldBegin
        LightSource "infinite" "rgb L" [1 1 1]
        Material "diffuse" "rgb reflectance" [0.7 0.7 0.7]
        Shape "sphere"
        WorldEnd
        """
        let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: scene)).parse())
        for depth in [1, 2] {
            let film = Film(resolution: (16, 16), diagonal: 35, filename: "")
            let integrator = try GPUBDPTIntegrator(camera: parsed.camera,
                                                   sampler: IndependentSampler(samplesPerPixel: 256),
                                                   film: film, maxDepth: depth, diagnosticsOptions: .off)
            integrator.render(scene: parsed.scene)
            XCTAssertNil(integrator.lastRenderFailure)
            var sum = SIMD3<Float>.zero
            for y in 4..<12 {
                for x in 4..<12 {
                    sum += film.getPixel(x: x, y: y).toSIMD3()
                }
            }
            let mean = sum / 64
            for channel in 0..<3 {
                XCTAssertEqual(mean[channel], 0.7, accuracy: 0.035, "Depth \(depth), channel \(channel)")
            }
        }
    }

    func testWavefrontMixedBlackbodyLightsAtGrazingIncidence() throws {
        // Full-frame linear RGB from PBRT-v4 path at 4,096 samples per pixel.
        let references: [(String, SIMD3<Float>)] = [
            ("diffuse", SIMD3(5.3089, 2.0611, 0.4410)),
            ("coateddiffuse", SIMD3(3.1830, 1.2357, 0.2641))
        ]
        for (material, reference) in references {
            let input = """
            Film "rgb" "integer xresolution" [16] "integer yresolution" [16]
            LookAt 0 -3 1.5  0 0 0  0 1 0
            Camera "perspective" "float fov" [14]
            Integrator "bdpt" "integer maxdepth" [2]
            WorldBegin
            Material "\(material)" "rgb reflectance" [0.7 0.7 0.7]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-20 -20 0  20 -20 0  20 20 0  -20 20 0]
            AttributeBegin
            AreaLightSource "diffuse" "blackbody L" [2500] "float scale" [100]
            Shape "trianglemesh" "integer indices" [0 2 1 0 3 2] "point3 P" [1 -0.5 1.5  2 -0.5 1.5  2 0.5 1.5  1 0.5 1.5]
            AttributeEnd
            AttributeBegin
            AreaLightSource "diffuse" "blackbody L" [3500] "float scale" [30]
            Translate -1.5 0 1.5
            Shape "sphere" "float radius" [0.3]
            AttributeEnd
            """
            let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: input)).parse())
            let film = RenderConfigurationResolver.makeFilm(scene: parsed.scene, camera: parsed.camera,
                                                             resolution: (16, 16))
            let integrator = try WavefrontIntegrator(camera: parsed.camera,
                                                     sampler: IndependentSampler(samplesPerPixel: 256),
                                                     film: film, maxDepth: 2, diagnosticsOptions: .off)
            integrator.render(scene: parsed.scene, progress: nil)
            XCTAssertNil(integrator.lastRenderSetupFailure)
            let mean = film.radianceSummary().avg
            for channel in 0..<3 {
                XCTAssertEqual(mean[channel], reference[channel], accuracy: reference[channel] * 0.05,
                               "\(material), channel \(channel)")
            }
        }
    }

    func testManyTriangleEmitterMatchesTheSameEmitterAsSeparateQuads() throws {
        // An emitter of more than two triangles has one of them picked by resampling
        // (facing and distance). The estimate must stay the same as for the identical
        // box built from six two-triangle shapes, which are six lights picked directly.
        let lo = SIMD3<Float>(-0.2, -0.2, 0.4), hi = SIMD3<Float>(0.2, 0.2, 0.8)
        let corners: [SIMD3<Float>] = [
            SIMD3(lo.x, lo.y, lo.z), SIMD3(hi.x, lo.y, lo.z), SIMD3(hi.x, hi.y, lo.z), SIMD3(lo.x, hi.y, lo.z),
            SIMD3(lo.x, lo.y, hi.z), SIMD3(hi.x, lo.y, hi.z), SIMD3(hi.x, hi.y, hi.z), SIMD3(lo.x, hi.y, hi.z)
        ]
        // Outward-facing faces, counter-clockwise seen from outside.
        let faces: [[Int]] = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [3, 7, 6, 2], [0, 4, 7, 3], [1, 2, 6, 5]]
        func points(_ indices: [Int]) -> String {
            indices.map { "\(corners[$0].x) \(corners[$0].y) \(corners[$0].z)" }.joined(separator: "  ")
        }
        let oneMesh = "Shape \"trianglemesh\" \"integer indices\" ["
            + faces.map { "\($0[0]) \($0[1]) \($0[2]) \($0[0]) \($0[2]) \($0[3])" }.joined(separator: " ")
            + "] \"point3 P\" [\(points(Array(0..<8)))]"
        let sixQuads = faces.map {
            "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [\(points($0))]"
        }.joined(separator: "\n")

        func mean(_ emitter: String) throws -> SIMD3<Float> {
            let input = """
            Film "rgb" "integer xresolution" [16] "integer yresolution" [16]
            LookAt 0 -3 1.5  0 0 0.3  0 0 1
            Camera "perspective" "float fov" [40]
            Integrator "volpath" "integer maxdepth" [2]
            WorldBegin
            Material "diffuse" "rgb reflectance" [0.7 0.7 0.7]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-20 -20 0  20 -20 0  20 20 0  -20 20 0]
            AttributeBegin
            AreaLightSource "diffuse" "rgb L" [10 10 10]
            \(emitter)
            AttributeEnd
            """
            let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: input)).parse())
            let film = RenderConfigurationResolver.makeFilm(scene: parsed.scene, camera: parsed.camera,
                                                             resolution: (16, 16))
            let integrator = try WavefrontIntegrator(camera: parsed.camera,
                                                     sampler: IndependentSampler(samplesPerPixel: 256),
                                                     film: film, maxDepth: 2, diagnosticsOptions: .off)
            integrator.render(scene: parsed.scene, progress: nil)
            XCTAssertNil(integrator.lastRenderSetupFailure)
            return film.radianceSummary().avg
        }
        let resampled = try mean(oneMesh)
        let direct = try mean(sixQuads)
        XCTAssertGreaterThan(direct.x, 0.05, "The box must light the floor")
        for channel in 0..<3 {
            XCTAssertEqual(resampled[channel], direct[channel], accuracy: direct[channel] * 0.02,
                           "channel \(channel)")
        }
    }

    func testCheckedInRenderFixtureProducesNonBlackImage() throws {
        let url = fixtureURL("direct_red_sphere.pbrt")
        let lexer = try PBRTLexer(contentsOf: url)
        let parser = PBRTParser(lexer: lexer)

        guard let parsed = parser.parse() else {
            XCTFail("Failed to parse scene")
            return
        }
        if let agg = parsed.scene.aggregate as? BVHAccel {
            XCTAssertGreaterThan(agg.primitives.count, 0)
        } else if let agg = parsed.scene.aggregate as? SimpleAggregate {
            XCTAssertGreaterThan(agg.primitives.count, 0)
        }
        let res = RenderConfigurationResolver.cameraFullResolution(parsed.camera, fallback: (16, 16))
        let film = RenderConfigurationResolver.makeFilm(scene: parsed.scene,
                                                        camera: parsed.camera,
                                                        resolution: res)
        let sampler = IndependentSampler(samplesPerPixel: 4)
        let integrator = SimplePathIntegrator(camera: parsed.camera,
                                              sampler: sampler,
                                              film: film,
                                              maxDepth: parsed.scene.maxDepth,
                                              sampleLights: parsed.scene.simplePathSettings.sampleLights,
                                              sampleBSDF: parsed.scene.simplePathSettings.sampleBSDF)

        integrator.render(scene: parsed.scene) { p in }

        let summary = film.radianceSummary()
        XCTAssertGreaterThan(summary.nonZeroPixels, 0, "Checked-in render fixture produced a completely black image.")
        XCTAssertGreaterThan(summary.avg.x + summary.avg.y + summary.avg.z, 0)
    }

    private func fixtureURL(_ filename: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/render")
            .appendingPathComponent(filename)
    }

    func testMeshAndCurveInputValidationMatchesPBRT() throws {
        func shapes(_ body: String) throws -> (meshes: [TriangleMesh], curves: [Curve]) {
            let scene = """
            Film "rgb" "integer xresolution" [8] "integer yresolution" [8]
            Camera "perspective"
            WorldBegin
            \(body)
            WorldEnd
            """
            let parsed = try XCTUnwrap(PBRTParser(lexer: PBRTLexer(string: scene)).parse())
            var meshes: [TriangleMesh] = []
            var curves: [Curve] = []
            func visit(_ primitive: Primitive) {
                if let aggregate = primitive as? SimpleAggregate {
                    aggregate.primitives.forEach(visit)
                } else if let bvh = primitive as? BVHAccel {
                    bvh.primitives.forEach(visit)
                } else if let mesh = primitive as? MeshPrimitive {
                    meshes.append(mesh.mesh)
                } else if let geometric = primitive as? GeometricPrimitive, let curve = geometric.shape as? Curve {
                    curves.append(curve)
                }
            }
            visit(parsed.scene.aggregate)
            return (meshes, curves)
        }
        let quad = "\"point3 P\" [0 0 0  1 0 0  1 1 0  0 1 0]"

        // Triangle::CreateMesh: excess indices are dropped, not the mesh.
        let excess = try shapes("Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2] \(quad)")
        XCTAssertEqual(excess.meshes.map(\.nTriangles), [1])

        // "N" and "uv" whose count differs from "P" are discarded.
        let badNormals = try shapes("Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \(quad) \"normal N\" [0 0 1  0 0 1] \"point2 uv\" [0 0  1 0  1 1  0 1]")
        XCTAssertEqual(badNormals.meshes.count, 1)
        XCTAssertNil(badNormals.meshes.first?.n)
        XCTAssertEqual(badNormals.meshes.first?.uv?.count, 4)
        let badUVs = try shapes("Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \(quad) \"normal N\" [0 0 1  0 0 1  0 0 1  0 0 1] \"point2 uv\" [0 0  1 0  1 1]")
        XCTAssertEqual(badUVs.meshes.first?.n?.count, 4)
        XCTAssertNil(badUVs.meshes.first?.uv)

        // An index outside "P" discards the mesh.
        XCTAssertTrue(try shapes("Shape \"trianglemesh\" \"integer indices\" [0 1 7] \(quad)").meshes.isEmpty)

        // A mesh left without a complete primitive is skipped rather than handed to the
        // acceleration structure with zero triangles, which would stop the render.
        XCTAssertTrue(try shapes("Shape \"trianglemesh\" \"integer indices\" [0 1] \(quad)").meshes.isEmpty)
        XCTAssertTrue(try shapes("Shape \"bilinearmesh\" \"integer indices\" [0 1 2] \(quad)").meshes.isEmpty)

        // Curve::Create: a ribbon needs one normal per segment end; other types ignore "N".
        let curveP = "\"point3 P\" [0 0 0  1 1 0  2 -1 0  3 0 0]"
        let ribbon = try shapes("Shape \"curve\" \(curveP) \"string type\" \"ribbon\" \"normal N\" [0 0 1  1 0 1]")
        XCTAssertEqual(ribbon.curves.count, 1)
        XCTAssertEqual(ribbon.curves.first?.type, "ribbon")
        XCTAssertEqual(ribbon.curves.first?.n.count, 2)
        XCTAssertTrue(try shapes("Shape \"curve\" \(curveP) \"string type\" \"ribbon\"").curves.isEmpty)
        XCTAssertTrue(try shapes("Shape \"curve\" \(curveP) \"string type\" \"ribbon\" \"normal N\" [0 0 1  1 0 1  0 1 0]").curves.isEmpty)
        let flat = try shapes("Shape \"curve\" \(curveP) \"normal N\" [0 0 1  1 0 1]")
        XCTAssertEqual(flat.curves.first?.n.count, 0)
    }

    func testTurbulenceAddsPBRTsUnresolvedOctaveTerm() {
        // pbrt-v4 Turbulence(): after the resolved octaves comes one term of the average
        // value 0.2 at the next octave's weight.
        let p = Point3f(0.3, 1.7, -2.2)
        XCTAssertEqual(turbulence(p, omega: 0.5, octaves: 0), 0.2, accuracy: 1e-6)
        let one = abs(perlinNoise(p.x, p.y, p.z))
        XCTAssertEqual(turbulence(p, omega: 0.5, octaves: 1), one + 0.5 * 0.2, accuracy: 1e-6)
    }
}
