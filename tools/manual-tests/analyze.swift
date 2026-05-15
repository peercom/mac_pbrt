import AppKit

let path = ProcessInfo.processInfo.environment["RAYLOOM_MANUAL_IMAGE"]
    ?? FileManager.default.temporaryDirectory.appendingPathComponent("out_gpu.png").path
let url = URL(fileURLWithPath: path)
if let image = NSImage(contentsOf: url),
   let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
    let rep = NSBitmapImageRep(cgImage: cgImage)
    if let ptr = rep.bitmapData {
        let width = cgImage.width
        let height = cgImage.height
        let bpp = rep.bitsPerPixel / 8
        var colors = [String: Int]()
        
        for i in 0..<(width * height) {
            let r = ptr[i * bpp]
            let g = ptr[i * bpp + 1]
            let b = ptr[i * bpp + 2]
            colors["\(r),\(g),\(b)", default: 0] += 1
        }
        
        print("Total unique colors:", colors.count)
        for (color, count) in colors.sorted(by: { $0.value > $1.value }).prefix(15) {
            let pct = (Double(count) / Double(width * height)) * 100
            print("\(color): \(String(format: "%.2f", pct))%")
        }
    }
}
