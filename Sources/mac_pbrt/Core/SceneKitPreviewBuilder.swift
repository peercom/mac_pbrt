import SceneKit
import simd

struct SceneKitPreviewResult: @unchecked Sendable {
    let scene: SCNScene
    let cameraNode: SCNNode?
}

func buildPreviewScene(from pbrtScene: PBRTScene, camera: Camera?) -> SceneKitPreviewResult {
    let diagnostics = DiagnosticsLogger()
    let scnScene = SCNScene()
    let rootNode = scnScene.rootNode

    // Walk primitive tree and add geometry
    var nodeCount = 0
    var triangleCount = 0
    let geometryNode = buildNode(from: pbrtScene.aggregate, path: "aggregate", nodeCount: &nodeCount, triangleCount: &triangleCount)
    rootNode.addChildNode(geometryNode)
    diagnostics.log(.debug, "[SceneKit Preview] Nodes: \(nodeCount), Triangles: \(triangleCount)")

    // Add lights
    addLights(pbrtScene.lights, to: rootNode, scene: scnScene, diagnostics: diagnostics)

    // Add ambient light if no infinite/environment light
    if pbrtScene.infiniteLights.isEmpty {
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = NSColor(white: 0.15, alpha: 1.0)
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        rootNode.addChildNode(ambientNode)
    }

    // Camera
    var cameraNode: SCNNode? = nil
    if let cam = camera {
        cameraNode = buildCameraNode(from: cam, sceneBounds: pbrtScene.aggregate.bounds())
    }

    return SceneKitPreviewResult(scene: scnScene, cameraNode: cameraNode)
}

// MARK: - Primitive Tree Traversal

/// Max total triangles for SceneKit preview — meshes beyond this budget are QEM-simplified
private let sceneKitPreviewTriangleBudget = 2_000_000
/// Per-mesh simplification threshold: meshes above this get decimated
private let perMeshSimplifyThreshold = 50_000

private func previewMesh(_ mesh: TriangleMesh, triangleCount: inout Int) -> TriangleMesh {
    let remaining = max(1, sceneKitPreviewTriangleBudget - triangleCount)
    let tris = mesh.nTriangles
    if tris > perMeshSimplifyThreshold || tris > remaining {
        let target = min(tris, min(remaining, perMeshSimplifyThreshold))
        return simplifyMesh(mesh, targetTriangles: target)
    }
    return mesh
}

private func buildNode(from primitive: Primitive, path: String, nodeCount: inout Int, triangleCount: inout Int) -> SCNNode {
    let node = SCNNode()

    if triangleCount >= sceneKitPreviewTriangleBudget { return node }

    if let bvh = primitive as? BVHAccel {
        for (idx, child) in bvh.primitives.enumerated() {
            if triangleCount >= sceneKitPreviewTriangleBudget { break }
            node.addChildNode(buildNode(from: child, path: "\(path).bvh.\(idx)", nodeCount: &nodeCount, triangleCount: &triangleCount))
        }
    } else if let agg = primitive as? SimpleAggregate {
        for (idx, child) in agg.primitives.enumerated() {
            if triangleCount >= sceneKitPreviewTriangleBudget { break }
            node.addChildNode(buildNode(from: child, path: "\(path).simple.\(idx)", nodeCount: &nodeCount, triangleCount: &triangleCount))
        }
    } else if let mesh = primitive as? MeshPrimitive {
        let simplified = previewMesh(mesh.mesh, triangleCount: &triangleCount)
        let geom = scnGeometry(from: simplified)
        geom.firstMaterial = scnMaterial(from: mesh.material, emission: mesh.areaLightEmission)
        let geomNode = SCNNode(geometry: geom)
        geomNode.name = path
        geomNode.simdTransform = matrix4x4(from: mesh.objectToWorld)
        node.addChildNode(geomNode)
        nodeCount += 1
        triangleCount += simplified.nTriangles
    } else if let geo = primitive as? GeometricPrimitive {
        let tessellated = geo.shape.tesselate()
        let simplified = previewMesh(tessellated, triangleCount: &triangleCount)
        let geom = scnGeometry(from: simplified)
        geom.firstMaterial = scnMaterial(from: geo.material, emission: nil)
        let geomNode = SCNNode(geometry: geom)
        geomNode.name = path
        geomNode.simdTransform = matrix4x4(from: geo.shape.objectToWorld)
        node.addChildNode(geomNode)
        nodeCount += 1
        triangleCount += simplified.nTriangles
    } else if let inst = primitive as? InstancePrimitive {
        let protoNode = buildNode(from: inst.prototype, path: "\(path).prototype", nodeCount: &nodeCount, triangleCount: &triangleCount)
        protoNode.name = path
        protoNode.simdTransform = matrix4x4(from: inst.instanceToWorld) * protoNode.simdTransform
        node.addChildNode(protoNode)
    }

    return node
}

