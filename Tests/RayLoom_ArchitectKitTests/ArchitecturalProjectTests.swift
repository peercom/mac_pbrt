import Testing
import Foundation
@testable import RayLoom_ArchitectKit

@Test func unitConversionNormalizesArchitecturalUnitsToMeters() {
    #expect(ArchitecturalUnit.feet.toMeters(10) == 3.048)
    #expect(ArchitecturalUnit.millimeters.fromMeters(1) == 1000)
    #expect(ArchitecturalUnit.inches.toMeters(12) == 0.30479999999999996)
}

@Test func projectOrientationWrapsRendererNorth() {
    let orientation = ProjectOrientation(trueNorthDegrees: 350, projectNorthOffsetDegrees: 25)
    #expect(orientation.rendererNorthDegrees == 15)
}

@Test func defaultProjectCarriesArchitecturePresetsAndCameras() {
    let project = ArchitecturalProject(name: "Reference House")
    #expect(project.cameras.contains { $0.projection == .twoPointPerspective })
    #expect(project.renderPresets.contains { $0.analysisMode == .falseColorIlluminance })
    #expect(project.renderPresets.contains { $0.name == "Presentation Exterior" })
}

@Test func projectSummaryReportExportsMarkdownAndCSV() {
    let project = ArchitecturalProject(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000501")!,
        name: "Library",
        clientName: "North Studio",
        location: GeoLocation(latitude: 48.2,
                              longitude: 16.3,
                              elevationMeters: 180,
                              timeZoneIdentifier: "Europe/Vienna"),
        orientation: ProjectOrientation(trueNorthDegrees: 350, projectNorthOffsetDegrees: 25),
        units: .feet,
        cameras: [
            ArchitecturalCameraDescriptor(name: "Hero"),
            ArchitecturalCameraDescriptor(name: "Axon", projection: .axonometric)
        ],
        renderPresets: [
            ArchitecturalRenderPreset(name: "Draft", quality: .draft, samplesPerPixel: 32, maxDepth: 4, denoisingEnabled: true)
        ]
    )

    let report = ProjectSummaryReportGenerator().report(project: project)
    let markdown = report.markdown()
    let csv = report.csv()

    #expect(markdown.contains("# Library Project Summary"))
    #expect(markdown.contains("- Client: North Studio"))
    #expect(markdown.contains("- Renderer north: 15.0 deg"))
    #expect(csv.contains("project_id,project,client,units,latitude"))
    #expect(csv.contains("00000000-0000-0000-0000-000000000501,Library,North Studio,feet,48.200000,16.300000"))
}
