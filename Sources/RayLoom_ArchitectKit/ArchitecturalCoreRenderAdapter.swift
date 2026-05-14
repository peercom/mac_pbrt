import Foundation
import RayLoom_Core

public enum ArchitecturalCoreRenderAdapterError: Error, Equatable, Sendable {
    case missingCamera
    case missingImportSource
    case unsupportedGeometryFidelity(CADBIMImportGeometryFidelity)
    case missingRenderableGeometry
    case exportFailed(ArchitecturalRendererSceneExportError)
    case unreadableDestination(String)
}

public struct ArchitecturalCoreRenderAdapter: Sendable {
    private let exporter: ArchitecturalRendererSceneExporter
    private let texturePathResolver = CADBIMTextureReferencePathResolver()

    public init(exporter: ArchitecturalRendererSceneExporter = ArchitecturalRendererSceneExporter()) {
        self.exporter = exporter
    }

    @discardableResult
    public func makeRequest(packet: ArchitecturalRenderExecutionPacket,
                            in directory: URL,
                            fileManager: FileManager = .default) throws -> RayLoomCoreRenderRequest {
        let validated = try validate(packet.renderIntent)
        let artifact: ArchitecturalRendererSceneArtifact
        do {
            artifact = try exporter.export(packet: packet, to: directory, fileManager: fileManager)
        } catch let error as ArchitecturalRendererSceneExportError {
            throw ArchitecturalCoreRenderAdapterError.exportFailed(error)
        } catch {
            throw ArchitecturalCoreRenderAdapterError.unreadableDestination(directory.path)
        }

        let requestURL = artifact.directory.appendingPathComponent(
            "\(artifact.objURL.deletingPathExtension().lastPathComponent).core-render-request.json"
        )
        let copiedTexturePaths = try copyTextureAssets(from: validated.importSource,
                                                       to: artifact.directory,
                                                       fileManager: fileManager)
        let textureSearchPaths = textureSearchPaths(from: validated.importSource, artifactDirectory: artifact.directory)
        var request = RayLoomCoreRenderRequest(
            jobID: packet.jobID,
            frameID: packet.frameID,
            jobKind: packet.jobKind.rawValue,
            jobName: packet.jobName,
            frameLabel: packet.frameLabel,
            outputBasename: packet.outputBasename,
            projectID: packet.renderIntent.projectID,
            projectName: packet.renderIntent.projectName,
            unitScaleToMeters: packet.renderIntent.unitScaleToMeters,
            rendererNorthDegrees: packet.renderIntent.rendererNorthDegrees,
            scene: RayLoomCoreSceneAsset(
                geometryFormat: .obj,
                geometryPath: artifact.objURL.path,
                materialPath: artifact.mtlURL.path,
                sourcePath: validated.importSource.sourcePath,
                textureSearchPaths: textureSearchPaths,
                copiedTexturePaths: copiedTexturePaths,
                materials: coreMaterials(validated.importSource.materialPreviews),
                lights: coreLights(importedLights: validated.importSource.lightPreviews,
                                   fixtureLights: packet.renderIntent.lightingFixtures ?? []),
                triangleCount: artifact.triangleCount,
                materialCount: artifact.materialCount
            ),
            camera: coreCamera(validated.camera),
            environment: coreEnvironment(packet.renderIntent.environment),
            settings: coreSettings(packet.renderIntent.renderPreset),
            intentManifestPath: artifact.manifestURL.path,
            requestPath: requestURL.path
        )

        do {
            try encodedRequestData(request).write(to: requestURL, options: .atomic)
        } catch {
            throw ArchitecturalCoreRenderAdapterError.unreadableDestination(directory.path)
        }

        request.requestPath = requestURL.path
        return request
    }

    private func validate(_ intent: ArchitecturalRendererSceneIntent) throws -> (camera: ArchitecturalRendererCameraIntent, importSource: ArchitecturalRendererImportIntent) {
        guard let camera = intent.camera else {
            throw ArchitecturalCoreRenderAdapterError.missingCamera
        }
        guard let importSource = intent.importSource else {
            throw ArchitecturalCoreRenderAdapterError.missingImportSource
        }
        guard importSource.geometryFidelity == .exactPreview else {
            throw ArchitecturalCoreRenderAdapterError.unsupportedGeometryFidelity(importSource.geometryFidelity)
        }
        guard importSource.previewMeshes.contains(where: { !$0.triangles.isEmpty }) else {
            throw ArchitecturalCoreRenderAdapterError.missingRenderableGeometry
        }
        return (camera, importSource)
    }

