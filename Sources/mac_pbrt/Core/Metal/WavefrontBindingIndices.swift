enum WavefrontKernelNames {
    static let generateRays = "generate_rays"
    static let compactActiveRays = "compact_active_rays"
    static let intersectRaysQueued = "intersect_rays_queued"
    static let capturePrimaryAOV = "capture_primary_aov"
    static let mergeFilterWeightedSample = "merge_filter_weighted_sample"
    static let compactMediumRays = "compact_medium_rays"
    static let processMediumRaysQueued = "process_medium_rays_queued"
    static let continueNullBoundaryHits = "continue_null_boundary_hits"
    static let handleEscapedRaysQueued = "handle_escaped_rays_queued"
    static let handleEmissiveHitsQueued = "handle_emissive_hits_queued"
    static let compactSurfaceHits = "compact_surface_hits"
    static let shadeSurfaceMatte = "shade_surface_matte"
    static let shadeSurfaceMirror = "shade_surface_mirror"
    static let shadeSurfaceGlass = "shade_surface_glass"
    static let shadeSurfaceMetal = "shade_surface_metal"
    static let shadeSurfacePlasticCoated = "shade_surface_plastic_coated"
    static let shadeSurfaceHair = "shade_surface_hair"
    static let shadeSurfaceMeasured = "shade_surface_measured"
    static let traceShadowRaysQueued = "trace_shadow_rays_queued"
    static let applyShadowMediumTransmittanceQueued = "apply_shadow_medium_transmittance_queued"
    static let accumulateShadowContributionsQueued = "accumulate_shadow_contributions_queued"
    static let prepareDenoiserInput = "prepare_denoiser_input"
    static let writeDenoiserOutput = "write_denoiser_output"
}

enum SPPMKernelNames {
    static let reduceBounds = "sppm_reduce_bounds"
    static let finalizeBounds = "sppm_finalize_bounds"
    static let generateVisiblePoints = "sppm_generate_visible_points"
    static let bdptConnectVisiblePoints = "bdpt_connect_visible_points"
    static let buildHashGrid = "sppm_build_hash_grid"
    static let tracePhotons = "sppm_trace_photons"
    static let updateStatistics = "sppm_update_statistics"
    static let writeFilm = "sppm_write_film"
}

enum WavefrontTextureBindings {
    static let materialTextureStart = 0
    static let materialTextureCount = 127
    static let environmentMap = 127
}

enum WavefrontRayGenerationBindings {
    static let rays = 0
    static let resolution = 1
    static let sampleIndex = 2
    static let camera = 3
    static let initialMediumIndex = 4
    static let filterConfig = 5
    static let filterMarginalCDF = 6
    static let filterConditionalCDF = 7
    static let filterCellWeights = 8
    static let pixelFilterWeights = 9
    static let lensData = 10
}

enum WavefrontFilterMergeBindings {
    static let samplePixels = 0
    static let pixels = 1
    static let pixelFilterWeights = 2
    static let pixelCount = 3
    static let filterSums = 4
    static let samplesMerged = 5
}

enum WavefrontActiveRayCompactionBindings {
    static let rays = 0
    static let resolution = 1
    static let activeRayIndices = 2
    static let activeRayCount = 3
}

enum WavefrontQueuedIntersectionBindings {
    static let rays = 0
    static let hits = 1
    static let activeRayIndices = 2
    static let activeRayCount = 3
    static let activeRayQueueCapacity = 4
    static let accelerationStructure = 5
    static let analyticShapes = 6
    static let analyticShapeCount = 7
    static let instanceData = 8
    static let materials = 9
    static let indices = 10
    static let uvs = 11
    static let vertices = 12
}

enum WavefrontMediumRayCompactionBindings {
    static let rays = 0
    static let activeRayIndices = 1
    static let activeRayCount = 2
    static let mediumRayIndices = 3
    static let mediumRayCount = 4
    static let activeRayQueueCapacity = 5
}

enum WavefrontNullBoundaryContinuationBindings {
    static let rays = 0
    static let hits = 1
    static let activeRayIndices = 2
    static let activeRayCount = 3
    static let activeRayQueueCapacity = 4
    static let instanceData = 5
    static let vertices = 6
    static let indices = 7
    static let nullContinuationCount = 8
    static let continuedRayIndices = 9
    static let continuedRayCount = 10
    static let normals = 11
}

enum WavefrontEscapedRayBindings {
    static let rays = 0
    static let hits = 1
    static let pixels = 2
    static let activeRayIndices = 3
    static let activeRayCount = 4
    static let lights = 5
    static let lightCount = 6
    static let activeRayQueueCapacity = 7
    static let envMapMarginalCDF = 8
    static let envMapConditionalCDF = 9
    static let rgb2specData = 10
    static let pathDepth = 11
    static let lightPMF = 12
    static let lightBVHNodes = 23
    static let lightToBVHIndex = 26
    static let environmentMapTexture = 0
}

