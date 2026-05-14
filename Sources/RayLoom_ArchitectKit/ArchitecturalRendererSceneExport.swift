import Foundation

public enum ArchitecturalRendererSceneExportError: Error, Equatable, Sendable {
    case missingRenderableGeometry
    case unreadableDestination(String)
}

public struct ArchitecturalRendererSceneArtifact: Equatable, Sendable {
    public var directory: URL
    public var objURL: URL
    public var mtlURL: URL
    public var manifestURL: URL
    public var triangleCount: Int
    public var materialCount: Int

    public init(directory: URL,
                objURL: URL,
                mtlURL: URL,
                manifestURL: URL,
                triangleCount: Int,
                materialCount: Int) {
        self.directory = directory
        self.objURL = objURL
        self.mtlURL = mtlURL
        self.manifestURL = manifestURL
        self.triangleCount = triangleCount
        self.materialCount = materialCount
    }
}

public struct ArchitecturalRendererSceneExporter: Sendable {
    private let texturePathResolver = CADBIMTextureReferencePathResolver()

    public init() {}

    public func export(packet: ArchitecturalRenderExecutionPacket,
                       to directory: URL,
                       fileManager: FileManager = .default) throws -> ArchitecturalRendererSceneArtifact {
        guard let importSource = packet.renderIntent.importSource,
              packet.renderIntent.isRenderable,
              importSource.previewMeshes.contains(where: { !$0.triangles.isEmpty }) else {
            throw ArchitecturalRendererSceneExportError.missingRenderableGeometry
        }

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ArchitecturalRendererSceneExportError.unreadableDestination(directory.path)
        }

        let basename = sanitizedName(packet.outputBasename, fallback: "render-frame")
        let objURL = directory.appendingPathComponent("\(basename).obj")
        let mtlURL = directory.appendingPathComponent("\(basename).mtl")
        let manifestURL = directory.appendingPathComponent("\(basename).renderintent.json")

        let materialLookup = Dictionary(uniqueKeysWithValues: importSource.materialPreviews.map { material in
            (material.name, material)
        })
        let materialNames = materialNames(from: importSource.previewMeshes)
        let mtlName = mtlURL.lastPathComponent
        let objText = objDocument(meshes: importSource.previewMeshes, materialLibraryName: mtlName)
        let mtlText = mtlDocument(materialNames: materialNames, materialLookup: materialLookup)
        let manifestData = try manifestData(for: packet)

        do {
            try objText.write(to: objURL, atomically: true, encoding: .utf8)
            try mtlText.write(to: mtlURL, atomically: true, encoding: .utf8)
            try manifestData.write(to: manifestURL, options: .atomic)
        } catch {
            throw ArchitecturalRendererSceneExportError.unreadableDestination(directory.path)
        }

