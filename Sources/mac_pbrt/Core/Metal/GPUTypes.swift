import Metal
import simd

public struct GPU_SampledWavelengths {
    public var lambda: simd_float4
    public var pdf: simd_float4
    
    public init(lambda: simd_float4 = .zero, pdf: simd_float4 = simd_float4(1,1,1,1)) {
        self.lambda = lambda
        self.pdf = pdf
    }
}

public struct GPU_SampledSpectrum {
    public var values: simd_float4
    
    public init(values: simd_float4 = .zero) {
        self.values = values
    }
}

// Binary-compatible with ShaderTypes.h
public struct GPU_Ray {
    public var origin: simd_float3
    public var direction: simd_float3
    public var prevSurfacePoint: simd_float3
    public var throughput: GPU_SampledSpectrum
    public var tMax: Float
    public var active: Bool
    public var anyNonSpecularBounces: Bool
    public var lastSpecularBounce: UInt32
    public var mediumIndex: Int32
    public var prevSurfaceNormal: simd_float3
    public var prevRU: simd_float4
    public var prevRL: simd_float4
    public var etaScale: Float
    public var lambda: GPU_SampledWavelengths
    public var renderOptions: UInt32
    public var rngSeed: UInt32
    
    public init(origin: simd_float3, direction: simd_float3, prevSurfacePoint: simd_float3 = .zero, throughput: GPU_SampledSpectrum = GPU_SampledSpectrum(values: simd_float4(1,1,1,1)), tMax: Float, active: Bool, anyNonSpecularBounces: Bool = false, lastSpecularBounce: UInt32 = 1, mediumIndex: Int32 = -1, prevSurfaceNormal: simd_float3 = .zero, prevRU: simd_float4 = simd_float4(1, 1, 1, 1), prevRL: simd_float4 = simd_float4(1, 1, 1, 1), etaScale: Float = 1.0, lambda: GPU_SampledWavelengths = GPU_SampledWavelengths(), renderOptions: UInt32 = 0, rngSeed: UInt32 = 0) {
        self.origin = origin
        self.direction = direction
        self.prevSurfacePoint = prevSurfacePoint
        self.throughput = throughput
        self.tMax = tMax
        self.active = active
        self.anyNonSpecularBounces = anyNonSpecularBounces
        self.lastSpecularBounce = lastSpecularBounce
        self.mediumIndex = mediumIndex
        self.prevSurfaceNormal = prevSurfaceNormal
        self.prevRU = prevRU
        self.prevRL = prevRL
        self.etaScale = etaScale
        self.lambda = lambda
        self.renderOptions = renderOptions
        self.rngSeed = rngSeed
    }
}

public struct GPU_Medium {
    public var sigma_a: simd_float3
    public var g: Float
    public var sigma_s: simd_float3
    public var maxDensity: Float
    public var worldToMedium: simd_float4x4
    public var type: Int32            // 0 = homogeneous, 1 = scalar grid, 2 = RGB grid
    public var densityTexIndex: Int32  // scalar grid texture, or RGB sigma_a texture for type 2
    public var scale: Float
    public var majorantGridBufferOffset: Int32  // Byte offset into majorant grid buffer (-1 if none)
    public var majorantRes: simd_int3           // Coarse majorant grid dimensions (mx, my, mz)
    public var pad2: Int32            // RGB sigma_s texture index for type 2, otherwise unused
    public var leTexIndex: Int32       // RGB Le texture index for emissive rgbgrid, otherwise -1
    public var leScale: Float          // RGBGrid Lescale
    public var pad3: simd_float2       // x/y: bit-cast spectral medium offset/count, or 0
    public var le: simd_float3         // Constant homogeneous medium Le
    public var pad4: Float
    public var temperatureTexIndex: Int32 // Grid/NanoVDB temperature texture, otherwise -1
    public var temperatureScale: Float
    public var temperatureOffset: Float
    public var temperatureTexChannel: Float // 0 = red, 1 = green
    public var textureCoordOffset: simd_float3
    public var pad6: Float
    public var mediumToTemperature = matrix_identity_float4x4

