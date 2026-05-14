import Foundation

public enum ArchitecturalSkyMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case clearSky = "Clear Sky"
    case overcastSky = "Overcast Sky"
    case hdri = "HDRI Environment"
    case physicalAtmosphere = "Physical Atmosphere"

    public var id: String { rawValue }
}

public struct PhysicalSkySettings: Codable, Equatable, Sendable {
    public var mode: ArchitecturalSkyMode
    public var turbidity: Double
    public var atmosphericHaze: Double
    public var groundAlbedo: Double
    public var hdriBookmark: String?
    public var exposureEV: Double

    public init(mode: ArchitecturalSkyMode = .clearSky,
                turbidity: Double = 2.5,
                atmosphericHaze: Double = 0.05,
                groundAlbedo: Double = 0.2,
                hdriBookmark: String? = nil,
                exposureEV: Double = 0) {
        self.mode = mode
        self.turbidity = max(1, min(10, turbidity))
        self.atmosphericHaze = max(0, min(1, atmosphericHaze))
        self.groundAlbedo = max(0, min(1, groundAlbedo))
        self.hdriBookmark = hdriBookmark
        self.exposureEV = exposureEV
    }
}

public struct DirectionalSunDescriptor: Codable, Equatable, Sendable {
    public var direction: SIMD3<Double>
    public var illuminanceLux: Double
    public var colorTemperatureKelvin: Double
    public var angularDiameterDegrees: Double

    public init(direction: SIMD3<Double>,
                illuminanceLux: Double,
                colorTemperatureKelvin: Double,
                angularDiameterDegrees: Double = 0.533) {
        self.direction = direction
        self.illuminanceLux = illuminanceLux
        self.colorTemperatureKelvin = colorTemperatureKelvin
        self.angularDiameterDegrees = angularDiameterDegrees
    }
}

public struct EnvironmentLightingDescriptor: Codable, Equatable, Sendable {
    public var mode: ArchitecturalSkyMode
    public var sun: DirectionalSunDescriptor?
    public var skyLuminanceCandelaPerSquareMeter: Double
    public var groundAlbedo: Double
    public var exposureEV: Double

    public init(mode: ArchitecturalSkyMode,
                sun: DirectionalSunDescriptor?,
                skyLuminanceCandelaPerSquareMeter: Double,
                groundAlbedo: Double,
                exposureEV: Double) {
        self.mode = mode
        self.sun = sun
        self.skyLuminanceCandelaPerSquareMeter = skyLuminanceCandelaPerSquareMeter
        self.groundAlbedo = groundAlbedo
        self.exposureEV = exposureEV
    }
}

public struct PhysicalSkyEngine: Sendable {
    public init() {}

    public func environment(for solarPosition: SolarPosition,
                            settings: PhysicalSkySettings) -> EnvironmentLightingDescriptor {
        let sunAltitudeFactor = max(0, sin(solarPosition.altitudeDegrees.radians))
        let hazeAttenuation = max(0.05, 1 - settings.atmosphericHaze * 0.75)
        let turbidityAttenuation = max(0.08, 1.18 - settings.turbidity * 0.08)

        switch settings.mode {
        case .clearSky, .physicalAtmosphere:
            let illuminance = 110_000 * pow(sunAltitudeFactor, 0.22) * hazeAttenuation * turbidityAttenuation
            let skyLuminance = 7_000 * pow(max(0.02, sunAltitudeFactor), 0.35) * hazeAttenuation
            return EnvironmentLightingDescriptor(
                mode: settings.mode,
                sun: sunAltitudeFactor > 0 ? DirectionalSunDescriptor(
                    direction: solarPosition.direction,
                    illuminanceLux: illuminance,
                    colorTemperatureKelvin: correlatedColorTemperature(altitudeDegrees: solarPosition.altitudeDegrees, turbidity: settings.turbidity)
                ) : nil,
                skyLuminanceCandelaPerSquareMeter: skyLuminance,
                groundAlbedo: settings.groundAlbedo,
                exposureEV: settings.exposureEV
            )
        case .overcastSky:
            let skyLuminance = 2_500 * max(0.15, sunAltitudeFactor)
            return EnvironmentLightingDescriptor(
                mode: settings.mode,
                sun: nil,
                skyLuminanceCandelaPerSquareMeter: skyLuminance,
                groundAlbedo: settings.groundAlbedo,
                exposureEV: settings.exposureEV
            )
        case .hdri:
            return EnvironmentLightingDescriptor(
                mode: settings.mode,
                sun: nil,
                skyLuminanceCandelaPerSquareMeter: 1_000,
                groundAlbedo: settings.groundAlbedo,
                exposureEV: settings.exposureEV
            )
        }
    }

    public func environment(for solarPosition: SolarPosition,
                            settings: PhysicalSkySettings,
                            weatherRecord: ArchitecturalWeatherRecord?) -> EnvironmentLightingDescriptor {
        var descriptor = environment(for: solarPosition, settings: settings)
        guard let weatherRecord else {
            return descriptor
        }

        let luminousEfficacy = 120.0
        if let directNormalRadiation = weatherRecord.directNormalRadiationWhPerSquareMeter,
           directNormalRadiation > 0 {
            let weatherIlluminance = directNormalRadiation * luminousEfficacy
            if let sun = descriptor.sun {
                descriptor.sun = DirectionalSunDescriptor(
                    direction: sun.direction,
                    illuminanceLux: max(0, weatherIlluminance),
                    colorTemperatureKelvin: sun.colorTemperatureKelvin,
                    angularDiameterDegrees: sun.angularDiameterDegrees
                )
            } else {
                descriptor.sun = DirectionalSunDescriptor(
                    direction: solarPosition.direction,
                    illuminanceLux: max(0, weatherIlluminance),
                    colorTemperatureKelvin: correlatedColorTemperature(altitudeDegrees: solarPosition.altitudeDegrees,
                                                                       turbidity: settings.turbidity)
                )
            }
        } else if weatherRecord.directNormalRadiationWhPerSquareMeter != nil {
            descriptor.sun = nil
        }

        if let diffuseHorizontalRadiation = weatherRecord.diffuseHorizontalRadiationWhPerSquareMeter {
            let diffuseIlluminance = max(0, diffuseHorizontalRadiation * luminousEfficacy)
            descriptor.skyLuminanceCandelaPerSquareMeter = diffuseIlluminance / Double.pi
        } else if let globalHorizontalRadiation = weatherRecord.globalHorizontalRadiationWhPerSquareMeter {
            let globalIlluminance = max(0, globalHorizontalRadiation * luminousEfficacy)
            descriptor.skyLuminanceCandelaPerSquareMeter = max(0, globalIlluminance / (2 * Double.pi))
        }

        if let skyCover = weatherRecord.totalSkyCoverTenths,
           skyCover >= 8,
           (weatherRecord.directNormalRadiationWhPerSquareMeter ?? 0) <= 25 {
            descriptor.mode = .overcastSky
            descriptor.sun = nil
        }

        return descriptor
    }

    private func correlatedColorTemperature(altitudeDegrees: Double, turbidity: Double) -> Double {
        let altitudeFactor = max(0, min(1, altitudeDegrees / 60))
        let clearSkyKelvin = 2_200 + altitudeFactor * 4_300
        let turbidityWarmth = max(0, turbidity - 2) * 110
        return max(1_800, clearSkyKelvin - turbidityWarmth)
    }
}
