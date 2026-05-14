import Foundation

public struct SolarStudyInput: Codable, Equatable, Sendable {
    public var location: GeoLocation
    public var orientation: ProjectOrientation
    public var date: Date

    public init(location: GeoLocation, orientation: ProjectOrientation = ProjectOrientation(), date: Date) {
        self.location = location
        self.orientation = orientation
        self.date = date
    }
}

public struct SolarPosition: Codable, Equatable, Sendable {
    public var altitudeDegrees: Double
    public var azimuthDegrees: Double
    public var projectAzimuthDegrees: Double
    public var direction: SIMD3<Double>

    public init(altitudeDegrees: Double, azimuthDegrees: Double, projectAzimuthDegrees: Double, direction: SIMD3<Double>) {
        self.altitudeDegrees = altitudeDegrees
        self.azimuthDegrees = azimuthDegrees
        self.projectAzimuthDegrees = projectAzimuthDegrees
        self.direction = direction
    }
}

public struct SolarDaySummary: Codable, Equatable, Sendable {
    public var sunrise: Date?
    public var solarNoon: Date
    public var sunset: Date?
    public var daylightDurationSeconds: TimeInterval

    public init(sunrise: Date?, solarNoon: Date, sunset: Date?, daylightDurationSeconds: TimeInterval) {
        self.sunrise = sunrise
        self.solarNoon = solarNoon
        self.sunset = sunset
        self.daylightDurationSeconds = daylightDurationSeconds
    }
}

public protocol SolarPositioning: Sendable {
    func position(for input: SolarStudyInput) -> SolarPosition
    func daySummary(for input: SolarStudyInput) -> SolarDaySummary
}

public struct SolarEngine: SolarPositioning {
    public init() {}

    public func position(for input: SolarStudyInput) -> SolarPosition {
        let calendar = Calendar.gregorianUTC
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: input.date)
        let dayOfYear = Double(calendar.ordinality(of: .day, in: .year, for: input.date) ?? 1)
        let hour = Double(components.hour ?? 0)
        let minute = Double(components.minute ?? 0)
        let second = Double(components.second ?? 0)
        let fractionalHourUTC = hour + minute / 60 + second / 3600
        let gamma = 2 * Double.pi / 365 * (dayOfYear - 1 + (fractionalHourUTC - 12) / 24)

        let equationOfTime = 229.18 * (
            0.000075
            + 0.001868 * cos(gamma)
            - 0.032077 * sin(gamma)
            - 0.014615 * cos(2 * gamma)
            - 0.040849 * sin(2 * gamma)
        )
        let declination = 0.006918
            - 0.399912 * cos(gamma)
            + 0.070257 * sin(gamma)
            - 0.006758 * cos(2 * gamma)
            + 0.000907 * sin(2 * gamma)
            - 0.002697 * cos(3 * gamma)
            + 0.00148 * sin(3 * gamma)

        let trueSolarMinutes = AngleMath.positiveModulo(
            fractionalHourUTC * 60 + equationOfTime + 4 * input.location.longitude,
            modulus: 1440
        )
        let hourAngleDegrees = trueSolarMinutes / 4 < 0 ? trueSolarMinutes / 4 + 180 : trueSolarMinutes / 4 - 180
        let hourAngle = hourAngleDegrees.radians
        let latitude = input.location.latitude.radians

        let cosZenith = sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hourAngle)
        let zenith = acos(max(-1, min(1, cosZenith)))
        let altitude = 90 - zenith.degrees

        let azimuth = atan2(
            sin(hourAngle),
            cos(hourAngle) * sin(latitude) - tan(declination) * cos(latitude)
        ).degrees + 180
        let normalizedAzimuth = AngleMath.normalizedDegrees(azimuth)
        let projectAzimuth = AngleMath.normalizedDegrees(normalizedAzimuth - input.orientation.rendererNorthDegrees)
        let direction = SolarEngine.direction(altitudeDegrees: altitude, azimuthDegrees: projectAzimuth)

        return SolarPosition(
            altitudeDegrees: altitude,
            azimuthDegrees: normalizedAzimuth,
            projectAzimuthDegrees: projectAzimuth,
            direction: direction
        )
    }

    public func daySummary(for input: SolarStudyInput) -> SolarDaySummary {
        let calendar = Calendar.gregorianUTC
        let dayStart = calendar.startOfDay(for: input.date)
        let dayOfYear = Double(calendar.ordinality(of: .day, in: .year, for: dayStart) ?? 1)
        let gamma = 2 * Double.pi / 365 * (dayOfYear - 1)
        let equationOfTime = 229.18 * (
            0.000075
            + 0.001868 * cos(gamma)
            - 0.032077 * sin(gamma)
            - 0.014615 * cos(2 * gamma)
            - 0.040849 * sin(2 * gamma)
        )
        let declination = 0.006918
            - 0.399912 * cos(gamma)
            + 0.070257 * sin(gamma)
            - 0.006758 * cos(2 * gamma)
            + 0.000907 * sin(2 * gamma)
            - 0.002697 * cos(3 * gamma)
            + 0.00148 * sin(3 * gamma)

        let latitude = input.location.latitude.radians
        let zenithAtSunrise = 90.833.radians
        let cosHourAngle = (cos(zenithAtSunrise) / (cos(latitude) * cos(declination))) - tan(latitude) * tan(declination)
        let solarNoonMinutesUTC = 720 - 4 * input.location.longitude - equationOfTime
        let solarNoon = dayStart.addingTimeInterval(solarNoonMinutesUTC * 60)

        if cosHourAngle > 1 {
            return SolarDaySummary(sunrise: nil, solarNoon: solarNoon, sunset: nil, daylightDurationSeconds: 0)
        }
        if cosHourAngle < -1 {
            return SolarDaySummary(sunrise: nil, solarNoon: solarNoon, sunset: nil, daylightDurationSeconds: 24 * 3600)
        }

        let hourAngle = acos(cosHourAngle).degrees
        let sunriseMinutesUTC = solarNoonMinutesUTC - hourAngle * 4
        let sunsetMinutesUTC = solarNoonMinutesUTC + hourAngle * 4
        let sunrise = dayStart.addingTimeInterval(sunriseMinutesUTC * 60)
        let sunset = dayStart.addingTimeInterval(sunsetMinutesUTC * 60)

        return SolarDaySummary(
            sunrise: sunrise,
            solarNoon: solarNoon,
            sunset: sunset,
            daylightDurationSeconds: sunset.timeIntervalSince(sunrise)
        )
    }

    private static func direction(altitudeDegrees: Double, azimuthDegrees: Double) -> SIMD3<Double> {
        let altitude = altitudeDegrees.radians
        let azimuth = azimuthDegrees.radians
        let horizontal = cos(altitude)
        return SIMD3<Double>(
            horizontal * sin(azimuth),
            sin(altitude),
            horizontal * cos(azimuth)
        )
    }
}

extension Calendar {
    public static var gregorianUTC: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}

extension AngleMath {
    static func positiveModulo(_ value: Double, modulus: Double) -> Double {
        let result = value.truncatingRemainder(dividingBy: modulus)
        return result >= 0 ? result : result + modulus
    }
}

extension Double {
    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
}
