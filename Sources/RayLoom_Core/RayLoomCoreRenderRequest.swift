import Foundation

public enum RayLoomCoreGeometryFormat: String, Codable, Equatable, Sendable {
    case obj
}

public struct RayLoomCorePhotometricDistribution: Codable, Equatable, Sendable {
    public struct CandelaSampleBin: Codable, Equatable, Sendable {
        public var horizontalIndex: Int
        public var verticalIndex: Int
        public var probability: Double
        public var candela: Double

        public init(horizontalIndex: Int,
                    verticalIndex: Int,
                    probability: Double,
                    candela: Double) {
            self.horizontalIndex = max(0, horizontalIndex)
            self.verticalIndex = max(0, verticalIndex)
            self.probability = max(0, probability)
            self.candela = max(0, candela)
        }
    }

    public var format: String
    public var sourceName: String?
    public var lampCount: Int
    public var lumensPerLamp: Double
    public var candelaMultiplier: Double
    public var verticalAngles: [Double]
    public var horizontalAngles: [Double]
    public var candelaValues: [Double]
    public var maxCandela: Double
    public var photometricType: Int
    public var unitsType: Int
    public var dimensions: [Double]

    public init(format: String,
                sourceName: String?,
                lampCount: Int,
                lumensPerLamp: Double,
                candelaMultiplier: Double,
                verticalAngles: [Double],
                horizontalAngles: [Double],
                candelaValues: [Double],
                maxCandela: Double,
                photometricType: Int,
                unitsType: Int,
                dimensions: [Double]) {
        self.format = format
        self.sourceName = sourceName
        self.lampCount = max(0, lampCount)
        self.lumensPerLamp = max(0, lumensPerLamp)
        self.candelaMultiplier = max(0, candelaMultiplier)
        self.verticalAngles = verticalAngles
        self.horizontalAngles = horizontalAngles
        self.candelaValues = candelaValues.map { max(0, $0) }
        self.maxCandela = max(0, maxCandela)
        self.photometricType = photometricType
        self.unitsType = unitsType
        var clampedDimensions = Array(dimensions.prefix(3)).map { max(0, $0) }
        while clampedDimensions.count < 3 {
            clampedDimensions.append(0)
        }
        self.dimensions = clampedDimensions
    }

    public var expectedCandelaCount: Int {
        verticalAngles.count * horizontalAngles.count
    }

    public var hasValidCandelaTable: Bool {
        !verticalAngles.isEmpty
            && !horizontalAngles.isEmpty
            && candelaValues.count == expectedCandelaCount
            && isMonotonic(verticalAngles)
            && isMonotonic(horizontalAngles)
    }

    public func candela(horizontalDegrees: Double, verticalDegrees: Double) -> Double? {
        guard hasValidCandelaTable else {
            return nil
        }
        let horizontal = clamped(horizontalDegrees,
                                 lower: horizontalAngles[0],
                                 upper: horizontalAngles[horizontalAngles.count - 1])
        let vertical = clamped(verticalDegrees,
                               lower: verticalAngles[0],
                               upper: verticalAngles[verticalAngles.count - 1])
        let hBracket = bracket(for: horizontal, in: horizontalAngles)
        let vBracket = bracket(for: vertical, in: verticalAngles)
        let c00 = candela(horizontalIndex: hBracket.lower, verticalIndex: vBracket.lower)
        let c01 = candela(horizontalIndex: hBracket.lower, verticalIndex: vBracket.upper)
        let c10 = candela(horizontalIndex: hBracket.upper, verticalIndex: vBracket.lower)
        let c11 = candela(horizontalIndex: hBracket.upper, verticalIndex: vBracket.upper)
        let verticalLower = lerp(c00, c01, vBracket.t)
        let verticalUpper = lerp(c10, c11, vBracket.t)
        return lerp(verticalLower, verticalUpper, hBracket.t)
    }

    public var totalCandelaWeight: Double {
        guard hasValidCandelaTable else {
            return 0
        }
        return candelaValues.reduce(0, +)
    }

    public var normalizedCandelaWeights: [Double] {
        guard totalCandelaWeight > 0 else {
            return Array(repeating: 0, count: candelaValues.count)
        }
        return candelaValues.map { $0 / totalCandelaWeight }
    }

