import Foundation

let path = "/Users/holgervonameln/Downloads/pbrt-v4-scenes-master/bmw-m6/bmw-m6.pbrt"
if FileManager.default.fileExists(atPath: path) {
    print("BMW Scene found at \(path)")
} else {
    print("BMW scene not found")
}
