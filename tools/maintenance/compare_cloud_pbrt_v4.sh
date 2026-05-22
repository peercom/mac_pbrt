#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
rayloom_bin="${RAYLOOM_BIN:-$repo_root/.build/arm64-apple-macosx/release/mac_pbrt}"
pbrt_bin="${PBRT_V4_BIN:-$repo_root/pbrt-v4/build/pbrt}"
imgtool_bin="${PBRT_IMGTOOL_BIN:-$repo_root/pbrt-v4/build/imgtool}"
magick_bin="${MAGICK_BIN:-magick}"
scene_src="${CLOUD_SCENE:-$repo_root/test_scenes/full scenes/clouds/clouds.pbrt}"
spp="${SPP:-32}"
width="${WIDTH:-32}"
height="${HEIGHT:-18}"
output_ext="${PARITY_OUTPUT_EXT:-png}"
metallib_override="${RAYLOOM_METALLIB_PATH:-}"
parity_sampler="${PARITY_SAMPLER:-}"
parity_filter="${PARITY_FILTER:-}"
disable_pixel_jitter="${PARITY_DISABLE_PIXEL_JITTER:-}"
disable_wavelength_jitter="${PARITY_DISABLE_WAVELENGTH_JITTER:-}"

if [[ ! -x "$rayloom_bin" ]]; then
  printf 'RayLoom CLI is missing or not executable: %s\nRun: swift build -c release --product mac_pbrt\n' "$rayloom_bin" >&2
  exit 1
fi

if [[ ! -x "$pbrt_bin" ]]; then
  printf 'PBRT v4 binary is missing or not executable: %s\nBuild PBRT v4 before running this parity check.\n' "$pbrt_bin" >&2
  exit 1
fi

if [[ "$output_ext" == "exr" && ! -x "$imgtool_bin" ]]; then
  printf 'PBRT imgtool is required for EXR parity stats: %s\nBuild PBRT v4 before running this parity check.\n' "$imgtool_bin" >&2
  exit 1
fi

if ! command -v "$magick_bin" >/dev/null 2>&1; then
  printf 'ImageMagick is required for image statistics/comparison: %s\n' "$magick_bin" >&2
  exit 1
fi

if [[ -z "$metallib_override" ]]; then
  metal_bin="$(xcrun -sdk macosx -find metal)"
  metallib_bin="$(xcrun -sdk macosx -find metallib)"
fi

if [[ ! -f "$scene_src" ]]; then
  printf 'Cloud scene is missing: %s\n' "$scene_src" >&2
  exit 1
fi

tmp_dir="${TMPDIR:-/tmp}/rayloom-cloud-pbrt-v4.$$"
mkdir -p "$tmp_dir"
trap 'printf "Cloud parity artifacts: %s\n" "$tmp_dir"' EXIT

if [[ -z "$metallib_override" ]]; then
  shader_dir="$repo_root/Sources/mac_pbrt/Shaders"
  "$metal_bin" -c "$shader_dir/Kernels.metal" -I "$shader_dir" -o "$tmp_dir/Kernels.air"
  "$metallib_bin" "$tmp_dir/Kernels.air" -o "$tmp_dir/default.metallib"
  metallib_override="$tmp_dir/default.metallib"
fi

scene_dir="$(cd "$(dirname "$scene_src")" && pwd)"
scene_path="$tmp_dir/cloud-parity-small.pbrt"

python3 - "$scene_src" "$scene_path" "$scene_dir" "$width" "$height" "$spp" "$output_ext" \
  "$parity_sampler" "$parity_filter" "$disable_pixel_jitter" "$disable_wavelength_jitter" <<'PY'
import os
import re
import sys

src, dst, scene_dir, width, height, spp, output_ext = sys.argv[1:8]
parity_sampler, parity_filter, disable_pixel_jitter, disable_wavelength_jitter = sys.argv[8:12]
text = open(src, encoding="utf-8").read()
text = re.sub(r'"integer xresolution"\s*\[?\s*\d+\s*\]?',
              f'"integer xresolution" [{width}]', text, count=1)
text = re.sub(r'"integer yresolution"\s*\[?\s*\d+\s*\]?',
              f'"integer yresolution" [{height}]', text, count=1)

option_lines = []
if disable_pixel_jitter:
    option_lines.append(f'Option "disablepixeljitter" {disable_pixel_jitter.lower()}')
if disable_wavelength_jitter:
    option_lines.append(f'Option "disablewavelengthjitter" {disable_wavelength_jitter.lower()}')
if option_lines:
    text = "\n".join(option_lines) + "\n\n" + text

