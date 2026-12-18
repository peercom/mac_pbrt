import Metal
import MetalKit
import MetalPerformanceShaders
import Foundation
import simd

struct WavefrontRenderPipelines {
    let generateRaysPipeline: MTLComputePipelineState
    let intersectRaysPipeline: MTLComputePipelineState
    let compactActiveRaysPipeline: MTLComputePipelineState
    let handleEscapedRaysPipeline: MTLComputePipelineState
    let handleEmissiveHitsPipeline: MTLComputePipelineState
    let compactSurfaceHitsPipeline: MTLComputePipelineState
    let continueNullBoundaryHitsPipeline: MTLComputePipelineState
    let traceShadowRaysPipeline: MTLComputePipelineState
    let accumulateShadowContributionsPipeline: MTLComputePipelineState

    init(context: MetalContext) throws {
        generateRaysPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.generateRays)
        intersectRaysPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.intersectRaysQueued)
        compactActiveRaysPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.compactActiveRays)
        handleEscapedRaysPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.handleEscapedRaysQueued)
        handleEmissiveHitsPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.handleEmissiveHitsQueued)
        compactSurfaceHitsPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.compactSurfaceHits)
        continueNullBoundaryHitsPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.continueNullBoundaryHits)
        traceShadowRaysPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.traceShadowRaysQueued)
        accumulateShadowContributionsPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.accumulateShadowContributionsQueued)
    }
}

public class WavefrontIntegrator: Integrator {
    static let rgb2specScaleCount = 64
    static let rgb2specCoeffCount = 3 * 64 * 64 * 64 * 3
    static let rgb2specTableStride = rgb2specScaleCount + rgb2specCoeffCount
    static let rgb2specTableCount = 2
    static let sensorParamBase = rgb2specTableStride * rgb2specTableCount
    static let sensorMaxComponentOffset = 14
    static let maxMaterialTextureSlots = 127

    struct FilmClampParameters {
        var maxComponentValue: Float
        var outputFromSensor: simd_float3x3
        var sensorFromOutput: simd_float3x3
    }

    public enum SetupError: LocalizedError {
        case metalContext(MetalContext.Error)
        case missingRGB2SpecBuffers

        public var errorDescription: String? {
            switch self {
            case .metalContext(let error):
                return error.localizedDescription
            case .missingRGB2SpecBuffers:
                return "Required GPU spectral data is missing."
            }
        }
    }

    public enum RenderSetupFailure: Equatable, LocalizedError {
        case mediumResources
        case mediumTextureCapacity(required: Int)
        case geometryBudget(Int)
        case geometryBuild
        case gpuExecution(String)
        case sceneBufferUpload
        case topLevelAccelerationStructure
        case missingSceneResources([String])
        case bufferAllocation(String)
        case commandBuffer(String)
        case blitEncoder(String)
        case computeEncoder(String)

        public var errorDescription: String? {
            switch self {
            case .mediumTextureCapacity(let required):
                return "Scene requires \(required) volume textures. The GPU supports eight."
            case .mediumResources:
                return "Failed to build GPU medium resources."
            case .geometryBudget(let limit):
                return "Scene geometry exceeds the configured limit of \(limit) vertices."
            case .geometryBuild:
                return "Failed to build a geometry acceleration structure."
            case .gpuExecution(let message):
                return "GPU execution failed: \(message)"
            case .sceneBufferUpload:
                return "Failed to upload collected scene buffers."
            case .topLevelAccelerationStructure:
                return "Failed to build the top-level acceleration structure."
            case .missingSceneResources(let names):
                let joinedNames = names.isEmpty ? "unknown resources" : names.joined(separator: ", ")
                return "Missing required scene GPU resources: \(joinedNames)."
            case .bufferAllocation(let label):
                return "Failed to allocate \(label)."
            case .commandBuffer(let label):
                return "Failed to create \(label) command buffer."
            case .blitEncoder(let label):
                return "Failed to create \(label) blit encoder."
            case .computeEncoder(let label):
                return "Failed to create \(label) compute encoder."
            }
        }
    }

