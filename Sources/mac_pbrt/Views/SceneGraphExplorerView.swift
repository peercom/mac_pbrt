import SwiftUI

func iconColor(for symbolName: String) -> Color {
    switch symbolName {
    case "camera":                                          return .blue
    case "lightbulb", "sun.max":                            return .yellow
    case "paintpalette", "paintpalette.fill":               return .pink
    case "aqi.medium", "aqi.low":                           return .purple
    default:                                                return .secondary
    }
}

struct SceneGraphProperty: Identifiable, Hashable, Sendable {
    let key: String
    let value: String
    let swatchR: Float?
    let swatchG: Float?
    let swatchB: Float?
    let materialName: String?
    let materialPropertyKey: String?

    var id: String { key + ":" + value }

    init(key: String, value: String, swatch: (r: Float, g: Float, b: Float)? = nil,
         materialName: String? = nil, materialPropertyKey: String? = nil) {
        self.key = key
        self.value = value
        self.swatchR = swatch?.r
        self.swatchG = swatch?.g
        self.swatchB = swatch?.b
        self.materialName = materialName
        self.materialPropertyKey = materialPropertyKey
    }

    var swatchColor: Color? {
        guard let r = swatchR, let g = swatchG, let b = swatchB else { return nil }
        return Color(red: Double(r), green: Double(g), blue: Double(b))
    }

    var isEditable: Bool {
        materialName != nil && materialPropertyKey != nil && swatchColor != nil
    }
}

struct SceneGraphNode: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let symbolName: String
    let properties: [SceneGraphProperty]
    let children: [SceneGraphNode]

    var childNodes: [SceneGraphNode]? {
        children.isEmpty ? nil : children
    }
}

extension SceneGraphNode {
    func find(id: String) -> SceneGraphNode? {
        if self.id == id { return self }
        for child in children {
            if let found = child.find(id: id) { return found }
        }
        return nil
    }
}

struct SceneGraphSnapshot: Sendable {
    let sceneName: String
    let root: SceneGraphNode

    var totalNodeCount: Int {
        nodeCount(for: root)
    }

    private func nodeCount(for node: SceneGraphNode) -> Int {
        1 + node.children.reduce(0) { $0 + nodeCount(for: $1) }
    }
}

struct SceneGraphExplorerView: View {
    let snapshot: SceneGraphSnapshot
    var namedMaterials: [String: Material]?
    var onColorChange: ((Material, String, Float, Float, Float) -> Void)?

    @State private var selectedNodeID: String?
    @State private var editedColors: [String: Color] = [:]

    private var selectedNode: SceneGraphNode {
        guard let selectedNodeID,
              let node = findNode(id: selectedNodeID, in: snapshot.root) else {
            return snapshot.root
        }
        return node
    }

    var body: some View {
        HSplitView {
            List(selection: $selectedNodeID) {
                OutlineGroup([snapshot.root], children: \.childNodes) { node in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(node.title)
                            if !node.subtitle.isEmpty {
                                Text(node.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: node.symbolName)
                            .foregroundStyle(iconColor(for: node.symbolName))
                    }
                    .tag(node.id)
                }
            }
            .frame(minWidth: 320)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(selectedNode.title)
                        .font(.title3)
                        .bold()

                    if !selectedNode.subtitle.isEmpty {
                        Text(selectedNode.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    if selectedNode.properties.isEmpty {
                        Text("No properties available")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(selectedNode.properties) { property in
                            HStack(alignment: .top) {
                                Text(property.key)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 140, alignment: .leading)
                                if property.isEditable {
                                    ColorPicker(
                                        "",
                                        selection: colorBinding(for: property),
                                        supportsOpacity: false
                                    )
                                    .labelsHidden()
                                    .frame(width: 24, height: 16)
                                } else if let swatch = property.swatchColor {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(swatch)
                                        .frame(width: 12, height: 12)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 2)
                                                .strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5)
                                        )
                                }
                                Text(property.value)
                                    .font(.caption)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 420)
        }
        .navigationTitle("Scene Graph")
        .onAppear {
            selectedNodeID = snapshot.root.id
        }
    }

