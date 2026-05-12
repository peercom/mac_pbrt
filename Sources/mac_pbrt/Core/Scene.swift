import Foundation
import simd

public struct FilmSensorSettings {
    public var iso: Float
    public var whiteBalance: Float
    public var sensorName: String
    public var outputColorSpaceName: String
    public var maxComponentValue: Float

    public init(iso: Float = 100.0,
                whiteBalance: Float = 0.0,
                sensorName: String = "cie1931",
                outputColorSpaceName: String = "srgb",
                maxComponentValue: Float = Float.greatestFiniteMagnitude) {
        self.iso = iso
        self.whiteBalance = whiteBalance
        self.sensorName = sensorName
        self.outputColorSpaceName = outputColorSpaceName
        self.maxComponentValue = maxComponentValue
    }
}

public struct FilmSettings {
    public var typeName: String
    public var filename: String
    public var diagonal: Float

    public var normalizedTypeName: String {
        typeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var usesRGBOutputFallback: Bool {
        normalizedTypeName != "rgb"
    }

    public var rgbOutputFallbackWarning: String? {
        guard usesRGBOutputFallback else { return nil }
        return "Film \"\(normalizedTypeName)\" requested; mac_pbrt currently writes RGB film output. PBRT spectral film buckets and G-buffer AOVs are not emitted."
    }

    public init(typeName: String = "rgb",
                filename: String = "pbrt.exr",
                diagonal: Float = 35.0) {
        self.typeName = typeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.filename = filename
        self.diagonal = diagonal
    }
}

public struct FilmCropWindow: Equatable, Sendable {
    public var xMin: Float
    public var xMax: Float
    public var yMin: Float
    public var yMax: Float

    public init(xMin: Float = 0.0, xMax: Float = 1.0, yMin: Float = 0.0, yMax: Float = 1.0) {
        self.xMin = max(0.0, min(1.0, min(xMin, xMax)))
        self.xMax = max(0.0, min(1.0, max(xMin, xMax)))
        self.yMin = max(0.0, min(1.0, min(yMin, yMax)))
        self.yMax = max(0.0, min(1.0, max(yMin, yMax)))
    }

    public init(pixelBounds: [Int], fullResolution: (x: Int, y: Int)) {
        let width = max(1, fullResolution.x)
        let height = max(1, fullResolution.y)
        let x0 = max(0, min(width, min(pixelBounds[0], pixelBounds[1])))
        let x1 = max(0, min(width, max(pixelBounds[0], pixelBounds[1])))
        let y0 = max(0, min(height, min(pixelBounds[2], pixelBounds[3])))
        let y1 = max(0, min(height, max(pixelBounds[2], pixelBounds[3])))
        self.init(xMin: Float(x0) / Float(width),
                  xMax: Float(x1) / Float(width),
                  yMin: Float(y0) / Float(height),
                  yMax: Float(y1) / Float(height))
    }

    public static let full = FilmCropWindow()

    public func pixelBounds(fullResolution: (x: Int, y: Int)) -> (minX: Int, minY: Int, maxX: Int, maxY: Int) {
        let width = max(1, fullResolution.x)
        let height = max(1, fullResolution.y)
        let epsilon: Float = 1e-5
        let minX = max(0, min(width - 1, Int(ceil(xMin * Float(width) - epsilon))))
        let minY = max(0, min(height - 1, Int(ceil(yMin * Float(height) - epsilon))))
        let maxX = max(minX + 1, min(width, Int(ceil(xMax * Float(width) - epsilon))))
        let maxY = max(minY + 1, min(height, Int(ceil(yMax * Float(height) - epsilon))))
        return (minX, minY, maxX, maxY)
    }

    public func croppedResolution(fullResolution: (x: Int, y: Int)) -> (x: Int, y: Int) {
        let b = pixelBounds(fullResolution: fullResolution)
        return (max(1, b.maxX - b.minX), max(1, b.maxY - b.minY))
    }

    public func sampleBoundsMin(fullResolution: (x: Int, y: Int)) -> (x: Int, y: Int) {
        let b = pixelBounds(fullResolution: fullResolution)
        return (b.minX, b.minY)
    }
}

public struct SPPMSettings {
    public var photonsPerIteration: Int = -1     // -1 = PBRT default (film pixel area)
    public var initialRadius: Float = -1.0       // -1 = PBRT default (1.0)
    public var alpha: Float = 2.0 / 3.0
    public var seed: Int = 0
    public init(photonsPerIteration: Int = -1, initialRadius: Float = -1.0, alpha: Float = 2.0 / 3.0, seed: Int = 0) {
        self.photonsPerIteration = photonsPerIteration
        self.initialRadius = initialRadius
        self.alpha = alpha
        self.seed = seed
    }
}

public struct SimplePathSettings {
    public var sampleLights: Bool
    public var sampleBSDF: Bool

