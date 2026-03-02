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

    public init(aggregate: Primitive,
                lights: [Light] = [],
                namedMedia: [String: Medium] = [:],
                namedMaterials: [String: Material] = [:],
                sampler: Sampler? = nil,
                pixelFilter: Filter? = nil,
                integratorName: String = "path",
                maxDepth: Int = 5,
                filmSensorSettings: FilmSensorSettings = FilmSensorSettings()) {
        self.aggregate = aggregate
        self.lights = lights
        self.namedMedia = namedMedia
        self.namedMaterials = namedMaterials
        self.sampler = sampler
        self.pixelFilter = pixelFilter
        self.integratorName = integratorName
        self.maxDepth = maxDepth
        self.filmSensorSettings = filmSensorSettings
        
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