// MARK: - Geometry Conversion

private func scnGeometry(from mesh: TriangleMesh) -> SCNGeometry {
    let positions = mesh.p.map { SCNVector3($0.x, $0.y, $0.z) }
    let positionSource = SCNGeometrySource(vertices: positions)

    var sources = [positionSource]

    if let normals = mesh.n {
        let normalVectors = normals.map { SCNVector3($0.x, $0.y, $0.z) }
        let normalSource = SCNGeometrySource(normals: normalVectors)
        sources.append(normalSource)
    }

    // Build index buffer — vertexIndices are Int, need Int32
    let indices = mesh.vertexIndices.map { Int32($0) }
    let indexData = Data(bytes: indices, count: indices.count * MemoryLayout<Int32>.size)
    let element = SCNGeometryElement(
        data: indexData,
        primitiveType: .triangles,
        primitiveCount: mesh.nTriangles,
        bytesPerIndex: MemoryLayout<Int32>.size
    )

    return SCNGeometry(sources: sources, elements: [element])
}

// MARK: - Material Mapping

private func scnMaterial(from material: Material?, emission: Spectrumf?) -> SCNMaterial {
    let mat = SCNMaterial()
    mat.lightingModel = .physicallyBased
    mat.isDoubleSided = true

    if let emission = emission, !emission.isBlack() {
        let rgb = emission.toRGB()
        let brightness = max(rgb.r, rgb.g, rgb.b)
        let scale: Float = brightness > 0 ? 1.0 / brightness : 1.0
        mat.emission.contents = NSColor(
            red: CGFloat(rgb.r * scale),
            green: CGFloat(rgb.g * scale),
            blue: CGFloat(rgb.b * scale),
            alpha: 1.0
        )
    }

    guard let material = material else {
        mat.diffuse.contents = NSColor(white: 0.5, alpha: 1.0)
        return mat
    }

    if let matte = material as? MatteMaterial {
        mat.diffuse.contents = extractColor(matte.kd)
        mat.metalness.contents = NSColor(white: 0.0, alpha: 1.0)
        mat.roughness.contents = NSColor(white: 1.0, alpha: 1.0)

    } else if let plastic = material as? PlasticMaterial {
        mat.diffuse.contents = extractColor(plastic.kd)
        mat.metalness.contents = NSColor(white: 0.0, alpha: 1.0)
        let roughColor = extractScalarColor(plastic.roughness, fallback: 0.3)
        mat.roughness.contents = roughColor

    } else if material is MirrorMaterial {
        mat.diffuse.contents = NSColor(white: 0.05, alpha: 1.0)
        mat.metalness.contents = NSColor(white: 1.0, alpha: 1.0)
        mat.roughness.contents = NSColor(white: 0.0, alpha: 1.0)

    } else if let metal = material as? MetalMaterial {
        mat.diffuse.contents = extractColor(metal.eta)
        mat.metalness.contents = NSColor(white: 1.0, alpha: 1.0)
        let roughColor = extractScalarColor(metal.uRoughness, fallback: 0.3)
        mat.roughness.contents = roughColor

    } else if let glass = material as? GlassMaterial {
        mat.diffuse.contents = extractColor(glass.kt)
        mat.transparency = 0.7
        mat.transparencyMode = .dualLayer
        mat.metalness.contents = NSColor(white: 0.0, alpha: 1.0)
        mat.roughness.contents = NSColor(white: 0.0, alpha: 1.0)

    } else if material is ThinDielectricMaterial {
        mat.diffuse.contents = NSColor(white: 0.95, alpha: 1.0)
        mat.transparency = 0.8
        mat.transparencyMode = .dualLayer

    } else if let coatedDiffuse = material as? CoatedDiffuseMaterial {
        mat.diffuse.contents = extractColor(coatedDiffuse.reflectance)
        mat.metalness.contents = NSColor(white: 0.0, alpha: 1.0)
        let roughColor = extractScalarColor(coatedDiffuse.uRoughness, fallback: 0.3)
        mat.roughness.contents = roughColor

    } else if let coatedConductor = material as? CoatedConductorMaterial {
        mat.diffuse.contents = extractColor(coatedConductor.conductorEta)
        mat.metalness.contents = NSColor(white: 1.0, alpha: 1.0)
        let roughColor = extractScalarColor(coatedConductor.conductorURoughness, fallback: 0.3)
        mat.roughness.contents = roughColor

    } else if let hair = material as? HairMaterial {
        if let colorTex = hair.color {
            mat.diffuse.contents = extractColor(colorTex)
        } else if let sigmaATex = hair.sigmaA {
            mat.diffuse.contents = extractColor(sigmaATex)
        } else {
            mat.diffuse.contents = NSColor(red: 0.15, green: 0.1, blue: 0.05, alpha: 1.0)
        }

    } else if let mix = material as? MixMaterial {
        // Use first material's appearance as approximation
        let inner = scnMaterial(from: mix.m1, emission: nil)
        mat.diffuse.contents = inner.diffuse.contents
        mat.metalness.contents = inner.metalness.contents
        mat.roughness.contents = inner.roughness.contents

    } else {
        mat.diffuse.contents = NSColor(white: 0.5, alpha: 1.0)
    }

    return mat
}