    public init(sigma_a: simd_float3 = .zero, g: Float = 0, sigma_s: simd_float3 = .zero,
                maxDensity: Float = 0, worldToMedium: simd_float4x4 = matrix_identity_float4x4,
                type: Int32 = 0, densityTexIndex: Int32 = -1, scale: Float = 1.0,
                majorantGridBufferOffset: Int32 = -1, majorantRes: simd_int3 = simd_int3(0, 0, 0),
                pad2: Int32 = 0, leTexIndex: Int32 = -1, leScale: Float = 0.0,
                pad3: simd_float2 = .zero, le: simd_float3 = .zero, pad4: Float = 0.0,
                temperatureTexIndex: Int32 = -1, temperatureScale: Float = 1.0,
                temperatureOffset: Float = 0.0, temperatureTexChannel: Float = 0.0,
                textureCoordOffset: simd_float3 = .zero, pad6: Float = 0.0) {
        self.sigma_a = sigma_a
        self.g = g
        self.sigma_s = sigma_s
        self.maxDensity = maxDensity
        self.worldToMedium = worldToMedium
        self.type = type
        self.densityTexIndex = densityTexIndex
        self.scale = scale
        self.majorantGridBufferOffset = majorantGridBufferOffset
        self.majorantRes = majorantRes
        self.pad2 = pad2
        self.leTexIndex = leTexIndex
        self.leScale = leScale
        self.pad3 = pad3
        self.le = le
        self.pad4 = pad4
        self.temperatureTexIndex = temperatureTexIndex
        self.temperatureScale = temperatureScale
        self.temperatureOffset = temperatureOffset
        self.temperatureTexChannel = temperatureTexChannel
        self.textureCoordOffset = textureCoordOffset
        self.pad6 = pad6
    }
}

public struct GPU_FilterConfig {
    public var radiusX: Float
    public var radiusY: Float
    public var gridN: Int32
    public var pad0: Int32 = 0
    public init(radiusX: Float, radiusY: Float, gridN: Int32) {
        self.radiusX = radiusX; self.radiusY = radiusY; self.gridN = gridN
    }
}

/// Mirror of GPU_ShadeFrame in ShaderTypes.h.
public struct GPU_ShadeFrame {
    public var emissiveNEESamples: UInt32 = 1
    public var footprintMode: Int32 = 0
    public var differentialScale: Float = 1
    public var focalDistance: Float = 0
    public var tangentBase: UInt32 = 0
    public var shadeFramePad0: UInt32 = 0
    public var shadeFramePad1: UInt32 = 0
    public var shadeFramePad2: UInt32 = 0
    public var cameraPosition: simd_float3 = .zero
    public var cameraRight: simd_float3 = .zero
    public var cameraUp: simd_float3 = .zero
    public var cameraForward: simd_float3 = .zero
    public var pixelDx: simd_float3 = .zero
    public var pixelDy: simd_float3 = .zero
    public var minPosDifferentialX: simd_float3 = .zero
    public var minPosDifferentialY: simd_float3 = .zero
    public var minDirDifferentialX: simd_float3 = .zero
    public var minDirDifferentialY: simd_float3 = .zero

    public init() {}

