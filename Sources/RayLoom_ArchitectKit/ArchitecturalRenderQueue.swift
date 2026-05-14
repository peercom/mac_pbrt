import Foundation

public enum ArchitecturalRenderJobKind: String, Codable, CaseIterable, Sendable {
    case singleFrame
    case sunStudyContactSheet
}

public enum ArchitecturalRenderJobStatus: String, Codable, CaseIterable, Sendable {
    case queued
    case rendering
    case completed
    case failed
    case cancelled
}

public struct ArchitecturalRenderFrame: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var date: Date
    public var solarPosition: SolarPosition
    public var environment: EnvironmentLightingDescriptor
    public var renderIntent: ArchitecturalRendererSceneIntent?

    public init(id: UUID = UUID(),
                label: String,
                date: Date,
                solarPosition: SolarPosition,
                environment: EnvironmentLightingDescriptor,
                renderIntent: ArchitecturalRendererSceneIntent? = nil) {
        self.id = id
        self.label = label
        self.date = date
        self.solarPosition = solarPosition
        self.environment = environment
        self.renderIntent = renderIntent
    }
}

public struct ArchitecturalRenderJob: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: ArchitecturalRenderJobKind
    public var name: String
    public var preset: ArchitecturalRenderPreset
    public var frames: [ArchitecturalRenderFrame]
    public var status: ArchitecturalRenderJobStatus
    public var createdAt: Date

    public init(id: UUID = UUID(),
                kind: ArchitecturalRenderJobKind,
                name: String,
                preset: ArchitecturalRenderPreset,
                frames: [ArchitecturalRenderFrame],
                status: ArchitecturalRenderJobStatus = .queued,
                createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.name = name
        self.preset = preset
        self.frames = frames
        self.status = status
        self.createdAt = createdAt
    }
}

public struct ArchitecturalRenderExecutionPacket: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(jobID.uuidString):\(frameID.uuidString)" }
    public var jobID: UUID
    public var frameID: UUID
    public var jobKind: ArchitecturalRenderJobKind
    public var jobName: String
    public var frameLabel: String
    public var presetName: String
    public var outputBasename: String
    public var renderIntent: ArchitecturalRendererSceneIntent

    public init(jobID: UUID,
                frameID: UUID,
                jobKind: ArchitecturalRenderJobKind,
                jobName: String,
                frameLabel: String,
                presetName: String,
                outputBasename: String,
                renderIntent: ArchitecturalRendererSceneIntent) {
        self.jobID = jobID
        self.frameID = frameID
        self.jobKind = jobKind
        self.jobName = jobName
        self.frameLabel = frameLabel
        self.presetName = presetName
        self.outputBasename = outputBasename
        self.renderIntent = renderIntent
    }
}

public struct ArchitecturalRenderQueue: Codable, Equatable, Sendable {
    public var jobs: [ArchitecturalRenderJob]

    public init(jobs: [ArchitecturalRenderJob] = []) {
        self.jobs = jobs
    }

    public var queuedFrameCount: Int {
        jobs.reduce(0) { count, job in
            guard job.status == .queued || job.status == .rendering else {
                return count
            }
            return count + job.frames.count
        }
    }

    public var renderableFrameCount: Int {
        jobs.reduce(0) { count, job in
            guard job.status == .queued || job.status == .rendering else {
                return count
            }
            return count + job.frames.filter { $0.renderIntent?.isRenderable == true }.count
        }
    }

    public var blockedFrameCount: Int {
        max(0, queuedFrameCount - renderableFrameCount)
    }

    public var executionPackets: [ArchitecturalRenderExecutionPacket] {
        jobs.flatMap { job in
            guard job.status == .queued || job.status == .rendering else {
                return [ArchitecturalRenderExecutionPacket]()
            }
            return job.frames.compactMap { frame in
                guard let intent = frame.renderIntent, intent.isRenderable else {
                    return nil
                }
                return ArchitecturalRenderExecutionPacket(
                    jobID: job.id,
                    frameID: frame.id,
                    jobKind: job.kind,
                    jobName: job.name,
                    frameLabel: frame.label,
                    presetName: job.preset.name,
                    outputBasename: outputBasename(jobName: job.name, frameLabel: frame.label),
                    renderIntent: intent
                )
            }
        }
    }

    public var nextExecutionPacket: ArchitecturalRenderExecutionPacket? {
        executionPackets.first
    }

    public mutating func enqueue(_ job: ArchitecturalRenderJob) {
        jobs.append(job)
    }

    public mutating func beginNextRenderableJob() -> ArchitecturalRenderExecutionPacket? {
        guard let packet = nextExecutionPacket,
              let jobIndex = jobs.firstIndex(where: { $0.id == packet.jobID }) else {
            return nil
        }
        jobs[jobIndex].status = .rendering
        return packet
    }

    private func outputBasename(jobName: String, frameLabel: String) -> String {
        let raw = "\(jobName) \(frameLabel)"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = raw.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(scalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "render-frame" : collapsed
    }
}

public struct ArchitecturalRenderQueueBuilder: Sendable {
    public init() {}

    public func contactSheetJob(project: ArchitecturalProject,
                                preset: ArchitecturalRenderPreset,
                                samples: [SunStudySample],
                                baseRenderIntent: ArchitecturalRendererSceneIntent? = nil,
                                createdAt: Date = Date()) -> ArchitecturalRenderJob {
        let frames = samples.map { sample in
            ArchitecturalRenderFrame(
                label: frameLabel(for: sample.date),
                date: sample.date,
                solarPosition: sample.solarPosition,
                environment: sample.environment,
                renderIntent: baseRenderIntent?.with(environment: sample.environment, preset: preset)
            )
        }

        return ArchitecturalRenderJob(
            kind: .sunStudyContactSheet,
            name: "\(project.name) Sun Study",
            preset: preset,
            frames: frames,
            createdAt: createdAt
        )
    }

    public func singleFrameJob(project: ArchitecturalProject,
                               preset: ArchitecturalRenderPreset,
                               date: Date,
                               solarPosition: SolarPosition,
                               environment: EnvironmentLightingDescriptor,
                               renderIntent: ArchitecturalRendererSceneIntent? = nil,
                               createdAt: Date = Date()) -> ArchitecturalRenderJob {
        ArchitecturalRenderJob(
            kind: .singleFrame,
            name: "\(project.name) Render",
            preset: preset,
            frames: [
                ArchitecturalRenderFrame(
                    label: frameLabel(for: date),
                    date: date,
                    solarPosition: solarPosition,
                    environment: environment,
                    renderIntent: renderIntent?.with(environment: environment, preset: preset)
                )
            ],
            createdAt: createdAt
        )
    }

    private func frameLabel(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = .gregorianUTC
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
