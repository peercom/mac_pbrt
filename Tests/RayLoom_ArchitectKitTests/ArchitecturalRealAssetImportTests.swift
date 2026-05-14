import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func curatedKenneyOBJAssetsProduceUsefulImportSummaries() throws {
    let root = fixtureRoot()
    guard FileManager.default.fileExists(atPath: root.path) else { return }
    let files = [
        "wall.obj",
        "wallWindow.obj",
        "floorFull.obj",
        "bedDouble.obj",
        "desk.obj",
        "kitchenCabinet.obj",
        "lampSquareFloor.obj"
    ]

    for file in files {
        let url = root.appendingPathComponent("curated/obj/kenney_room_primitives/\(file)")
        try requireFile(url)
        let summary = try ArchitecturalSceneImportService().summarize(url: url)
        #expect(summary.format == .obj)
        #expect(summary.meshCount > 0)
        #expect(summary.triangleCount > 0)
        #expect(summary.materialCount > 0)
        #expect(summary.bounds?.diagonal ?? 0 > 0)
    }
}

@Test func curatedGLBAssetsProduceUsefulImportSummaries() throws {
    let root = fixtureRoot()
    guard FileManager.default.fileExists(atPath: root.path) else { return }
    let files = [
        "curated/glb/khronos/Box.glb",
        "curated/glb/khronos/ChairDamaskPurplegold.glb",
        "curated/glb/kenney/bedDouble.glb",
        "curated/glb/kenney/wallWindow.glb",
        "curated/glb/nasa/VehicleAssemblyBuildingVAB.glb"
    ]

    for file in files {
        let url = root.appendingPathComponent(file)
        try requireFile(url)
        let summary = try ArchitecturalSceneImportService().summarize(url: url)
        #expect(summary.format == .gltf)
        #expect(summary.meshCount > 0)
        #expect(summary.triangleCount > 0)
        #expect(summary.bounds?.diagonal ?? 0 > 0)
        if file.contains("VehicleAssemblyBuildingVAB") {
            #expect(summary.geometryFidelity == .exactPreview)
            #expect(summary.previewMeshes.reduce(0) { $0 + $1.triangleCount } == summary.triangleCount)
            let sourceBounds = try #require(summary.bounds)
            let decodedBounds = try #require(previewBounds(summary.previewMeshes))
            #expect(boundsApproximatelyMatch(decodedBounds, sourceBounds, tolerance: 0.025))
        }
    }
}

private func fixtureRoot() -> URL {
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("test_scenes/cad_bim_import")
}

private func requireFile(_ url: URL) throws {
    if !FileManager.default.fileExists(atPath: url.path) {
        throw MissingCADBIMFixture(path: url.path)
    }
}

private func previewBounds(_ meshes: [CADBIMPreviewMesh]) -> CADBIMImportBounds? {
    var result: CADBIMImportBounds?
    for mesh in meshes {
        for triangle in mesh.triangles {
            for vertex in [triangle.a, triangle.b, triangle.c] {
                let pointBounds = CADBIMImportBounds(minX: vertex.x,
                                                     minY: vertex.y,
                                                     minZ: vertex.z,
                                                     maxX: vertex.x,
                                                     maxY: vertex.y,
                                                     maxZ: vertex.z)
                result = result.map { $0.merged(with: pointBounds) } ?? pointBounds
            }
        }
    }
    return result
}

private func boundsApproximatelyMatch(_ lhs: CADBIMImportBounds,
                                      _ rhs: CADBIMImportBounds,
                                      tolerance: Double) -> Bool {
    abs(lhs.minX - rhs.minX) <= tolerance
        && abs(lhs.minY - rhs.minY) <= tolerance
        && abs(lhs.minZ - rhs.minZ) <= tolerance
        && abs(lhs.maxX - rhs.maxX) <= tolerance
        && abs(lhs.maxY - rhs.maxY) <= tolerance
        && abs(lhs.maxZ - rhs.maxZ) <= tolerance
}

private struct MissingCADBIMFixture: Error, CustomStringConvertible {
    let path: String
    var description: String { "External CAD/BIM fixture missing at \(path)" }
}