    /// The footprint data of a perspective or orthographic camera, following pbrt-v4
    /// CameraBase::FindMinimumDifferentials. Other cameras, and cameras whose transform
    /// is not a rigid motion, leave the footprint unknown.
    public init(camera: GPU_Camera, emissiveNEESamples: UInt32, samplesPerPixel: Int) {
        self.emissiveNEESamples = emissiveNEESamples
        guard camera.type == 0 || camera.type == 1 else { return }
        let m = camera.cameraToWorld
        let right = simd_float3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let up = simd_float3(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let forward = simd_float3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        let tolerance: Float = 1e-3
        guard abs(simd_length(right) - 1) < tolerance, abs(simd_length(up) - 1) < tolerance,
              abs(simd_length(forward) - 1) < tolerance,
              abs(simd_dot(right, up)) < tolerance, abs(simd_dot(right, forward)) < tolerance,
              abs(simd_dot(up, forward)) < tolerance else { return }

        func toRender(_ v: simd_float3) -> simd_float3 { v.x * right + v.y * up + v.z * forward }
        func rasterToCamera(_ x: Float, _ y: Float) -> simd_float3 {
            let q = camera.rasterToCamera * simd_float4(x, y, 0, 1)
            return abs(q.w) > 0 ? simd_float3(q.x, q.y, q.z) / q.w : simd_float3(q.x, q.y, q.z)
        }
        let perspective = camera.type == 0
        // Camera-space origin and direction of the ray through a raster point.
        func cameraRay(_ x: Float, _ y: Float) -> (o: simd_float3, d: simd_float3) {
            let q = rasterToCamera(x, y)
            return perspective ? (.zero, simd_normalize(q)) : (q, simd_float3(0, 0, 1))
        }

        let origin = rasterToCamera(0, 0)
        if perspective {
            guard abs(origin.z) > 0 else { return }
            let depthOne = { (x: Float, y: Float) -> simd_float3 in
                let q = rasterToCamera(x, y)
                return q / q.z
            }
            pixelDx = toRender(depthOne(1, 0) - depthOne(0, 0))
            pixelDy = toRender(depthOne(0, 1) - depthOne(0, 0))
        } else {
            pixelDx = toRender(rasterToCamera(1, 0) - origin)
            pixelDy = toRender(rasterToCamera(0, 1) - origin)
        }

        // pbrt's CoordinateSystem, for Frame::FromZ.
        func toFrame(_ z: simd_float3, _ v: simd_float3) -> simd_float3 {
            let sign: Float = z.z < 0 ? -1 : 1
            let a = -1 / (sign + z.z)
            let b = z.x * z.y * a
            let x = simd_float3(1 + sign * z.x * z.x * a, sign * b, -sign * z.x)
            let y = simd_float3(b, sign + z.y * z.y * a, -z.y)
            return simd_float3(simd_dot(v, x), simd_dot(v, y), simd_dot(v, z))
        }
        var minPosX = simd_float3(repeating: .infinity), minPosY = minPosX
        var minDirX = minPosX, minDirY = minPosX
        let count = 512
        for i in 0..<count {
            let t = Float(i) / Float(count - 1)
            let x = t * Float(camera.fullResolution.x), y = t * Float(camera.fullResolution.y)
            let ray = cameraRay(x, y), rayX = cameraRay(x + 1, y), rayY = cameraRay(x, y + 1)
            let dox = rayX.o - ray.o, doy = rayY.o - ray.o
            if simd_length(dox) < simd_length(minPosX) { minPosX = dox }
            if simd_length(doy) < simd_length(minPosY) { minPosY = doy }
            // pbrt builds the frame from the render-space direction.
            let d = simd_normalize(toRender(ray.d))
            let df = toFrame(d, d)
            let dxf = simd_normalize(toFrame(d, simd_normalize(toRender(rayX.d))))
            let dyf = simd_normalize(toFrame(d, simd_normalize(toRender(rayY.d))))
            if simd_length(dxf - df) < simd_length(minDirX) { minDirX = dxf - df }
            if simd_length(dyf - df) < simd_length(minDirY) { minDirY = dyf - df }
        }
        let all = [minPosX, minPosY, minDirX, minDirY, pixelDx, pixelDy]
        guard all.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return }

        cameraPosition = simd_float3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        cameraRight = right
        cameraUp = up
        cameraForward = forward
        minPosDifferentialX = minPosX
        minPosDifferentialY = minPosY
        minDirDifferentialX = minDirX
        minDirDifferentialY = minDirY
        focalDistance = camera.lensRadius > 0 ? camera.focalDistance : 0
        let jitterDisabled = (camera.renderOptions & 1) != 0
        differentialScale = jitterDisabled ? 1 : max(0.125, 1 / Float(max(1, samplesPerPixel)).squareRoot())
        footprintMode = perspective ? 1 : 2
    }
}

public struct GPU_Camera {
    public var cameraToWorld: simd_float4x4
    public var rasterToCamera: simd_float4x4
    public var lensRadius: Float
    public var focalDistance: Float
    public var type: Int32 // 0 perspective, 1 orthographic, 2 spherical equirect, 3 spherical equal-area, 4 realistic
    public var rayWeight: Float // 1 except for the perspective stand-in of a realistic camera
    public var fullResolution: simd_uint2
    public var rasterOffset: simd_uint2
    public var rngSeed: UInt32
    public var renderOptions: UInt32
    public var filterType: UInt32
    public var filterIntegral: Float
    public var filterParams: simd_float4
    
    public init(cameraToWorld: simd_float4x4,
                rasterToCamera: simd_float4x4,
                lensRadius: Float,
                focalDistance: Float,
                type: Int32,
                fullResolution: simd_uint2 = simd_uint2(1, 1),
                rasterOffset: simd_uint2 = simd_uint2(0, 0),
                rngSeed: UInt32 = 0,
                renderOptions: UInt32 = 0,
                filterType: UInt32 = 2,
                filterIntegral: Float = 1.4657769,
                filterParams: simd_float4 = simd_float4(1.5, 1.5, 2.0, 0.0)) {
        self.cameraToWorld = cameraToWorld
        self.rasterToCamera = rasterToCamera
        self.lensRadius = lensRadius
        self.focalDistance = focalDistance
        self.type = type
        self.rayWeight = 1
        self.fullResolution = fullResolution
        self.rasterOffset = rasterOffset
        self.rngSeed = rngSeed
        self.renderOptions = renderOptions
        self.filterType = filterType
        self.filterIntegral = filterIntegral
        self.filterParams = filterParams
    }
}

