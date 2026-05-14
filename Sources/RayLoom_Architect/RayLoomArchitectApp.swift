import RayLoom_ArchitectKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct RayLoomArchitectApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: ArchitecturalProjectDocument()) { file in
            ArchitectWorkspaceView(document: file.$document)
        }
        .windowToolbarStyle(.unified)
        .commands {
            ArchitectCommands()
        }
    }
}

