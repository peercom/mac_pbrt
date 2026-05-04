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

public struct SPPMSettings {
    public var photonsPerIteration: Int = -1     // -1 = auto (nPixels)
    public var initialRadius: Float = -1.0       // -1 = auto (diagonal/1000)
    public var alpha: Float = 2.0 / 3.0
    public init(photonsPerIteration: Int = -1, initialRadius: Float = -1.0, alpha: Float = 2.0 / 3.0) {
        self.photonsPerIteration = photonsPerIteration
        self.initialRadius = initialRadius
        self.alpha = alpha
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
    public let filmSensorSettings: FilmSensorSettings
    public let sppmSettings: SPPMSettings
    public let simplePathSettings: SimplePathSettings
    public let aoSettings: AOSettings

    public init(aggregate: Primitive,
                lights: [Light] = [],
                namedMedia: [String: Medium] = [:],
                namedMaterials: [String: Material] = [:],
                sampler: Sampler? = nil,
                pixelFilter: Filter? = nil,
                integratorName: String = "path",
                maxDepth: Int = 5,
                filmSensorSettings: FilmSensorSettings = FilmSensorSettings(),
                sppmSettings: SPPMSettings = SPPMSettings(),
                simplePathSettings: SimplePathSettings = SimplePathSettings(),
                aoSettings: AOSettings = AOSettings()) {
        self.aggregate = aggregate
        self.lights = lights
        self.namedMedia = namedMedia
        self.namedMaterials = namedMaterials
        self.sampler = sampler
        self.pixelFilter = pixelFilter
        self.integratorName = integratorName
        self.maxDepth = maxDepth
        self.filmSensorSettings = filmSensorSettings
        self.sppmSettings = sppmSettings
        self.simplePathSettings = simplePathSettings
        self.aoSettings = aoSettings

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