    private func colorBinding(for property: SceneGraphProperty) -> Binding<Color> {
        Binding<Color>(
            get: {
                editedColors[property.id] ?? property.swatchColor ?? .gray
            },
            set: { newColor in
                editedColors[property.id] = newColor

                guard let matName = property.materialName,
                      let propKey = property.materialPropertyKey,
                      let material = namedMaterials?[matName] else { return }

                let nsColor = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor(newColor)
                let r = Float(nsColor.redComponent)
                let g = Float(nsColor.greenComponent)
                let b = Float(nsColor.blueComponent)
                onColorChange?(material, propKey, r, g, b)
            }
        )
    }

    private func findNode(id: String, in node: SceneGraphNode) -> SceneGraphNode? {
        if node.id == id { return node }
        for child in node.children {
            if let found = findNode(id: id, in: child) {
                return found
            }
        }
        return nil
    }
}

struct SceneGraphExplorerSheetView: View {
    let snapshot: SceneGraphSnapshot?
    var namedMaterials: [String: Material]?
    var onColorChange: ((Material, String, Float, Float, Float) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Scene Graph Explorer")
                    .font(.headline)
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            Group {
                if let snapshot {
                    SceneGraphExplorerView(
                        snapshot: snapshot,
                        namedMaterials: namedMaterials,
                        onColorChange: onColorChange
                    )
                } else {
                    VStack(spacing: 10) {
                        Text("Scene Graph Explorer")
                            .font(.headline)
                        Text("Load a scene first to inspect its graph.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 560)
    }
}

func buildSceneGraphSnapshot(scene: PBRTScene, camera: Camera?, sceneName: String) -> SceneGraphSnapshot {
    var children: [SceneGraphNode] = []

    if let camera {
        children.append(buildCameraNode(camera: camera, path: "camera"))
    }

    children.append(buildPrimitiveNode(primitive: scene.aggregate, path: "aggregate"))
    let authoredLights = scene.lights.filter { !$0.isGeneratedTriangleAreaLight }
    children.append(buildLightsNode(lights: authoredLights, path: "lights"))

    if !scene.namedMedia.isEmpty {
        children.append(buildMediaNode(namedMedia: scene.namedMedia, path: "media"))
    }

    if !scene.namedMaterials.isEmpty {
        children.append(buildMaterialsNode(namedMaterials: scene.namedMaterials, path: "materials"))
    }

    let bounds = scene.worldBound()
    let root = SceneGraphNode(
        id: "root",
        title: sceneName,
        subtitle: "PBRTScene",
        symbolName: "cube.transparent",
        properties: [
            SceneGraphProperty(key: "Integrator", value: scene.integratorName),
            SceneGraphProperty(key: "Max Depth", value: "\(scene.maxDepth)"),
            SceneGraphProperty(key: "Lights", value: "\(authoredLights.count)"),
            SceneGraphProperty(key: "Emissive Meshes", value: "\(countEmissiveMeshes(primitive: scene.aggregate))"),
            SceneGraphProperty(key: "Infinite Lights", value: "\(scene.infiniteLights.count)"),
            SceneGraphProperty(key: "Named Media", value: "\(scene.namedMedia.count)"),
            SceneGraphProperty(key: "Named Materials", value: "\(scene.namedMaterials.count)"),
            SceneGraphProperty(key: "Bounds Min", value: pointString(bounds.pMin)),
            SceneGraphProperty(key: "Bounds Max", value: pointString(bounds.pMax))
        ],
        children: children
    )

    return SceneGraphSnapshot(sceneName: sceneName, root: root)
}

private func countEmissiveMeshes(primitive: Primitive) -> Int {
    if let simple = primitive as? SimpleAggregate {
        return simple.primitives.reduce(0) { $0 + countEmissiveMeshes(primitive: $1) }
    } else if let bvh = primitive as? BVHAccel {
        return bvh.primitives.reduce(0) { $0 + countEmissiveMeshes(primitive: $1) }
    } else if let mesh = primitive as? MeshPrimitive {
        return mesh.areaLightEmission != nil ? 1 : 0
    } else if let instance = primitive as? InstancePrimitive {
        return countEmissiveMeshes(primitive: instance.prototype)
    }
    return 0
}

private func buildCameraNode(camera: Camera, path: String) -> SceneGraphNode {
    // Decompose cameraToWorld for human-readable display
    let m = camera.cameraToWorld.m
    let eyeX = m.m[0][3], eyeY = m.m[1][3], eyeZ = m.m[2][3]
    let fwdX = m.m[0][2], fwdY = m.m[1][2], fwdZ = m.m[2][2]

    var properties: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: camera))"),
        SceneGraphProperty(key: "Eye", value: String(format: "(%.3f, %.3f, %.3f)", eyeX, eyeY, eyeZ)),
        SceneGraphProperty(key: "Look At", value: String(format: "(%.3f, %.3f, %.3f)", eyeX + fwdX, eyeY + fwdY, eyeZ + fwdZ)),
        SceneGraphProperty(key: "Medium", value: camera.mediumName.isEmpty ? "none" : camera.mediumName),
        SceneGraphProperty(key: "Shutter", value: "\(format(camera.shutterOpen)) - \(format(camera.shutterClose))")
    ]

    if let perspective = camera as? PerspectiveCamera {
        let m00 = perspective.cameraToScreen.m.m[0][0]
        let fovDeg = m00 > 0 ? 2.0 * atan(1.0 / m00) * 180.0 / .pi : 0
        properties.append(contentsOf: [
            SceneGraphProperty(key: "FOV", value: String(format: "%.1f\u{00B0}", fovDeg)),
            SceneGraphProperty(key: "Resolution", value: "\(perspective.fullResolution.x) x \(perspective.fullResolution.y)"),
            SceneGraphProperty(key: "Lens Radius", value: format(perspective.lensRadius)),
            SceneGraphProperty(key: "Focal Distance", value: format(perspective.focalDistance))
        ])
    } else if let ortho = camera as? OrthographicCamera {
        properties.append(contentsOf: [
            SceneGraphProperty(key: "Resolution", value: "\(ortho.fullResolution.x) x \(ortho.fullResolution.y)"),
            SceneGraphProperty(key: "Lens Radius", value: format(ortho.lensRadius)),
            SceneGraphProperty(key: "Focal Distance", value: format(ortho.focalDistance))
        ])
    } else if let spherical = camera as? SphericalCamera {
        properties.append(contentsOf: [
            SceneGraphProperty(key: "Resolution", value: "\(spherical.fullResolution.x) x \(spherical.fullResolution.y)"),
            SceneGraphProperty(key: "Mapping", value: spherical.mapping.rawValue)
        ])
    }

    properties.append(SceneGraphProperty(key: "CameraToWorld", value: matrixString(camera.cameraToWorld.m)))

    return SceneGraphNode(
        id: path,
        title: "Camera",
        subtitle: "\(type(of: camera))",
        symbolName: "camera",
        properties: properties,
        children: []
    )
}

private func buildPrimitiveNode(primitive: Primitive, path: String) -> SceneGraphNode {
    if let simple = primitive as? SimpleAggregate {
        let children = simple.primitives.enumerated().map { idx, child in
            buildPrimitiveNode(primitive: child, path: "\(path).simple.\(idx)")
        }
        return SceneGraphNode(
            id: path,
            title: "Simple Aggregate",
            subtitle: "\(children.count) children",
            symbolName: "square.stack.3d.up",
            properties: [
                SceneGraphProperty(key: "Primitive Count", value: "\(simple.primitives.count)")
            ],
            children: children
        )
    }

    if let bvh = primitive as? BVHAccel {
        let children = bvh.primitives.enumerated().map { idx, child in
            buildPrimitiveNode(primitive: child, path: "\(path).bvh.\(idx)")
        }
        return SceneGraphNode(
            id: path,
            title: "BVH Aggregate",
            subtitle: "\(children.count) primitives",
            symbolName: "cube.box",
            properties: [
                SceneGraphProperty(key: "Primitive Count", value: "\(bvh.primitives.count)")
            ],
            children: children
        )
    }

    if let geo = primitive as? GeometricPrimitive {
        var children: [SceneGraphNode] = [
            buildShapeNode(shape: geo.shape, path: "\(path).shape")
        ]
        if let material = geo.material {
            children.append(buildMaterialNode(material: material, path: "\(path).material"))
        }
        if let areaLight = geo.areaLight {
            children.append(buildLightNode(light: areaLight, path: "\(path).areaLight"))
        }

        return SceneGraphNode(
            id: path,
            title: "Geometric Primitive",
            subtitle: "\(type(of: geo.shape))",
            symbolName: "square.on.circle",
            properties: [
                SceneGraphProperty(key: "Inside Medium", value: geo.insideMedium.isEmpty ? "none" : geo.insideMedium),
                SceneGraphProperty(key: "Outside Medium", value: geo.outsideMedium.isEmpty ? "none" : geo.outsideMedium)
            ],
            children: children
        )
    }

    if let mesh = primitive as? MeshPrimitive {
        var children: [SceneGraphNode] = []
        if let material = mesh.material {
            children.append(buildMaterialNode(material: material, path: "\(path).material"))
        }

        return SceneGraphNode(
            id: path,
            title: "Mesh Primitive",
            subtitle: "TriangleMesh",
            symbolName: "triangle.3d",
            properties: [
                SceneGraphProperty(key: "Triangles", value: "\(mesh.mesh.nTriangles)"),
                SceneGraphProperty(key: "Vertices", value: "\(mesh.mesh.nVertices)"),
                SceneGraphProperty(key: "Indices", value: "\(mesh.mesh.vertexIndices.count)"),
                SceneGraphProperty(key: "Inside Medium", value: mesh.insideMedium.isEmpty ? "none" : mesh.insideMedium),
                SceneGraphProperty(key: "Outside Medium", value: mesh.outsideMedium.isEmpty ? "none" : mesh.outsideMedium),
                SceneGraphProperty(key: "ObjectToWorld", value: matrixString(mesh.objectToWorld.m))
            ],
            children: children
        )
    }

    if let instance = primitive as? InstancePrimitive {
        let summary = summarizePrimitive(instance.prototype)
        return SceneGraphNode(
            id: path,
            title: "Instance Primitive",
            subtitle: "\(type(of: instance.prototype))",
            symbolName: "square.stack.3d.down.right",
            properties: [
                SceneGraphProperty(key: "InstanceToWorld", value: matrixString(instance.instanceToWorld.m)),
                SceneGraphProperty(key: "Prototype Kind", value: summary.kind),
                SceneGraphProperty(key: "Prototype Meshes", value: "\(summary.meshCount)"),
                SceneGraphProperty(key: "Prototype Triangles", value: "\(summary.triangleCount)"),
                SceneGraphProperty(key: "Prototype Vertices", value: "\(summary.vertexCount)")
            ],
            children: []
        )
    }

    return SceneGraphNode(
        id: path,
        title: "Primitive",
        subtitle: "\(type(of: primitive))",
        symbolName: "cube",
        properties: [],
        children: []
    )
}

private func summarizePrimitive(_ primitive: Primitive) -> (kind: String, meshCount: Int, triangleCount: Int, vertexCount: Int) {
    if let simple = primitive as? SimpleAggregate {
        return simple.primitives.reduce(
            (kind: "SimpleAggregate", meshCount: 0, triangleCount: 0, vertexCount: 0)
        ) { partial, child in
            let next = summarizePrimitive(child)
            return (
                kind: partial.kind,
                meshCount: partial.meshCount + next.meshCount,
                triangleCount: partial.triangleCount + next.triangleCount,
                vertexCount: partial.vertexCount + next.vertexCount
            )
        }
    }
    if let bvh = primitive as? BVHAccel {
        return bvh.primitives.reduce(
            (kind: "BVHAccel", meshCount: 0, triangleCount: 0, vertexCount: 0)
        ) { partial, child in
            let next = summarizePrimitive(child)
            return (
                kind: partial.kind,
                meshCount: partial.meshCount + next.meshCount,
                triangleCount: partial.triangleCount + next.triangleCount,
                vertexCount: partial.vertexCount + next.vertexCount
            )
        }
    }
    if let mesh = primitive as? MeshPrimitive {
        return ("MeshPrimitive", 1, mesh.mesh.nTriangles, mesh.mesh.nVertices)
    }
    if let geo = primitive as? GeometricPrimitive {
        if let tri = geo.shape as? Triangle {
            return ("GeometricPrimitive", 1, tri.mesh.nTriangles, tri.mesh.nVertices)
        }
        return ("GeometricPrimitive", 0, 0, 0)
    }
    if let instance = primitive as? InstancePrimitive {
        let nested = summarizePrimitive(instance.prototype)
        return ("InstancePrimitive", nested.meshCount, nested.triangleCount, nested.vertexCount)
    }
    return ("\(type(of: primitive))", 0, 0, 0)
}

private func buildShapeNode(shape: Shape, path: String) -> SceneGraphNode {
    let bounds = shape.bounds()
    var properties: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: shape))"),
        SceneGraphProperty(key: "Area", value: shapeAreaSummary(shape)),
        SceneGraphProperty(key: "Bounds Min", value: pointString(bounds.pMin)),
        SceneGraphProperty(key: "Bounds Max", value: pointString(bounds.pMax)),
        SceneGraphProperty(key: "ObjectToWorld", value: matrixString(shape.objectToWorld.m))
    ]

    if let sphere = shape as? Sphere {
        properties.append(contentsOf: [
            SceneGraphProperty(key: "Radius", value: format(sphere.radius)),
            SceneGraphProperty(key: "Z Min", value: format(sphere.zMin)),
            SceneGraphProperty(key: "Z Max", value: format(sphere.zMax)),
            SceneGraphProperty(key: "Phi Max", value: format(sphere.phiMax))
        ])
    } else if let cylinder = shape as? Cylinder {
        properties.append(contentsOf: [
            SceneGraphProperty(key: "Radius", value: format(cylinder.radius)),
            SceneGraphProperty(key: "Z Min", value: format(cylinder.zMin)),
            SceneGraphProperty(key: "Z Max", value: format(cylinder.zMax)),
            SceneGraphProperty(key: "Phi Max", value: format(cylinder.phiMax))
        ])
    } else if let triangle = shape as? Triangle {
        properties.append(contentsOf: [
            SceneGraphProperty(key: "Triangle Index", value: "\(triangle.triangleIndex)"),
            SceneGraphProperty(key: "Mesh Triangles", value: "\(triangle.mesh.nTriangles)"),
            SceneGraphProperty(key: "Mesh Vertices", value: "\(triangle.mesh.nVertices)")
        ])
    }

    return SceneGraphNode(
        id: path,
        title: "Shape",
        subtitle: "\(type(of: shape))",
        symbolName: "square.3.layers.3d",
        properties: properties,
        children: []
    )
}