public func makeGPUFilmFilterMetadata(_ filter: Filter?) -> (type: UInt32, integral: Float, params: simd_float4) {
    let f: Filter = filter ?? GaussianFilter(radius: simd_float2(1.5, 1.5), alpha: 2.0)
    let radius = f.radius
    var type: UInt32 = 2
    var params = simd_float4(radius.x, radius.y, 2.0, 0.0)
    if f is BoxFilter {
        type = 0
        params.z = 0
        params.w = 0
    } else if f is TriangleFilter {
        type = 1
        params.z = 0
        params.w = 0
    } else if let gaussian = f as? GaussianFilter {
        type = 2
        params.z = gaussian.alpha
        params.w = 0
    } else if let mitchell = f as? MitchellFilter {
        type = 3
        params.z = mitchell.B
        params.w = mitchell.C
    } else if let lanczos = f as? LanczosSincFilter {
        type = 4
        params.z = lanczos.tau
        params.w = 0
    }

    let integral = f.integral
    return (type, max(integral, 1e-6), params)
}

public struct GPU_AnalyticShape {
    public var radius: Float
    public var zMin: Float
    public var zMax: Float
    public var phiMax: Float
    public var objectToWorld: simd_float4x3
    public var worldToObject: simd_float4x3
    public var type: Int32
    public var reverseOrientation: Int32
    public var pad0: Int32
    public var pad1: Int32
    
    public init(radius: Float, zMin: Float, zMax: Float, phiMax: Float, 
                objectToWorld: simd_float4x3, worldToObject: simd_float4x3, 
                type: Int32, reverseOrientation: Bool) {
        self.radius = radius
        self.zMin = zMin
        self.zMax = zMax
        self.phiMax = phiMax
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
        self.type = type
        self.reverseOrientation = reverseOrientation ? 1 : 0
        self.pad0 = 0
        self.pad1 = 0
    }
}

public struct GPU_Intersection {
    public var p: simd_float3
    public var n: simd_float3
    public var uv: simd_float2
    public var barycentrics: simd_float2
    public var distance: Float
    public var primitiveIndex: Int32
    public var materialIndex: Int32
    public var materialOverrideIndex: Int32 = -1

    public init(p: simd_float3, n: simd_float3, uv: simd_float2, barycentrics: simd_float2, distance: Float, primitiveIndex: Int32, materialIndex: Int32) {
        self.p = p
        self.n = n
        self.uv = uv
        self.barycentrics = barycentrics
        self.distance = distance
        self.primitiveIndex = primitiveIndex
        self.materialIndex = materialIndex
    }
}

public struct GPU_InstanceData {
    public var vertexOffset: UInt32
    public var indexOffset: UInt32
    public var materialIndex: Int32
    public var insideMediumIndex: Int32
    public var outsideMediumIndex: Int32
    public var objectToWorld: simd_float4x3
    public var worldToObject: simd_float4x3
    
    public init(vertexOffset: UInt32, indexOffset: UInt32, materialIndex: Int32, insideMediumIndex: Int32 = -1, outsideMediumIndex: Int32 = -1, objectToWorld: simd_float4x3, worldToObject: simd_float4x3) {
        self.vertexOffset = vertexOffset
        self.indexOffset = indexOffset
        self.materialIndex = materialIndex
        self.insideMediumIndex = insideMediumIndex
        self.outsideMediumIndex = outsideMediumIndex
        self.objectToWorld = objectToWorld
        self.worldToObject = worldToObject
    }
}

public struct GPU_LightBVHNode {
    public var boundsMinAndLeft: simd_float4
    public var boundsMaxAndRight: simd_float4
    public var coneAxisAndLeaf: simd_float4
    public var fluxAndAngles: simd_float4
    
    public init() {
        self.boundsMinAndLeft = simd_float4()
        self.boundsMaxAndRight = simd_float4()
        self.coneAxisAndLeaf = simd_float4()
        self.fluxAndAngles = simd_float4()
    }
    
    public init(boundsMinAndLeft: simd_float4, boundsMaxAndRight: simd_float4, coneAxisAndLeaf: simd_float4, fluxAndAngles: simd_float4) {
        self.boundsMinAndLeft = boundsMinAndLeft
        self.boundsMaxAndRight = boundsMaxAndRight
        self.coneAxisAndLeaf = coneAxisAndLeaf
        self.fluxAndAngles = fluxAndAngles
    }
}