enum WavefrontEmissiveHitBindings {
    static let rays = 0
    static let hits = 1
    static let pixels = 2
    static let activeRayIndices = 3
    static let activeRayCount = 4
    static let materials = 5
    static let instanceData = 6
    static let emissiveTriangleCount = 7
    static let activeRayQueueCapacity = 8
    static let emissiveTriangles = 9
    static let emissiveTriangleCDF = 10
    static let emissivePrimitiveToLightIndex = 11
    static let emissivePrimitiveCount = 12
    static let rgb2specData = 13
    static let pathDepth = 14
    static let lights = 15
    static let lightCount = 16
    static let lightPMF = 17
    static let emissiveTriangleToAreaLightIndex = 18
    static let lightBVHNodes = 23
    static let lightToBVHIndex = 26
}

enum WavefrontShadowTraceBindings {
    static let shadowRays = 0
    static let shadowVisibility = 1
    static let shadowRayCount = 2
    static let shadowQueueCapacity = 3
    static let accelerationStructure = 4
    static let analyticShapes = 5
    static let analyticShapeCount = 6
    static let instanceData = 7
    static let materials = 8
    static let indices = 9
    static let uvs = 10
}

enum WavefrontShadowAccumulationBindings {
    static let shadowRays = 0
    static let shadowVisibility = 1
    static let shadowRayCount = 2
    static let shadowQueueCapacity = 3
    static let pixels = 4
    static let rgb2specData = 5
}

enum WavefrontShadowMediumTransmittanceBindings {
    static let shadowRays = 0
    static let shadowVisibility = 1
    static let shadowRayCount = 2
    static let shadowQueueCapacity = 3
    static let accelerationStructure = 4
    static let analyticShapes = 5
    static let analyticShapeCount = 6
    static let instanceData = 7
    static let vertices = 8
    static let indices = 9
    static let media = 10
    static let mediumSlotCount = 11
    static let rgb2specData = 12
    static let majorantGridData = 13
    static let spectralMediumData = 14
    static let rngSeedBase = 15
    static let normals = 16
    static let mediumTextureStart = 0
    static let mediumTextureCount = 8
}

enum WavefrontSurfaceHitCompactionBindings {
    static let rays = 0
    static let hits = 1
    static let activeRayIndices = 2
    static let activeRayCount = 3
    static let materials = 4
    static let instanceData = 5
    static let matteHitIndices = 6
    static let matteHitCount = 7
    static let mirrorHitIndices = 8
    static let mirrorHitCount = 9
    static let glassHitIndices = 10
    static let glassHitCount = 11
    static let metalHitIndices = 12
    static let metalHitCount = 13
    static let plasticCoatedHitIndices = 14
    static let plasticCoatedHitCount = 15
    static let hairHitIndices = 16
    static let hairHitCount = 17
    static let activeRayQueueCapacity = 18
    static let sampleIndex = 19
    static let measuredHitIndices = 20
    static let measuredHitCount = 21
}

enum WavefrontPrimaryAOVBindings {
    static let hits = 0
    static let depthTexture = 0
    static let resolution = 1
}

enum WavefrontDenoiserInputBindings {
    static let pixels = 0
    static let colorTexture = 0
    static let resolution = 1
    static let inverseSampleCount = 2
}

enum WavefrontDenoiserOutputBindings {
    static let colorTexture = 0
    static let pixels = 0
    static let resolution = 1
    static let sampleCount = 2
}

enum SPPMTextureBindings {
    static let materialTextureStart = 0
    static let materialTextureCount = 119
    static let mediumTextureStart = 119
    static let mediumTextureCount = 8
    static let environmentMap = 127
}

enum SPPMVisiblePointGenerationBindings {
    static let visiblePoints = 0
    static let pixels = 1
    static let resolution = 2
    static let iterationIndex = 3
    static let camera = 4
    static let initialRadius = 5
    static let materials = 6
    static let accelerationStructure = 7
    static let instanceData = 8
    static let vertices = 9
    static let indices = 10
    static let normals = 11
    static let uvs = 12
    static let lights = 13
    static let lightCount = 14
    static let analyticShapes = 15
    static let analyticShapeCount = 16
    static let initialMediumIndex = 17
    static let maxDepth = 18
    static let rgb2specData = 19
    static let envMapMarginalCDF = 20
    static let envMapConditionalCDF = 21
    static let lightPMF = 22
    static let emissiveTriangles = 23
    static let emissiveTriangleCount = 24
    static let emissiveTriangleCDF = 25
    static let media = 26
    static let mediumSlotCount = 27
    static let measuredBRDFData = 28
    static let majorantGridData = 29
    static let emissivePrimitiveToLightIndex = 30
}