private func shapeAreaSummary(_ shape: Shape) -> String {
    guard let curve = shape as? Curve else {
        return format(shape.area())
    }

    let area = Float.pi * approximateCurveWidth(curve) * approximateCurveLength(curve)
    return "\(format(area)) (approx.)"
}

private func approximateCurveLength(_ curve: Curve) -> Float {
    guard curve.p.count > 1 else { return 0 }

    var length: Float = 0
    for index in 1..<curve.p.count {
        let p0 = curve.objectToWorld.apply(curve.p[index - 1])
        let p1 = curve.objectToWorld.apply(curve.p[index])
        length += (p1 - p0).length
    }
    return length
}

private func approximateCurveWidth(_ curve: Curve) -> Float {
    guard !curve.width.isEmpty else { return 0.05 }
    let total = curve.width.reduce(Float(0), +)
    return max(0, total / Float(curve.width.count))
}

private func buildLightsNode(lights: [Light], path: String) -> SceneGraphNode {
    let children = lights.enumerated().map { idx, light in
        buildLightNode(light: light, path: "\(path).\(idx)")
    }

    return SceneGraphNode(
        id: path,
        title: "Lights",
        subtitle: "\(lights.count) entries",
        symbolName: "lightbulb",
        properties: [
            SceneGraphProperty(key: "Count", value: "\(lights.count)")
        ],
        children: children
    )
}