struct GPU_EnvironmentImage {
    var texture: MTLResourceID
    var marginalCDFOffset: UInt32
    var conditionalCDFOffset: UInt32
}

public struct GPU_Light {
    public var worldToLight: simd_float4x4
    public var color: simd_float3
    public var position: simd_float3
    public var direction: simd_float3
    public var coneAngles: simd_float2
    public var texIndex: Int32
    public var type: Int32 // 0: Point, 1: Distant, 2: Infinite, 3: Spot, 4: Gonio, 5: Projection, 6: Area
    public var envMapSizeIntegral: simd_float3 // x: width, y: height, z: integral
    public var phi: Float
    public var cosTheta_o: Float
    public var cosTheta_e: Float
    public var twoSided: Bool
    private var padding1: Bool = false
    private var padding2: Bool = false
    private var padding3: Bool = false
    // Portal fields for infinite environment lights
    public var portalV0: simd_float3 = .zero
    public var portalV1: simd_float3 = .zero
    public var portalV2: simd_float3 = .zero
    public var portalV3: simd_float3 = .zero
    public var portalNormal: simd_float3 = .zero
    public var portalArea: Float = 0
    public var hasPortal: Int32 = 0
    public var portalPad: Int32 = 0 // RGB color space table: 0=sRGB/D65, 1=ACES2065-1/D60
    // Zero denotes uniform radiance, one the directly bound texture. Larger
    // values index GPU_EnvironmentImage records in the tail of the light buffer.
    public var environmentMapIndex: UInt32 = 0

    public init(color: simd_float3, position: simd_float3, direction: simd_float3, type: Int32,
                worldToLight: simd_float4x4 = matrix_identity_float4x4,
                coneAngles: simd_float2 = .zero, texIndex: Int32 = -1,
                envMapSizeIntegral: simd_float3 = .zero,
                phi: Float = 0, cosTheta_o: Float = 1, cosTheta_e: Float = 1, twoSided: Bool = false,
                portalV0: simd_float3 = .zero, portalV1: simd_float3 = .zero,
                portalV2: simd_float3 = .zero, portalV3: simd_float3 = .zero,
                portalNormal: simd_float3 = .zero, portalArea: Float = 0, hasPortal: Int32 = 0,
                rgbColorSpaceIndex: Int32 = 0) {
        self.worldToLight = worldToLight
        self.color = color
        self.position = position
        self.direction = direction
        self.coneAngles = coneAngles
        self.texIndex = texIndex
        self.type = type
        self.envMapSizeIntegral = envMapSizeIntegral
        self.phi = phi
        self.cosTheta_o = cosTheta_o
        self.cosTheta_e = cosTheta_e
        self.twoSided = twoSided
        self.portalV0 = portalV0
        self.portalV1 = portalV1
        self.portalV2 = portalV2
        self.portalV3 = portalV3
        self.portalNormal = portalNormal
        self.portalArea = portalArea
        self.hasPortal = hasPortal
        self.portalPad = rgbColorSpaceIndex
    }
}

public struct GPU_EmissiveTriangle {
    public var p0: simd_float3
    public var p1: simd_float3
    public var p2: simd_float3
    public var normal: simd_float3
    public var emission: simd_float3
    public var area: Float
    public var twoSidedFlag: Float
    public var emitterSlot: Float
    public var outsideMediumIndex: Int32
    public var blackbodyTemperature: Float
    public var blackbodyScale: Float

    /// Area prefix within this emitter, including the current triangle.
    public var cumulativeArea: Float = 0

    /// Emission image: float index of its linear RGB texels from the start of the emissive
    /// triangle buffer (-1 = none), the triangle's texture coordinates and the image size.
    public var imageOffset: Int32 = -1
    public var uv0: simd_float2 = .zero
    public var uv1: simd_float2 = .zero
    public var uv2: simd_float2 = .zero
    public var imageWidth: Int32 = 0
    public var imageHeight: Int32 = 0
    public var lightSampleScale: Float = 1

    public init(p0: simd_float3, p1: simd_float3, p2: simd_float3, normal: simd_float3 = simd_float3(0, 1, 0), emission: simd_float3, area: Float, twoSidedFlag: Float = 0, emitterSlot: Float = 0, outsideMediumIndex: Int32 = -1, blackbodyTemperature: Float = 0, blackbodyScale: Float = 0) {
        self.p0 = p0
        self.p1 = p1
        self.p2 = p2
        self.normal = normal
        self.emission = emission
        self.area = area
        self.twoSidedFlag = twoSidedFlag
        self.emitterSlot = emitterSlot
        self.outsideMediumIndex = outsideMediumIndex
        self.blackbodyTemperature = blackbodyTemperature
        self.blackbodyScale = blackbodyScale
    }
}