        return ArchitecturalRendererSceneArtifact(
            directory: directory,
            objURL: objURL,
            mtlURL: mtlURL,
            manifestURL: manifestURL,
            triangleCount: importSource.previewMeshes.reduce(0) { $0 + $1.triangleCount },
            materialCount: materialNames.count
        )
    }

    private func objDocument(meshes: [CADBIMPreviewMesh],
                             materialLibraryName: String) -> String {
        var lines: [String] = [
            "# RayLoom Architect render handoff",
            "mtllib \(materialLibraryName)"
        ]
        var vertexIndex = 1
        var texcoordIndex = 1
        var normalIndex = 1
        var currentMaterial: String?

        for mesh in meshes where !mesh.triangles.isEmpty {
            lines.append("o \(sanitizedName(mesh.name, fallback: "Mesh"))")
            lines.append("s off")
            for triangle in mesh.triangles {
                let materialName = sanitizedName(triangle.materialName ?? "DefaultMaterial",
                                                 fallback: "DefaultMaterial")
                if materialName != currentMaterial {
                    lines.append("usemtl \(materialName)")
                    currentMaterial = materialName
                }
                appendVertex(triangle.a, to: &lines)
                appendVertex(triangle.b, to: &lines)
                appendVertex(triangle.c, to: &lines)
                if triangle.hasTextureCoordinates && triangle.hasNormals {
                    appendTexcoord(triangle.a, to: &lines)
                    appendTexcoord(triangle.b, to: &lines)
                    appendTexcoord(triangle.c, to: &lines)
                    appendNormal(triangle.a, to: &lines)
                    appendNormal(triangle.b, to: &lines)
                    appendNormal(triangle.c, to: &lines)
                    lines.append("f \(vertexIndex)/\(texcoordIndex)/\(normalIndex) \(vertexIndex + 1)/\(texcoordIndex + 1)/\(normalIndex + 1) \(vertexIndex + 2)/\(texcoordIndex + 2)/\(normalIndex + 2)")
                    texcoordIndex += 3
                    normalIndex += 3
                } else if triangle.hasTextureCoordinates {
                    appendTexcoord(triangle.a, to: &lines)
                    appendTexcoord(triangle.b, to: &lines)
                    appendTexcoord(triangle.c, to: &lines)
                    lines.append("f \(vertexIndex)/\(texcoordIndex) \(vertexIndex + 1)/\(texcoordIndex + 1) \(vertexIndex + 2)/\(texcoordIndex + 2)")
                    texcoordIndex += 3
                } else if triangle.hasNormals {
                    appendNormal(triangle.a, to: &lines)
                    appendNormal(triangle.b, to: &lines)
                    appendNormal(triangle.c, to: &lines)
                    lines.append("f \(vertexIndex)//\(normalIndex) \(vertexIndex + 1)//\(normalIndex + 1) \(vertexIndex + 2)//\(normalIndex + 2)")
                    normalIndex += 3
                } else {
                    lines.append("f \(vertexIndex) \(vertexIndex + 1) \(vertexIndex + 2)")
                }
                vertexIndex += 3
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func mtlDocument(materialNames: [String],
                             materialLookup: [String: CADBIMImportedMaterial]) -> String {
        var lines: [String] = ["# RayLoom Architect material handoff"]
        for name in materialNames {
            let original = materialLookup[name] ?? materialLookup.first { sanitizedName($0.key, fallback: "DefaultMaterial") == name }?.value
            let color = original?.baseColor ?? CADBIMLinearColor()
            lines.append("newmtl \(name)")
            lines.append("Kd \(format(color.red)) \(format(color.green)) \(format(color.blue))")
            lines.append("Pr \(format(original?.roughness ?? 0.5))")
            lines.append("Pm \(format(original?.metallic ?? 0.0))")
            if let texturePath = original.flatMap(baseColorTexturePath(for:)) {
                lines.append("map_Kd \(texturePath)")
            }
            if let opacity = original?.opacity, opacity < 1 {
                lines.append("d \(format(opacity))")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private func manifestData(for packet: ArchitecturalRenderExecutionPacket) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(packet)
    }

    private func materialNames(from meshes: [CADBIMPreviewMesh]) -> [String] {
        let names = meshes.flatMap(\.triangles).map { triangle in
            sanitizedName(triangle.materialName ?? "DefaultMaterial", fallback: "DefaultMaterial")
        }
        return Array(Set(names.isEmpty ? ["DefaultMaterial"] : names)).sorted()
    }

    private func appendVertex(_ vertex: CADBIMPreviewVertex, to lines: inout [String]) {
        lines.append("v \(format(vertex.x)) \(format(vertex.y)) \(format(vertex.z))")
    }

    private func appendTexcoord(_ vertex: CADBIMPreviewVertex, to lines: inout [String]) {
        lines.append("vt \(format(vertex.textureU ?? 0)) \(format(vertex.textureV ?? 0))")
    }

    private func appendNormal(_ vertex: CADBIMPreviewVertex, to lines: inout [String]) {
        lines.append("vn \(format(vertex.normalX ?? 0)) \(format(vertex.normalY ?? 0)) \(format(vertex.normalZ ?? 1))")
    }

    private func baseColorTexturePath(for material: CADBIMImportedMaterial) -> String? {
        guard let reference = material.textureReferences.first(where: { texturePathResolver.parsed($0).role == "baseColor" }) else {
            return nil
        }
        return texturePathResolver.handoffRelativePath(from: reference)
    }

    private func sanitizedName(_ value: String, fallback: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        let scalars = value.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        let collapsed = String(scalars)
            .split(separator: "_", omittingEmptySubsequences: true)
            .joined(separator: "_")
        return collapsed.isEmpty ? fallback : collapsed
    }

    private func format(_ value: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

private extension CADBIMPreviewTriangle {
    var hasTextureCoordinates: Bool {
        a.textureU != nil && a.textureV != nil
            && b.textureU != nil && b.textureV != nil
            && c.textureU != nil && c.textureV != nil
    }

    var hasNormals: Bool {
        a.normalX != nil && a.normalY != nil && a.normalZ != nil
            && b.normalX != nil && b.normalY != nil && b.normalZ != nil
            && c.normalX != nil && c.normalY != nil && c.normalZ != nil
    }
}
