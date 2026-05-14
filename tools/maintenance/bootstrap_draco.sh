#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

source_dir="ThirdParty/draco-src"
build_dir="${DRACO_BUILD_DIR:-ThirdParty/draco-build}"
install_dir="${DRACO_INSTALL_DIR:-ThirdParty/draco-install}"
build_type="${DRACO_BUILD_TYPE:-Release}"
jobs="${DRACO_BUILD_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"

if [[ ! -f "$source_dir/CMakeLists.txt" ]]; then
  printf 'Draco source tree is missing at %s.\n' "$source_dir" >&2
  exit 1
fi

if [[ "${1:-}" == "--clean" ]]; then
  rm -rf "$build_dir" "$install_dir"
elif [[ $# -gt 0 ]]; then
  printf 'Usage: %s [--clean]\n' "$0" >&2
  printf 'Environment overrides: DRACO_BUILD_DIR, DRACO_INSTALL_DIR, DRACO_BUILD_TYPE, DRACO_BUILD_JOBS.\n' >&2
  exit 2
fi

cmake -S "$source_dir" -B "$build_dir" \
  -DCMAKE_BUILD_TYPE="$build_type" \
  -DCMAKE_INSTALL_PREFIX="$repo_root/$install_dir" \
  -DDRACO_INSTALL=ON \
  -DDRACO_TESTS=OFF \
  -DDRACO_BUILD_EXECUTABLES=ON \
  -DDRACO_TRANSCODER_SUPPORTED=OFF \
  -DDRACO_WASM=OFF \
  -DDRACO_UNITY_PLUGIN=OFF \
  -DDRACO_MAYA_PLUGIN=OFF

cmake --build "$build_dir" --config "$build_type" --parallel "$jobs"
cmake --install "$build_dir" --config "$build_type"

tools/maintenance/check_draco_dependency.sh