public struct GPU_Material {
    public var albedo: simd_float3
    public var type: Int32 // 0: Matte, 1: Mirror, 2: Glass/Dielectric, 3: Metal, 4: Plastic, 5: ThinDielectric, 6: Hair, 7: CoatedDiffuse, 8: CoatedConductor, 9: Mix, 10: Subsurface, 11: DiffuseTransmission, 12: Measured
    public var albedoTexIndex: Int32
    public var roughness: simd_float2
    public var eta: simd_float3
    public var k: simd_float3
    public var emission: simd_float3
    public var sigmaA: simd_float3
    public var betaM: Float
    public var betaN: Float
    public var hairEta: Float
    public var alpha: Float
    public var bumpTexIndex: Int32
    public var bumpScale: Float
    public var alphaTexIndex: Int32 = -1
    public var normalTexIndex: Int32 = -1
    public var texUScale: Float = 1.0
    public var texVScale: Float = 1.0
    public var texUOffset: Float = 0.0
    public var texVOffset: Float = 0.0
    public var bumpTexTransform: simd_float4 = simd_float4(1, 1, 0, 0)
    public var alphaTexTransform: simd_float4 = simd_float4(1, 1, 0, 0)
    public var normalTexTransform: simd_float4 = simd_float4(1, 1, 0, 0)
    public var transmittanceTexTransform: simd_float4 = simd_float4(1, 1, 0, 0)
    /// Coated conductor base layer: x, y = conductor roughness (alpha), z = 1 when the
    /// conductor is given by a textured `reflectance`.
    public var conductorParams: simd_float4 = .zero
    public var texMappingType: Int32 = 0
    /// Texture program references, packed as in ShaderTypes.h.
    public var texturePrograms: Int32 = 0
    public var roughnessPrograms: Int32 = 0
    public var conductorRoughnessPrograms: Int32 = 0
    public var textureFromRender: simd_float4x4 = matrix_identity_float4x4
    public var planarS: simd_float4 = simd_float4(1, 0, 0, 0)
    public var planarT: simd_float4 = simd_float4(0, 1, 0, 0)
    public var texScaleR: Float = 1.0
    public var texScaleG: Float = 1.0
    public var texScaleB: Float = 1.0
    public var albedoWrapMode: Int32 = 0
    public var bumpWrapMode: Int32 = 0
    public var alphaWrapMode: Int32 = 0
    public var normalWrapMode: Int32 = 0
    public var transmittanceWrapMode: Int32 = 0
    public var textureProgramInfo: Int32 = 0
    /// Further textured parameters, each (target << 16) | program; see ShaderTypes.h.
    public var paramPrograms0: simd_int4 = .zero
    public var paramPrograms1: simd_int4 = .zero

