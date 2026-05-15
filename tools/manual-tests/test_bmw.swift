import Foundation

guard let path = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_BMW_SCENE"] else {
    print("Set RAYLOOM_MANUAL_BMW_SCENE to the BMW PBRT scene path.")
    exit(2)
}
if FileManager.default.fileExists(atPath: path) {
    print("BMW Scene found at \(path)")
} else {
    print("BMW scene not found")
}
