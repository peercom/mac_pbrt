import Foundation
import Testing
@testable import RayLoom_ArchitectKit

@Test func renderPresetDefaultsIncludeArchitectureOutputIntent() {
    let presentation = ArchitecturalRenderPreset.defaults.first { $0.name == "Presentation Exterior" }
    let daylight = ArchitecturalRenderPreset.defaults.first { $0.name == "Daylight Study" }

    #expect(presentation?.outputFormat == .tiff)
    #expect(presentation?.toneMapping == .architectural)
    #expect(presentation?.causticsEnabled == true)
    #expect(daylight?.analysisMode == .falseColorIlluminance)
    #expect(daylight?.toneMapping == .linear)
}

@Test func renderPresetClampsSamplesDepthAndGlassQuality() {
    let preset = ArchitecturalRenderPreset(
        name: "Unsafe",
        quality: .draft,
        samplesPerPixel: -8,
        maxDepth: 0,
        denoisingEnabled: true,
        glassQuality: 4
    )

    #expect(preset.samplesPerPixel == 1)
    #expect(preset.maxDepth == 1)
    #expect(preset.glassQuality == 1)
}

@Test func projectAddsAndRemovesRenderPresetsConservatively() {
    var project = ArchitecturalProject(renderPresets: [
        ArchitecturalRenderPreset(name: "Keep",
                                  quality: .draft,
                                  samplesPerPixel: 16,
                                  maxDepth: 4,
                                  denoisingEnabled: true)
    ])

    let addedID = project.addRenderPreset(named: "Night Draft",
                                          quality: .draft,
                                          analysisMode: .beauty,
                                          samplesPerPixel: 64,
                                          maxDepth: 6)
    let fallbackID = project.removeRenderPreset(id: addedID)
    let protectedID = project.removeRenderPreset(id: project.renderPresets[0].id)

    #expect(project.renderPresets.count == 1)
    #expect(fallbackID == project.renderPresets[0].id)
    #expect(protectedID == project.renderPresets[0].id)
}

@Test func renderPresetScheduleReportExportsMarkdownAndCSV() {
    let project = ArchitecturalProject(
        name: "Gallery",
        clientName: "North Studio",
        renderPresets: [
            ArchitecturalRenderPreset(name: "Marketing",
                                      quality: .presentation,
                                      analysisMode: .beauty,
                                      samplesPerPixel: 512,
                                      maxDepth: 10,
                                      denoisingEnabled: true,
                                      glassQuality: 0.85,
                                      exposureEV: -0.5,
                                      outputFormat: .tiff,
                                      toneMapping: .architectural,
                                      causticsEnabled: true)
        ]
    )

    let report = RenderPresetScheduleReportGenerator().report(project: project)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(report.rows.count == 1)
    #expect(markdown.contains("# Gallery Render Preset Schedule"))
    #expect(markdown.contains("| Marketing | presentation | Beauty | 512 | 10 | Yes | 0.85 | -0.50 | TIFF | Architectural | Yes | No |"))
    #expect(csv.contains("preset,quality,analysis_mode,samples"))
    #expect(csv.contains("Marketing,presentation,Beauty,512,10,true,0.8500,-0.5000,TIFF,Architectural,true,false"))
}

@Test func renderPresetDecodesLegacyJSONWithNewDefaults() throws {
    let json = """
    {
      "id": "00000000-0000-0000-0000-000000000301",
      "name": "Legacy Preset",
      "quality": "draft",
      "analysisMode": "Beauty",
      "samplesPerPixel": 32,
      "maxDepth": 5,
      "denoisingEnabled": true,
      "glassQuality": 0.75,
      "exposureEV": 0.5
    }
    """.data(using: .utf8)!

    let preset = try JSONDecoder().decode(ArchitecturalRenderPreset.self, from: json)

    #expect(preset.outputFormat == .exr)
    #expect(preset.toneMapping == .architectural)
    #expect(preset.causticsEnabled == false)
    #expect(preset.transparentBackground == false)
}