private func buildLightNode(light: Light, path: String) -> SceneGraphNode {
    var properties: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: light))"),
        SceneGraphProperty(key: "Samples", value: "\(light.nSamples)"),
        SceneGraphProperty(key: "Flags", value: lightFlagsString(light.flags))
    ]

    if let point = light as? PointLight {
        properties.append(SceneGraphProperty(key: "Position", value: pointString(point.pLight)))
        properties.append(SceneGraphProperty(key: "Intensity", value: spectrumString(point.i)))
    } else if let distant = light as? DistantLight {
        properties.append(SceneGraphProperty(key: "Direction", value: vectorString(distant.wLight)))
        properties.append(SceneGraphProperty(key: "Radiance", value: spectrumString(distant.l)))
    } else if let spot = light as? SpotLight {
        properties.append(SceneGraphProperty(key: "Position", value: pointString(spot.pLight)))
        properties.append(SceneGraphProperty(key: "Direction", value: vectorString(spot.wLight)))
        properties.append(SceneGraphProperty(key: "Intensity", value: spectrumString(spot.I)))
        let totalWidthDeg = acos(spot.cosTotalWidth) * 180.0 / .pi
        let falloffStartDeg = acos(spot.cosFalloffStart) * 180.0 / .pi
        properties.append(SceneGraphProperty(key: "Total Width", value: "\(format(totalWidthDeg))°"))
        properties.append(SceneGraphProperty(key: "Falloff Start", value: "\(format(falloffStartDeg))°"))
    } else if let projection = light as? ProjectionLight {
        properties.append(SceneGraphProperty(key: "Position", value: pointString(projection.pLight)))
        properties.append(SceneGraphProperty(key: "Intensity", value: spectrumString(projection.I)))
        properties.append(SceneGraphProperty(key: "FOV", value: format(projection.fov)))
        properties.append(SceneGraphProperty(key: "Projection Map", value: projection.texMapName.isEmpty ? "none" : projection.texMapName))
    } else if let gonio = light as? GoniometricLight {
        properties.append(SceneGraphProperty(key: "Position", value: pointString(gonio.pLight)))
        properties.append(SceneGraphProperty(key: "Intensity", value: spectrumString(gonio.I)))
        properties.append(SceneGraphProperty(key: "Goniometric Map", value: gonio.texMapName.isEmpty ? "none" : gonio.texMapName))
    } else if let infinite = light as? InfiniteAreaLight {
        properties.append(SceneGraphProperty(key: "Radiance", value: spectrumString(infinite.L)))
        properties.append(SceneGraphProperty(key: "World Center", value: pointString(infinite.worldCenter)))
        properties.append(SceneGraphProperty(key: "World Radius", value: format(infinite.worldRadius)))
        properties.append(SceneGraphProperty(key: "Environment File", value: infinite.filename ?? "none"))
    } else if let imageInfinite = light as? ImageInfiniteLight {
        properties.append(SceneGraphProperty(key: "Radiance Scale", value: spectrumString(imageInfinite.L)))
        properties.append(SceneGraphProperty(key: "World Center", value: pointString(imageInfinite.worldCenter)))
        properties.append(SceneGraphProperty(key: "World Radius", value: format(imageInfinite.worldRadius)))
        properties.append(SceneGraphProperty(key: "Environment File", value: imageInfinite.filename))
        properties.append(SceneGraphProperty(key: "Resolution", value: "\(imageInfinite.resolution.x) x \(imageInfinite.resolution.y)"))
    } else if let area = light as? DiffuseAreaLight {
        properties.append(SceneGraphProperty(key: "Emission", value: spectrumString(area.Lemit)))
        properties.append(SceneGraphProperty(key: "Shape", value: "\(type(of: area.shape))"))
    }

    return SceneGraphNode(
        id: path,
        title: "Light",
        subtitle: "\(type(of: light))",
        symbolName: "sun.max",
        properties: properties,
        children: []
    )
}

