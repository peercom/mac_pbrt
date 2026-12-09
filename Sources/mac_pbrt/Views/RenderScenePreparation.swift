import Foundation

struct RenderScenePreparationRequest: @unchecked Sendable {
    let requestedResolution: (x: Int, y: Int)
    let usesResolutionOverride: Bool
    let sceneURL: URL?
    let cachedParse: CachedParseResult?
    let editedCamera: SendableCameraBox?
}

struct PreparedRenderScene: @unchecked Sendable {
    let scene: PBRTScene
    let camera: Camera
    let resolution: (x: Int, y: Int)
    let importReport: ImportReport?
    let importSummary: GltfImportSummary?
}

enum RenderScenePreparation {
    typealias StatusHandler = @MainActor @Sendable (String) -> Void

    static func prepare(request: RenderScenePreparationRequest,
                        status: @escaping StatusHandler) async throws -> PreparedRenderScene {
        var resolution = request.requestedResolution

        if let cached = request.cachedParse {
            resolution = request.usesResolutionOverride ? resolution : cached.resolution
            let source = request.editedCamera?.camera ?? cached.camera
            let camera: Camera
            if resolution == cached.resolution {
                camera = source
            } else if let resized = cameraAtResolution(source, resolution) {
                camera = resized
            } else {
                throw NSError(domain: "RenderScenePreparation", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Could not rebuild the camera for the requested film resolution."
                ])
            }
            await status("Building acceleration structures...")
            return PreparedRenderScene(
                scene: cached.scene,
                camera: camera,
                resolution: resolution,
                importReport: cached.importReport,
                importSummary: cached.importSummary
            )
        }

        guard let targetURL = request.sceneURL else {
            await status("Parsing scene...")
            let fallback = buildFallbackScene(resolution: resolution)
            return PreparedRenderScene(
                scene: fallback.scene,
                camera: fallback.camera,
                resolution: fallback.resolution,
                importReport: nil,
                importSummary: nil
            )
        }

        await status("Parsing scene...")
        let parseURL: URL
        if targetURL.pathExtension.lowercased() == "blend" {
            parseURL = try await BlenderImporter.shared.importScene(from: targetURL) { message in
                Task { @MainActor in
                    status(message)
                }
            }
        } else {
            parseURL = targetURL
        }

        let parsed = try parseScene(
            url: parseURL,
            resolution: request.usesResolutionOverride ? resolution : nil
        )
        resolution = parsed.resolution
        return PreparedRenderScene(
            scene: parsed.scene,
            camera: parsed.camera,
            resolution: resolution,
            importReport: parsed.importReport,
            importSummary: parsed.importSummary
        )
    }
}
