import XCTest
@testable import mac_pbrt

final class WavefrontBindingIndicesTests: XCTestCase {
    private func assertBinding(_ bindings: [String: Int],
                               _ argumentName: String,
                               _ expectedIndex: Int,
                               file: StaticString = #filePath,
                               line: UInt = #line) {
        XCTAssertEqual(bindings[argumentName], expectedIndex, "\(argumentName) binding mismatch", file: file, line: line)
    }

    private func assertBindings(_ bindings: [String: Int],
                                _ expected: [(String, Int)],
                                file: StaticString = #filePath,
                                line: UInt = #line) {
        for (argumentName, expectedIndex) in expected {
            assertBinding(bindings, argumentName, expectedIndex, file: file, line: line)
        }
    }

    func testWavefrontKernelNamesExistInShaderSources() throws {
        let kernels = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let layeredBSDF = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsLayeredBSDF.metalh")
        let measuredBRDF = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsMeasuredBRDF.metalh")
        let shaderSources = [kernels, layeredBSDF, measuredBRDF].joined(separator: "\n")
        let names = [
            WavefrontKernelNames.generateRays,
            WavefrontKernelNames.compactActiveRays,
            WavefrontKernelNames.intersectRaysQueued,
            WavefrontKernelNames.capturePrimaryAOV,
            WavefrontKernelNames.compactMediumRays,
            WavefrontKernelNames.processMediumRaysQueued,
            WavefrontKernelNames.continueNullBoundaryHits,
            WavefrontKernelNames.handleEscapedRaysQueued,
            WavefrontKernelNames.handleEmissiveHitsQueued,
            WavefrontKernelNames.compactSurfaceHits,
            WavefrontKernelNames.shadeSurfaceMatte,
            WavefrontKernelNames.shadeSurfaceMirror,
            WavefrontKernelNames.shadeSurfaceGlass,
            WavefrontKernelNames.shadeSurfaceMetal,
            WavefrontKernelNames.shadeSurfacePlasticCoated,
            WavefrontKernelNames.shadeSurfaceHair,
            WavefrontKernelNames.shadeSurfaceMeasured,
            WavefrontKernelNames.traceShadowRaysQueued,
            WavefrontKernelNames.applyShadowMediumTransmittanceQueued,
            WavefrontKernelNames.accumulateShadowContributionsQueued,
            WavefrontKernelNames.prepareDenoiserInput,
            WavefrontKernelNames.writeDenoiserOutput
        ]
        for name in names {
            XCTAssertTrue(shaderSources.contains("kernel void \(name)("), "Missing Metal kernel named \(name)")
        }
    }

    func testSPPMKernelNamesExistInShaderSources() throws {
        let kernels = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let names = [
            SPPMKernelNames.generateVisiblePoints,
            SPPMKernelNames.bdptConnectVisiblePoints,
            SPPMKernelNames.buildHashGrid,
            SPPMKernelNames.tracePhotons,
            SPPMKernelNames.updateStatistics,
            SPPMKernelNames.writeFilm
        ]
        for name in names {
            XCTAssertTrue(kernels.contains("kernel void \(name)("), "Missing Metal kernel named \(name)")
        }
    }