    public var cumulativeCandelaWeights: [Double] {
        var cumulative = 0.0
        return normalizedCandelaWeights.map { weight in
            cumulative += weight
            return min(1, cumulative)
        }
    }

    public func sampleCandelaBin(unitSample: Double) -> CandelaSampleBin? {
        guard hasValidCandelaTable,
              totalCandelaWeight > 0 else {
            return nil
        }
        let sample = clamped(unitSample, lower: 0, upper: 1)
        let weights = normalizedCandelaWeights
        let cdf = cumulativeCandelaWeights
        let flatIndex = cdf.firstIndex { sample <= $0 } ?? cdf.count - 1
        let horizontalIndex = flatIndex / verticalAngles.count
        let verticalIndex = flatIndex % verticalAngles.count
        return CandelaSampleBin(horizontalIndex: horizontalIndex,
                                verticalIndex: verticalIndex,
                                probability: weights[flatIndex],
                                candela: candelaValues[flatIndex])
    }

    private func candela(horizontalIndex: Int, verticalIndex: Int) -> Double {
        candelaValues[horizontalIndex * verticalAngles.count + verticalIndex]
    }

    private func bracket(for value: Double, in values: [Double]) -> (lower: Int, upper: Int, t: Double) {
        if values.count == 1 {
            return (0, 0, 0)
        }
        if value <= values[0] {
            return (0, 0, 0)
        }
        let last = values.count - 1
        if value >= values[last] {
            return (last, last, 0)
        }
        for index in 0..<last where value <= values[index + 1] {
            let lower = values[index]
            let upper = values[index + 1]
            let t = upper == lower ? 0 : (value - lower) / (upper - lower)
            return (index, index + 1, t)
        }
        return (last, last, 0)
    }

    private func isMonotonic(_ values: [Double]) -> Bool {
        guard values.count > 1 else {
            return true
        }
        return zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
    }

    private func clamped(_ value: Double, lower: Double, upper: Double) -> Double {
        max(lower, min(upper, value))
    }

    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}

public struct RayLoomCoreLightRequest: Codable, Equatable, Sendable {
    public var name: String
    public var type: String
    public var color: [Double]
    public var intensity: Double?
    public var intensityUnit: String?
    public var effectiveLumens: Double?
    public var colorTemperatureKelvin: Double?
    public var range: Double?
    public var innerConeAngle: Double?
    public var outerConeAngle: Double?
    public var position: [Double]?
    public var direction: [Double]?
    public var group: String?
    public var iesProfileName: String?
    public var iesProfilePath: String?
    public var manufacturer: String?
    public var photometricDistribution: RayLoomCorePhotometricDistribution?

    public init(name: String,
                type: String,
                color: [Double],
                intensity: Double?,
                intensityUnit: String? = nil,
                effectiveLumens: Double? = nil,
                colorTemperatureKelvin: Double? = nil,
                range: Double?,
                innerConeAngle: Double?,
                outerConeAngle: Double?,
                position: [Double]? = nil,
                direction: [Double]? = nil,
                group: String? = nil,
                iesProfileName: String? = nil,
                iesProfilePath: String? = nil,
                manufacturer: String? = nil,
                photometricDistribution: RayLoomCorePhotometricDistribution? = nil) {
        self.name = name
        self.type = type
        self.color = color
        self.intensity = intensity.map { max(0, $0) }
        self.intensityUnit = intensityUnit
        self.effectiveLumens = effectiveLumens.map { max(0, $0) }
        self.colorTemperatureKelvin = colorTemperatureKelvin.map { max(1_000, min(20_000, $0)) }
        self.range = range.map { max(0, $0) }
        self.innerConeAngle = innerConeAngle.map { max(0, $0) }
        self.outerConeAngle = outerConeAngle.map { max(0, $0) }
        self.position = position.map { Array($0.prefix(3)) }
        self.direction = direction.map { Array($0.prefix(3)) }
        self.group = group
        self.iesProfileName = iesProfileName
        self.iesProfilePath = iesProfilePath
        self.manufacturer = manufacturer
        self.photometricDistribution = photometricDistribution
    }
}

