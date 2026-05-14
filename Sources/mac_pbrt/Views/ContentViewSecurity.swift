import SwiftUI
import UniformTypeIdentifiers
import AppKit
import ImageIO
import simd

extension ContentView {
    // MARK: - Security Scoped Access

    func ensureSceneAssetAccess(for sceneURL: URL) -> Bool {
        let sceneGranted = securityAccess.grantAccess(to: sceneURL) || securityAccess.hasAccess(to: sceneURL)
        if !sceneGranted { return false }
        let sceneFolder = sceneURL.deletingLastPathComponent()
        if securityAccess.grantAccess(to: sceneFolder) || securityAccess.hasAccess(to: sceneFolder) {
            return true
        }
        let folderPanel = NSOpenPanel()
        folderPanel.allowsMultipleSelection = false
        folderPanel.canChooseDirectories = true
        folderPanel.canChooseFiles = false
        folderPanel.directoryURL = sceneFolder
        folderPanel.prompt = "Grant Access"
        folderPanel.message = "Select the folder containing this scene's referenced assets."
        guard folderPanel.runModal() == .OK, let folderURL = folderPanel.url else { return false }
        return securityAccess.grantAccess(to: folderURL)
    }

}