private func buildMediaNode(namedMedia: [String: Medium], path: String) -> SceneGraphNode {
    let keys = namedMedia.keys.sorted()
    let children = keys.enumerated().compactMap { idx, key -> SceneGraphNode? in
        guard let medium = namedMedia[key] else { return nil }
        var properties: [SceneGraphProperty] = [
            SceneGraphProperty(key: "Name", value: key),
            SceneGraphProperty(key: "Type", value: "\(type(of: medium))")
        ]

        if let homogeneous = medium as? HomogeneousMedium {
            properties.append(SceneGraphProperty(key: "sigma_a", value: spectrumString(homogeneous.sigma_a)))
            properties.append(SceneGraphProperty(key: "sigma_s", value: spectrumString(homogeneous.sigma_s)))
            properties.append(SceneGraphProperty(key: "sigma_t", value: spectrumString(homogeneous.sigma_t)))
            properties.append(SceneGraphProperty(key: "g", value: format(homogeneous.g)))
        }

        return SceneGraphNode(
            id: "\(path).\(idx)",
            title: key,
            subtitle: "\(type(of: medium))",
            symbolName: "aqi.low",
            properties: properties,
            children: []
        )
    }

    return SceneGraphNode(
        id: path,
        title: "Media",
        subtitle: "\(children.count) entries",
        symbolName: "aqi.medium",
        properties: [SceneGraphProperty(key: "Count", value: "\(children.count)")],
        children: children
    )
}

