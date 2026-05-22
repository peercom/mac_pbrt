#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/rayloom-measured-bsdf.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

bsdf_writer="$tmp_dir/write_measured_bsdf.swift"
cat > "$bsdf_writer" <<'SWIFT'
import Foundation

struct Field {
    let name: String
    let shape: [UInt64]
    let values: [Float]
    let dtype: UInt8 = 9
}

func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var little = value.littleEndian
    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
}

func appendFloat(_ value: Float, to data: inout Data) {
    appendLE(value.bitPattern, to: &data)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "minimal"

func makeMinimalFields() -> [Field] {
    [
        Field(name: "phi_i", shape: [1], values: [0]),
        Field(name: "theta_i", shape: [1], values: [0]),
        Field(name: "ndf", shape: [2, 2], values: [1, 1, 1, 1]),
        Field(name: "sigma", shape: [2, 2], values: [1, 1, 1, 1]),
        Field(name: "vndf", shape: [1, 1, 2, 2], values: [1, 1, 1, 1]),
        Field(name: "luminance", shape: [1, 1, 2, 2], values: [1, 1, 1, 1]),
        Field(name: "rgb", shape: [1, 1, 3, 2, 2],
              values: [0.8, 0.8, 0.8, 0.8,
                       0.55, 0.55, 0.55, 0.55,
                       0.25, 0.25, 0.25, 0.25])
    ]
}

func makeAngularFields() -> [Field] {
    let nPhi = 2
    let nTheta = 3
    let xSize = 4
    let ySize = 4
    let cellCount = xSize * ySize
    let sliceCount = nPhi * nTheta

    var ndf: [Float] = []
    var sigma: [Float] = []
    for y in 0..<ySize {
        for x in 0..<xSize {
            ndf.append(0.75 + Float(x + y) * 0.04)
            sigma.append(0.55 + Float(x) * 0.03 + Float(y) * 0.02)
        }
    }

    var vndf: [Float] = []
    var luminance: [Float] = []
    for slice in 0..<sliceCount {
        for cell in 0..<cellCount {
            let gradient = Float(cell % xSize) * 0.025 + Float(cell / xSize) * 0.015
            vndf.append(0.35 + Float(slice) * 0.04 + gradient)
            luminance.append(0.45 + Float(slice) * 0.05 + gradient)
        }
    }

    var rgb: [Float] = []
    for slice in 0..<sliceCount {
        for channel in 0..<3 {
            for cell in 0..<cellCount {
                let gradient = Float(cell % xSize) * 0.015 + Float(cell / xSize) * 0.01
                let channelBase: Float = channel == 0 ? 0.80 : (channel == 1 ? 0.55 : 0.32)
                rgb.append(channelBase + Float(slice) * 0.02 + gradient)
            }
        }
    }

    return [
        Field(name: "phi_i", shape: [UInt64(nPhi)], values: [0, Float.pi]),
        Field(name: "theta_i", shape: [UInt64(nTheta)], values: [0, 0.45, 0.9]),
        Field(name: "ndf", shape: [UInt64(ySize), UInt64(xSize)], values: ndf),
        Field(name: "sigma", shape: [UInt64(ySize), UInt64(xSize)], values: sigma),
        Field(name: "vndf", shape: [UInt64(nPhi), UInt64(nTheta), UInt64(ySize), UInt64(xSize)], values: vndf),
        Field(name: "luminance", shape: [UInt64(nPhi), UInt64(nTheta), UInt64(ySize), UInt64(xSize)], values: luminance),
        Field(name: "rgb", shape: [UInt64(nPhi), UInt64(nTheta), 3, UInt64(ySize), UInt64(xSize)], values: rgb)
    ]
}

func makeLargerAngularFields() -> [Field] {
    let nPhi = 4
    let nTheta = 4
    let xSize = 8
    let ySize = 8
    let cellCount = xSize * ySize
    let sliceCount = nPhi * nTheta

    var ndf: [Float] = []
    var sigma: [Float] = []
    for y in 0..<ySize {
        for x in 0..<xSize {
            let ripple = Float((x * 3 + y * 5) % 7) * 0.006
            ndf.append(0.55 + Float(x) * 0.018 + Float(y) * 0.012 + ripple)
            sigma.append(0.40 + Float(x) * 0.011 + Float(y) * 0.014 + ripple)
        }
    }

    var vndf: [Float] = []
    var luminance: [Float] = []
    for slice in 0..<sliceCount {
        let phi = slice / nTheta
        let theta = slice % nTheta
        for cell in 0..<cellCount {
            let x = cell % xSize
            let y = cell / xSize
            let gradient = Float(x) * 0.009 + Float(y) * 0.007
            let angular = Float(phi) * 0.025 + Float(theta) * 0.035
            vndf.append(0.28 + angular + gradient)
            luminance.append(0.36 + angular + gradient * 1.15)
        }
    }

    var rgb: [Float] = []
    for slice in 0..<sliceCount {
        let phi = slice / nTheta
        let theta = slice % nTheta
        for channel in 0..<3 {
            for cell in 0..<cellCount {
                let x = cell % xSize
                let y = cell / xSize
                let channelBase: Float = channel == 0 ? 0.72 : (channel == 1 ? 0.52 : 0.34)
                let angular = Float(phi) * 0.018 + Float(theta) * 0.014
                let gradient = Float(x) * 0.006 + Float(y) * 0.004
                rgb.append(channelBase + angular + gradient)
            }
        }
    }

    return [
        Field(name: "phi_i", shape: [UInt64(nPhi)], values: [0, 1.1, 2.4, Float.pi]),
        Field(name: "theta_i", shape: [UInt64(nTheta)], values: [0, 0.28, 0.62, 1.05]),
        Field(name: "ndf", shape: [UInt64(ySize), UInt64(xSize)], values: ndf),
        Field(name: "sigma", shape: [UInt64(ySize), UInt64(xSize)], values: sigma),
        Field(name: "vndf", shape: [UInt64(nPhi), UInt64(nTheta), UInt64(ySize), UInt64(xSize)], values: vndf),
        Field(name: "luminance", shape: [UInt64(nPhi), UInt64(nTheta), UInt64(ySize), UInt64(xSize)], values: luminance),
        Field(name: "rgb", shape: [UInt64(nPhi), UInt64(nTheta), 3, UInt64(ySize), UInt64(xSize)], values: rgb)
    ]
}

let fields: [Field]
switch variant {
case "minimal":
    fields = makeMinimalFields()
case "angular":
    fields = makeAngularFields()
case "larger-angular":
    fields = makeLargerAngularFields()
default:
    fputs("Unknown measured BSDF variant: \(variant)\n", stderr)
    exit(1)
}

var directorySize = 12 + 2 + 4
for field in fields {
    directorySize += 2 + field.name.utf8.count + 2 + 1 + 8 + field.shape.count * 8
}

var payloadOffset = UInt64(directorySize)
let offsets = fields.map { field -> UInt64 in
    defer { payloadOffset += UInt64(field.values.count * MemoryLayout<Float>.size) }
    return payloadOffset
}

var data = Data()
data.append("tensor_file".data(using: .ascii)!)
data.append(0)
data.append(contentsOf: [1, 0])
appendLE(UInt32(fields.count), to: &data)

for (index, field) in fields.enumerated() {
    appendLE(UInt16(field.name.utf8.count), to: &data)
    data.append(field.name.data(using: .ascii)!)
    appendLE(UInt16(field.shape.count), to: &data)
    data.append(field.dtype)
    appendLE(offsets[index], to: &data)
    for dim in field.shape {
        appendLE(dim, to: &data)
    }
}

for field in fields {
    for value in field.values {
        appendFloat(value, to: &data)
    }
}

try data.write(to: output)
SWIFT

validator="$tmp_dir/validate_png_metrics.swift"
cat > "$validator" <<'SWIFT'
import AppKit
import Foundation

func fail(_ message: String) -> Never {
    fputs(message + "\n", stderr)
    exit(1)
}

let path = CommandLine.arguments[1]
let nonBlackMin = Int(CommandLine.arguments[2])!
let nonBlackMax = Int(CommandLine.arguments[3])!
let luminanceMin = Int(CommandLine.arguments[4])!
let luminanceMax = Int(CommandLine.arguments[5])!
guard let image = NSImage(contentsOfFile: path),
      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fail("Failed to decode measured BSDF render output: \(path)")
}

