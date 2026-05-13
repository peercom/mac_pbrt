import XCTest
@testable import mac_pbrt

final class MaterialCatalogTests: XCTestCase {
    func testBundledRGLCatalogLoadsCurrentEntries() throws {
        let catalog = try RGLMaterialCatalogStore.shared.catalog()

        XCTAssertEqual(catalog.catalog, "rgl")
        XCTAssertGreaterThanOrEqual(catalog.materials.count, 60)

        let felt = try RGLMaterialCatalogStore.shared.material(idOrName: "rgl/acrylic_felt_green")
        XCTAssertEqual(felt.name, "acrylic_felt_green")
        XCTAssertTrue(felt.tags.contains("isotropic"))
        XCTAssertNotNil(felt.variants.spectral?.url)
        XCTAssertNotNil(felt.variants.rgb?.url)
    }

    func testGltfRayloomMeasuredMaterialExtensionIsPreserved() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("measured_material_\(UUID().uuidString).gltf")
        let json = """
        {
          "asset": { "version": "2.0", "generator": "mac_pbrtTests" },
          "extensionsUsed": [ "RAYLOOM_measured_material" ],
          "scene": 0,
          "scenes": [ { "nodes": [0] } ],
          "nodes": [ { "name": "root" } ],
          "materials": [
            {
              "name": "Measured Felt",
              "extensions": {
                "RAYLOOM_measured_material": {
                  "catalog": "rgl",
                  "id": "acrylic_felt_green",
                  "variant": "rgb",
                  "downloadIfNeeded": false
                }
              }
            }
          ]
        }
        """
        try json.data(using: .utf8)!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try GltfImporter(url: url, targetResolution: (x: 16, y: 16)).load()

        XCTAssertEqual(result.rayLoomScene.materials.count, 1)
        let measured = result.rayLoomScene.materials[0].measured
        XCTAssertEqual(measured?.catalog, "rgl")
        XCTAssertEqual(measured?.id, "acrylic_felt_green")
        XCTAssertEqual(measured?.variant, .rgb)
        XCTAssertEqual(measured?.downloadIfNeeded, false)
    }
}
