import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func renderQueueBuilderCreatesContactSheetJobFromSunStudySamples() {
    let baseDate = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Library Atrium")
    let samples = SunStudyPlanner().samples(
        for: project,
        baseDate: baseDate,
        configuration: SunStudyConfiguration(preset: .springEquinox, startHour: 9, endHour: 11, hourStep: 1),
        skySettings: PhysicalSkySettings()
    )

    let job = ArchitecturalRenderQueueBuilder().contactSheetJob(
        project: project,
        preset: ArchitecturalRenderPreset.defaults[1],
        samples: samples,
        createdAt: baseDate
    )

    #expect(job.kind == .sunStudyContactSheet)
    #expect(job.name == "Library Atrium Sun Study")
    #expect(job.frames.count == 3)
    #expect(job.frames[0].label == "2025-03-20 09:00")
    #expect(job.status == .queued)
}

@Test func renderQueueBuilderSnapshotsRendererIntentForSingleFrame() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Gallery")
    let solar = SolarPosition(altitudeDegrees: 42,
                              azimuthDegrees: 150,
                              projectAzimuthDegrees: 140,
                              direction: SIMD3<Double>(0.4, 0.66, -0.63))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let intent = renderableIntent(project: project, environment: environment, preset: preset)

    let job = ArchitecturalRenderQueueBuilder().singleFrameJob(project: project,
                                                               preset: preset,
                                                               date: date,
                                                               solarPosition: solar,
                                                               environment: environment,
                                                               renderIntent: intent,
                                                               createdAt: date)

    #expect(job.frames.first?.renderIntent?.projectName == "Gallery")
    #expect(job.frames.first?.renderIntent?.environment.sunIlluminanceLux == environment.sun?.illuminanceLux)
    #expect(job.frames.first?.renderIntent?.renderPreset.presetID == preset.id)
    #expect(job.frames.first?.renderIntent?.isRenderable == true)
}

@Test func renderQueueBuilderSnapshotsPerSampleEnvironmentForContactSheet() {
    let baseDate = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Atrium")
    let preset = ArchitecturalRenderPreset.defaults[1]
    let samples = SunStudyPlanner().samples(
        for: project,
        baseDate: baseDate,
        configuration: SunStudyConfiguration(preset: .springEquinox, startHour: 9, endHour: 10, hourStep: 1),
        skySettings: PhysicalSkySettings()
    )
    let baseIntent = renderableIntent(project: project, environment: samples[0].environment, preset: preset)

    let job = ArchitecturalRenderQueueBuilder().contactSheetJob(project: project,
                                                                preset: preset,
                                                                samples: samples,
                                                                baseRenderIntent: baseIntent,
                                                                createdAt: baseDate)

    #expect(job.frames.count == 2)
    #expect(job.frames[0].renderIntent?.environment.sunDirection == samples[0].environment.sun?.direction)
    #expect(job.frames[1].renderIntent?.environment.sunDirection == samples[1].environment.sun?.direction)
    #expect(job.frames[0].renderIntent?.importSource?.sourceName == "building.obj")
    #expect(job.frames[1].renderIntent?.isRenderable == true)
}

@Test func renderQueueCountsOnlyQueuedAndRenderingFrames() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let solar = SolarPosition(altitudeDegrees: 30,
                              azimuthDegrees: 120,
                              projectAzimuthDegrees: 120,
                              direction: SIMD3<Double>(0.75, 0.5, -0.43))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let frame = ArchitecturalRenderFrame(label: "Frame", date: date, solarPosition: solar, environment: environment)
    let preset = ArchitecturalRenderPreset.defaults[0]

    let queued = ArchitecturalRenderJob(kind: .singleFrame, name: "Queued", preset: preset, frames: [frame])
    let complete = ArchitecturalRenderJob(kind: .singleFrame, name: "Done", preset: preset, frames: [frame], status: .completed)

    let queue = ArchitecturalRenderQueue(jobs: [queued, complete])

    #expect(queue.queuedFrameCount == 1)
}