// MARK: - Color Extraction

private func extractColor(_ tex: Texture<Spectrumf>) -> NSColor {
    if let ct = tex as? ConstantTexture<Spectrumf> {
        let rgb = ct.value.toRGB()
        return NSColor(
            red: CGFloat(clamp01(rgb.r)),
            green: CGFloat(clamp01(rgb.g)),
            blue: CGFloat(clamp01(rgb.b)),
            alpha: 1.0
        )
    }
    return NSColor(white: 0.5, alpha: 1.0)
}

private func extractScalarColor(_ tex: Texture<Float>, fallback: Float) -> NSColor {
    if let ct = tex as? ConstantTexture<Float> {
        return NSColor(white: CGFloat(clamp01(ct.value)), alpha: 1.0)
    }
    return NSColor(white: CGFloat(fallback), alpha: 1.0)
}

private func clamp01(_ v: Float) -> Float {
    min(max(v, 0.0), 1.0)
}

// MARK: - Light Mapping

private func addLights(_ lights: [Light], to rootNode: SCNNode, scene: SCNScene, diagnostics: DiagnosticsLogger) {
    for light in lights {
        if let point = light as? PointLight {
            let scnLight = SCNLight()
            scnLight.type = .omni
            scnLight.color = spectrumToColor(point.i)
            scnLight.intensity = 1000
            let node = SCNNode()
            node.light = scnLight
            node.simdPosition = simd_float3(point.pLight.x, point.pLight.y, point.pLight.z)
            rootNode.addChildNode(node)

        } else if let distant = light as? DistantLight {
            let scnLight = SCNLight()
            scnLight.type = .directional
            scnLight.color = spectrumToColor(distant.l)
            scnLight.intensity = 1000
            let node = SCNNode()
            node.light = scnLight
            // Orient along wLight direction
            let dir = simd_float3(distant.wLight.x, distant.wLight.y, distant.wLight.z)
            node.simdLook(at: simd_float3(0, 0, 0) - dir)
            rootNode.addChildNode(node)

        } else if let spot = light as? SpotLight {
            let scnLight = SCNLight()
            scnLight.type = .spot
            scnLight.color = spectrumToColor(spot.I)
            scnLight.intensity = 1000
            // Convert cos angles to degrees
            scnLight.spotOuterAngle = CGFloat(acos(spot.cosTotalWidth) * 180.0 / .pi)
            scnLight.spotInnerAngle = CGFloat(acos(spot.cosFalloffStart) * 180.0 / .pi)
            let node = SCNNode()
            node.light = scnLight
            node.simdPosition = simd_float3(spot.pLight.x, spot.pLight.y, spot.pLight.z)
            let dir = simd_float3(spot.wLight.x, spot.wLight.y, spot.wLight.z)
            node.simdLook(at: node.simdPosition + dir)
            rootNode.addChildNode(node)

        } else if let imgInf = light as? ImageInfiniteLight {
            // Build NSImage from imagePixels for environment map
            let w = Int(imgInf.resolution.x)
            let h = Int(imgInf.resolution.y)
            diagnostics.log(.debug, "[SceneKit Preview] ImageInfiniteLight: \(w)x\(h), pixels: \(imgInf.imagePixels.count)")
            if w > 0 && h > 0 && !imgInf.imagePixels.isEmpty {
                if let nsImage = buildNSImage(from: imgInf.imagePixels, width: w, height: h) {
                    scene.background.contents = nsImage
                    scene.lightingEnvironment.contents = nsImage
                    scene.lightingEnvironment.intensity = 1.0
                } else {
                    diagnostics.log(.debug, "[SceneKit Preview] Warning: buildNSImage returned nil for env map")
                }
            } else {
                diagnostics.log(.debug, "[SceneKit Preview] Warning: env map pixels empty or invalid size")
            }

        } else if let inf = light as? InfiniteAreaLight {
            let rgb = inf.L.toRGB()
            scene.background.contents = NSColor(
                red: CGFloat(clamp01(rgb.r)),
                green: CGFloat(clamp01(rgb.g)),
                blue: CGFloat(clamp01(rgb.b)),
                alpha: 1.0
            )
        }
        // DiffuseAreaLight emission is handled via material emission in buildNode
    }
}

