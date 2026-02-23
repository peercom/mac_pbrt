import SwiftUI
import Foundation

@main
struct mac_pbrtApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Load Scene...") {
                    NotificationCenter.default.post(name: .init("LoadSceneNotification"), object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                
                Button("Save Image...") {
                    NotificationCenter.default.post(name: .init("SaveImageNotification"), object: nil)
                }
                .keyboardShortcut("s", modifiers: .command)
            }
        }
        
        Settings {
            SettingsView()
        }
    }
}
