import AppKit
import UniformTypeIdentifiers

class SavePanelDelegateWrapper: NSObject {
    weak var panel: NSSavePanel?
    init(panel: NSSavePanel) { self.panel = panel }
    
    @objc func formatChanged(_ sender: NSPopUpButton) {
        guard let panel = panel else { return }
        let isEXR = sender.indexOfSelectedItem == 1
        panel.allowedContentTypes = isEXR ? [UTType("com.ilm.openexr-image")!] : [.png]
        let currentName = panel.nameFieldStringValue
        let base = (currentName as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + (isEXR ? ".exr" : ".png")
    }
}

let app = NSApplication.shared
let panel = NSSavePanel()
panel.nameFieldStringValue = "Render.png"
panel.allowedContentTypes = [.png]
panel.canCreateDirectories = true

let formatView = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 30))
let formatLabel = NSTextField(labelWithString: "Format:")
formatLabel.frame = NSRect(x: 0, y: 5, width: 60, height: 20)
let formatPopup = NSPopUpButton(frame: NSRect(x: 65, y: 4, width: 140, height: 24))
formatPopup.addItems(withTitles: ["PNG Image", "OpenEXR Image"])
formatView.addSubview(formatLabel)
formatView.addSubview(formatPopup)

let wrapper = SavePanelDelegateWrapper(panel: panel)
formatPopup.target = wrapper
formatPopup.action = #selector(SavePanelDelegateWrapper.formatChanged(_:))

panel.accessoryView = formatView

var retainedWrapper: SavePanelDelegateWrapper? = wrapper

// Simulate a run without UI blocking
print("Script parsed successfully")
