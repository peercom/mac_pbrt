import AppKit
import Darwin.Mach
import Foundation
import UniformTypeIdentifiers
import simd

// MARK: - Free Functions (Scene Parsing, Stats, etc.)

func cameraFullResolution(_ camera: Camera) -> (x: Int, y: Int) {
    if let perspective = camera as? PerspectiveCamera { return perspective.fullResolution }
    if let orthographic = camera as? OrthographicCamera { return orthographic.fullResolution }
    if let spherical = camera as? SphericalCamera { return spherical.fullResolution }
    if let realistic = camera as? RealisticCamera { return realistic.fullResolution }
    return (x: 1280, y: 720)
}

func previewExposureValue(_ exposure: Double) -> Float {
    guard exposure.isFinite, exposure >= 0.01 else { return 1.0 }
    return Float(exposure)
}

func parseScene(url: URL, resolution: (x: Int, y: Int)?) throws -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int), sceneSamples: Int?, importReport: ImportReport?, importSummary: GltfImportSummary?) {
    let ext = url.pathExtension.lowercased()

    if ext == "blend" {
        throw NSError(domain: "RayLoom.blender.import", code: 3002,
                      userInfo: [NSLocalizedDescriptionKey: "Blender files must be converted to PBRT before parsing. Use Import Blender Scene so the headless exporter runs first."])
    }

    if ext == "loom" {
        let result = try readLoomFile(from: url)
        let sceneSamples = result.scene.sampler?.samplesPerPixel
        return (result.scene, result.camera, result.resolution, sceneSamples, nil, nil)
    }

    if ext == "gltf" || ext == "glb" {
        let targetRes = resolution ?? (x: 1280, y: 720)
        let importer = GltfImporter(url: url, targetResolution: targetRes)
        let result = try importer.load()
        let diagnostics = DiagnosticsLogger()
        for warning in result.report.warnings { diagnostics.log("[glTF Import Warning] \(warning.message)") }
        for error in result.report.errors { diagnostics.log("[glTF Import Error] \(error.message)") }
        if result.report.hasErrors {
            throw NSError(domain: "RayLoom.gltf.import", code: 2001,
                          userInfo: [NSLocalizedDescriptionKey: "glTF import failed with \(result.report.errors.count) error(s)"])
        }
        var effectiveResolution = targetRes
        if let perspective = result.camera as? PerspectiveCamera { effectiveResolution = perspective.fullResolution }
        let sceneSamples = result.pbrtScene.sampler?.samplesPerPixel
        return (result.pbrtScene, result.camera, effectiveResolution, sceneSamples, result.report, result.summary)
    }

    let lexer = try PBRTLexer(contentsOf: url)
    let parser = PBRTParser(lexer: lexer, overrideResolution: resolution)
    guard let parsed = parser.parse() else {
        throw NSError(domain: "PBRTSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "Could not parse PBRT scene"])
    }

    var effectiveResolution = resolution ?? (x: 1280, y: 720)
        if let perspective = parsed.camera as? PerspectiveCamera {
            effectiveResolution = perspective.fullResolution
        } else if let realistic = parsed.camera as? RealisticCamera {
            effectiveResolution = realistic.fullResolution
        }
    effectiveResolution = parsed.scene.filmCropWindow.croppedResolution(fullResolution: cameraFullResolution(parsed.camera))
    let sceneSamples = parsed.scene.sampler?.samplesPerPixel
    return (parsed.scene, parsed.camera, effectiveResolution, sceneSamples, nil, nil)
}

func buildFallbackScene(resolution: (x: Int, y: Int)) -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int)) {
    let identity = Transform()
    let greyMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.5, 0.5, 0.5, 1.0])), sigma: ConstantTexture(value: 0.0))
    let redMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.8, 0.2, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
    let greenMatte = MatteMaterial(kd: ConstantTexture(value: Spectrumf(values: [0.2, 0.8, 0.2, 1.0])), sigma: ConstantTexture(value: 0.0))
    let mirror = MirrorMaterial(kr: ConstantTexture(value: Spectrumf(values: [0.9, 0.9, 0.9, 1.0])))

    let floorTransform = Transform(Matrix4x4([[1,0,0,0],[0,1,0,-101],[0,0,1,0],[0,0,0,1]]))
    let floorSphere = Sphere(objectToWorld: floorTransform, worldToObject: floorTransform.inverse(), reverseOrientation: false, radius: 100.0, zMin: -100, zMax: 100, phiMax: 360)
    let mirrorSphere = Sphere(objectToWorld: identity, worldToObject: identity, reverseOrientation: false, radius: 1.0, zMin: -1, zMax: 1, phiMax: 360)
    let leftTransform = Transform(Matrix4x4([[1,0,0,-2.5],[0,1,0,-0.5],[0,0,1,1],[0,0,0,1]]))
    let rightTransform = Transform(Matrix4x4([[1,0,0,2.5],[0,1,0,-0.5],[0,0,1,1],[0,0,0,1]]))
    let leftSphere = Sphere(objectToWorld: leftTransform, worldToObject: leftTransform.inverse(), reverseOrientation: false, radius: 0.5, zMin: -0.5, zMax: 0.5, phiMax: 360)
    let rightSphere = Sphere(objectToWorld: rightTransform, worldToObject: rightTransform.inverse(), reverseOrientation: false, radius: 0.5, zMin: -0.5, zMax: 0.5, phiMax: 360)

    let primitives: [Primitive] = [
        GeometricPrimitive(shape: floorSphere, material: greyMatte),
        GeometricPrimitive(shape: mirrorSphere, material: mirror),
        GeometricPrimitive(shape: leftSphere, material: redMatte),
        GeometricPrimitive(shape: rightSphere, material: greenMatte)
    ]
    let aggregate = SimpleAggregate(primitives: primitives)
    let light1 = PointLight(pLight: Point3f(5, 10, -5), i: Spectrumf(values: [500, 500, 500, 1.0]))
    let light2 = PointLight(pLight: Point3f(-5, 5, -5), i: Spectrumf(values: [100, 100, 100, 1.0]))
    let scene = PBRTScene(aggregate: aggregate, lights: [light1, light2])
    let cameraToWorld = Transform(Matrix4x4([[1,0,0,0],[0,0.9659,-0.2588,1.5],[0,0.2588,0.9659,-5],[0,0,0,1]]))
    let screenWindow = Bounds3f(Point3f(-1, -0.75, 0), Point3f(1, 0.75, 0))
    let camera = PerspectiveCamera(cameraToWorld: cameraToWorld, screenWindow: screenWindow, shutterOpen: 0, shutterClose: 1, lensRadius: 0, focalDistance: 10, fov: 60, fullResolution: resolution)
    return (scene, camera, resolution)
}

