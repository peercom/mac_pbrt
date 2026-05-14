import SwiftUI

private struct ArchitectImportSceneActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ArchitectRenderFrameActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ArchitectImportWeatherActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ArchitectExportHBJSONActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var architectImportSceneAction: (() -> Void)? {
        get { self[ArchitectImportSceneActionKey.self] }
        set { self[ArchitectImportSceneActionKey.self] = newValue }
    }

    var architectRenderFrameAction: (() -> Void)? {
        get { self[ArchitectRenderFrameActionKey.self] }
        set { self[ArchitectRenderFrameActionKey.self] = newValue }
    }

    var architectImportWeatherAction: (() -> Void)? {
        get { self[ArchitectImportWeatherActionKey.self] }
        set { self[ArchitectImportWeatherActionKey.self] = newValue }
    }

    var architectExportHBJSONAction: (() -> Void)? {
        get { self[ArchitectExportHBJSONActionKey.self] }
        set { self[ArchitectExportHBJSONActionKey.self] = newValue }
    }
}

struct ArchitectCommands: Commands {
    @FocusedValue(\.architectImportSceneAction) private var importScene
    @FocusedValue(\.architectRenderFrameAction) private var renderFrame
    @FocusedValue(\.architectImportWeatherAction) private var importWeather
    @FocusedValue(\.architectExportHBJSONAction) private var exportHBJSON

    var body: some Commands {
        CommandMenu("Architect") {
            Button("New Sun Study") {}
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Import CAD/BIM Scene...") {
                importScene?()
            }
            .disabled(importScene == nil)
            .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Import EPW Weather...") {
                importWeather?()
            }
            .disabled(importWeather == nil)
            Button("Export HBJSON Interchange...") {
                exportHBJSON?()
            }
            .disabled(exportHBJSON == nil)
            Button("Render Presentation Image") {
                renderFrame?()
            }
            .disabled(renderFrame == nil)
            .keyboardShortcut("r", modifiers: [.command])
        }
    }
}