private func buildMaterialsNode(namedMaterials: [String: Material], path: String) -> SceneGraphNode {
    let keys = namedMaterials.keys.sorted()
    let children = keys.enumerated().compactMap { idx, key -> SceneGraphNode? in
        guard let material = namedMaterials[key] else { return nil }
        let properties = materialProperties(material, materialName: key)

        return SceneGraphNode(
            id: "\(path).\(idx)",
            title: key,
            subtitle: "\(type(of: material))",
            symbolName: "paintpalette",
            properties: properties,
            children: []
        )
    }

    return SceneGraphNode(
        id: path,
        title: "Materials",
        subtitle: "\(children.count) entries",
        symbolName: "paintpalette.fill",
        properties: [SceneGraphProperty(key: "Count", value: "\(children.count)")],
        children: children
    )
}

private func lightFlagsString(_ flags: LightFlags) -> String {
    var values: [String] = []
    if flags.contains(.deltaPosition) { values.append("deltaPosition") }
    if flags.contains(.deltaDirection) { values.append("deltaDirection") }
    if flags.contains(.area) { values.append("area") }
    if flags.contains(.infinite) { values.append("infinite") }
    return values.isEmpty ? "none" : values.joined(separator: ", ")
}

private func spectrumString(_ s: Spectrumf) -> String {
    if s.values.count >= 3 {
        return String(format: "[%.3f, %.3f, %.3f]", s.values[0], s.values[1], s.values[2])
    }
    return "[]"
}

