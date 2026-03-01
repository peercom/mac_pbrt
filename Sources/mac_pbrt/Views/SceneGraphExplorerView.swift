import SwiftUI

struct SceneGraphProperty: Identifiable, Hashable, Sendable {
    let key: String
    let value: String

    var id: String { key + ":" + value }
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

    @State private var selectedNodeID: String?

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
                    SceneGraphExplorerView(snapshot: snapshot)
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
    children.append(buildLightsNode(lights: scene.lights, path: "lights"))

    if !scene.namedMedia.isEmpty {
        children.append(buildMediaNode(namedMedia: scene.namedMedia, path: "media"))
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
            SceneGraphProperty(key: "Lights", value: "\(scene.lights.count)"),
            SceneGraphProperty(key: "Emissive Meshes", value: "\(countEmissiveMeshes(primitive: scene.aggregate))"),
            SceneGraphProperty(key: "Infinite Lights", value: "\(scene.infiniteLights.count)"),
            SceneGraphProperty(key: "Named Media", value: "\(scene.namedMedia.count)"),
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
    var properties: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: camera))"),
        SceneGraphProperty(key: "Medium", value: camera.mediumName.isEmpty ? "none" : camera.mediumName),
        SceneGraphProperty(key: "Shutter", value: "\(format(camera.shutterOpen)) - \(format(camera.shutterClose))"),
        SceneGraphProperty(key: "CameraToWorld", value: matrixString(camera.cameraToWorld.m))
    ]

    if let perspective = camera as? PerspectiveCamera {
        properties.append(contentsOf: [
            SceneGraphProperty(key: "Resolution", value: "\(perspective.fullResolution.x) x \(perspective.fullResolution.y)"),
            SceneGraphProperty(key: "Lens Radius", value: format(perspective.lensRadius)),
            SceneGraphProperty(key: "Focal Distance", value: format(perspective.focalDistance))
        ])
    }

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
            children.append(
                SceneGraphNode(
                    id: "\(path).material",
                    title: "Material",
                    subtitle: "\(type(of: material))",
                    symbolName: "paintpalette",
                    properties: [
                        SceneGraphProperty(key: "Type", value: "\(type(of: material))")
                    ],
                    children: []
                )
            )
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
            children.append(
                SceneGraphNode(
                    id: "\(path).material",
                    title: "Material",
                    subtitle: "\(type(of: material))",
                    symbolName: "paintpalette",
                    properties: [SceneGraphProperty(key: "Type", value: "\(type(of: material))")],
                    children: []
                )
            )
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
        let prototype = buildPrimitiveNode(primitive: instance.prototype, path: "\(path).prototype")
        return SceneGraphNode(
            id: path,
            title: "Instance Primitive",
            subtitle: "\(type(of: instance.prototype))",
            symbolName: "square.stack.3d.down.right",
            properties: [
                SceneGraphProperty(key: "InstanceToWorld", value: matrixString(instance.instanceToWorld.m))
            ],
            children: [prototype]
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

private func buildShapeNode(shape: Shape, path: String) -> SceneGraphNode {
    let bounds = shape.bounds()
    var properties: [SceneGraphProperty] = [
        SceneGraphProperty(key: "Type", value: "\(type(of: shape))"),
        SceneGraphProperty(key: "Area", value: format(shape.area())),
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
        properties.append(SceneGraphProperty(key: "Intensity", value: spectrumString(spot.I)))
        properties.append(SceneGraphProperty(key: "Cos Total Width", value: format(spot.cosTotalWidth)))
        properties.append(SceneGraphProperty(key: "Cos Falloff Start", value: format(spot.cosFalloffStart)))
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
    let children = keys.enumerated().map { idx, key in
        let medium = namedMedia[key]!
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
