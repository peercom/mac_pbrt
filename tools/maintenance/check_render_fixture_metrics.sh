#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

fixture_dir="${RENDER_FIXTURE_DIR:-Tests/Fixtures/render}"
if [[ "$fixture_dir" = /* ]]; then
  fixture_search_dir="$fixture_dir"
else
  fixture_search_dir="$repo_root/$fixture_dir"
fi
warning_manifest="$fixture_search_dir/warning_fixtures.tsv"
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/rayloom-render-fixtures.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

validator_path="$tmp_dir/validate_render_fixture.swift"
cat > "$validator_path" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

func fail(_ message: String) -> Never {
    fputs(message + "\n", stderr)
    exit(1)
}

func parseMetrics(at url: URL) throws -> [String: Int] {
    let text = try String(contentsOf: url, encoding: .utf8)
    var result: [String: Int] = [:]
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { continue }
        let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, let value = Int(parts[1].trimmingCharacters(in: .whitespaces)) else {
            fail("Invalid fixture metric line: \(rawLine)")
        }
        result[parts[0].trimmingCharacters(in: .whitespaces)] = value
    }
    return result
}

func metric(_ name: String, in metrics: [String: Int]) -> Int {
    guard let value = metrics[name] else {
        fail("Missing fixture metric: \(name)")
    }
    return value
}

func optionalMetric(_ name: String, in metrics: [String: Int]) -> Int? {
    metrics[name]
}

let args = CommandLine.arguments
guard args.count == 3 else {
    fail("Usage: validate_render_fixture.swift <image.png> <fixture.metrics>")
}

let imageURL = URL(fileURLWithPath: args[1])
let metricsURL = URL(fileURLWithPath: args[2])
let metrics: [String: Int]
do {
    metrics = try parseMetrics(at: metricsURL)
} catch {
    fail("Failed to read fixture metrics: \(error)")
}

guard let image = NSImage(contentsOf: imageURL),
      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fail("Failed to decode render fixture PNG: \(imageURL.path)")
}

let width = cgImage.width
let height = cgImage.height
let expectedWidth = metric("width", in: metrics)
let expectedHeight = metric("height", in: metrics)
guard width == expectedWidth, height == expectedHeight else {
    fail("Fixture dimensions changed: \(width)x\(height), expected \(expectedWidth)x\(expectedHeight)")
}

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
    fail("Failed to allocate render fixture validation context")
}

context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

var nonBlackPixels = 0
var luminanceSum = 0
var redSum = 0
var greenSum = 0
var blueSum = 0
var maxRed = 0
var maxGreen = 0
var maxBlue = 0

for index in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
    let red = Int(pixels[index])
    let green = Int(pixels[index + 1])
    let blue = Int(pixels[index + 2])
    redSum += red
    greenSum += green
    blueSum += blue
    luminanceSum += red + green + blue
    maxRed = max(maxRed, red)
    maxGreen = max(maxGreen, green)
    maxBlue = max(maxBlue, blue)
    if red > 2 || green > 2 || blue > 2 {
        nonBlackPixels += 1
    }
}

let nonBlackMin = metric("nonBlackMin", in: metrics)
let nonBlackMax = metric("nonBlackMax", in: metrics)
guard (nonBlackMin...nonBlackMax).contains(nonBlackPixels) else {
    fail("Fixture non-black pixel count changed: \(nonBlackPixels), expected \(nonBlackMin)...\(nonBlackMax)")
}

let luminanceMin = metric("luminanceMin", in: metrics)
let luminanceMax = metric("luminanceMax", in: metrics)
guard (luminanceMin...luminanceMax).contains(luminanceSum) else {
    fail("Fixture luminance changed: \(luminanceSum), expected \(luminanceMin)...\(luminanceMax)")
}

if let redSumMin = optionalMetric("redSumMin", in: metrics),
   let redSumMax = optionalMetric("redSumMax", in: metrics),
   !(redSumMin...redSumMax).contains(redSum) {
    fail("Fixture red channel sum changed: \(redSum), expected \(redSumMin)...\(redSumMax)")
}

if let greenSumMin = optionalMetric("greenSumMin", in: metrics),
   let greenSumMax = optionalMetric("greenSumMax", in: metrics),
   !(greenSumMin...greenSumMax).contains(greenSum) {
    fail("Fixture green channel sum changed: \(greenSum), expected \(greenSumMin)...\(greenSumMax)")
}

if let blueSumMin = optionalMetric("blueSumMin", in: metrics),
   let blueSumMax = optionalMetric("blueSumMax", in: metrics),
   !(blueSumMin...blueSumMax).contains(blueSum) {
    fail("Fixture blue channel sum changed: \(blueSum), expected \(blueSumMin)...\(blueSumMax)")
}

guard maxRed >= metric("maxRedMin", in: metrics),
      maxGreen >= metric("maxGreenMin", in: metrics),
      maxBlue >= metric("maxBlueMin", in: metrics) else {
    fail("Fixture highlight changed: max=(\(maxRed),\(maxGreen),\(maxBlue))")
}

print("Fixture metrics matched: \(imageURL.lastPathComponent), nonBlack=\(nonBlackPixels), luminance=\(luminanceSum), sums=(\(redSum),\(greenSum),\(blueSum)), max=(\(maxRed),\(maxGreen),\(maxBlue))")
SWIFT

shopt -s nullglob
metric_files=("$fixture_search_dir"/*.metrics)
if [[ ${#metric_files[@]} -eq 0 ]]; then
  printf 'No render fixture metrics found in %s\n' "$fixture_dir" >&2
  exit 1
fi

required_metric_keys=(
  samples
  width
  height
  nonBlackMin
  nonBlackMax
  luminanceMin
  luminanceMax
  maxRedMin
  maxGreenMin
  maxBlueMin
)

is_warning_fixture() {
  local scene_name="$1"
  local warning_scene warning_name
  [[ -f "$warning_manifest" ]] || return 1
  while IFS=$'\t' read -r warning_scene _; do
    [[ -z "$warning_scene" || "$warning_scene" == \#* ]] && continue
    warning_name="${warning_scene%.pbrt}"
    [[ "$scene_name" == "$warning_name" ]] && return 0
  done < "$warning_manifest"
  return 1
}

metric_value() {
  local key="$1"
  local metrics_path="$2"
  awk -F= -v key="$key" '
    $0 !~ /^[[:space:]]*#/ {
      metric_key = $1
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", metric_key)
      if (metric_key != key) {
        next
      }
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
      print $2
      exit
    }
  ' "$metrics_path"
}

validate_metric_file() {
  local metrics_path="$1"
  local scene_path="$2"
  local fixture_name
  fixture_name="$(basename "$metrics_path" .metrics)"

  if [[ ! -f "$scene_path" ]]; then
    printf 'Missing render fixture scene for metrics %s: %s\n' "$metrics_path" "$scene_path" >&2
    exit 1
  fi

  for key in "${required_metric_keys[@]}"; do
    local value
    value="$(metric_value "$key" "$metrics_path")"
    if [[ -z "$value" ]]; then
      printf 'Missing required render fixture metric %s in %s\n' "$key" "$metrics_path" >&2
      exit 1
    fi
    if [[ ! "$value" =~ ^[0-9]+$ ]]; then
      printf 'Render fixture metric %s in %s must be a non-negative integer, got %s\n' "$key" "$metrics_path" "$value" >&2
      exit 1
    fi
  done

  local samples width height non_black_min non_black_max luminance_min luminance_max
  samples="$(metric_value samples "$metrics_path")"
  width="$(metric_value width "$metrics_path")"
  height="$(metric_value height "$metrics_path")"
  non_black_min="$(metric_value nonBlackMin "$metrics_path")"
  non_black_max="$(metric_value nonBlackMax "$metrics_path")"
  luminance_min="$(metric_value luminanceMin "$metrics_path")"
  luminance_max="$(metric_value luminanceMax "$metrics_path")"

  if (( samples < 1 || width < 1 || height < 1 )); then
    printf 'Render fixture %s must use positive samples and dimensions.\n' "$fixture_name" >&2
    exit 1
  fi
  if (( non_black_min > non_black_max || luminance_min > luminance_max )); then
    printf 'Render fixture %s has inverted metric bounds.\n' "$fixture_name" >&2
    exit 1
  fi
}

for scene_path in "$fixture_search_dir"/*.pbrt; do
  scene_name="$(basename "$scene_path" .pbrt)"
  if is_warning_fixture "$scene_name"; then
    continue
  fi
  if [[ ! -f "$fixture_search_dir/$scene_name.metrics" ]]; then
    printf 'Render fixture scene has no matching metrics file: %s\n' "$scene_path" >&2
    exit 1
  fi
done

for metrics_path in "${metric_files[@]}"; do
  fixture_name="$(basename "$metrics_path" .metrics)"
  validate_metric_file "$metrics_path" "$fixture_search_dir/$fixture_name.pbrt"
done

swift build --product mac_pbrt
binary_path="$(swift build --show-bin-path)/mac_pbrt"
if [[ ! -x "$binary_path" ]]; then
  printf 'Missing built mac_pbrt executable: %s\n' "$binary_path" >&2
  exit 1
fi

shader_dir="$repo_root/Sources/mac_pbrt/Shaders"
kernel_source="$shader_dir/Kernels.metal"
if [[ ! -f "$kernel_source" ]]; then
  printf 'Missing Metal shader entry point: %s\n' "$kernel_source" >&2
  exit 1
fi

metal_bin="$(xcrun -sdk macosx -find metal)"
metallib_bin="$(xcrun -sdk macosx -find metallib)"
"$metal_bin" \
  -c "$kernel_source" \
  -I "$shader_dir" \
  -o "$tmp_dir/Kernels.air"
"$metallib_bin" \
  "$tmp_dir/Kernels.air" \
  -o "$tmp_dir/default.metallib"

if [[ ! -s "$tmp_dir/default.metallib" ]]; then
  printf 'Metal shader compile produced an empty metallib: %s\n' "$tmp_dir/default.metallib" >&2
  exit 1
fi

for metrics_path in "${metric_files[@]}"; do
  fixture_name="$(basename "$metrics_path" .metrics)"
  scene_path="$fixture_search_dir/$fixture_name.pbrt"
  absolute_scene_path="$scene_path"
  output_path="$tmp_dir/$fixture_name.png"

  if [[ ! -f "$scene_path" ]]; then
    printf 'Missing render fixture scene: %s\n' "$scene_path" >&2
    exit 1
  fi

  samples="$(metric_value samples "$metrics_path")"

  printf 'Rendering fixture: %s\n' "$scene_path"
  (
    cd "$tmp_dir"
    "$binary_path" --file "$absolute_scene_path" --out "$output_path" --samples "$samples"
  )

  if [[ ! -s "$output_path" ]]; then
    printf 'Render fixture did not produce an output image: %s\n' "$output_path" >&2
    exit 1
  fi

  png_signature="$(xxd -p -l 8 "$output_path")"
  if [[ "$png_signature" != "89504e470d0a1a0a" ]]; then
    printf 'Render fixture output is not a PNG: %s\n' "$output_path" >&2
    exit 1
  fi

  swift "$validator_path" "$output_path" "$metrics_path"
done

printf 'Render fixture metric checks passed.\n'
