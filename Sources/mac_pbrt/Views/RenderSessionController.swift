import Foundation

@MainActor
final class RenderSessionController: ObservableObject {
    @Published private(set) var isRendering = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var warnings: [RenderCompletionReport.Warning] = []
    @Published private(set) var startTime: Date?

    private var cancellationToken: RenderCancellationToken?

    func begin() -> RenderCancellationToken {
        let token = RenderCancellationToken()
        cancellationToken = token
        isRendering = true
        progress = 0
        warnings = []
        startTime = Date()
        return token
    }

    func requestCancellation() {
        cancellationToken?.cancel()
    }

    func resetProgress() {
        guard !isRendering else { return }
        progress = 0
        warnings = []
        startTime = nil
    }

    func updateProgress(_ newProgress: Double) {
        progress = min(max(newProgress, 0), 1)
    }

    func finish(warnings newWarnings: [RenderCompletionReport.Warning] = [],
                progress finalProgress: Double? = nil) {
        isRendering = false
        cancellationToken = nil
        warnings = newWarnings
        if let finalProgress {
            updateProgress(finalProgress)
        }
    }
}