private func pointString(_ p: Point3f) -> String {
    String(format: "(%.3f, %.3f, %.3f)", p.x, p.y, p.z)
}

private func vectorString(_ v: Vector3f) -> String {
    String(format: "(%.3f, %.3f, %.3f)", v.x, v.y, v.z)
}

private func format(_ value: Float) -> String {
    String(format: "%.4f", value)
}

private func matrixString(_ m: Matrix4x4) -> String {
    m.m
        .map { row in row.map { String(format: "%.3f", $0) }.joined(separator: ", ") }
        .joined(separator: " | ")
}

func describeTexture<T: MIPMapSample>(_ tex: Texture<T>) -> String {
    if let ct = tex as? ConstantTexture<Spectrumf> {
        let v = ct.value
        return String(format: "(%.3g, %.3g, %.3g)", v.values[0], v.values[1], v.values[2])
    }
    if let ct = tex as? ConstantTexture<Float> {
        return String(format: "%.4g", ct.value)
    }
    if let img = tex as? ImageTexture<T> {
        let name = (img.filename as NSString).lastPathComponent
        return "image: \(name)"
    }
    if tex is ScaleTexture<T> { return "scale(...)" }
    if tex is CheckerboardTexture<T> { return "checkerboard" }
    if tex is MixTexture<T> { return "mix(...)" }
    return "\(type(of: tex))"
}

