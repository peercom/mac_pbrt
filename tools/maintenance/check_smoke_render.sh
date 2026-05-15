#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/rayloom-smoke-render.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

scene_path="$tmp_dir/smoke.pbrt"
output_path="$tmp_dir/smoke.png"

cat > "$scene_path" <<'PBRT'
Integrator "ambientocclusion" "integer maxdepth" [1]
Sampler "independent" "integer pixelsamples" [1]
Film "rgb" "integer xresolution" [16] "integer yresolution" [16] "string filename" ["smoke.png"]
LookAt 0 0 4  0 0 0  0 1 0
Camera "perspective" "float fov" [35]

WorldBegin
  Material "diffuse" "rgb reflectance" [0.8 0.2 0.2]
  Shape "sphere" "float radius" [1]
WorldEnd
PBRT

swift run mac_pbrt --file "$scene_path" --out "$output_path" --samples 1

if [[ ! -s "$output_path" ]]; then
  printf 'Smoke render did not produce an output image: %s\n' "$output_path" >&2
  exit 1
fi

png_signature="$(xxd -p -l 8 "$output_path")"
if [[ "$png_signature" != "89504e470d0a1a0a" ]]; then
  printf 'Smoke render output is not a PNG: %s\n' "$output_path" >&2
  exit 1
fi

width="$(sips -g pixelWidth "$output_path" 2>/dev/null | awk '/pixelWidth:/ { print $2 }')"
height="$(sips -g pixelHeight "$output_path" 2>/dev/null | awk '/pixelHeight:/ { print $2 }')"

if [[ "$width" != "16" || "$height" != "16" ]]; then
  printf 'Smoke render output has unexpected dimensions: %sx%s\n' "${width:-?}" "${height:-?}" >&2
  exit 1
fi

validator_path="$tmp_dir/validate_png.swift"
cat > "$validator_path" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count == 2 else {
    fputs("Usage: validate_png.swift <image.png>\n", stderr)
    exit(2)
}

let imageURL = URL(fileURLWithPath: args[1])
guard let image = NSImage(contentsOf: imageURL),
      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to decode smoke render PNG: \(imageURL.path)\n", stderr)
    exit(1)
}

let width = cgImage.width
let height = cgImage.height
let bytesPerPixel = 4
let bytesPerRow = width * bytesPerPixel
var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)

let colorSpace = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
guard let context = CGContext(data: &pixels,
                              width: width,
                              height: height,
                              bitsPerComponent: 8,
                              bytesPerRow: bytesPerRow,
                              space: colorSpace,
                              bitmapInfo: bitmapInfo) else {
    fputs("Failed to allocate PNG validation context\n", stderr)
    exit(1)
}

context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

var nonBlackPixels = 0
var luminanceSum = 0
var maxRed = 0
var maxGreen = 0
var maxBlue = 0
for index in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
    let red = Int(pixels[index])
    let green = Int(pixels[index + 1])
    let blue = Int(pixels[index + 2])
    luminanceSum += red + green + blue
    maxRed = max(maxRed, red)
    maxGreen = max(maxGreen, green)
    maxBlue = max(maxBlue, blue)
    if red > 2 || green > 2 || blue > 2 {
        nonBlackPixels += 1
    }
}

guard nonBlackPixels >= 8 else {
    fputs("Smoke render PNG is effectively blank: \(nonBlackPixels) non-black pixels\n", stderr)
    exit(1)
}

guard (160...220).contains(nonBlackPixels) else {
    fputs("Smoke render content changed unexpectedly: \(nonBlackPixels) non-black pixels\n", stderr)
    exit(1)
}

guard maxRed >= 32 || maxGreen >= 32 || maxBlue >= 32 else {
    fputs("Smoke render PNG has no meaningful bright content: max=(\(maxRed),\(maxGreen),\(maxBlue))\n", stderr)
    exit(1)
}

guard maxRed >= 200, maxGreen >= 200, maxBlue >= 200 else {
    fputs("Smoke render highlight changed unexpectedly: max=(\(maxRed),\(maxGreen),\(maxBlue))\n", stderr)
    exit(1)
}

guard (90_000...120_000).contains(luminanceSum) else {
    fputs("Smoke render luminance changed unexpectedly: \(luminanceSum)\n", stderr)
    exit(1)
}

print("Smoke render content: \(nonBlackPixels) non-black pixels, luminance=\(luminanceSum), max=(\(maxRed),\(maxGreen),\(maxBlue))")
SWIFT

swift "$validator_path" "$output_path"

printf 'Smoke render check passed: %s (%sx%s)\n' "$output_path" "$width" "$height"