    func testWavefrontKernelBindingsMatchMetalSignatures() throws {
        let kernels = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        let measuredBRDF = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/KernelsMeasuredBRDF.metalh")

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: WavefrontKernelNames.generateRays, in: kernels),
            [
                ("rays", WavefrontRayGenerationBindings.rays),
                ("resolution", WavefrontRayGenerationBindings.resolution),
                ("sampleIndex", WavefrontRayGenerationBindings.sampleIndex),
                ("camera", WavefrontRayGenerationBindings.camera),
                ("initialMediumIndex", WavefrontRayGenerationBindings.initialMediumIndex),
                ("filterConfig", WavefrontRayGenerationBindings.filterConfig),
                ("filterMarginalCDF", WavefrontRayGenerationBindings.filterMarginalCDF),
                ("filterConditionalCDF", WavefrontRayGenerationBindings.filterConditionalCDF)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: WavefrontKernelNames.intersectRaysQueued, in: kernels),
            [
                ("rays", WavefrontQueuedIntersectionBindings.rays),
                ("hits", WavefrontQueuedIntersectionBindings.hits),
                ("activeRayIndices", WavefrontQueuedIntersectionBindings.activeRayIndices),
                ("activeRayCount", WavefrontQueuedIntersectionBindings.activeRayCount),
                ("activeRayQueueCapacity", WavefrontQueuedIntersectionBindings.activeRayQueueCapacity),
                ("accel", WavefrontQueuedIntersectionBindings.accelerationStructure),
                ("analyticShapes", WavefrontQueuedIntersectionBindings.analyticShapes),
                ("numAnalyticShapes", WavefrontQueuedIntersectionBindings.analyticShapeCount),
                ("instanceData", WavefrontQueuedIntersectionBindings.instanceData),
                ("materials", WavefrontQueuedIntersectionBindings.materials),
                ("indices", WavefrontQueuedIntersectionBindings.indices),
                ("uvs", WavefrontQueuedIntersectionBindings.uvs)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: WavefrontKernelNames.processMediumRaysQueued, in: kernels),
            [
                ("rays", WavefrontMediumProcessingBindings.rays),
                ("hits", WavefrontMediumProcessingBindings.hits),
                ("mediumRayIndices", WavefrontMediumProcessingBindings.mediumRayIndices),
                ("mediumRayCount", WavefrontMediumProcessingBindings.mediumRayCount),
                ("mediumQueueCapacity", WavefrontMediumProcessingBindings.mediumQueueCapacity),
                ("media", WavefrontMediumProcessingBindings.media),
                ("mediumSlotCount", WavefrontMediumProcessingBindings.mediumSlotCount),
                ("mediumDebugCounters", WavefrontMediumProcessingBindings.mediumDebugCounters),
                ("rgb2specData", WavefrontMediumProcessingBindings.rgb2specData),
                ("lights", WavefrontMediumProcessingBindings.lights),
                ("lightCount", WavefrontMediumProcessingBindings.lightCount),
                ("lightPMF", WavefrontMediumProcessingBindings.lightPMF),
                ("shadowRays", WavefrontMediumProcessingBindings.shadowRays),
                ("shadowRayCount", WavefrontMediumProcessingBindings.shadowRayCount),
                ("shadowQueueCapacity", WavefrontMediumProcessingBindings.shadowQueueCapacity),
                ("pathDepth", WavefrontMediumProcessingBindings.pathDepth),
                ("emissiveTriangles", WavefrontMediumProcessingBindings.emissiveTriangles),
                ("emissiveTriangleCDF", WavefrontMediumProcessingBindings.emissiveTriangleCDF),
                ("emissivePrimitiveToLightIndex", WavefrontMediumProcessingBindings.emissivePrimitiveToLightIndex),
                ("emissiveTriangleCount", WavefrontMediumProcessingBindings.emissiveTriangleCount),
                ("rngSeedBase", WavefrontMediumProcessingBindings.rngSeedBase),
                ("activeRayQueueCapacity", WavefrontMediumProcessingBindings.activeRayQueueCapacity),
                ("activeRayCount", WavefrontMediumProcessingBindings.activeRayCount),
                ("envMapMarginalCDF", WavefrontMediumProcessingBindings.envMapMarginalCDF),
                ("envMapConditionalCDF", WavefrontMediumProcessingBindings.envMapConditionalCDF),
                ("majorantGridData", WavefrontMediumProcessingBindings.majorantGridData),
                ("pixels", WavefrontMediumProcessingBindings.pixels),
                ("sampleIndex", WavefrontMediumProcessingBindings.sampleIndex),
                ("spectralMediumData", WavefrontMediumProcessingBindings.spectralMediumData)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: WavefrontKernelNames.applyShadowMediumTransmittanceQueued, in: kernels),
            [
                ("shadowRays", WavefrontShadowMediumTransmittanceBindings.shadowRays),
                ("shadowVisibility", WavefrontShadowMediumTransmittanceBindings.shadowVisibility),
                ("shadowRayCount", WavefrontShadowMediumTransmittanceBindings.shadowRayCount),
                ("shadowQueueCapacity", WavefrontShadowMediumTransmittanceBindings.shadowQueueCapacity),
                ("accel", WavefrontShadowMediumTransmittanceBindings.accelerationStructure),
                ("analyticShapes", WavefrontShadowMediumTransmittanceBindings.analyticShapes),
                ("numAnalyticShapes", WavefrontShadowMediumTransmittanceBindings.analyticShapeCount),
                ("instanceData", WavefrontShadowMediumTransmittanceBindings.instanceData),
                ("vertices", WavefrontShadowMediumTransmittanceBindings.vertices),
                ("indices", WavefrontShadowMediumTransmittanceBindings.indices),
                ("media", WavefrontShadowMediumTransmittanceBindings.media),
                ("mediumSlotCount", WavefrontShadowMediumTransmittanceBindings.mediumSlotCount),
                ("rgb2specData", WavefrontShadowMediumTransmittanceBindings.rgb2specData),
                ("majorantGridData", WavefrontShadowMediumTransmittanceBindings.majorantGridData),
                ("spectralMediumData", WavefrontShadowMediumTransmittanceBindings.spectralMediumData),
                ("rngSeedBase", WavefrontShadowMediumTransmittanceBindings.rngSeedBase),
                ("normals", WavefrontShadowMediumTransmittanceBindings.normals)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: WavefrontKernelNames.accumulateShadowContributionsQueued, in: kernels),
            [
                ("shadowRays", WavefrontShadowAccumulationBindings.shadowRays),
                ("shadowVisibility", WavefrontShadowAccumulationBindings.shadowVisibility),
                ("shadowRayCount", WavefrontShadowAccumulationBindings.shadowRayCount),
                ("shadowQueueCapacity", WavefrontShadowAccumulationBindings.shadowQueueCapacity),
                ("pixels", WavefrontShadowAccumulationBindings.pixels),
                ("rgb2specData", WavefrontShadowAccumulationBindings.rgb2specData)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: WavefrontKernelNames.shadeSurfaceMeasured, in: measuredBRDF),
            [
                ("rays", WavefrontSurfaceShadingBindings.rays),
                ("hits", WavefrontSurfaceShadingBindings.hits),
                ("pixels", WavefrontSurfaceShadingBindings.pixels),
                ("lightPMF", WavefrontSurfaceShadingBindings.lightPMF),
                ("vertices", WavefrontSurfaceShadingBindings.vertices),
                ("indices", WavefrontSurfaceShadingBindings.indices),
                ("sampleIndex", WavefrontSurfaceShadingBindings.sampleIndex),
                ("lights", WavefrontSurfaceShadingBindings.lights),
                ("lightCount", WavefrontSurfaceShadingBindings.lightCount),
                ("materials", WavefrontSurfaceShadingBindings.materials),
                ("accel", WavefrontSurfaceShadingBindings.accelerationStructure),
                ("instanceData", WavefrontSurfaceShadingBindings.instanceData),
                ("uvs", WavefrontSurfaceShadingBindings.uvs),
                ("normals", WavefrontSurfaceShadingBindings.normals),
                ("envMapMarginalCDF", WavefrontSurfaceShadingBindings.envMapMarginalCDF),
                ("envMapConditionalCDF", WavefrontSurfaceShadingBindings.envMapConditionalCDF),
                ("emissiveTriangles", WavefrontSurfaceShadingBindings.emissiveTriangles),
                ("emissiveTriangleCount", WavefrontSurfaceShadingBindings.emissiveTriangleCount),
                ("emissiveTriangleCDF", WavefrontSurfaceShadingBindings.emissiveTriangleCDF),
                ("shadeFrame", WavefrontSurfaceShadingBindings.shadeFrame),
                ("pathDepth", WavefrontSurfaceShadingBindings.pathDepth),
                ("surfaceHitIndices", WavefrontSurfaceShadingBindings.surfaceHitIndices),
                ("surfaceHitCount", WavefrontSurfaceShadingBindings.surfaceHitCount),
                ("surfaceHitQueueCapacity", WavefrontSurfaceShadingBindings.surfaceHitQueueCapacity),
                ("shadowRays", WavefrontSurfaceShadingBindings.shadowRays),
                ("shadowRayCount", WavefrontSurfaceShadingBindings.shadowRayCount),
                ("enableQueuedShadowRays", WavefrontSurfaceShadingBindings.enableQueuedShadowRays),
                ("shadowQueueCapacity", WavefrontSurfaceShadingBindings.shadowQueueCapacity),
                ("shadowQueueOverflowCount", WavefrontSurfaceShadingBindings.shadowQueueOverflowCount),
                ("measuredBRDFData", WavefrontSurfaceShadingBindings.materialAuxiliaryData),
                ("rgb2specData", WavefrontSurfaceShadingBindings.rgb2specData)
            ]
        )
    }

    func testSPPMKernelBindingsMatchMetalSignatures() throws {
        let kernels = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: SPPMKernelNames.generateVisiblePoints, in: kernels),
            [
                ("visiblePoints", SPPMVisiblePointGenerationBindings.visiblePoints),
                ("pixels", SPPMVisiblePointGenerationBindings.pixels),
                ("resolution", SPPMVisiblePointGenerationBindings.resolution),
                ("iterationIndex", SPPMVisiblePointGenerationBindings.iterationIndex),
                ("camera", SPPMVisiblePointGenerationBindings.camera),
                ("initialRadius", SPPMVisiblePointGenerationBindings.initialRadius),
                ("materials", SPPMVisiblePointGenerationBindings.materials),
                ("accel", SPPMVisiblePointGenerationBindings.accelerationStructure),
                ("instanceData", SPPMVisiblePointGenerationBindings.instanceData),
                ("vertices", SPPMVisiblePointGenerationBindings.vertices),
                ("indices", SPPMVisiblePointGenerationBindings.indices),
                ("normals", SPPMVisiblePointGenerationBindings.normals),
                ("uvs", SPPMVisiblePointGenerationBindings.uvs),
                ("lights", SPPMVisiblePointGenerationBindings.lights),
                ("lightCount", SPPMVisiblePointGenerationBindings.lightCount),
                ("analyticShapes", SPPMVisiblePointGenerationBindings.analyticShapes),
                ("numAnalyticShapes", SPPMVisiblePointGenerationBindings.analyticShapeCount),
                ("initialMediumIndex", SPPMVisiblePointGenerationBindings.initialMediumIndex),
                ("maxDepth", SPPMVisiblePointGenerationBindings.maxDepth),
                ("rgb2specData", SPPMVisiblePointGenerationBindings.rgb2specData),
                ("envMapMarginalCDF", SPPMVisiblePointGenerationBindings.envMapMarginalCDF),
                ("envMapConditionalCDF", SPPMVisiblePointGenerationBindings.envMapConditionalCDF),
                ("lightPMF", SPPMVisiblePointGenerationBindings.lightPMF),
                ("emissiveTriangles", SPPMVisiblePointGenerationBindings.emissiveTriangles),
                ("emissiveTriangleCount", SPPMVisiblePointGenerationBindings.emissiveTriangleCount),
                ("emissiveTriangleCDF", SPPMVisiblePointGenerationBindings.emissiveTriangleCDF),
                ("media", SPPMVisiblePointGenerationBindings.media),
                ("mediumSlotCount", SPPMVisiblePointGenerationBindings.mediumSlotCount),
                ("measuredBRDFData", SPPMVisiblePointGenerationBindings.measuredBRDFData),
                ("majorantGridData", SPPMVisiblePointGenerationBindings.majorantGridData),
                ("emissivePrimitiveToLightIndex", SPPMVisiblePointGenerationBindings.emissivePrimitiveToLightIndex)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "texture", kernelName: SPPMKernelNames.generateVisiblePoints, in: kernels),
            [
                ("textures", SPPMTextureBindings.materialTextureStart),
                ("mediumTextures", SPPMTextureBindings.mediumTextureStart),
                ("envMap", SPPMTextureBindings.environmentMap)
            ]
        )

        assertBindings(
            try ShaderSourceTestSupport.argumentBindings(kind: "buffer", kernelName: SPPMKernelNames.tracePhotons, in: kernels),
            [
                ("visiblePoints", SPPMPhotonTraceBindings.visiblePoints),
                ("hashGrid", SPPMPhotonTraceBindings.hashGrid),
                ("nPixels", SPPMPhotonTraceBindings.pixelCount),
                ("gridSize", SPPMPhotonTraceBindings.gridSize),
                ("gridMin", SPPMPhotonTraceBindings.gridMin),
                ("gridScaleAndVisibility", SPPMPhotonTraceBindings.gridScaleAndVisibility),
                ("listNodes", SPPMPhotonTraceBindings.listNodePool),
                ("maxNodes", SPPMPhotonTraceBindings.maxNodes),
                ("materials", SPPMPhotonTraceBindings.materials),
                ("accel", SPPMPhotonTraceBindings.accelerationStructure),
                ("instanceData", SPPMPhotonTraceBindings.instanceData),
                ("vertices", SPPMPhotonTraceBindings.vertices),
                ("indices_buf", SPPMPhotonTraceBindings.indices),
                ("normals", SPPMPhotonTraceBindings.normals),
                ("uvs", SPPMPhotonTraceBindings.uvs),
                ("lights", SPPMPhotonTraceBindings.lights),
                ("lightCount", SPPMPhotonTraceBindings.lightCount),
                ("lightPMF", SPPMPhotonTraceBindings.lightPMF),
                ("emissiveTriangles", SPPMPhotonTraceBindings.emissiveTriangles),
                ("emissiveTriangleCount", SPPMPhotonTraceBindings.emissiveTriangleCount),
                ("emissiveTriangleCDF", SPPMPhotonTraceBindings.emissiveTriangleCDF),
                ("iterationIndex", SPPMPhotonTraceBindings.iterationIndex),
                ("maxDepth", SPPMPhotonTraceBindings.maxDepth),
                ("analyticShapes", SPPMPhotonTraceBindings.analyticShapes),
                ("numAnalyticShapes", SPPMPhotonTraceBindings.analyticShapeCount),
                ("sceneLaunch", SPPMPhotonTraceBindings.sceneLaunch),
                ("rgb2specData", SPPMPhotonTraceBindings.rgb2specData),
                ("media", SPPMPhotonTraceBindings.media),
                ("mediumSlotCount", SPPMPhotonTraceBindings.mediumSlotCount),
                ("measuredBRDFData", SPPMPhotonTraceBindings.measuredBRDFData),
                ("majorantGridData", SPPMPhotonTraceBindings.majorantGridData)
            ]
        )
    }

    func testSPPMTextureBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(SPPMTextureBindings.materialTextureStart, 0)
        XCTAssertEqual(SPPMTextureBindings.materialTextureCount, 119)
        XCTAssertEqual(SPPMTextureBindings.mediumTextureStart, 119)
        XCTAssertEqual(SPPMTextureBindings.mediumTextureCount, 8)
        XCTAssertEqual(SPPMTextureBindings.environmentMap, 127)
    }

    func testSPPMVisiblePointGenerationBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.visiblePoints, 0)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.pixels, 1)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.resolution, 2)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.iterationIndex, 3)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.camera, 4)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.initialRadius, 5)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.materials, 6)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.accelerationStructure, 7)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.instanceData, 8)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.vertices, 9)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.indices, 10)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.normals, 11)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.uvs, 12)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.lights, 13)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.lightCount, 14)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.analyticShapes, 15)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.analyticShapeCount, 16)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.initialMediumIndex, 17)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.maxDepth, 18)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.rgb2specData, 19)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.envMapMarginalCDF, 20)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.envMapConditionalCDF, 21)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.lightPMF, 22)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.emissiveTriangles, 23)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.emissiveTriangleCount, 24)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.emissiveTriangleCDF, 25)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.media, 26)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.mediumSlotCount, 27)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.measuredBRDFData, 28)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.majorantGridData, 29)
        XCTAssertEqual(SPPMVisiblePointGenerationBindings.emissivePrimitiveToLightIndex, 30)
    }

    func testSPPMBDPTVisiblePointConnectionBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.visiblePoints, 0)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.pixels, 1)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.pixelCount, 2)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.materials, 3)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.accelerationStructure, 4)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.instanceData, 5)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.vertices, 6)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.indices, 7)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.normals, 8)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.uvs, 9)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.lights, 10)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.lightCount, 11)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.lightPMF, 12)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.emissiveTriangles, 13)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.emissiveTriangleCount, 14)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.emissiveTriangleCDF, 15)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.iterationIndex, 16)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.maxDepth, 17)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.analyticShapes, 18)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.analyticShapeCount, 19)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.rgb2specData, 20)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.measuredBRDFData, 21)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.media, 22)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.mediumSlotCount, 23)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.majorantGridData, 24)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.sceneLaunch, 25)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.envMapMarginalCDF, 26)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.envMapConditionalCDF, 27)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.camera, 28)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.activeResolution, 29)
        XCTAssertEqual(SPPMBDPTVisiblePointConnectionBindings.spectralMediumData, 30)
    }

    func testSPPMHashGridAndStatisticsBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(SPPMHashGridBuildBindings.visiblePoints, 0)
        XCTAssertEqual(SPPMHashGridBuildBindings.hashGrid, 1)
        XCTAssertEqual(SPPMHashGridBuildBindings.pixelCount, 2)
        XCTAssertEqual(SPPMHashGridBuildBindings.gridSize, 3)
        XCTAssertEqual(SPPMHashGridBuildBindings.gridMin, 4)
        XCTAssertEqual(SPPMHashGridBuildBindings.inverseCellSize, 5)
        XCTAssertEqual(SPPMHashGridBuildBindings.listNodePool, 6)
        XCTAssertEqual(SPPMHashGridBuildBindings.nodeCounter, 7)
        XCTAssertEqual(SPPMHashGridBuildBindings.maxNodes, 8)

        XCTAssertEqual(SPPMStatisticsUpdateBindings.visiblePoints, 0)
        XCTAssertEqual(SPPMStatisticsUpdateBindings.pixelCount, 1)
        XCTAssertEqual(SPPMStatisticsUpdateBindings.alpha, 2)
    }

    func testSPPMPhotonTraceBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(SPPMPhotonTraceBindings.visiblePoints, 0)
        XCTAssertEqual(SPPMPhotonTraceBindings.hashGrid, 1)
        XCTAssertEqual(SPPMPhotonTraceBindings.pixelCount, 2)
        XCTAssertEqual(SPPMPhotonTraceBindings.gridSize, 3)
        XCTAssertEqual(SPPMPhotonTraceBindings.gridMin, 4)
        XCTAssertEqual(SPPMPhotonTraceBindings.gridScaleAndVisibility, 5)
        XCTAssertEqual(SPPMPhotonTraceBindings.listNodePool, 6)
        XCTAssertEqual(SPPMPhotonTraceBindings.maxNodes, 7)
        XCTAssertEqual(SPPMPhotonTraceBindings.materials, 8)
        XCTAssertEqual(SPPMPhotonTraceBindings.accelerationStructure, 9)
        XCTAssertEqual(SPPMPhotonTraceBindings.instanceData, 10)
        XCTAssertEqual(SPPMPhotonTraceBindings.vertices, 11)
        XCTAssertEqual(SPPMPhotonTraceBindings.indices, 12)
        XCTAssertEqual(SPPMPhotonTraceBindings.normals, 13)
        XCTAssertEqual(SPPMPhotonTraceBindings.uvs, 14)
        XCTAssertEqual(SPPMPhotonTraceBindings.lights, 15)
        XCTAssertEqual(SPPMPhotonTraceBindings.lightCount, 16)
        XCTAssertEqual(SPPMPhotonTraceBindings.lightPMF, 17)
        XCTAssertEqual(SPPMPhotonTraceBindings.emissiveTriangles, 18)
        XCTAssertEqual(SPPMPhotonTraceBindings.emissiveTriangleCount, 19)
        XCTAssertEqual(SPPMPhotonTraceBindings.emissiveTriangleCDF, 20)
        XCTAssertEqual(SPPMPhotonTraceBindings.iterationIndex, 21)
        XCTAssertEqual(SPPMPhotonTraceBindings.maxDepth, 22)
        XCTAssertEqual(SPPMPhotonTraceBindings.analyticShapes, 23)
        XCTAssertEqual(SPPMPhotonTraceBindings.analyticShapeCount, 24)
        XCTAssertEqual(SPPMPhotonTraceBindings.sceneLaunch, 25)
        XCTAssertEqual(SPPMPhotonTraceBindings.rgb2specData, 26)
        XCTAssertEqual(SPPMPhotonTraceBindings.media, 27)
        XCTAssertEqual(SPPMPhotonTraceBindings.mediumSlotCount, 28)
        XCTAssertEqual(SPPMPhotonTraceBindings.measuredBRDFData, 29)
        XCTAssertEqual(SPPMPhotonTraceBindings.majorantGridData, 30)
    }

    func testRayGenerationBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontRayGenerationBindings.rays, 0)
        XCTAssertEqual(WavefrontRayGenerationBindings.resolution, 1)
        XCTAssertEqual(WavefrontRayGenerationBindings.sampleIndex, 2)
        XCTAssertEqual(WavefrontRayGenerationBindings.camera, 3)
        XCTAssertEqual(WavefrontRayGenerationBindings.initialMediumIndex, 4)
        XCTAssertEqual(WavefrontRayGenerationBindings.filterConfig, 5)
        XCTAssertEqual(WavefrontRayGenerationBindings.filterMarginalCDF, 6)
        XCTAssertEqual(WavefrontRayGenerationBindings.filterConditionalCDF, 7)
    }

    func testActiveRayCompactionBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontActiveRayCompactionBindings.rays, 0)
        XCTAssertEqual(WavefrontActiveRayCompactionBindings.resolution, 1)
        XCTAssertEqual(WavefrontActiveRayCompactionBindings.activeRayIndices, 2)
        XCTAssertEqual(WavefrontActiveRayCompactionBindings.activeRayCount, 3)
    }

    func testQueuedIntersectionBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.rays, 0)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.hits, 1)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.activeRayIndices, 2)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.activeRayCount, 3)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.activeRayQueueCapacity, 4)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.accelerationStructure, 5)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.analyticShapes, 6)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.analyticShapeCount, 7)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.instanceData, 8)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.materials, 9)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.indices, 10)
        XCTAssertEqual(WavefrontQueuedIntersectionBindings.uvs, 11)
    }

    func testMediumRayCompactionBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontMediumRayCompactionBindings.rays, 0)
        XCTAssertEqual(WavefrontMediumRayCompactionBindings.activeRayIndices, 1)
        XCTAssertEqual(WavefrontMediumRayCompactionBindings.activeRayCount, 2)
        XCTAssertEqual(WavefrontMediumRayCompactionBindings.mediumRayIndices, 3)
        XCTAssertEqual(WavefrontMediumRayCompactionBindings.mediumRayCount, 4)
        XCTAssertEqual(WavefrontMediumRayCompactionBindings.activeRayQueueCapacity, 5)
    }

    func testNullBoundaryContinuationBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.rays, 0)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.hits, 1)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.activeRayIndices, 2)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.activeRayCount, 3)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.activeRayQueueCapacity, 4)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.instanceData, 5)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.vertices, 6)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.indices, 7)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.nullContinuationCount, 8)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.continuedRayIndices, 9)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.continuedRayCount, 10)
        XCTAssertEqual(WavefrontNullBoundaryContinuationBindings.normals, 11)
    }

    func testEscapedRayBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontEscapedRayBindings.rays, 0)
        XCTAssertEqual(WavefrontEscapedRayBindings.hits, 1)
        XCTAssertEqual(WavefrontEscapedRayBindings.pixels, 2)
        XCTAssertEqual(WavefrontEscapedRayBindings.activeRayIndices, 3)
        XCTAssertEqual(WavefrontEscapedRayBindings.activeRayCount, 4)
        XCTAssertEqual(WavefrontEscapedRayBindings.lights, 5)
        XCTAssertEqual(WavefrontEscapedRayBindings.lightCount, 6)
        XCTAssertEqual(WavefrontEscapedRayBindings.activeRayQueueCapacity, 7)
        XCTAssertEqual(WavefrontEscapedRayBindings.envMapMarginalCDF, 8)
        XCTAssertEqual(WavefrontEscapedRayBindings.envMapConditionalCDF, 9)
        XCTAssertEqual(WavefrontEscapedRayBindings.rgb2specData, 10)
        XCTAssertEqual(WavefrontEscapedRayBindings.pathDepth, 11)
        XCTAssertEqual(WavefrontEscapedRayBindings.lightPMF, 12)
        XCTAssertEqual(WavefrontEscapedRayBindings.lightBVHNodes, 23)
        XCTAssertEqual(WavefrontEscapedRayBindings.lightToBVHIndex, 26)
        XCTAssertEqual(WavefrontEscapedRayBindings.environmentMapTexture, 0)
    }

    func testEmissiveHitBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontEmissiveHitBindings.rays, 0)
        XCTAssertEqual(WavefrontEmissiveHitBindings.hits, 1)
        XCTAssertEqual(WavefrontEmissiveHitBindings.pixels, 2)
        XCTAssertEqual(WavefrontEmissiveHitBindings.activeRayIndices, 3)
        XCTAssertEqual(WavefrontEmissiveHitBindings.activeRayCount, 4)
        XCTAssertEqual(WavefrontEmissiveHitBindings.materials, 5)
        XCTAssertEqual(WavefrontEmissiveHitBindings.instanceData, 6)
        XCTAssertEqual(WavefrontEmissiveHitBindings.emissiveTriangleCount, 7)
        XCTAssertEqual(WavefrontEmissiveHitBindings.activeRayQueueCapacity, 8)
        XCTAssertEqual(WavefrontEmissiveHitBindings.emissiveTriangles, 9)
        XCTAssertEqual(WavefrontEmissiveHitBindings.emissiveTriangleCDF, 10)
        XCTAssertEqual(WavefrontEmissiveHitBindings.emissivePrimitiveToLightIndex, 11)
        XCTAssertEqual(WavefrontEmissiveHitBindings.emissivePrimitiveCount, 12)
        XCTAssertEqual(WavefrontEmissiveHitBindings.rgb2specData, 13)
        XCTAssertEqual(WavefrontEmissiveHitBindings.pathDepth, 14)
        XCTAssertEqual(WavefrontEmissiveHitBindings.lights, 15)
        XCTAssertEqual(WavefrontEmissiveHitBindings.lightCount, 16)
        XCTAssertEqual(WavefrontEmissiveHitBindings.lightPMF, 17)
        XCTAssertEqual(WavefrontEmissiveHitBindings.emissiveTriangleToAreaLightIndex, 18)
        XCTAssertEqual(WavefrontEmissiveHitBindings.lightBVHNodes, 23)
        XCTAssertEqual(WavefrontEmissiveHitBindings.lightToBVHIndex, 26)
    }

    func testShadowTraceBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontShadowTraceBindings.shadowRays, 0)
        XCTAssertEqual(WavefrontShadowTraceBindings.shadowVisibility, 1)
        XCTAssertEqual(WavefrontShadowTraceBindings.shadowRayCount, 2)
        XCTAssertEqual(WavefrontShadowTraceBindings.shadowQueueCapacity, 3)
        XCTAssertEqual(WavefrontShadowTraceBindings.accelerationStructure, 4)
        XCTAssertEqual(WavefrontShadowTraceBindings.analyticShapes, 5)
        XCTAssertEqual(WavefrontShadowTraceBindings.analyticShapeCount, 6)
        XCTAssertEqual(WavefrontShadowTraceBindings.instanceData, 7)
        XCTAssertEqual(WavefrontShadowTraceBindings.materials, 8)
        XCTAssertEqual(WavefrontShadowTraceBindings.indices, 9)
        XCTAssertEqual(WavefrontShadowTraceBindings.uvs, 10)
    }

    func testShadowAccumulationBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontShadowAccumulationBindings.shadowRays, 0)
        XCTAssertEqual(WavefrontShadowAccumulationBindings.shadowVisibility, 1)
        XCTAssertEqual(WavefrontShadowAccumulationBindings.shadowRayCount, 2)
        XCTAssertEqual(WavefrontShadowAccumulationBindings.shadowQueueCapacity, 3)
        XCTAssertEqual(WavefrontShadowAccumulationBindings.pixels, 4)
        XCTAssertEqual(WavefrontShadowAccumulationBindings.rgb2specData, 5)
    }

    func testSurfaceHitCompactionBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.rays, 0)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.hits, 1)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.activeRayIndices, 2)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.activeRayCount, 3)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.materials, 4)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.instanceData, 5)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.matteHitIndices, 6)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.matteHitCount, 7)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.mirrorHitIndices, 8)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.mirrorHitCount, 9)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.glassHitIndices, 10)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.glassHitCount, 11)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.metalHitIndices, 12)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.metalHitCount, 13)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.plasticCoatedHitIndices, 14)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.plasticCoatedHitCount, 15)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.hairHitIndices, 16)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.hairHitCount, 17)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.activeRayQueueCapacity, 18)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.sampleIndex, 19)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.measuredHitIndices, 20)
        XCTAssertEqual(WavefrontSurfaceHitCompactionBindings.measuredHitCount, 21)
    }

    func testDenoiserBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontPrimaryAOVBindings.hits, 0)
        XCTAssertEqual(WavefrontPrimaryAOVBindings.depthTexture, 0)
        XCTAssertEqual(WavefrontPrimaryAOVBindings.resolution, 1)

        XCTAssertEqual(WavefrontDenoiserInputBindings.pixels, 0)
        XCTAssertEqual(WavefrontDenoiserInputBindings.colorTexture, 0)
        XCTAssertEqual(WavefrontDenoiserInputBindings.resolution, 1)
        XCTAssertEqual(WavefrontDenoiserInputBindings.inverseSampleCount, 2)

        XCTAssertEqual(WavefrontDenoiserOutputBindings.colorTexture, 0)
        XCTAssertEqual(WavefrontDenoiserOutputBindings.pixels, 0)
        XCTAssertEqual(WavefrontDenoiserOutputBindings.resolution, 1)
        XCTAssertEqual(WavefrontDenoiserOutputBindings.sampleCount, 2)
    }

    func testSurfaceShadingBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontSurfaceShadingBindings.rays, 0)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.hits, 1)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.pixels, 2)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.lightPMF, 3)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.vertices, 4)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.indices, 5)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.sampleIndex, 6)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.lights, 7)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.lightCount, 8)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.materials, 9)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.accelerationStructure, 10)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.instanceData, 11)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.uvs, 12)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.normals, 13)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.envMapMarginalCDF, 14)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.envMapConditionalCDF, 15)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.emissiveTriangles, 16)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.emissiveTriangleCount, 17)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.emissiveTriangleCDF, 18)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.shadeFrame, 19)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.pathDepth, 20)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.surfaceHitIndices, 21)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.surfaceHitCount, 22)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.surfaceHitQueueCapacity, 23)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.shadowRays, 24)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.shadowRayCount, 25)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.enableQueuedShadowRays, 26)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.shadowQueueCapacity, 27)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.shadowQueueOverflowCount, 28)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.materialAuxiliaryData, 29)
        XCTAssertEqual(WavefrontSurfaceShadingBindings.rgb2specData, 30)
    }

    func testSharedTextureBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontTextureBindings.materialTextureStart, 0)
        XCTAssertEqual(WavefrontTextureBindings.materialTextureCount, 127)
        XCTAssertEqual(WavefrontTextureBindings.environmentMap, 127)
    }

    func testMediumProcessingBindingIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontMediumProcessingBindings.rays, 0)
        XCTAssertEqual(WavefrontMediumProcessingBindings.hits, 1)
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumRayIndices, 2)
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumRayCount, 3)
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumQueueCapacity, 4)
        XCTAssertEqual(WavefrontMediumProcessingBindings.media, 5)
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumSlotCount, 6)
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumDebugCounters, 7)
        XCTAssertEqual(WavefrontMediumProcessingBindings.rgb2specData, 8)
        XCTAssertEqual(WavefrontMediumProcessingBindings.lights, 9)
        XCTAssertEqual(WavefrontMediumProcessingBindings.lightCount, 10)
        XCTAssertEqual(WavefrontMediumProcessingBindings.lightPMF, 11)
        XCTAssertEqual(WavefrontMediumProcessingBindings.shadowRays, 12)
        XCTAssertEqual(WavefrontMediumProcessingBindings.shadowRayCount, 13)
        XCTAssertEqual(WavefrontMediumProcessingBindings.shadowQueueCapacity, 14)
        XCTAssertEqual(WavefrontMediumProcessingBindings.pathDepth, 15)
        XCTAssertEqual(WavefrontMediumProcessingBindings.emissiveTriangles, 16)
        XCTAssertEqual(WavefrontMediumProcessingBindings.emissiveTriangleCDF, 17)
        XCTAssertEqual(WavefrontMediumProcessingBindings.emissivePrimitiveToLightIndex, 18)
        XCTAssertEqual(WavefrontMediumProcessingBindings.emissiveTriangleCount, 19)
        XCTAssertEqual(WavefrontMediumProcessingBindings.rngSeedBase, 20)
        XCTAssertEqual(WavefrontMediumProcessingBindings.activeRayQueueCapacity, 21)
        XCTAssertEqual(WavefrontMediumProcessingBindings.activeRayCount, 22)
        XCTAssertEqual(WavefrontMediumProcessingBindings.lightBVHNodes, 23)
        XCTAssertEqual(WavefrontMediumProcessingBindings.envMapMarginalCDF, 24)
        XCTAssertEqual(WavefrontMediumProcessingBindings.envMapConditionalCDF, 25)
        XCTAssertEqual(WavefrontMediumProcessingBindings.lightToBVHIndex, 26)
        XCTAssertEqual(WavefrontMediumProcessingBindings.majorantGridData, 27)
        XCTAssertEqual(WavefrontMediumProcessingBindings.pixels, 28)
        XCTAssertEqual(WavefrontMediumProcessingBindings.sampleIndex, 29)
        XCTAssertEqual(WavefrontMediumProcessingBindings.spectralMediumData, 30)
    }

    func testMediumProcessingTextureIndicesMatchCurrentMetalSignature() {
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumTextureStart, 0)
        XCTAssertEqual(WavefrontMediumProcessingBindings.mediumTextureCount, 8)
        XCTAssertEqual(WavefrontMediumProcessingBindings.environmentMapTexture, 8)
        XCTAssertEqual(WavefrontMediumProcessingBindings.materialTextureStart, 9)
        XCTAssertEqual(WavefrontMediumProcessingBindings.materialTextureCount, 119)
    }

    /// The shader asserts the byte size of the structs it shares with Swift; the Swift
    /// mirrors have to have the same stride or every element after the first is misread.
    func testSharedStructStridesMatchShaderAssertions() throws {
        let kernels = try ShaderSourceTestSupport.shaderSource(relativePath: "Sources/mac_pbrt/Shaders/Kernels.metal")
        func assertedSize(_ name: String) throws -> Int {
            let marker = "static_assert(sizeof(\(name)) == "
            let start = try XCTUnwrap(kernels.range(of: marker), "\(name) has no size assertion").upperBound
            let digits = kernels[start...].prefix { $0.isNumber }
            return try XCTUnwrap(Int(digits))
        }
        XCTAssertEqual(MemoryLayout<GPU_Material>.stride, try assertedSize("GPU_Material"))
        XCTAssertEqual(MemoryLayout<GPU_ShadeFrame>.stride, try assertedSize("GPU_ShadeFrame"))
    }

    /// pbrt-v4 ReadFloatFile: `#` starts a comment that runs to the end of the line.
    func testSpectrumFileIgnoresHashComments() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("spd-comments-\(UUID().uuidString).spd")
        try "# measured 400 0.9\n400 0.25 # trailing 500 0.9\n700 0.75\n"
            .write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let spectrum = try XCTUnwrap(Spectrumf.loadSPDSpectrum(from: url.path))
        XCTAssertEqual(spectrum.spectralPairs, [400, 0.25, 700, 0.75])
    }
}