private func buildMaterialNode(material: Material, path: String) -> SceneGraphNode {
    var properties: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: material))")
    ]
    var children: [SceneGraphNode] = []

    if let m = material as? MatteMaterial {
        properties.append(SceneGraphProperty(key: "kd", value: describeTexture(m.kd)))
        properties.append(SceneGraphProperty(key: "sigma", value: describeTexture(m.sigma)))
    } else if let m = material as? MirrorMaterial {
        properties.append(SceneGraphProperty(key: "kr", value: describeTexture(m.kr)))
    } else if let m = material as? PlasticMaterial {
        properties.append(SceneGraphProperty(key: "kd", value: describeTexture(m.kd)))
        properties.append(SceneGraphProperty(key: "ks", value: describeTexture(m.ks)))
        properties.append(SceneGraphProperty(key: "roughness", value: describeTexture(m.roughness)))
    } else if let m = material as? GlassMaterial {
        properties.append(SceneGraphProperty(key: "kr", value: describeTexture(m.kr)))
        properties.append(SceneGraphProperty(key: "kt", value: describeTexture(m.kt)))
        properties.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        properties.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        properties.append(SceneGraphProperty(key: "index", value: describeTexture(m.index)))
        properties.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = material as? MetalMaterial {
        properties.append(SceneGraphProperty(key: "eta", value: describeTexture(m.eta)))
        properties.append(SceneGraphProperty(key: "k", value: describeTexture(m.k)))
        properties.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        properties.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        properties.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = material as? ThinDielectricMaterial {
        properties.append(SceneGraphProperty(key: "index", value: describeTexture(m.index)))
    } else if let m = material as? CoatedDiffuseMaterial {
        properties.append(SceneGraphProperty(key: "reflectance", value: describeTexture(m.reflectance)))
        properties.append(SceneGraphProperty(key: "uRoughness", value: describeTexture(m.uRoughness)))
        properties.append(SceneGraphProperty(key: "vRoughness", value: describeTexture(m.vRoughness)))
        properties.append(SceneGraphProperty(key: "thickness", value: describeTexture(m.thickness)))
        properties.append(SceneGraphProperty(key: "eta", value: describeTexture(m.eta)))
        properties.append(SceneGraphProperty(key: "albedo", value: describeTexture(m.albedo)))
        properties.append(SceneGraphProperty(key: "g", value: describeTexture(m.g)))
        properties.append(SceneGraphProperty(key: "maxDepth", value: "\(m.maxDepth)"))
        properties.append(SceneGraphProperty(key: "nSamples", value: "\(m.nSamples)"))
        properties.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = material as? CoatedConductorMaterial {
        properties.append(SceneGraphProperty(key: "conductorEta", value: describeTexture(m.conductorEta)))
        properties.append(SceneGraphProperty(key: "conductorK", value: describeTexture(m.conductorK)))
        properties.append(SceneGraphProperty(key: "conductorURoughness", value: describeTexture(m.conductorURoughness)))
        properties.append(SceneGraphProperty(key: "conductorVRoughness", value: describeTexture(m.conductorVRoughness)))
        properties.append(SceneGraphProperty(key: "interfaceURoughness", value: describeTexture(m.interfaceURoughness)))
        properties.append(SceneGraphProperty(key: "interfaceVRoughness", value: describeTexture(m.interfaceVRoughness)))
        properties.append(SceneGraphProperty(key: "thickness", value: describeTexture(m.thickness)))
        properties.append(SceneGraphProperty(key: "interfaceEta", value: describeTexture(m.interfaceEta)))
        properties.append(SceneGraphProperty(key: "albedo", value: describeTexture(m.albedo)))
        properties.append(SceneGraphProperty(key: "g", value: describeTexture(m.g)))
        properties.append(SceneGraphProperty(key: "maxDepth", value: "\(m.maxDepth)"))
        properties.append(SceneGraphProperty(key: "nSamples", value: "\(m.nSamples)"))
        properties.append(SceneGraphProperty(key: "remapRoughness", value: "\(m.remapRoughness)"))
    } else if let m = material as? HairMaterial {
        if let sigmaA = m.sigmaA {
            properties.append(SceneGraphProperty(key: "sigmaA", value: describeTexture(sigmaA)))
        }
        if let color = m.color {
            properties.append(SceneGraphProperty(key: "color", value: describeTexture(color)))
        }
        properties.append(SceneGraphProperty(key: "eta", value: describeTexture(m.eta)))
        properties.append(SceneGraphProperty(key: "betaM", value: describeTexture(m.betaM)))
        properties.append(SceneGraphProperty(key: "betaN", value: describeTexture(m.betaN)))
        properties.append(SceneGraphProperty(key: "alpha", value: describeTexture(m.alpha)))
        if let eumelanin = m.eumelanin {
            properties.append(SceneGraphProperty(key: "eumelanin", value: describeTexture(eumelanin)))
        }
        if let pheomelanin = m.pheomelanin {
            properties.append(SceneGraphProperty(key: "pheomelanin", value: describeTexture(pheomelanin)))
        }
    } else if let m = material as? MixMaterial {
        properties.append(SceneGraphProperty(key: "amount", value: describeTexture(m.amount)))
        children.append(buildMaterialNode(material: m.m1, path: "\(path).m1"))
        children.append(buildMaterialNode(material: m.m2, path: "\(path).m2"))
    }

    if let disp = material.displacement {
        properties.append(SceneGraphProperty(key: "displacement", value: describeTexture(disp)))
    }
    if let alpha = material.alphaTexture {
        properties.append(SceneGraphProperty(key: "alphaTexture", value: describeTexture(alpha)))
    }

    return SceneGraphNode(
        id: path,
        title: "Material",
        subtitle: "\(type(of: material))",
        symbolName: "paintpalette",
        properties: properties,
        children: children
    )
}
