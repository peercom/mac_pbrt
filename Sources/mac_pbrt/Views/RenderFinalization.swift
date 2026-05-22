import CoreGraphics
import Foundation
import ImageIO

struct RenderFinalizationRequest {
    let film: Film
    let resolution: (x: Int, y: Int)
    let samplesPerPixel: Int
    let integratorName: String
    let exposure: Float
    let useACES: Bool
    let outputURL: URL
    let diagnosticsLogger: DiagnosticsLogger
}

enum RenderFinalization {
    static func finish(request: RenderFinalizationRequest) -> CGImage? {
        writeDiagnosticsArtifacts(for: request)
        try? RenderOutputWriter.writeRenderOutput(to: request.outputURL,
                                                  film: request.film,
                                                  exposure: request.exposure,
                                                  useACES: request.useACES)
        return request.film.makeImage(exposure: request.exposure, useACES: request.useACES)
    }

    static func diagnosticsText(film: Film,
                                resolution: (x: Int, y: Int),
                                samplesPerPixel: Int,
                                integratorName: String,
                                exposure: Float,
                                useACES: Bool) -> String {
        let summary = film.radianceSummary()
        return """
        resolution=\(resolution.x)x\(resolution.y)
        samples=\(samplesPerPixel)
        integrator=\(integratorName)
        exposure=\(exposure)
        useACES=\(useACES)
        min=\(summary.min.x),\(summary.min.y),\(summary.min.z)
        max=\(summary.max.x),\(summary.max.y),\(summary.max.z)
        avg=\(summary.avg.x),\(summary.avg.y),\(summary.avg.z)
        nonZeroPixels=\(summary.nonZeroPixels)
        weightedPixels=\(summary.weightedPixels)
        """
    }

    private static func writeDiagnosticsArtifacts(for request: RenderFinalizationRequest) {
        guard let statsURL = request.diagnosticsLogger.debugArtifactURL(named: "mac_pbrt_gui_render_stats.txt") else {
            return
        }

        let text = diagnosticsText(film: request.film,
                                   resolution: request.resolution,
                                   samplesPerPixel: request.samplesPerPixel,
                                   integratorName: request.integratorName,
                                   exposure: request.exposure,
                                   useACES: request.useACES)
        try? text.write(to: statsURL, atomically: true, encoding: .utf8)

        guard let hdrImage = request.film.makeHDRImage(),
              let exrURL = request.diagnosticsLogger.debugArtifactURL(named: "mac_pbrt_gui_last.exr"),
              let destination = CGImageDestinationCreateWithURL(exrURL as CFURL,
                                                                "com.ilm.openexr-image" as CFString,
                                                                1,
                                                                nil) else {
            return
        }
        CGImageDestinationAddImage(destination, hdrImage, nil)
        CGImageDestinationFinalize(destination)
    }
}
