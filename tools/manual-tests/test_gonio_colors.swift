import Foundation

guard let path = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_EXR"] else {
    print("Set RAYLOOM_MANUAL_EXR to the EXR file to inspect.")
    exit(2)
}

// Just making sure EXR reads perfectly and color values aren't mangled by ImageIO