private func spectrumToColor(_ s: Spectrumf) -> NSColor {
    let rgb = s.toRGB()
    let maxC = max(rgb.r, max(rgb.g, rgb.b))
    let scale: Float = maxC > 1.0 ? 1.0 / maxC : 1.0
    return NSColor(
        red: CGFloat(clamp01(rgb.r * scale)),
        green: CGFloat(clamp01(rgb.g * scale)),
        blue: CGFloat(clamp01(rgb.b * scale)),
        alpha: 1.0
    )
}

private func buildNSImage(from pixels: [simd_float4], width: Int, height: Int) -> NSImage? {
    guard pixels.count >= width * height else { return nil }

    var rgbaBytes = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<(width * height) {
        let p = pixels[i]
        // Tone map with simple Reinhard
        let r = p.x / (1.0 + p.x)
        let g = p.y / (1.0 + p.y)
        let b = p.z / (1.0 + p.z)
        rgbaBytes[i * 4 + 0] = UInt8(clamp01(r) * 255)
        rgbaBytes[i * 4 + 1] = UInt8(clamp01(g) * 255)
        rgbaBytes[i * 4 + 2] = UInt8(clamp01(b) * 255)
        rgbaBytes[i * 4 + 3] = 255
    }

    guard let provider = CGDataProvider(data: Data(rgbaBytes) as CFData),
          let cgImage = CGImage(
              width: width, height: height,
              bitsPerComponent: 8, bitsPerPixel: 32,
              bytesPerRow: width * 4,
              space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
              provider: provider,
              decode: nil, shouldInterpolate: true,
              intent: .defaultIntent
          ) else { return nil }

    return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
}

// MARK: - Camera

private func buildCameraNode(from camera: Camera, sceneBounds: Bounds3f) -> SCNNode {
    let scnCamera = SCNCamera()

    // Set FOV from perspective camera projection matrix
    if let persp = camera as? PerspectiveCamera {
        let m11 = persp.cameraToScreen.m.m[1][1]
        if m11 > 0 {
            scnCamera.fieldOfView = CGFloat(2.0 * atan(1.0 / m11) * 180.0 / .pi)
        }
    }

    // Compute reasonable near/far from scene bounds
    let diag = sceneBounds.pMax - sceneBounds.pMin
    let sceneSize = max(abs(diag.x), max(abs(diag.y), abs(diag.z)))
    scnCamera.zNear = Double(max(sceneSize * 0.001, 0.01))
    scnCamera.zFar = Double(max(sceneSize * 10.0, 1000.0))

    let cameraNode = SCNNode()
    cameraNode.camera = scnCamera

    // Apply cameraToWorld transform
    // PBRT camera looks down -Z in camera space, same as SceneKit
    var transform = matrix4x4(from: camera.cameraToWorld)

    // PBRT uses a LookAt convention where the camera looks down +Z in camera space
    // (the LookAt builds worldToCamera with dir as +Z column, then inverts).
    // SceneKit cameras look down -Z. We need to negate Z (and X to keep handedness).
    let flipZX = simd_float4x4(columns: (
        simd_float4(-1, 0, 0, 0),
        simd_float4(0, 1, 0, 0),
        simd_float4(0, 0, -1, 0),
        simd_float4(0, 0, 0, 1)
    ))
    transform = transform * flipZX

    cameraNode.simdTransform = transform
    return cameraNode
}

// MARK: - Transform Conversion

private func matrix4x4(from t: Transform) -> simd_float4x4 {
    let m = t.m.m
    // Matrix4x4 is row-major (m[row][col]), simd_float4x4 is column-major
    return simd_float4x4(columns: (
        simd_float4(m[0][0], m[1][0], m[2][0], m[3][0]),
        simd_float4(m[0][1], m[1][1], m[2][1], m[3][1]),
        simd_float4(m[0][2], m[1][2], m[2][2], m[3][2]),
        simd_float4(m[0][3], m[1][3], m[2][3], m[3][3])
    ))
}
