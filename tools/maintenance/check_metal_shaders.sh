#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

shader_dir="Sources/mac_pbrt/Shaders"
kernel_source="$shader_dir/Kernels.metal"
build_dir="${METAL_BUILD_DIR:-${TMPDIR:-/tmp}/rayloom-metal-shaders}"

if [[ ! -f "$kernel_source" ]]; then
  printf 'Missing Metal shader entry point: %s\n' "$kernel_source" >&2
  exit 1
fi

metal_bin="$(xcrun -sdk macosx -find metal)"
metallib_bin="$(xcrun -sdk macosx -find metallib)"

rm -rf "$build_dir"
mkdir -p "$build_dir"

"$metal_bin" \
  -c "$kernel_source" \
  -I "$shader_dir" \
  -o "$build_dir/Kernels.air"

"$metallib_bin" \
  "$build_dir/Kernels.air" \
  -o "$build_dir/default.metallib"

if [[ ! -s "$build_dir/default.metallib" ]]; then
  printf 'Metal shader compile produced an empty metallib: %s\n' "$build_dir/default.metallib" >&2
  exit 1
fi

printf 'Metal shader compile check passed: %s\n' "$build_dir/default.metallib"
