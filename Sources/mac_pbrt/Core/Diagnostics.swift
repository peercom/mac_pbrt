import Foundation

public enum RendererDiagnosticsLevel: Int, Comparable, Sendable {
    case off = 0
    case summary = 1
    case debug = 2
    case trace = 3

    public static func < (lhs: RendererDiagnosticsLevel, rhs: RendererDiagnosticsLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(environmentValue value: String?) {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "0", "off", "none", "false", "no":
            self = .off
        case "2", "debug":
            self = .debug
        case "3", "trace", "verbose":
            self = .trace
        case "1", "summary", "on", "true", "yes":
            self = .summary
        default:
            self = .off
        }
    }
}

public struct RendererDiagnosticsOptions: Sendable {
    public var level: RendererDiagnosticsLevel
    public var enableGPUReadbacks: Bool
    public var writeDebugArtifacts: Bool
    public var enableMemoryTracker: Bool

    public init(level: RendererDiagnosticsLevel = .off,
                enableGPUReadbacks: Bool = false,
                writeDebugArtifacts: Bool = false,
                enableMemoryTracker: Bool = false) {
        self.level = level
        self.enableGPUReadbacks = enableGPUReadbacks
        self.writeDebugArtifacts = writeDebugArtifacts
        self.enableMemoryTracker = enableMemoryTracker
    }

    public static let off = RendererDiagnosticsOptions(level: .off)

    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> RendererDiagnosticsOptions {
        let levelValue = environment["PBRT_DIAGNOSTICS"] ?? environment["RAYLOOM_DIAGNOSTICS"]
        let level = RendererDiagnosticsLevel(environmentValue: levelValue)
        return RendererDiagnosticsOptions(level: level,
                                          enableGPUReadbacks: flag("PBRT_GPU_DEBUG_READBACKS", in: environment),
                                          writeDebugArtifacts: flag("PBRT_WRITE_DEBUG_ARTIFACTS", in: environment),
                                          enableMemoryTracker: flag("PBRT_MEMORY_TRACKER", in: environment))
    }

    public func allows(_ requestedLevel: RendererDiagnosticsLevel) -> Bool {
        level != .off && level >= requestedLevel
    }

    private static func flag(_ key: String, in environment: [String: String]) -> Bool {
        switch environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on":
            return true
        default:
            return false
        }
    }
}

public struct DiagnosticsLogger: Sendable {
    public let options: RendererDiagnosticsOptions

    public init(options: RendererDiagnosticsOptions = .fromEnvironment()) {
        self.options = options
    }

    public func allows(_ level: RendererDiagnosticsLevel) -> Bool {
        options.allows(level)
    }

    public var gpuReadbacksEnabled: Bool {
        options.enableGPUReadbacks && options.allows(.debug)
    }

    public var debugArtifactsEnabled: Bool {
        options.writeDebugArtifacts && options.allows(.debug)
    }

    public var memoryTrackerEnabled: Bool {
        options.enableMemoryTracker && options.allows(.debug)
    }

    public func log(_ level: RendererDiagnosticsLevel = .summary, _ message: @autoclosure () -> String) {
        guard allows(level) else { return }
        print(message())
    }

    public func log(_ message: @autoclosure () -> String) {
        log(.summary, message())
    }
}