public struct RayLoomCoreMaterialRequest: Codable, Equatable, Sendable {
    public var name: String
    public var baseColor: [Double]
    public var roughness: Double?
    public var metallic: Double?
    public var opacity: Double?
    public var textureReferences: [String: String]
    public var textureScaleMeters: [Double]?
    public var textureRotationDegrees: Double?
    public var ior: Double?
    public var transmission: Double?
    public var absorption: Double?
    public var thicknessMeters: Double?
    public var shadowTransparency: Double?

    public init(name: String,
                baseColor: [Double],
                roughness: Double?,
                metallic: Double?,
                opacity: Double?,
                textureReferences: [String: String] = [:],
                textureScaleMeters: [Double]? = nil,
                textureRotationDegrees: Double? = nil,
                ior: Double? = nil,
                transmission: Double? = nil,
                absorption: Double? = nil,
                thicknessMeters: Double? = nil,
                shadowTransparency: Double? = nil) {
        self.name = name
        self.baseColor = Array(baseColor.prefix(3)).map { max(0, $0) }
        while self.baseColor.count < 3 {
            self.baseColor.append(1)
        }
        self.roughness = roughness.map { max(0, min(1, $0)) }
        self.metallic = metallic.map { max(0, min(1, $0)) }
        self.opacity = opacity.map { max(0, min(1, $0)) }
        self.textureReferences = textureReferences
        if let textureScaleMeters {
            var clampedScale = Array(textureScaleMeters.prefix(2)).map { max(0.001, $0) }
            if clampedScale.count == 1 {
                clampedScale.append(clampedScale[0])
            }
            self.textureScaleMeters = clampedScale.isEmpty ? nil : clampedScale
        } else {
            self.textureScaleMeters = nil
        }
        self.textureRotationDegrees = textureRotationDegrees
        self.ior = ior.map { max(1, min(2.5, $0)) }
        self.transmission = transmission.map { max(0, min(1, $0)) }
        self.absorption = absorption.map { max(0, min(1, $0)) }
        self.thicknessMeters = thicknessMeters.map { max(0.0001, $0) }
        self.shadowTransparency = shadowTransparency.map { max(0, min(1, $0)) }
    }
}

public struct RayLoomCoreSceneAsset: Codable, Equatable, Sendable {
    public var geometryFormat: RayLoomCoreGeometryFormat
    public var geometryPath: String
    public var materialPath: String?
    public var sourcePath: String?
    public var textureSearchPaths: [String]
    public var copiedTexturePaths: [String]
    public var materials: [RayLoomCoreMaterialRequest]
    public var lights: [RayLoomCoreLightRequest]
    public var triangleCount: Int
    public var materialCount: Int

    public init(geometryFormat: RayLoomCoreGeometryFormat,
                geometryPath: String,
                materialPath: String?,
                sourcePath: String?,
                textureSearchPaths: [String],
                copiedTexturePaths: [String] = [],
                materials: [RayLoomCoreMaterialRequest] = [],
                lights: [RayLoomCoreLightRequest] = [],
                triangleCount: Int,
                materialCount: Int) {
        self.geometryFormat = geometryFormat
        self.geometryPath = geometryPath
        self.materialPath = materialPath
        self.sourcePath = sourcePath
        self.textureSearchPaths = textureSearchPaths
        self.copiedTexturePaths = copiedTexturePaths
        self.materials = materials
        self.lights = lights
        self.triangleCount = max(0, triangleCount)
        self.materialCount = max(0, materialCount)
    }
}

public struct RayLoomCoreCameraRequest: Codable, Equatable, Sendable {
    public var name: String
    public var projection: String
    public var focalLengthMillimeters: Double
    public var horizontalShift: Double
    public var verticalShift: Double
    public var verticalCorrectionEnabled: Bool
    public var orthographicLike: Bool

    public init(name: String,
                projection: String,
                focalLengthMillimeters: Double,
                horizontalShift: Double,
                verticalShift: Double,
                verticalCorrectionEnabled: Bool,
                orthographicLike: Bool) {
        self.name = name
        self.projection = projection
        self.focalLengthMillimeters = focalLengthMillimeters
        self.horizontalShift = horizontalShift
        self.verticalShift = verticalShift
        self.verticalCorrectionEnabled = verticalCorrectionEnabled
        self.orthographicLike = orthographicLike
    }
}

