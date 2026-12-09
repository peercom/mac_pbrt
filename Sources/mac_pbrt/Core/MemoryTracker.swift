import Foundation
import Darwin.Mach
import Metal

/// Opt-in phase measurements. Footprint and Metal allocations overlap on unified
/// memory and must be reported separately, never added together.
final class RenderMemoryBenchmark: @unchecked Sendable {
    static let shared = RenderMemoryBenchmark()
    private let enabled = ProcessInfo.processInfo.environment["PBRT_MEMORY_BENCHMARK"] == "1"
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var device: MTLDevice?
    private var phase = ""
    private var started: TimeInterval = 0
    private var footprint: UInt64 = 0
    private var metalBytes = 0
    private var records: [[String: Any]] = []

    func begin(_ name: String, device: MTLDevice? = nil) {
        guard enabled else { return }
        lock.lock()
        defer { lock.unlock() }
        sampleLocked()
        finishPhaseLocked()
        if let device { self.device = device }
        phase = name
        started = ProcessInfo.processInfo.systemUptime
        footprint = 0
        metalBytes = 0
        sampleLocked()
        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "RenderMemoryBenchmark"))
            timer.schedule(deadline: .now(), repeating: .milliseconds(20))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.sampleLocked()
                self.lock.unlock()
            }
            self.timer = timer
            timer.resume()
        }
    }

    func finish() {
        guard enabled else { return }
        lock.lock()
        timer?.cancel()
        timer = nil
        sampleLocked()
        finishPhaseLocked()
        let result = records
        records = []
        phase = ""
        device = nil
        lock.unlock()
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            DiagnosticsLogger(options: .init(level: .summary)).log("[MemoryBenchmark] \(json)")
        }
    }

    private func finishPhaseLocked() {
        guard !phase.isEmpty else { return }
        records.append(["phase": phase,
                        "seconds": ProcessInfo.processInfo.systemUptime - started,
                        "peakFootprintBytes": footprint,
                        "peakMetalBytes": metalBytes])
    }

    private func sampleLocked() {
        footprint = max(footprint, currentProcessFootprintBytes())
        metalBytes = max(metalBytes, device?.currentAllocatedSize ?? 0)
    }
}

func currentProcessFootprintBytes() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

public final class MemoryTracker: @unchecked Sendable {
    public static let shared = MemoryTracker()

    private struct TypeStats {
        var allocationCount: Int = 0
        var totalBytes: Int = 0
    }

    private var stats: [String: TypeStats] = [:]
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private let diagnostics = DiagnosticsLogger()

    private init() {}

    // MARK: - Start / Stop

    public func start(interval: TimeInterval = 10.0) {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + interval, repeating: interval)
        t.setEventHandler { [weak self] in
            self?.dump()
        }
        t.resume()
        timer = t
        diagnostics.log(.debug, "[MemoryTracker] Started — dumping every \(Int(interval))s")
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    // MARK: - Tracking

    public func track(_ type: String, bytes: Int, count: Int = 1) {
        lock.lock()
        var s = stats[type, default: TypeStats()]
        s.allocationCount += count
        s.totalBytes += bytes
        stats[type] = s
        lock.unlock()
    }

    public func untrack(_ type: String, bytes: Int, count: Int = 1) {
        lock.lock()
        if var s = stats[type] {
            s.allocationCount = max(0, s.allocationCount - count)
            s.totalBytes = max(0, s.totalBytes - bytes)
            stats[type] = s
        }
        lock.unlock()
    }

    // MARK: - Dump

    public func dump() {
        lock.lock()
        let snapshot = stats.sorted { $0.value.totalBytes > $1.value.totalBytes }
        lock.unlock()

        guard !snapshot.isEmpty else {
            diagnostics.log(.debug, "[MemoryTracker] No allocations tracked.")
            return
        }

        var totalBytes = 0
        var totalCount = 0
        var lines: [String] = []
        lines.append("┌─────────────────────────────────────────────────────────────────┐")
        lines.append("│ Memory Tracker Summary                                          │")
        lines.append("├──────────────────────────────┬──────────────┬────────────────────┤")
        lines.append("│ Type                         │   Count      │   Memory           │")
        lines.append("├──────────────────────────────┼──────────────┼────────────────────┤")
        for (type, s) in snapshot {
            let name = type.padding(toLength: 28, withPad: " ", startingAt: 0)
            let count = String(s.allocationCount).leftPad(12)
            let mem = formatBytes(s.totalBytes).leftPad(18)
            lines.append("│ \(name) │ \(count) │ \(mem) │")
            totalBytes += s.totalBytes
            totalCount += s.allocationCount
        }
        lines.append("├──────────────────────────────┼──────────────┼────────────────────┤")
        let totalName = "TOTAL".padding(toLength: 28, withPad: " ", startingAt: 0)
        let totalCountStr = String(totalCount).leftPad(12)
        let totalMemStr = formatBytes(totalBytes).leftPad(18)
        lines.append("│ \(totalName) │ \(totalCountStr) │ \(totalMemStr) │")
        lines.append("└──────────────────────────────┴──────────────┴────────────────────┘")

        diagnostics.log(.debug, lines.joined(separator: "\n"))
    }

    public func reset() {
        lock.lock()
        stats.removeAll()
        lock.unlock()
    }

    // MARK: - Formatting

    private func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        } else if bytes < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", Double(bytes) / (1024.0 * 1024.0 * 1024.0))
        }
    }
}

private extension String {
    func leftPad(_ length: Int) -> String {
        if self.count >= length { return self }
        return String(repeating: " ", count: length - self.count) + self
    }
}