    public enum TextureUploadIssue: Equatable, LocalizedError {
        case materialTextureTableFull(kind: String, filename: String)
        case imageTextureLoad(filename: String, reason: String)
        case textureAllocation(String)
        case textureOptimizationSkipped(String)
        case mipmapGenerationSkipped(String)

        public var errorDescription: String? {
            switch self {
            case .materialTextureTableFull(let kind, let filename):
                return "Material texture table is full; skipped \(kind) texture \(filename)."
            case .imageTextureLoad(let filename, let reason):
                return "Failed to load image texture \(filename): \(reason)."
            case .textureAllocation(let label):
                return "Failed to allocate \(label)."
            case .textureOptimizationSkipped(let label):
                return "Skipped texture optimization for \(label)."
            case .mipmapGenerationSkipped(let label):
                return "Skipped mipmap generation for \(label)."
            }
        }
    }

    let camera: Camera
    let film: Film
    let sampler: Sampler
    let maxDepth: Int
    let diagnostics: DiagnosticsLogger
    public internal(set) var lastRenderSetupFailure: RenderSetupFailure?
    public internal(set) var textureUploadIssues: [TextureUploadIssue] = []

    // Metal resources
    let context: MetalContext
    let asBuilder: MetalAccelerationStructureBuilder
    // Bits 0–1 select absent, uniform, single-image or multi-image environment lighting.
    // Bit 2 selects the bidirectional camera walk in the shared visible-point kernel.
    static let bidirectionalTransportBit: UInt16 = 4

    func transportOptions(for scene: PBRTScene, bidirectional: Bool = false) -> UInt16 {
        let environment: UInt16
        if !secondaryEnvironmentMaps.isEmpty { environment = 3 }
        else if environmentMap != nil { environment = 2 }
        else if scene.lights.contains(where: { $0 is EnvironmentLight }) { environment = 1 }
        else { environment = 0 }
        return environment | (bidirectional ? Self.bidirectionalTransportBit : 0)
    }

    static func transportConstants(options: UInt16) -> MTLFunctionConstantValues {
        var options = options
        let constants = MTLFunctionConstantValues()
        constants.setConstantValue(&options, type: .ushort, index: 44)
        return constants
    }

    struct MediumPipelines {
        let options: UInt16
        let compact: MTLComputePipelineState
        let process: MTLComputePipelineState
        let shadowTransmittance: MTLComputePipelineState

        init(context: MetalContext, options: UInt16) throws {
            self.options = options
            shadowTransmittance = try context.makeComputePipelineState(functionName: WavefrontKernelNames.applyShadowMediumTransmittanceQueued)
            compact = try context.makeComputePipelineState(functionName: WavefrontKernelNames.compactMediumRays)
            process = try context.makeComputePipelineState(functionName: WavefrontKernelNames.processMediumRaysQueued,
                                                          constants: WavefrontIntegrator.transportConstants(options: options))
        }
    }

    var mediumPipelines: MediumPipelines?
    var renderPipelines: WavefrontRenderPipelines?
    var shadingPipelines: [String: MTLComputePipelineState] = [:]

    // Texture programs: PBRT texture trees evaluated per hit by the shade
    // kernels (see compileTextureProgram and KernelsCore.metalh).
    var textureProgramTexture: MTLTexture?
    var textureProgramRowCount = 0
    var textureProgramCache: [ObjectIdentifier: Int32] = [:]
    static let textureProgramNodeTexels = 10
    static let textureProgramMaxRows = 1024
    static let textureProgramMaxNodes = 16
    var shadeSurfaceMeasuredPipeline: MTLComputePipelineState?

    lazy var mergeFilterWeightedSamplePipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.mergeFilterWeightedSample)

    // Denoiser pipelines
    lazy var capturePrimaryAOVPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.capturePrimaryAOV)
    lazy var prepareDenoiserInputPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.prepareDenoiserInput)
    lazy var writeDenoiserOutputPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.writeDenoiserOutput)

    public var denoiserEnabled: Bool = false

    // Cached AS and Geometry (internal for SPPMIntegrator access)
    var ias: MTLAccelerationStructure?
    var iasDescriptorBuffer: MTLBuffer?
    var primitiveAccelerationStructures: [MTLAccelerationStructure] = []
    var gpuAnalyticShapes: [GPU_AnalyticShape] = []
    let vertexBudget: Int = {
        guard let value = ProcessInfo.processInfo.environment["PBRT_MAX_VERTICES"].flatMap(Int.init),
              value > 0 else { return 40_000_000 }
        return value
    }()
    var meshGeometryCache: [ObjectIdentifier: (accel: MTLAccelerationStructure, vertexOffset: UInt32, indexOffset: UInt32)] = [:]
    var hasNullBoundaries = false
    /// Number of instances with an interface (null) material.
    var nullBoundaryInstanceCount = 0
    var hasSurfaceEmission = false
    var materialQueueKinds: Set<Int> = Set(0..<7)

    /// Mirrors compact_surface_hits, including its fallback for unresolved mixes.
    static func materialQueueKind(type: Int32) -> Int {
        switch type {
        case 1: return 1
        case 2, 5: return 2
        case 3: return 3
        case 4, 7, 8, 10: return 4
        case 6: return 5
        case 12: return 6
        default: return 0
        }
    }

    var vertexBuffer: MTLBuffer?
    var normalBuffer: MTLBuffer?
    var indexBuffer: MTLBuffer?
    var uvBuffer: MTLBuffer?
    var lightBuffer: MTLBuffer?
    var lightPMFBuffer: MTLBuffer?
    var lightBVHNodeBuffer: MTLBuffer?
    var lightToBVHIndexBuffer: MTLBuffer?
    var lightCDFBuffer: MTLBuffer?
    var gpuLightCount: UInt32 = 0
    var emissiveTriangleBuffer: MTLBuffer?
    var emissiveTriangleCount: UInt32 = 0
    /// Constant shape alpha below 1, by GPU material index. Emitters need it: pbrt-v4
    /// masks the light's sample points with it, and alpha 0 makes an invisible light.
    var constantAlphaByGPUMaterial: [Int32: Float] = [:]
    /// Alpha textures (not constant) of emitting materials, by GPU material index. The
    /// emitter upload stores them as an image so the light can mask its own points.
    var alphaTextureByGPUMaterial: [Int32: Texture<Float>] = [:]
    /// Slots of tabulated emission spectra in `rgb2specDataBuffer`, by registry code.
    var emissionSpectrumSlotByCode: [Float: Int] = [:]
    var warnedEmissionSpectrumSlots = false
    var emissiveTriangleCDFBuffer: MTLBuffer?
    var emissiveTriangleToAreaLightIndexBuffer: MTLBuffer?
    var emissivePrimitiveToLightIndexBuffer: MTLBuffer?
    var emissivePrimitiveCount: UInt32 = 0
    var emissiveNEESamples: UInt32 = 2
    var materialBuffer: MTLBuffer?
    var instanceDataBuffer: MTLBuffer?
    var textures: [MTLTexture] = []
    var environmentMap: MTLTexture?
    var secondaryEnvironmentMaps: [MTLResource] = []
    var environmentImageRecords: [GPU_EnvironmentImage] = []
    var envMapMarginalCDF: MTLBuffer?
    var envMapConditionalCDF: MTLBuffer?
    var envMapCompensatedMarginalCDF: MTLBuffer?
    var envMapCompensatedConditionalCDF: MTLBuffer?
    var rgb2specDataBuffer: MTLBuffer?
    var measuredBRDFBuffer: MTLBuffer?
    var measuredBRDFHeaderBuffer: MTLBuffer?
    var hasMeasuredMaterials: Bool = false
    var spectralConductorBuffer: MTLBuffer?
    var spectralConductorData: [Float] = []
    /// Per-vertex "S" tangents of the meshes that have them, by first vertex in the
    /// shared vertex buffer. They are uploaded behind the normals.
    var pendingMeshTangents: [(vertexStart: Int, tangents: [Vector3f])] = []
    /// Index of the first tangent in the normals buffer; 0 when no mesh has tangents.
    var meshTangentBase: UInt32 = 0
    public var analyticShapeBuffer: MTLBuffer?
    public var gpuAnalyticShapeCount: UInt32 = 0
    let tessellateSpheres: Bool
    let tessellateCylinders: Bool
    let tessellateDisks: Bool
    var mediumBuffer: MTLBuffer?
    var mediumSlotCount: UInt32 = 0
    var initialCameraMediumIndex: Int32 = -1
    var densityTextures3D: [MTLTexture] = []
    var dummyDensityTexture3D: MTLTexture?
    var majorantGridBuffer: MTLBuffer?
    var prioritizeBaseTextures = false
    
    struct MaterialCacheKey: Hashable {
        let matId: ObjectIdentifier
        let emission: simd_float3
    }
    
    var memoryTrackers: [DeallocationTracker] = []

    // MARK: - Transient Buffer Pool
    // Reuses GPU buffers across render() calls to avoid allocation churn.
    // Keyed by (size, storageMode) — returns a cached buffer if available, or allocates a new one.
    var bufferPool: [(buffer: MTLBuffer, size: Int, storageMode: MTLResourceOptions)] = []
    
    public static func preflightCompatibilityCheck() throws {
        let context: MetalContext
        do {
            context = try MetalContext.shared()
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }
        _ = try context.makeComputePipelineState(functionName: WavefrontKernelNames.generateRays)
        guard loadRGB2SpecBuffer(device: context.device,
                                 cameraExposureTime: nil,
                                 sensorSettings: FilmSensorSettings(),
                                 writeDiagnostics: false) != nil else {
            throw SetupError.missingRGB2SpecBuffers
        }
    }

    public init(camera: Camera,
                sampler: Sampler,
                film: Film,
                maxDepth: Int,
                sensorSettings: FilmSensorSettings = FilmSensorSettings(),
                diagnosticsOptions: RendererDiagnosticsOptions = .fromEnvironment(),
                prepareRenderPipelines: Bool = true) throws {
        self.diagnostics = DiagnosticsLogger(options: diagnosticsOptions)
        self.diagnostics.log(.debug, "[WFI init] sensorSettings: name=\(sensorSettings.sensorName), iso=\(sensorSettings.iso), wb=\(sensorSettings.whiteBalance)")
        memoryTrackers.append(DeallocationTracker("WavefrontIntegrator"))
        self.camera = camera
        self.sampler = sampler
        self.film = film
        self.maxDepth = maxDepth
        self.tessellateSpheres = UserDefaults.standard.object(forKey: "tessellateSpheres") as? Bool ?? false
        self.tessellateCylinders = UserDefaults.standard.bool(forKey: "tessellateCylinders")
        self.tessellateDisks = UserDefaults.standard.bool(forKey: "tessellateDisks")
        do {
            self.context = try MetalContext.shared()
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }
        self.asBuilder = MetalAccelerationStructureBuilder(device: context.device, commandQueue: context.commandQueue)
        
        do {
            renderPipelines = prepareRenderPipelines ? try WavefrontRenderPipelines(context: context) : nil
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }

        let shutterDelta = max(0.0, camera.shutterClose - camera.shutterOpen)
        let cameraExposureTime: Float? = shutterDelta > 0 ? shutterDelta : nil
        guard let dataBuffer = Self.loadRGB2SpecBuffer(device: context.device,
                                                       cameraExposureTime: cameraExposureTime,
                                                       sensorSettings: sensorSettings) else {
            throw SetupError.missingRGB2SpecBuffers
        }
        self.rgb2specDataBuffer = dataBuffer
    }

    // MARK: - Measured BRDF registration

    /// Map from BSDFData identity (filename) to BRDF index for GPU.
    var measuredBRDFMap: [String: Int] = [:]
    var measuredBRDFGPUList: [MeasuredBRDFGPUData] = []

}
