import XCTest
@testable import mac_pbrt

@MainActor
final class RenderExecutionTests: XCTestCase {
    func testExecutionReportsCompletionForwardsProgressAndCapturesEarlyPreview() async {
        let integrator = ProgressProbeIntegrator()
        let film = Film(resolution: (x: 1, y: 1), diagonal: 35, filename: "test.png")
        film.addPixelSample(pixelX: 0, pixelY: 0, L: Spectrumf(values: [1, 1, 1, 1]))
        let token = RenderCancellationToken()
        var progressValues: [Double] = []
        var previewProgressValues: [Double] = []
        let fixedDate = Date(timeIntervalSince1970: 1_000)

        let result = RenderExecution.execute(
            request: RenderExecutionRequest(
                scene: PBRTScene(aggregate: SimpleAggregate(primitives: [])),
                integrator: integrator,
                film: film,
                exposure: 1,
                useACES: false,
                cancellationToken: token,
                setupWarnings: []
            ),
            clock: { fixedDate },
            progressHandler: { progress, previewImage in
                progressValues.append(progress)
                if previewImage != nil {
                    previewProgressValues.append(progress)
                }
            }
        )

        await Task.yield()

        XCTAssertFalse(result.wasCancelled)
        XCTAssertNil(result.completionReport.failureMessage)
        XCTAssertEqual(progressValues, [0.25, 1.0])
        XCTAssertEqual(previewProgressValues, [0.25, 1.0])
        XCTAssertFalse(integrator.cancelSeen)
    }

    func testExecutionThrottlesNonInitialPreviewsBeforeCompletion() async {
        let integrator = MultiProgressProbeIntegrator(progressValues: [0.1, 0.2, 0.3])
        let film = Film(resolution: (x: 1, y: 1), diagonal: 35, filename: "test.png")
        film.addPixelSample(pixelX: 0, pixelY: 0, L: Spectrumf(values: [1, 1, 1, 1]))
        let token = RenderCancellationToken()
        var previewProgressValues: [Double] = []
        let fixedDate = Date(timeIntervalSince1970: 1_000)

        _ = RenderExecution.execute(
            request: RenderExecutionRequest(
                scene: PBRTScene(aggregate: SimpleAggregate(primitives: [])),
                integrator: integrator,
                film: film,
                exposure: 1,
                useACES: false,
                cancellationToken: token,
                setupWarnings: []
            ),
            clock: { fixedDate },
            progressHandler: { progress, previewImage in
                if previewImage != nil {
                    previewProgressValues.append(progress)
                }
            }
        )

        await Task.yield()

        XCTAssertEqual(previewProgressValues, [0.1])
    }

    func testExecutionPassesCancellationToIntegratorAndResult() async {
        let integrator = ProgressProbeIntegrator()
        let film = Film(resolution: (x: 1, y: 1), diagonal: 35, filename: "test.png")
        let token = RenderCancellationToken()
        token.cancel()

        let result = RenderExecution.execute(
            request: RenderExecutionRequest(
                scene: PBRTScene(aggregate: SimpleAggregate(primitives: [])),
                integrator: integrator,
                film: film,
                exposure: 1,
                useACES: false,
                cancellationToken: token,
                setupWarnings: []
            ),
            progressHandler: { _, _ in }
        )

        XCTAssertTrue(result.wasCancelled)
        XCTAssertTrue(integrator.cancelSeen)
    }
}

private final class ProgressProbeIntegrator: Integrator {
    var cancelSeen = false

    func render(scene: PBRTScene,
                progress: ((Double) -> Void)?,
                shouldCancel: (() -> Bool)?) {
        cancelSeen = shouldCancel?() == true
        if cancelSeen {
            return
        }
        progress?(0.25)
        progress?(1.0)
    }
}

private final class MultiProgressProbeIntegrator: Integrator {
    let progressValues: [Double]

    init(progressValues: [Double]) {
        self.progressValues = progressValues
    }

    func render(scene: PBRTScene,
                progress: ((Double) -> Void)?,
                shouldCancel: (() -> Bool)?) {
        guard shouldCancel?() != true else { return }
        for value in progressValues {
            progress?(value)
        }
    }
}