let width = cgImage.width
let height = cgImage.height
guard width == 16, height == 16 else {
    fail("Unexpected measured BSDF render dimensions: \(width)x\(height)")
}

var pixels = [UInt8](repeating: 0, count: width * height * 4)
let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
guard let context = CGContext(data: &pixels,
                              width: width,
                              height: height,
                              bitsPerComponent: 8,
                              bytesPerRow: width * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: bitmapInfo) else {
    fail("Failed to allocate validation context")
}
context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

var nonBlack = 0
var luminance = 0
var maxRed = 0
var maxGreen = 0
var maxBlue = 0

for index in stride(from: 0, to: pixels.count, by: 4) {
    let red = Int(pixels[index])
    let green = Int(pixels[index + 1])
    let blue = Int(pixels[index + 2])
    if red > 2 || green > 2 || blue > 2 {
        nonBlack += 1
    }
    luminance += red + green + blue
    maxRed = max(maxRed, red)
    maxGreen = max(maxGreen, green)
    maxBlue = max(maxBlue, blue)
}

guard (nonBlackMin...nonBlackMax).contains(nonBlack) else {
    fail("Measured BSDF non-black pixel count changed: \(nonBlack), expected \(nonBlackMin)...\(nonBlackMax)")
}
guard (luminanceMin...luminanceMax).contains(luminance) else {
    fail("Measured BSDF luminance changed: \(luminance), expected \(luminanceMin)...\(luminanceMax)")
}
guard maxRed >= 240, maxGreen >= 240, maxBlue >= 240 else {
    fail("Measured BSDF highlight changed: max=(\(maxRed),\(maxGreen),\(maxBlue))")
}