func buildSceneStats(scene: PBRTScene, sceneName: String) -> SceneStats {
    var primitiveStats = PrimitiveStats()
    collectPrimitiveStats(primitive: scene.aggregate, into: &primitiveStats)
    let bounds = scene.worldBound()
    let size = bounds.pMax - bounds.pMin
    let authoredLightCount = scene.lights.filter { !$0.isGeneratedTriangleAreaLight }.count
    return SceneStats(sceneName: sceneName, objectCount: primitiveStats.objectCount, meshCount: primitiveStats.meshCount,
                      instanceCount: primitiveStats.instanceCount, triangleCount: primitiveStats.triangleCount,
                      vertexCount: primitiveStats.vertexCount, lightCount: authoredLightCount,
                      environmentLightCount: scene.infiniteLights.count, areaLightCount: primitiveStats.areaLightCount,
                      namedMediumCount: scene.namedMedia.count,
                      worldSize: (x: size.x, y: size.y, z: size.z),
                      estimatedGeometryBytes: primitiveStats.estimatedGeometryBytes)
}

func collectPrimitiveStats(primitive: Primitive, into stats: inout PrimitiveStats) {
    if let agg = primitive as? SimpleAggregate {
        for child in agg.primitives { collectPrimitiveStats(primitive: child, into: &stats) }
        return
    }
    if let bvh = primitive as? BVHAccel {
        for child in bvh.primitives { collectPrimitiveStats(primitive: child, into: &stats) }
        return
    }
    if let geo = primitive as? GeometricPrimitive {
        stats.objectCount += 1
        if geo.areaLight != nil { stats.areaLightCount += 1 }
        if let tri = geo.shape as? Triangle {
            stats.triangleCount += 1
            stats.vertexCount += 3
            stats.estimatedGeometryBytes += UInt64(MemoryLayout<Point3f>.stride * tri.mesh.nVertices + MemoryLayout<Int>.stride * tri.mesh.vertexIndices.count)
        }
        return
    }
    if let mesh = primitive as? MeshPrimitive {
        stats.objectCount += 1
        stats.meshCount += 1
        if mesh.areaLightEmission != nil { stats.areaLightCount += 1 }
        stats.triangleCount += mesh.mesh.nTriangles
        stats.vertexCount += mesh.mesh.nVertices
        var bytes = UInt64(MemoryLayout<Point3f>.stride * mesh.mesh.p.count)
        bytes += UInt64(MemoryLayout<Int>.stride * mesh.mesh.vertexIndices.count)
        if let normals = mesh.mesh.n { bytes += UInt64(MemoryLayout<Normal3f>.stride * normals.count) }
        if let uv = mesh.mesh.uv { bytes += UInt64(MemoryLayout<(u: Float, v: Float)>.stride * uv.count) }
        stats.estimatedGeometryBytes += bytes
        return
    }
    if let instance = primitive as? InstancePrimitive {
        stats.objectCount += 1
        stats.instanceCount += 1
        var prototypeStats = PrimitiveStats()
        collectPrimitiveStats(primitive: instance.prototype, into: &prototypeStats)
        stats.meshCount += prototypeStats.meshCount
        stats.triangleCount += prototypeStats.triangleCount
        stats.vertexCount += prototypeStats.vertexCount
        stats.areaLightCount += prototypeStats.areaLightCount
        stats.estimatedGeometryBytes += prototypeStats.estimatedGeometryBytes
        return
    }
    stats.objectCount += 1
}