@Test func renderQueueCountsRenderableAndBlockedQueuedFrames() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Queue")
    let solar = SolarPosition(altitudeDegrees: 30,
                              azimuthDegrees: 120,
                              projectAzimuthDegrees: 120,
                              direction: SIMD3<Double>(0.75, 0.5, -0.43))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let ready = ArchitecturalRenderFrame(label: "Ready",
                                         date: date,
                                         solarPosition: solar,
                                         environment: environment,
                                         renderIntent: renderableIntent(project: project, environment: environment, preset: preset))
    let blocked = ArchitecturalRenderFrame(label: "Blocked",
                                           date: date,
                                           solarPosition: solar,
                                           environment: environment)
    let completeReady = ArchitecturalRenderFrame(label: "Complete",
                                                 date: date,
                                                 solarPosition: solar,
                                                 environment: environment,
                                                 renderIntent: renderableIntent(project: project, environment: environment, preset: preset))
    let queue = ArchitecturalRenderQueue(jobs: [
        ArchitecturalRenderJob(kind: .singleFrame, name: "Queued", preset: preset, frames: [ready, blocked]),
        ArchitecturalRenderJob(kind: .singleFrame, name: "Done", preset: preset, frames: [completeReady], status: .completed)
    ])

    #expect(queue.queuedFrameCount == 2)
    #expect(queue.renderableFrameCount == 1)
    #expect(queue.blockedFrameCount == 1)
}

@Test func renderQueueBuildsExecutionPacketsForRenderableFramesOnly() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Render Wing")
    let solar = SolarPosition(altitudeDegrees: 30,
                              azimuthDegrees: 120,
                              projectAzimuthDegrees: 120,
                              direction: SIMD3<Double>(0.75, 0.5, -0.43))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let ready = ArchitecturalRenderFrame(label: "2025-03-20 12:00",
                                         date: date,
                                         solarPosition: solar,
                                         environment: environment,
                                         renderIntent: renderableIntent(project: project, environment: environment, preset: preset))
    let blocked = ArchitecturalRenderFrame(label: "Blocked",
                                           date: date,
                                           solarPosition: solar,
                                           environment: environment)
    let queue = ArchitecturalRenderQueue(jobs: [
        ArchitecturalRenderJob(kind: .singleFrame,
                               name: "Render Wing Render",
                               preset: preset,
                               frames: [ready, blocked])
    ])

    let packets = queue.executionPackets

    #expect(packets.count == 1)
    #expect(packets[0].frameID == ready.id)
    #expect(packets[0].jobName == "Render Wing Render")
    #expect(packets[0].presetName == "Fast Preview")
    #expect(packets[0].outputBasename == "Render-Wing-Render-2025-03-20-12-00")
    #expect(packets[0].renderIntent.isRenderable)
}

@Test func renderQueueBeginNextRenderableJobMarksJobRendering() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Queue Start")
    let solar = SolarPosition(altitudeDegrees: 30,
                              azimuthDegrees: 120,
                              projectAzimuthDegrees: 120,
                              direction: SIMD3<Double>(0.75, 0.5, -0.43))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let frame = ArchitecturalRenderFrame(label: "Frame",
                                         date: date,
                                         solarPosition: solar,
                                         environment: environment,
                                         renderIntent: renderableIntent(project: project, environment: environment, preset: preset))
    var queue = ArchitecturalRenderQueue(jobs: [
        ArchitecturalRenderJob(kind: .singleFrame,
                               name: "Queued Render",
                               preset: preset,
                               frames: [frame])
    ])

    let packet = queue.beginNextRenderableJob()

    #expect(packet?.frameID == frame.id)
    #expect(queue.jobs[0].status == .rendering)
    #expect(queue.nextExecutionPacket?.frameID == frame.id)
}

@Test func renderQueueExecutorPreparesCoreRequestAndMarksJobRendering() throws {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Executor Gallery")
    let solar = SolarPosition(altitudeDegrees: 30,
                              azimuthDegrees: 120,
                              projectAzimuthDegrees: 120,
                              direction: SIMD3<Double>(0.75, 0.5, -0.43))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let frame = ArchitecturalRenderFrame(label: "2025-03-20 12:00",
                                         date: date,
                                         solarPosition: solar,
                                         environment: environment,
                                         renderIntent: renderableIntent(project: project, environment: environment, preset: preset))
    var queue = ArchitecturalRenderQueue(jobs: [
        ArchitecturalRenderJob(kind: .singleFrame,
                               name: "Executor Gallery Render",
                               preset: preset,
                               frames: [frame])
    ])
    let outputRoot = try temporaryRenderQueueDirectory()

    let handoff = try ArchitecturalRenderQueueExecutor().prepareNextCoreRequest(queue: &queue, outputRoot: outputRoot)

    #expect(handoff.packet.frameID == frame.id)
    #expect(handoff.directory.deletingLastPathComponent() == outputRoot)
    #expect(handoff.request.outputBasename == "Executor-Gallery-Render-2025-03-20-12-00")
    #expect(handoff.request.requestPath?.hasSuffix(".core-render-request.json") == true)
    #expect(handoff.request.scene.geometryPath.hasSuffix(".obj"))
    #expect(FileManager.default.fileExists(atPath: handoff.request.scene.geometryPath))
    #expect(FileManager.default.fileExists(atPath: handoff.request.requestPath ?? ""))
    #expect(queue.jobs[0].status == .rendering)
}

