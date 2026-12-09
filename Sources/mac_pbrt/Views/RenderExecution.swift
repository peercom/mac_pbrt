import CoreGraphics
import Foundation

struct RenderExecutionRequest {
    let scene: PBRTScene
    let integrator: Integrator
    let film: Film
    let exposure: Float
    let useACES: Bool
    let cancellationToken: RenderCancellationToken
    let setupWarnings: [RenderSetupWarning]
}

struct RenderExecutionResult {
    let completionReport: RenderCompletionReport
    let wasCancelled: Bool
}

enum RenderExecution {
    typealias ProgressHandler = @MainActor @Sendable (_ progress: Double, _ previewImage: CGImage?) -> Void
    typealias Clock = @Sendable () -> Date

    static func execute(request: RenderExecutionRequest,
                        progressHandler: @escaping ProgressHandler) -> RenderExecutionResult {
        execute(request: request, clock: Date.init, progressHandler: progressHandler)
    }

    static func execute(request: RenderExecutionRequest,
                        clock: @escaping Clock,
                        progressHandler: @escaping ProgressHandler) -> RenderExecutionResult {
        var lastPreviewTime = clock()
        var hasPreviewedPositiveProgress = false

        request.integrator.render(scene: request.scene, progress: { progress in
            let now = clock()
            var previewImage: CGImage?
            let shouldCaptureFirstPreview = progress > 0 && !hasPreviewedPositiveProgress
            let shouldCaptureThrottledPreview = now.timeIntervalSince(lastPreviewTime) >= 0.5
            if shouldCaptureFirstPreview || shouldCaptureThrottledPreview || progress >= 1.0 {
                previewImage = request.film.makeImage(exposure: request.exposure,
                                                      useACES: request.useACES)
                lastPreviewTime = now
                if progress > 0 {
                    hasPreviewedPositiveProgress = true
                }
            }
            Task { @MainActor in
                progressHandler(progress, previewImage)
            }
        }, shouldCancel: {
            request.cancellationToken.isCancelled()
        })

        (request.integrator as? WavefrontIntegrator)?.releaseBufferPool()
        return RenderExecutionResult(
            completionReport: RenderConfigurationResolver.completionReport(
                for: request.integrator,
                setupWarnings: request.setupWarnings
            ),
            wasCancelled: request.cancellationToken.isCancelled()
        )
    }
}