    private func coreCamera(_ camera: ArchitecturalRendererCameraIntent) -> RayLoomCoreCameraRequest {
        RayLoomCoreCameraRequest(
            name: camera.name,
            projection: camera.projection.rawValue,
            focalLengthMillimeters: camera.focalLengthMillimeters,
            horizontalShift: camera.horizontalShift,
            verticalShift: camera.verticalShift,
            verticalCorrectionEnabled: camera.verticalCorrectionEnabled,
            orthographicLike: camera.orthographicLike
        )
    }

    private func coreEnvironment(_ environment: ArchitecturalRendererEnvironmentIntent) -> RayLoomCoreEnvironmentRequest {
        RayLoomCoreEnvironmentRequest(
            mode: environment.mode.rawValue,
            sunDirection: environment.sunDirection.map { [$0.x, $0.y, $0.z] },
            sunIlluminanceLux: environment.sunIlluminanceLux,
            sunColorTemperatureKelvin: environment.sunColorTemperatureKelvin,
            skyLuminanceCandelaPerSquareMeter: environment.skyLuminanceCandelaPerSquareMeter,
            groundAlbedo: environment.groundAlbedo,
            exposureEV: environment.exposureEV
        )
    }

    private func coreSettings(_ preset: ArchitecturalRendererPresetIntent) -> RayLoomCoreRenderSettings {
        RayLoomCoreRenderSettings(
            presetName: preset.name,
            quality: preset.quality.rawValue,
            analysisMode: preset.analysisMode.rawValue,
            samplesPerPixel: preset.samplesPerPixel,
            maxDepth: preset.maxDepth,
            denoisingEnabled: preset.denoisingEnabled,
            glassQuality: preset.glassQuality,
            exposureEV: preset.exposureEV,
            outputFormat: preset.outputFormat.rawValue,
            toneMapping: preset.toneMapping.rawValue,
            causticsEnabled: preset.causticsEnabled,
            transparentBackground: preset.transparentBackground
        )
    }

    private func coreLights(importedLights: [CADBIMImportedLight],
                            fixtureLights: [ArchitecturalRendererLightIntent]) -> [RayLoomCoreLightRequest] {
        coreImportedLights(importedLights) + coreFixtureLights(fixtureLights)
    }

    private func coreImportedLights(_ lights: [CADBIMImportedLight]) -> [RayLoomCoreLightRequest] {
        lights.map { light in
            RayLoomCoreLightRequest(
                name: light.name,
                type: light.type.rawValue,
                color: [light.color.red, light.color.green, light.color.blue],
                intensity: light.intensity,
                range: light.range,
                innerConeAngle: light.innerConeAngle,
                outerConeAngle: light.outerConeAngle,
                position: light.position,
                direction: light.direction
            )
        }
    }

    private func coreFixtureLights(_ fixtures: [ArchitecturalRendererLightIntent]) -> [RayLoomCoreLightRequest] {
        fixtures.map { fixture in
            RayLoomCoreLightRequest(
                name: fixture.name,
                type: fixture.type.rawValue,
                color: [fixture.color.red, fixture.color.green, fixture.color.blue],
                intensity: fixture.intensityValue,
                intensityUnit: fixture.intensityUnit.rawValue,
                effectiveLumens: fixture.effectiveLumens,
                colorTemperatureKelvin: fixture.colorTemperatureKelvin,
                range: fixture.rangeMeters,
                innerConeAngle: nil,
                outerConeAngle: fixture.type == .point ? nil : fixture.beamAngleDegrees * Double.pi / 180,
                position: [fixture.positionMeters.x, fixture.positionMeters.y, fixture.positionMeters.z],
                direction: fixture.type == .spot || fixture.type == .iesFixture || fixture.type == .linear
                    ? [fixture.direction.x, fixture.direction.y, fixture.direction.z]
                    : nil,
                group: fixture.group.rawValue,
                iesProfileName: fixture.iesProfileName,
                iesProfilePath: fixture.iesProfilePath,
                manufacturer: fixture.manufacturer,
                photometricDistribution: corePhotometricDistribution(fixture.photometricProfile)
            )
        }
    }

    private func corePhotometricDistribution(_ profile: IESPhotometricProfile?) -> RayLoomCorePhotometricDistribution? {
        guard let profile else {
            return nil
        }
        return RayLoomCorePhotometricDistribution(
            format: "IES",
            sourceName: profile.sourceName,
            lampCount: profile.lampCount,
            lumensPerLamp: profile.lumensPerLamp,
            candelaMultiplier: profile.candelaMultiplier,
            verticalAngles: profile.verticalAngles,
            horizontalAngles: profile.horizontalAngles,
            candelaValues: profile.candelaValues,
            maxCandela: profile.maxCandela,
            photometricType: profile.photometricType,
            unitsType: profile.unitsType,
            dimensions: [profile.width, profile.length, profile.height]
        )
    }