func estimateRendererMemoryBytes(resolution: (x: Int, y: Int)) -> UInt64 {
    let nPixels = max(1, resolution.x * resolution.y)
    let shadowMultiplier = nPixels <= 1_000_000 ? 4 : 2
    let bytes = nPixels * MemoryLayout<GPU_Ray>.stride +
        nPixels * MemoryLayout<GPU_Intersection>.stride +
        nPixels * MemoryLayout<GPU_FilmPixel>.stride +
        nPixels * MemoryLayout<UInt32>.stride * 3 +
        (nPixels * shadowMultiplier) * MemoryLayout<GPU_ShadowRay>.stride +
        (nPixels * shadowMultiplier) * MemoryLayout<UInt32>.stride
    return UInt64(bytes)
}

func currentResidentMemoryBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let result: kern_return_t = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return UInt64(info.resident_size)
}

// MARK: - Save Panel Delegate

@MainActor
class SavePanelDelegateWrapper: NSObject {
    weak var panel: NSSavePanel?
    init(panel: NSSavePanel) { self.panel = panel }

    @objc func formatChanged(_ sender: NSPopUpButton) {
        guard let panel = panel else { return }
        let selected = sender.indexOfSelectedItem
        switch selected {
        case 1: panel.allowedContentTypes = [UTType("com.ilm.openexr-image")!]
        case 2: panel.allowedContentTypes = [UTType(filenameExtension: "hdr") ?? .data]
        case 3: panel.allowedContentTypes = [.tiff]
        default: panel.allowedContentTypes = [.png]
        }
        let currentName = panel.nameFieldStringValue as NSString
        let base = currentName.deletingPathExtension
        if !base.isEmpty {
            let ext: String
            switch selected {
            case 1: ext = ".exr"
            case 2: ext = ".hdr"
            case 3: ext = ".tiff"
            default: ext = ".png"
            }
            panel.nameFieldStringValue = base + ext
        }
    }
}