    public init(albedo: simd_float3, type: Int32, albedoTexIndex: Int32 = -1, roughness: simd_float2 = .zero, eta: simd_float3 = .zero, k: simd_float3 = .zero, emission: simd_float3 = .zero, sigmaA: simd_float3 = .zero, betaM: Float = 0.0, betaN: Float = 0.0, hairEta: Float = 0.0, alpha: Float = 0.0, bumpTexIndex: Int32 = -1, bumpScale: Float = 1.0, alphaTexIndex: Int32 = -1, normalTexIndex: Int32 = -1, texUScale: Float = 1.0, texVScale: Float = 1.0, texUOffset: Float = 0.0, texVOffset: Float = 0.0, bumpTexTransform: simd_float4 = simd_float4(1, 1, 0, 0), alphaTexTransform: simd_float4 = simd_float4(1, 1, 0, 0), normalTexTransform: simd_float4 = simd_float4(1, 1, 0, 0), transmittanceTexTransform: simd_float4 = simd_float4(1, 1, 0, 0), texMappingType: Int32 = 0, textureFromRender: simd_float4x4 = matrix_identity_float4x4, planarS: simd_float4 = simd_float4(1, 0, 0, 0), planarT: simd_float4 = simd_float4(0, 1, 0, 0), texScaleR: Float = 1.0, texScaleG: Float = 1.0, texScaleB: Float = 1.0, albedoWrapMode: Int32 = 0, bumpWrapMode: Int32 = 0, alphaWrapMode: Int32 = 0, normalWrapMode: Int32 = 0, transmittanceWrapMode: Int32 = 0) {
        self.albedo = albedo
        self.type = type
        self.albedoTexIndex = albedoTexIndex
        self.roughness = roughness
        self.eta = eta
        self.k = k
        self.emission = emission
        self.sigmaA = sigmaA
        self.betaM = betaM
        self.betaN = betaN
        self.hairEta = hairEta
        self.alpha = alpha
        self.bumpTexIndex = bumpTexIndex
        self.bumpScale = bumpScale
        self.alphaTexIndex = alphaTexIndex
        self.normalTexIndex = normalTexIndex
        self.texUScale = texUScale
        self.texVScale = texVScale
        self.texUOffset = texUOffset
        self.texVOffset = texVOffset
        self.bumpTexTransform = bumpTexTransform
        self.alphaTexTransform = alphaTexTransform
        self.normalTexTransform = normalTexTransform
        self.transmittanceTexTransform = transmittanceTexTransform
        self.texMappingType = texMappingType
        self.texturePrograms = 0
        self.roughnessPrograms = 0
        self.conductorRoughnessPrograms = 0
        self.textureFromRender = textureFromRender
        self.planarS = planarS
        self.planarT = planarT
        self.texScaleR = texScaleR
        self.texScaleG = texScaleG
        self.texScaleB = texScaleB
        self.albedoWrapMode = albedoWrapMode
        self.bumpWrapMode = bumpWrapMode
        self.alphaWrapMode = alphaWrapMode
        self.normalWrapMode = normalWrapMode
        self.transmittanceWrapMode = transmittanceWrapMode
        self.textureProgramInfo = 0
    }
}

public struct GPU_FilmPixel {
    public var color: simd_float4
    public var samplesPerPixel: Int32
    
    public init(color: simd_float4, samplesPerPixel: Int32) {
        self.color = color
        self.samplesPerPixel = samplesPerPixel
    }
}

public struct GPU_ShadowRay {
    public var origin: simd_float3
    public var direction: simd_float3
    public var maxDistance: Float
    public var pixelIndex: UInt32
    /// Wavelength packet at `lambda` (converted to RGB when accumulated).
    public var contribution: simd_float4
    /// Medium the ray starts in.
    public var mediumIndex: Int32
    public var r_u: simd_float4
    public var r_l: simd_float4
    public var lambda: GPU_SampledWavelengths

    public init(origin: simd_float3 = .zero,
                direction: simd_float3 = simd_float3(0, 0, 1),
                maxDistance: Float = 0,
                pixelIndex: UInt32 = 0,
                contribution: simd_float4 = .zero,
                mediumIndex: Int32 = -1,
                r_u: simd_float4 = simd_float4(1, 1, 1, 1),
                r_l: simd_float4 = simd_float4(0, 0, 0, 0),
                lambda: GPU_SampledWavelengths = GPU_SampledWavelengths()) {
        self.origin = origin
        self.direction = direction
        self.maxDistance = maxDistance
        self.pixelIndex = pixelIndex
        self.contribution = contribution
        self.mediumIndex = mediumIndex
        self.r_u = r_u
        self.r_l = r_l
        self.lambda = lambda
    }
}

public struct GPU_MeasuredBRDF {
    public var ndfDataOffset: UInt32
    public var sigmaDataOffset: UInt32
    public var vndfDataOffset: UInt32
    public var vndfCondCDFOffset: UInt32
    public var vndfMargCDFOffset: UInt32
    public var lumDataOffset: UInt32
    public var lumCondCDFOffset: UInt32
    public var lumMargCDFOffset: UInt32
    public var rgbDataOffset: UInt32
    public var spectraDataOffset: UInt32
    public var wavelengthsOffset: UInt32
    public var thetaParamsOffset: UInt32
    public var phiParamsOffset: UInt32
    public var ndfXSize: UInt32
    public var ndfYSize: UInt32
    public var vndfXSize: UInt32
    public var vndfYSize: UInt32
    public var lumXSize: UInt32
    public var lumYSize: UInt32
    public var rgbXSize: UInt32
    public var rgbYSize: UInt32
    public var spectraXSize: UInt32
    public var spectraYSize: UInt32
    public var nTheta: UInt32
    public var nPhi: UInt32
    public var nWavelengths: UInt32
    public var hasSpectra: UInt32
    public var isotropic: UInt32
    public var phiStride: UInt32
    public var thetaStride: UInt32
    public var pad0: UInt32