enum SPPMBDPTVisiblePointConnectionBindings {
    static let visiblePoints = 0
    static let pixels = 1
    static let pixelCount = 2
    static let materials = 3
    static let accelerationStructure = 4
    static let instanceData = 5
    static let vertices = 6
    static let indices = 7
    static let normals = 8
    static let uvs = 9
    static let lights = 10
    static let lightCount = 11
    static let lightPMF = 12
    static let emissiveTriangles = 13
    static let emissiveTriangleCount = 14
    static let emissiveTriangleCDF = 15
    static let iterationIndex = 16
    static let maxDepth = 17
    static let analyticShapes = 18
    static let analyticShapeCount = 19
    static let rgb2specData = 20
    static let measuredBRDFData = 21
    static let media = 22
    static let mediumSlotCount = 23
    static let majorantGridData = 24
    static let sceneLaunch = 25
    static let envMapMarginalCDF = 26
    static let envMapConditionalCDF = 27
    static let camera = 28
    static let activeResolution = 29
    static let spectralMediumData = 30
}

enum SPPMHashGridBuildBindings {
    static let visiblePoints = 0
    static let hashGrid = 1
    static let pixelCount = 2
    static let gridSize = 3
    static let gridMin = 4
    static let inverseCellSize = 5
    static let listNodePool = 6
    static let nodeCounter = 7
    static let maxNodes = 8
}

enum SPPMPhotonTraceBindings {
    static let visiblePoints = 0
    static let hashGrid = 1
    static let pixelCount = 2
    static let gridSize = 3
    static let gridMin = 4
    static let gridScaleAndVisibility = 5
    static let listNodePool = 6
    static let maxNodes = 7
    static let materials = 8
    static let accelerationStructure = 9
    static let instanceData = 10
    static let vertices = 11
    static let indices = 12
    static let normals = 13
    static let uvs = 14
    static let lights = 15
    static let lightCount = 16
    static let lightPMF = 17
    static let emissiveTriangles = 18
    static let emissiveTriangleCount = 19
    static let emissiveTriangleCDF = 20
    static let iterationIndex = 21
    static let maxDepth = 22
    static let analyticShapes = 23
    static let analyticShapeCount = 24
    static let sceneLaunch = 25
    static let rgb2specData = 26
    static let media = 27
    static let mediumSlotCount = 28
    static let measuredBRDFData = 29
    static let majorantGridData = 30
}

enum SPPMStatisticsUpdateBindings {
    static let visiblePoints = 0
    static let pixelCount = 1
    static let alpha = 2
}

enum WavefrontSurfaceShadingBindings {
    static let rays = 0
    static let hits = 1
    static let pixels = 2
    static let lightPMF = 3
    static let vertices = 4
    static let indices = 5
    static let sampleIndex = 6
    static let lights = 7
    static let lightCount = 8
    static let materials = 9
    static let accelerationStructure = 10
    static let instanceData = 11
    static let uvs = 12
    static let normals = 13
    static let envMapMarginalCDF = 14
    static let envMapConditionalCDF = 15
    static let emissiveTriangles = 16
    static let emissiveTriangleCount = 17
    static let emissiveTriangleCDF = 18
    static let shadeFrame = 19
    static let pathDepth = 20
    static let surfaceHitIndices = 21
    static let surfaceHitCount = 22
    static let surfaceHitQueueCapacity = 23
    static let shadowRays = 24
    static let shadowRayCount = 25
    static let enableQueuedShadowRays = 26
    static let shadowQueueCapacity = 27
    static let shadowQueueOverflowCount = 28
    static let materialAuxiliaryData = 29
    static let rgb2specData = 30
}

enum WavefrontMediumProcessingBindings {
    static let rays = 0
    static let hits = 1
    static let mediumRayIndices = 2
    static let mediumRayCount = 3
    static let mediumQueueCapacity = 4
    static let media = 5
    static let mediumSlotCount = 6
    static let mediumDebugCounters = 7
    static let rgb2specData = 8
    static let lights = 9
    static let lightCount = 10
    static let lightPMF = 11
    static let shadowRays = 12
    static let shadowRayCount = 13
    static let shadowQueueCapacity = 14
    static let pathDepth = 15
    static let emissiveTriangles = 16
    static let emissiveTriangleCDF = 17
    static let emissivePrimitiveToLightIndex = 18
    static let emissiveTriangleCount = 19
    static let rngSeedBase = 20
    static let activeRayQueueCapacity = 21
    static let activeRayCount = 22
    static let lightBVHNodes = 23
    static let envMapMarginalCDF = 24
    static let envMapConditionalCDF = 25
    static let lightToBVHIndex = 26
    static let majorantGridData = 27
    static let pixels = 28
    static let sampleIndex = 29
    static let spectralMediumData = 30

    static let mediumTextureStart = 0
    static let mediumTextureCount = 8
    static let environmentMapTexture = 8
    static let materialTextureStart = 9
    static let materialTextureCount = 119
}
