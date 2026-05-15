import Metal
import MetalKit
import MetalPerformanceShaders
import Foundation
import simd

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
        case sceneBufferUpload
        case topLevelAccelerationStructure
        case missingSceneResources([String])
        case bufferAllocation(String)
        case commandBuffer(String)
        case blitEncoder(String)
        case computeEncoder(String)

        public var errorDescription: String? {
            switch self {
            case .mediumResources:
                return "Failed to build GPU medium resources."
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
    let generateRaysPipeline: MTLComputePipelineState
    let intersectRaysPipeline: MTLComputePipelineState
    let shadeSurfaceMattePipeline: MTLComputePipelineState
    let shadeSurfaceMirrorPipeline: MTLComputePipelineState
    let shadeSurfaceGlassPipeline: MTLComputePipelineState
    let shadeSurfaceMetalPipeline: MTLComputePipelineState
    let shadeSurfacePlasticCoatedPipeline: MTLComputePipelineState
    let shadeSurfaceHairPipeline: MTLComputePipelineState
    var shadeSurfaceMeasuredPipeline: MTLComputePipelineState?
    let compactActiveRaysPipeline: MTLComputePipelineState
    let handleEscapedRaysPipeline: MTLComputePipelineState
    let handleEmissiveHitsPipeline: MTLComputePipelineState
    let compactSurfaceHitsPipeline: MTLComputePipelineState
    let continueNullBoundaryHitsPipeline: MTLComputePipelineState
    let compactMediumRaysPipeline: MTLComputePipelineState
    let processMediumRaysPipeline: MTLComputePipelineState
    let traceShadowRaysPipeline: MTLComputePipelineState
    let accumulateShadowContributionsPipeline: MTLComputePipelineState

    // Denoiser pipelines
    var capturePrimaryAOVPipeline: MTLComputePipelineState?
    var prepareDenoiserInputPipeline: MTLComputePipelineState?
    var writeDenoiserOutputPipeline: MTLComputePipelineState?

    public var denoiserEnabled: Bool = false

    // Cached AS and Geometry (internal for SPPMIntegrator access)
    var ias: MTLAccelerationStructure?
    var iasDescriptorBuffer: MTLBuffer?
    var primitiveAccelerationStructures: [MTLAccelerationStructure] = []
    var gpuAnalyticShapes: [GPU_AnalyticShape] = []

    var primitiveGeometryBuffers: [(vBuf: MTLBuffer, iBuf: MTLBuffer)] = []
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
    var emissiveTriangleCDFBuffer: MTLBuffer?
    var emissiveTriangleToAreaLightIndexBuffer: MTLBuffer?
    var emissivePrimitiveToLightIndexBuffer: MTLBuffer?
    var emissivePrimitiveCount: UInt32 = 0
    var emissiveNEESamples: UInt32 = 2
    var materialBuffer: MTLBuffer?
    var instanceDataBuffer: MTLBuffer?
    var textures: [MTLTexture] = []
    var environmentMap: MTLTexture?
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
                diagnosticsOptions: RendererDiagnosticsOptions = .fromEnvironment()) throws {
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
        
        // Setup pipelines
        let genPipeline: MTLComputePipelineState
        let intersectPipeline: MTLComputePipelineState
        let compactPipeline: MTLComputePipelineState
        let escapedPipeline: MTLComputePipelineState
        let emissivePipeline: MTLComputePipelineState
        let compactHitsPipeline: MTLComputePipelineState
        let nullBoundaryPipeline: MTLComputePipelineState
        let compactMediumPipeline: MTLComputePipelineState
        let processMediumPipeline: MTLComputePipelineState
        let traceShadowPipeline: MTLComputePipelineState
        let accumulateShadowPipeline: MTLComputePipelineState
        let shadeMattePipeline: MTLComputePipelineState
        let shadeMirrorPipeline: MTLComputePipelineState
        let shadeGlassPipeline: MTLComputePipelineState
        let shadeMetalPipeline: MTLComputePipelineState
        let shadePlasticCoatedPipeline: MTLComputePipelineState
        let shadeHairPipeline: MTLComputePipelineState
        do {
            genPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.generateRays)
            intersectPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.intersectRaysQueued)
            shadeMattePipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfaceMatte)
            shadeMirrorPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfaceMirror)
            shadeGlassPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfaceGlass)
            shadeMetalPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfaceMetal)
            shadePlasticCoatedPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfacePlasticCoated)
            shadeHairPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.shadeSurfaceHair)
            compactPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.compactActiveRays)
            escapedPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.handleEscapedRaysQueued)
            emissivePipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.handleEmissiveHitsQueued)
            compactHitsPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.compactSurfaceHits)
            nullBoundaryPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.continueNullBoundaryHits)
            compactMediumPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.compactMediumRays)
            processMediumPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.processMediumRaysQueued)
            traceShadowPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.traceShadowRaysQueued)
            accumulateShadowPipeline = try context.makeComputePipelineState(functionName: WavefrontKernelNames.accumulateShadowContributionsQueued)
        } catch let error as MetalContext.Error {
            throw SetupError.metalContext(error)
        }
        self.generateRaysPipeline = genPipeline
        self.intersectRaysPipeline = intersectPipeline
        self.shadeSurfaceMattePipeline = shadeMattePipeline
        self.shadeSurfaceMirrorPipeline = shadeMirrorPipeline
        self.shadeSurfaceGlassPipeline = shadeGlassPipeline
        self.shadeSurfaceMetalPipeline = shadeMetalPipeline
        self.shadeSurfacePlasticCoatedPipeline = shadePlasticCoatedPipeline
        self.shadeSurfaceHairPipeline = shadeHairPipeline
        self.compactActiveRaysPipeline = compactPipeline
        self.handleEscapedRaysPipeline = escapedPipeline
        self.handleEmissiveHitsPipeline = emissivePipeline
        self.compactSurfaceHitsPipeline = compactHitsPipeline
        self.continueNullBoundaryHitsPipeline = nullBoundaryPipeline
        self.compactMediumRaysPipeline = compactMediumPipeline
        self.processMediumRaysPipeline = processMediumPipeline
        self.traceShadowRaysPipeline = traceShadowPipeline
        self.accumulateShadowContributionsPipeline = accumulateShadowPipeline

        // Denoiser kernels (optional — don't fail init if missing)
        self.capturePrimaryAOVPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.capturePrimaryAOV)
        self.prepareDenoiserInputPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.prepareDenoiserInput)
        self.writeDenoiserOutputPipeline = try? context.makeComputePipelineState(functionName: WavefrontKernelNames.writeDenoiserOutput)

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
