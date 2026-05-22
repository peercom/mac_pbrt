import Foundation

struct RenderTaskFailurePresentation: Equatable {
    let status: String
    let marksGPUIncompatible: Bool

    static func parseFailure(_ error: Error) -> RenderTaskFailurePresentation {
        RenderTaskFailurePresentation(status: "Scene parse failed: \(error.localizedDescription)",
                                      marksGPUIncompatible: false)
    }

    static let cancelled = RenderTaskFailurePresentation(status: "Cancelled",
                                                         marksGPUIncompatible: false)

    static let noGeometry = RenderTaskFailurePresentation(status: "Render aborted: parsed scene contains no geometry.",
                                                          marksGPUIncompatible: false)

    static func gpuSetupFailure(_ error: Error,
                                messageProvider: (Error) -> String) -> RenderTaskFailurePresentation {
        RenderTaskFailurePresentation(status: messageProvider(error),
                                      marksGPUIncompatible: true)
    }

    static func renderFailure(_ message: String) -> RenderTaskFailurePresentation {
        RenderTaskFailurePresentation(status: message,
                                      marksGPUIncompatible: false)
    }
}