    public init(ndfDataOffset: UInt32 = 0, sigmaDataOffset: UInt32 = 0,
                vndfDataOffset: UInt32 = 0, vndfCondCDFOffset: UInt32 = 0, vndfMargCDFOffset: UInt32 = 0,
                lumDataOffset: UInt32 = 0, lumCondCDFOffset: UInt32 = 0, lumMargCDFOffset: UInt32 = 0,
                rgbDataOffset: UInt32 = 0,
                spectraDataOffset: UInt32 = 0, wavelengthsOffset: UInt32 = 0,
                thetaParamsOffset: UInt32 = 0, phiParamsOffset: UInt32 = 0,
                ndfXSize: UInt32 = 0, ndfYSize: UInt32 = 0,
                vndfXSize: UInt32 = 0, vndfYSize: UInt32 = 0,
                lumXSize: UInt32 = 0, lumYSize: UInt32 = 0,
                rgbXSize: UInt32 = 0, rgbYSize: UInt32 = 0,
                spectraXSize: UInt32 = 0, spectraYSize: UInt32 = 0,
                nTheta: UInt32 = 0, nPhi: UInt32 = 0,
                nWavelengths: UInt32 = 0, hasSpectra: UInt32 = 0,
                isotropic: UInt32 = 0, phiStride: UInt32 = 0, thetaStride: UInt32 = 0,
                pad0: UInt32 = 0) {
        self.ndfDataOffset = ndfDataOffset
        self.sigmaDataOffset = sigmaDataOffset
        self.vndfDataOffset = vndfDataOffset
        self.vndfCondCDFOffset = vndfCondCDFOffset
        self.vndfMargCDFOffset = vndfMargCDFOffset
        self.lumDataOffset = lumDataOffset
        self.lumCondCDFOffset = lumCondCDFOffset
        self.lumMargCDFOffset = lumMargCDFOffset
        self.rgbDataOffset = rgbDataOffset
        self.spectraDataOffset = spectraDataOffset
        self.wavelengthsOffset = wavelengthsOffset
        self.thetaParamsOffset = thetaParamsOffset
        self.phiParamsOffset = phiParamsOffset
        self.ndfXSize = ndfXSize
        self.ndfYSize = ndfYSize
        self.vndfXSize = vndfXSize
        self.vndfYSize = vndfYSize
        self.lumXSize = lumXSize
        self.lumYSize = lumYSize
        self.rgbXSize = rgbXSize
        self.rgbYSize = rgbYSize
        self.spectraXSize = spectraXSize
        self.spectraYSize = spectraYSize
        self.nTheta = nTheta
        self.nPhi = nPhi
        self.nWavelengths = nWavelengths
        self.hasSpectra = hasSpectra
        self.isotropic = isotropic
        self.phiStride = phiStride
        self.thetaStride = thetaStride
        self.pad0 = pad0
    }
}

public struct GPU_SPPMVisiblePoint {
    public var position: simd_float3
    public var searchRadius: Float
    public var normal: simd_float3
    public var N: Float
    public var geomNormal: simd_float3
    public var geomPad: Float
    public var wo: simd_float3
    public var M: Float
    public var throughput: simd_float4
    public var lambda: GPU_SampledWavelengths
    public var materialIndex: Int32
    public var valid: Int32
    public var uv: simd_float2
    public var tau: simd_float4
    public var phi_x: Float
    public var phi_y: Float
    public var phi_z: Float
    public var phi_w: Float
    public var mediumIndex: Int32
    public var cameraPdfFwd: Float
    public var cameraPdfRev: Float
    public var cameraMisPrefix: Float
    public var cameraDepth: UInt32

    public init() {
        self.position = .zero
        self.searchRadius = 0
        self.normal = .zero
        self.N = 0
        self.geomNormal = .zero
        self.geomPad = 0
        self.wo = .zero
        self.M = 0
        self.throughput = .zero
        self.lambda = GPU_SampledWavelengths()
        self.materialIndex = 0
        self.valid = 0
        self.uv = .zero
        self.tau = .zero
        self.phi_x = 0
        self.phi_y = 0
        self.phi_z = 0
        self.phi_w = 0
        self.mediumIndex = -1
        self.cameraPdfFwd = 0
        self.cameraPdfRev = 0
        self.cameraMisPrefix = 0
        self.cameraDepth = 0
    }
}

public struct GPU_SPPMHashCell {
    public var head: Int32

    public init() {
        self.head = -1
    }
}

public struct GPU_SPPMListNode {
    public var vpIndex: Int32
    public var nextNode: Int32

    public init() {
        self.vpIndex = 0
        self.nextNode = -1
    }
}