    public init(sampleLights: Bool = true, sampleBSDF: Bool = true) {
        self.sampleLights = sampleLights
        self.sampleBSDF = sampleBSDF
    }
}

public struct AOSettings {
    public var cosSample: Bool
    public var maxDistance: Float

    public init(cosSample: Bool = true, maxDistance: Float = .infinity) {
        self.cosSample = cosSample
        self.maxDistance = maxDistance
    }
}

public struct RenderOptions {
    public var seed: Int
    public var disablePixelJitter: Bool
    public var disableWavelengthJitter: Bool
    public var renderCoordinateSystem: String
    public var regularizePathBSDFs: Bool
    public var lightSamplerStrategy: String

    public init(seed: Int = 0,
                disablePixelJitter: Bool = false,
                disableWavelengthJitter: Bool = false,
                renderCoordinateSystem: String = "camera",
                regularizePathBSDFs: Bool = false,
                lightSamplerStrategy: String = "bvh") {
        self.seed = seed
        self.disablePixelJitter = disablePixelJitter
        self.disableWavelengthJitter = disableWavelengthJitter
        self.renderCoordinateSystem = renderCoordinateSystem
        self.regularizePathBSDFs = regularizePathBSDFs
        self.lightSamplerStrategy = lightSamplerStrategy
    }
}

public struct FunctionIntegratorSettings {
    public static let supportedFunctionNames: Set<String> = [
        "step",
        "diagonal",
        "disk",
        "checkerboard",
        "rotatedcheckerboard",
        "gaussian"
    ]

    public var functionName: String
    public var filename: String
    public var imageFilename: String
    public var skipBad: Bool

    public init(functionName: String = "step",
                filename: String = "",
                imageFilename: String = "",
                skipBad: Bool = true) {
        self.functionName = functionName
        self.filename = filename
        self.imageFilename = imageFilename
        self.skipBad = skipBad
    }
}

public class PBRTScene {
    public let aggregate: Primitive
    public var lights: [Light]
    public let namedMedia: [String: Medium]
    public let namedMaterials: [String: Material]

    public let infiniteLights: [EnvironmentLight]
    public let sampler: Sampler?
    public let pixelFilter: Filter?
    public let integratorName: String
    public let maxDepth: Int
    public let filmSettings: FilmSettings
    public let filmSensorSettings: FilmSensorSettings
    public let filmCropWindow: FilmCropWindow
    public let sppmSettings: SPPMSettings
    public let simplePathSettings: SimplePathSettings
    public let aoSettings: AOSettings
    public let functionSettings: FunctionIntegratorSettings
    public let renderOptions: RenderOptions

    public init(aggregate: Primitive,
                lights: [Light] = [],
                namedMedia: [String: Medium] = [:],
                namedMaterials: [String: Material] = [:],
                sampler: Sampler? = nil,
                pixelFilter: Filter? = nil,
                integratorName: String = "volpath",
                maxDepth: Int = 5,
                filmSettings: FilmSettings = FilmSettings(),
                filmSensorSettings: FilmSensorSettings = FilmSensorSettings(),
                filmCropWindow: FilmCropWindow = .full,
                sppmSettings: SPPMSettings = SPPMSettings(),
                simplePathSettings: SimplePathSettings = SimplePathSettings(),
                aoSettings: AOSettings = AOSettings(),
                functionSettings: FunctionIntegratorSettings = FunctionIntegratorSettings(),
                renderOptions: RenderOptions = RenderOptions()) {
        self.aggregate = aggregate
        self.lights = lights
        self.namedMedia = namedMedia
        self.namedMaterials = namedMaterials
        self.sampler = sampler
        self.pixelFilter = pixelFilter
        self.integratorName = integratorName
        self.maxDepth = maxDepth
        self.filmSettings = filmSettings
        self.filmSensorSettings = filmSensorSettings
        self.filmCropWindow = filmCropWindow
        self.sppmSettings = sppmSettings
        self.simplePathSettings = simplePathSettings
        self.aoSettings = aoSettings
        self.functionSettings = functionSettings
        self.renderOptions = renderOptions

        var infLights: [EnvironmentLight] = []
        for light in lights {
            if let infLight = light as? EnvironmentLight {
                infLights.append(infLight)
            }
        }
        self.infiniteLights = infLights
        
        let bounds = aggregate.bounds()
        let center = Point3f(
            (bounds.pMin.x + bounds.pMax.x) * 0.5,
            (bounds.pMin.y + bounds.pMax.y) * 0.5,
            (bounds.pMin.z + bounds.pMax.z) * 0.5
        )
        let diff = bounds.pMax - bounds.pMin
        let radius = simd_length(diff.toSIMD3()) * 0.5
        
        for light in self.infiniteLights {
            light.worldCenter = center
            // Slightly expand the bounding sphere to avoid precision issues
            light.worldRadius = max(radius, 0.001) * 1.01
        }
    }

    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        aggregate.intersect(ray: ray)
    }

    public func worldBound() -> Bounds3f {
        aggregate.bounds()
    }
}
