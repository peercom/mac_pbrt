#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

install_dir="${DRACO_INSTALL_DIR:-ThirdParty/draco-install}"
missing=()

required_paths=(
  "$install_dir/include/draco/compression/decode.h"
  "$install_dir/include/draco/core/decoder_buffer.h"
  "$install_dir/include/draco/mesh/mesh.h"
  "$install_dir/lib/libdraco.a"
)

for path in "${required_paths[@]}"; do
  if [[ ! -e "$path" ]]; then
    missing+=("$path")
  fi
done

if (( ${#missing[@]} > 0 )); then
  printf 'Draco dependency check failed. Missing required files:\n' >&2
  printf '  %s\n' "${missing[@]}" >&2
  printf '\nExpected a local Draco install under %s.\n' "$install_dir" >&2
  printf 'Run tools/maintenance/bootstrap_draco.sh --clean to rebuild it from ThirdParty/draco-src.\n' >&2
  exit 1
fi

if [[ -e "ThirdParty/draco-build" ]]; then
  printf 'Draco dependency check warning: ThirdParty/draco-build exists and should not be committed or required for normal builds.\n' >&2
fi

printf 'Draco dependency check passed.\n'
