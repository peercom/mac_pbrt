import Foundation

public enum SunStudyPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case custom = "Custom"
    case springEquinox = "Spring Equinox"
    case summerSolstice = "Summer Solstice"
    case autumnEquinox = "Autumn Equinox"
    case winterSolstice = "Winter Solstice"

    public var id: String { rawValue }
}

public struct SunStudyConfiguration: Codable, Equatable, Sendable {
    public var preset: SunStudyPreset
    public var startHour: Int
    public var endHour: Int
    public var hourStep: Int

    public init(preset: SunStudyPreset = .springEquinox,
                startHour: Int = 8,
                endHour: Int = 18,
                hourStep: Int = 1) {
        self.preset = preset
        self.startHour = max(0, min(23, startHour))
        self.endHour = max(0, min(23, endHour))
        self.hourStep = max(1, min(12, hourStep))
        if self.endHour < self.startHour {
            self.endHour = self.startHour
        }
    }

    public func studyDate(for baseDate: Date, calendar: Calendar = .gregorianUTC) -> Date {
        guard preset != .custom else {
            return baseDate
        }

        let year = calendar.component(.year, from: baseDate)
        let monthDay: (month: Int, day: Int)
        switch preset {
        case .custom:
            monthDay = (calendar.component(.month, from: baseDate), calendar.component(.day, from: baseDate))
        case .springEquinox:
            monthDay = (3, 20)
        case .summerSolstice:
            monthDay = (6, 21)
        case .autumnEquinox:
            monthDay = (9, 22)
        case .winterSolstice:
            monthDay = (12, 21)
        }

        var components = calendar.dateComponents([.hour, .minute, .second], from: baseDate)
        components.year = year
        components.month = monthDay.month
        components.day = monthDay.day
        return calendar.date(from: components) ?? baseDate
    }

    public func sampleDates(baseDate: Date, calendar: Calendar = .gregorianUTC) -> [Date] {
        let date = studyDate(for: baseDate, calendar: calendar)
        let baseComponents = calendar.dateComponents([.year, .month, .day], from: date)
        return stride(from: startHour, through: endHour, by: hourStep).compactMap { hour in
            var components = baseComponents
            components.hour = hour
            components.minute = 0
            components.second = 0
            return calendar.date(from: components)
        }
    }
}

public struct SunStudySample: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var solarPosition: SolarPosition
    public var environment: EnvironmentLightingDescriptor
    public var weatherRecord: ArchitecturalWeatherRecord?

    public init(id: UUID = UUID(),
                date: Date,
                solarPosition: SolarPosition,
                environment: EnvironmentLightingDescriptor,
                weatherRecord: ArchitecturalWeatherRecord? = nil) {
        self.id = id
        self.date = date
        self.solarPosition = solarPosition
        self.environment = environment
        self.weatherRecord = weatherRecord
    }
}

public struct SunStudyPlanner: Sendable {
    private let solarEngine: SolarEngine
    private let skyEngine: PhysicalSkyEngine

    public init(solarEngine: SolarEngine = SolarEngine(), skyEngine: PhysicalSkyEngine = PhysicalSkyEngine()) {
        self.solarEngine = solarEngine
        self.skyEngine = skyEngine
    }

    public func samples(for project: ArchitecturalProject,
                        baseDate: Date,
                        configuration: SunStudyConfiguration,
                        skySettings: PhysicalSkySettings,
                        weatherFile: ArchitecturalWeatherFile? = nil) -> [SunStudySample] {
        configuration.sampleDates(baseDate: baseDate).map { date in
            let solar = solarEngine.position(for: SolarStudyInput(location: project.location,
                                                                  orientation: project.orientation,
                                                                  date: date))
            let weatherRecord = weatherFile?.record(for: date)
            let environment = skyEngine.environment(for: solar,
                                                    settings: skySettings,
                                                    weatherRecord: weatherRecord)
            return SunStudySample(date: date,
                                  solarPosition: solar,
                                  environment: environment,
                                  weatherRecord: weatherRecord)
        }
    }
}