@Test func renderQueueExecutorRejectsQueueWithoutRenderableFrames() throws {
    var queue = ArchitecturalRenderQueue()

    #expect(throws: ArchitecturalRenderQueueExecutorError.noRenderableFrame) {
        try ArchitecturalRenderQueueExecutor().prepareNextCoreRequest(queue: &queue,
                                                                      outputRoot: temporaryRenderQueueDirectory())
    }
}

@Test func renderQueueExecutorMarksJobFailedWhenAdapterCannotWrite() throws {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Failing Gallery")
    let solar = SolarPosition(altitudeDegrees: 30,
                              azimuthDegrees: 120,
                              projectAzimuthDegrees: 120,
                              direction: SIMD3<Double>(0.75, 0.5, -0.43))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]
    let frame = ArchitecturalRenderFrame(label: "Frame",
                                         date: date,
                                         solarPosition: solar,
                                         environment: environment,
                                         renderIntent: renderableIntent(project: project, environment: environment, preset: preset))
    var queue = ArchitecturalRenderQueue(jobs: [
        ArchitecturalRenderJob(kind: .singleFrame,
                               name: "Failing Render",
                               preset: preset,
                               frames: [frame])
    ])

    do {
        _ = try ArchitecturalRenderQueueExecutor().prepareNextCoreRequest(queue: &queue,
                                                                          outputRoot: URL(fileURLWithPath: "/dev/null"))
        Issue.record("Expected adapter failure for an unwritable output root")
    } catch ArchitecturalRenderQueueExecutorError.adapterFailed {
        #expect(queue.jobs[0].status == .failed)
    }
}

@Test func renderQueueBuilderCreatesSingleFrameJobFromActivePreviewState() {
    let date = Date(timeIntervalSince1970: 1_742_472_000)
    let project = ArchitecturalProject(name: "Gallery")
    let solar = SolarPosition(altitudeDegrees: 42,
                              azimuthDegrees: 150,
                              projectAzimuthDegrees: 140,
                              direction: SIMD3<Double>(0.4, 0.66, -0.63))
    let environment = PhysicalSkyEngine().environment(for: solar, settings: PhysicalSkySettings())
    let preset = ArchitecturalRenderPreset.defaults[0]

    let job = ArchitecturalRenderQueueBuilder().singleFrameJob(project: project,
                                                               preset: preset,
                                                               date: date,
                                                               solarPosition: solar,
                                                               environment: environment,
                                                               createdAt: date)

    #expect(job.kind == .singleFrame)
    #expect(job.name == "Gallery Render")
    #expect(job.frames.count == 1)
    #expect(job.frames[0].label == "2025-03-20 12:00")
    #expect(job.frames[0].solarPosition.projectAzimuthDegrees == 140)
    #expect(job.preset.name == "Fast Preview")
}

private func renderableIntent(project: ArchitecturalProject,
                              environment: EnvironmentLightingDescriptor,
                              preset: ArchitecturalRenderPreset) -> ArchitecturalRendererSceneIntent {
    let summary = CADBIMImportSummary(
        format: .obj,
        sourceName: "building.obj",
        geometryFidelity: .exactPreview,
        previewMeshes: [
            CADBIMPreviewMesh(
                name: "Wall",
                objectKind: .object,
                triangles: [
                    CADBIMPreviewTriangle(
                        a: CADBIMPreviewVertex(x: 0, y: 0, z: 0),
                        b: CADBIMPreviewVertex(x: 1, y: 0, z: 0),
                        c: CADBIMPreviewVertex(x: 1, y: 1, z: 0)
                    )
                ]
            )
        ],
        meshCount: 1,
        triangleCount: 1
    )
    let importedScene = ImportedArchitecturalScene(
        sourceName: "building.obj",
        summary: summary,
        cleanupPlan: CADBIMImportPlanner().cleanupPlan(for: summary, policy: CADBIMImportCleanupPolicy())
    )
    return ArchitecturalRendererBridge().sceneIntent(project: project,
                                                     selectedCameraID: nil,
                                                     importedScene: importedScene,
                                                     environment: environment,
                                                     preset: preset)
}

private func temporaryRenderQueueDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}