public struct RayLoomCoreEnvironmentRequest: Codable, Equatable, Sendable {
    public var mode: String
    public var sunDirection: [Double]?
    public var sunIlluminanceLux: Double?
    public var sunColorTemperatureKelvin: Double?
    public var skyLuminanceCandelaPerSquareMeter: Double
    public var groundAlbedo: Double
    public var exposureEV: Double

    public init(mode: String,
                sunDirection: [Double]?,
                sunIlluminanceLux: Double?,
                sunColorTemperatureKelvin: Double?,
                skyLuminanceCandelaPerSquareMeter: Double,
                groundAlbedo: Double,
                exposureEV: Double) {
        self.mode = mode
        self.sunDirection = sunDirection
        self.sunIlluminanceLux = sunIlluminanceLux
        self.sunColorTemperatureKelvin = sunColorTemperatureKelvin
        self.skyLuminanceCandelaPerSquareMeter = skyLuminanceCandelaPerSquareMeter
        self.groundAlbedo = groundAlbedo
        self.exposureEV = exposureEV
    }
}

public struct RayLoomCoreRenderSettings: Codable, Equatable, Sendable {
    public var presetName: String
    public var quality: String
    public var analysisMode: String
    public var samplesPerPixel: Int
    public var maxDepth: Int
    public var denoisingEnabled: Bool
    public var glassQuality: Double
    public var exposureEV: Double
    public var outputFormat: String
    public var toneMapping: String
    public var causticsEnabled: Bool
    public var transparentBackground: Bool

    public init(presetName: String,
                quality: String,
                analysisMode: String,
                samplesPerPixel: Int,
                maxDepth: Int,
                denoisingEnabled: Bool,
                glassQuality: Double,
                exposureEV: Double,
                outputFormat: String,
                toneMapping: String,
                causticsEnabled: Bool,
                transparentBackground: Bool) {
        self.presetName = presetName
        self.quality = quality
        self.analysisMode = analysisMode
        self.samplesPerPixel = max(1, samplesPerPixel)
        self.maxDepth = max(1, maxDepth)
        self.denoisingEnabled = denoisingEnabled
        self.glassQuality = max(0, min(1, glassQuality))
        self.exposureEV = exposureEV
        self.outputFormat = outputFormat
        self.toneMapping = toneMapping
        self.causticsEnabled = causticsEnabled
        self.transparentBackground = transparentBackground
    }
}

public struct RayLoomCoreRenderRequest: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var jobID: UUID
    public var frameID: UUID
    public var jobKind: String
    public var jobName: String
    public var frameLabel: String
    public var outputBasename: String
    public var projectID: UUID
    public var projectName: String
    public var unitScaleToMeters: Double
    public var rendererNorthDegrees: Double
    public var scene: RayLoomCoreSceneAsset
    public var camera: RayLoomCoreCameraRequest
    public var environment: RayLoomCoreEnvironmentRequest
    public var settings: RayLoomCoreRenderSettings
    public var intentManifestPath: String
    public var requestPath: String?

    public init(schemaVersion: Int = 1,
                jobID: UUID,
                frameID: UUID,
                jobKind: String,
                jobName: String,
                frameLabel: String,
                outputBasename: String,
                projectID: UUID,
                projectName: String,
                unitScaleToMeters: Double,
                rendererNorthDegrees: Double,
                scene: RayLoomCoreSceneAsset,
                camera: RayLoomCoreCameraRequest,
                environment: RayLoomCoreEnvironmentRequest,
                settings: RayLoomCoreRenderSettings,
                intentManifestPath: String,
                requestPath: String? = nil) {
        self.schemaVersion = schemaVersion
        self.jobID = jobID
        self.frameID = frameID
        self.jobKind = jobKind
        self.jobName = jobName
        self.frameLabel = frameLabel
        self.outputBasename = outputBasename
        self.projectID = projectID
        self.projectName = projectName
        self.unitScaleToMeters = unitScaleToMeters
        self.rendererNorthDegrees = rendererNorthDegrees
        self.scene = scene
        self.camera = camera
        self.environment = environment
        self.settings = settings
        self.intentManifestPath = intentManifestPath
        self.requestPath = requestPath
    }
}