print("Measured BSDF render metrics matched: nonBlack=\(nonBlack), luminance=\(luminance), max=(\(maxRed),\(maxGreen),\(maxBlue))")
SWIFT

swift build --product mac_pbrt
binary_path="$(swift build --show-bin-path)/mac_pbrt"

shader_dir="$repo_root/Sources/mac_pbrt/Shaders"
metal_bin="$(xcrun -sdk macosx -find metal)"
metallib_bin="$(xcrun -sdk macosx -find metallib)"
"$metal_bin" -c "$shader_dir/Kernels.metal" -I "$shader_dir" -o "$tmp_dir/Kernels.air"
"$metallib_bin" "$tmp_dir/Kernels.air" -o "$tmp_dir/default.metallib"

render_measured_case() {
  local case_name="$1"
  local variant="$2"
  local non_black_min="$3"
  local non_black_max="$4"
  local luminance_min="$5"
  local luminance_max="$6"

  swift "$bsdf_writer" "$tmp_dir/$case_name.bsdf" "$variant"

  cat > "$tmp_dir/$case_name.pbrt" <<PBRT
Integrator "path" "integer maxdepth" [1]
Sampler "independent" "integer pixelsamples" [2]
Film "rgb" "integer xresolution" [16] "integer yresolution" [16] "string filename" ["$case_name.png"]

LookAt 0 0 4  0 0 0  0 1 0
Camera "perspective" "float fov" [35]

WorldBegin
  LightSource "point" "point3 from" [0 2 3] "rgb I" [2500000 2500000 2500000]
  Material "measured" "string filename" ["$case_name.bsdf"]
  Shape "sphere" "float radius" [1]
WorldEnd
PBRT

  (
    cd "$tmp_dir"
    "$binary_path" --file "$tmp_dir/$case_name.pbrt" --out "$tmp_dir/$case_name.png" --samples 2
  )

  swift "$validator" "$tmp_dir/$case_name.png" "$non_black_min" "$non_black_max" "$luminance_min" "$luminance_max"
}

render_measured_case "minimal_measured_sphere" "minimal" 110 150 85000 110000
render_measured_case "angular_measured_sphere" "angular" 110 160 85000 120000
render_measured_case "larger_angular_measured_sphere" "larger-angular" 110 160 85000 120000
