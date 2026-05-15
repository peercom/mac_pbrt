#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

fixtures=(
  "test_scenes/isolation tests/mat_diffuse.pbrt"
  "test_scenes/light_tests/point_light.pbrt"
  "test_scenes/isolation tests/reverse_test.pbrt"
)

swift build --product mac_pbrt
binary_path="$(swift build --show-bin-path)/mac_pbrt"
if [[ ! -x "$binary_path" ]]; then
  printf 'Missing built mac_pbrt executable: %s\n' "$binary_path" >&2
  exit 1
fi

for fixture in "${fixtures[@]}"; do
  if [[ ! -f "$fixture" ]]; then
    printf 'Missing scene fixture: %s\n' "$fixture" >&2
    exit 1
  fi

  printf 'Importing fixture: %s\n' "$fixture"
  "$binary_path" --file "$fixture" --import-only
done

printf 'Scene fixture import check passed.\n'