    private func coreMaterials(_ materials: [CADBIMImportedMaterial]) -> [RayLoomCoreMaterialRequest] {
        materials.map { material in
            RayLoomCoreMaterialRequest(
                name: material.name,
                baseColor: [
                    material.baseColor.red,
                    material.baseColor.green,
                    material.baseColor.blue
                ],
                roughness: material.roughness,
                metallic: material.metallic,
                opacity: material.opacity,
                textureReferences: coreTextureReferences(material.textureReferences),
                textureScaleMeters: coreTextureScale(material),
                textureRotationDegrees: material.textureRotationDegrees,
                ior: material.ior,
                transmission: material.transmission,
                absorption: material.absorption,
                thicknessMeters: material.thicknessMeters,
                shadowTransparency: material.shadowTransparency
            )
        }
    }

    private func coreTextureScale(_ material: CADBIMImportedMaterial) -> [Double]? {
        guard let width = material.realWorldWidthMeters,
              let height = material.realWorldHeightMeters else {
            return nil
        }
        return [width, height]
    }

    private func coreTextureReferences(_ references: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for reference in references {
            let parsed = parsedTextureReference(reference)
            result[parsed.role] = parsed.path
        }
        return result
    }

    private func parsedTextureReference(_ reference: String) -> (role: String, path: String) {
        texturePathResolver.parsed(reference)
    }

    private func textureSearchPaths(from importSource: ArchitecturalRendererImportIntent,
                                    artifactDirectory: URL) -> [String] {
        var paths = Set<String>()
        paths.insert(artifactDirectory.path)
        if let sourcePath = importSource.sourcePath {
            paths.insert(URL(fileURLWithPath: sourcePath).deletingLastPathComponent().path)
        }
        for reference in importSource.assetReferences where isTextureLike(reference) {
            let url = URL(fileURLWithPath: materialTexturePath(from: reference.path))
            let directory = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
            if !directory.path.isEmpty {
                paths.insert(directory.path)
            }
        }
        return paths.sorted()
    }

    private func copyTextureAssets(from importSource: ArchitecturalRendererImportIntent,
                                   to artifactDirectory: URL,
                                   fileManager: FileManager) throws -> [String] {
        let sourceDirectory = importSource.sourcePath.map {
            URL(fileURLWithPath: $0).deletingLastPathComponent()
        }
        var copiedPaths: [String] = []
        var copiedDestinations = Set<String>()

        for reference in importSource.assetReferences where isTextureLike(reference) {
            guard reference.exists != false,
                  let sourceURL = resolvedTextureURL(for: reference.path, sourceDirectory: sourceDirectory),
                  fileManager.fileExists(atPath: sourceURL.path) else {
                continue
            }
            let destination = artifactDirectory.appendingPathComponent(
                relativeTextureDestination(for: reference.path),
                isDirectory: false
            )
            guard !copiedDestinations.contains(destination.path) else {
                continue
            }
            do {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: sourceURL, to: destination)
            } catch {
                throw ArchitecturalCoreRenderAdapterError.unreadableDestination(artifactDirectory.path)
            }
            copiedDestinations.insert(destination.path)
            copiedPaths.append(destination.path)
        }

        return copiedPaths.sorted()
    }

    private func isTextureLike(_ reference: CADBIMImportAssetReference) -> Bool {
        reference.kind == .texture || reference.kind == .image
    }

    private func resolvedTextureURL(for referencePath: String,
                                    sourceDirectory: URL?) -> URL? {
        let path = materialTexturePath(from: referencePath)
        guard !path.isEmpty,
              !path.hasPrefix("data:") else {
            return nil
        }
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        guard let sourceDirectory else {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        return sourceDirectory.appendingPathComponent(path).standardizedFileURL
    }

    private func relativeTextureDestination(for referencePath: String) -> String {
        texturePathResolver.handoffRelativePath(from: referencePath) ?? "textures/\(URL(fileURLWithPath: materialTexturePath(from: referencePath)).lastPathComponent)"
    }

    private func materialTexturePath(from referencePath: String) -> String {
        texturePathResolver.payloadPath(from: referencePath)
    }

    private func encodedRequestData(_ request: RayLoomCoreRenderRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(request)
    }
}