if parity_sampler:
    sampler_line = f'Sampler "{parity_sampler}" "integer pixelsamples" [{spp}]'
    sampler_re = re.compile(r'^Sampler\s+"[^"]+"[^\n]*(?:\n\s+"[^"]+"[^\n]*)*', re.MULTILINE)
    text, replaced = sampler_re.subn(sampler_line, text, count=1)
    if not replaced:
        text = sampler_line + "\n" + text

if parity_filter:
    filter_params = {
        "box": '"float xradius" [0.5] "float yradius" [0.5]',
        "gaussian": '"float xradius" [1.5] "float yradius" [1.5] "float sigma" [0.5]',
        "triangle": '"float xradius" [2] "float yradius" [2]',
        "mitchell": '"float xradius" [2] "float yradius" [2] "float B" [0.3333333333] "float C" [0.3333333333]',
        "sinc": '"float xradius" [4] "float yradius" [4] "float tau" [3]',
    }.get(parity_filter, "")
    filter_line = f'PixelFilter "{parity_filter}"'
    if filter_params:
        filter_line += f" {filter_params}"
    filter_re = re.compile(r'^PixelFilter\s+"[^"]+"[^\n]*(?:\n\s+"[^"]+"[^\n]*)*', re.MULTILINE)
    text, replaced = filter_re.subn(filter_line, text, count=1)
    if not replaced:
        film_match = re.search(r'^Film\s+', text, re.MULTILINE)
        insert_at = film_match.start() if film_match else 0
        text = text[:insert_at] + filter_line + "\n\n" + text[insert_at:]

film_filename_replaced = False

def rewrite_filename(match: re.Match[str]) -> str:
    global film_filename_replaced
    value = match.group(1)
    if not film_filename_replaced:
        film_filename_replaced = True
        return f'"string filename" "pbrt-clouds.{output_ext}"'
    if value.startswith("/") or "://" in value:
        return match.group(0)
    return f'"string filename" "{os.path.join(scene_dir, value)}"'

text = re.sub(r'"string filename"\s+"([^"]+)"', rewrite_filename, text)
open(dst, "w", encoding="utf-8").write(text)
PY

(
  cd "$tmp_dir"
  "$pbrt_bin" --spp "$spp" "$(basename "$scene_path")" --quiet
)

RAYLOOM_METALLIB_PATH="$metallib_override" "$rayloom_bin" --file "$scene_path" --out "$tmp_dir/rayloom-clouds.$output_ext" --samples "$spp" >/tmp/rayloom-cloud-pbrt-v4.log

if [[ "$output_ext" == "exr" ]]; then
  "$imgtool_bin" convert --outfile "$tmp_dir/pbrt-clouds-rgb.png" "$tmp_dir/pbrt-clouds.exr"
  "$imgtool_bin" convert --outfile "$tmp_dir/rayloom-clouds-rgb.png" "$tmp_dir/rayloom-clouds.exr"
else
  "$magick_bin" "$tmp_dir/pbrt-clouds.$output_ext" -alpha off "$tmp_dir/pbrt-clouds-rgb.png"
  "$magick_bin" "$tmp_dir/rayloom-clouds.$output_ext" -alpha off "$tmp_dir/rayloom-clouds-rgb.png"
fi
"$magick_bin" "$tmp_dir/pbrt-clouds-rgb.png" "$tmp_dir/rayloom-clouds-rgb.png" +append "$tmp_dir/side-by-side.png"

printf 'PBRT v4 (%sx%s, %s spp):\n' "$width" "$height" "$spp"
if [[ "$output_ext" == "exr" ]]; then
  "$imgtool_bin" info "$tmp_dir/pbrt-clouds.exr" | rg 'resolution|avg|min|max|Channels' | head -30
else
  "$magick_bin" identify -verbose "$tmp_dir/pbrt-clouds-rgb.png" | rg 'Geometry|mean:|min:|max:' | head -30
fi
printf '\nRayLoom (%sx%s, %s spp):\n' "$width" "$height" "$spp"
if [[ "$output_ext" == "exr" ]]; then
  "$imgtool_bin" info "$tmp_dir/rayloom-clouds.exr" | rg 'resolution|avg|min|max|Channels' | head -30
  printf '\nRGB MSE: '
  "$imgtool_bin" diff --reference "$tmp_dir/pbrt-clouds.exr" --metric MSE "$tmp_dir/rayloom-clouds.exr" 2>&1 | rg 'MSE|avg =' || true
else
  "$magick_bin" identify -verbose "$tmp_dir/rayloom-clouds-rgb.png" | rg 'Geometry|mean:|min:|max:' | head -30
  printf '\nRGB RMSE: '
  "$magick_bin" compare -metric RMSE "$tmp_dir/pbrt-clouds-rgb.png" "$tmp_dir/rayloom-clouds-rgb.png" null: 2>&1 || true
fi
printf '\nSide-by-side: %s\n' "$tmp_dir/side-by-side.png"
