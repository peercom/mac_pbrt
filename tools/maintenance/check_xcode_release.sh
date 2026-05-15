#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

scheme="${XCODE_SCHEME:-RayLoom_Architect}"
configuration="${XCODE_CONFIGURATION:-Release}"
derived_data="${XCODE_DERIVED_DATA_PATH:-${TMPDIR:-/tmp}/rayloom-xcode-derived-${scheme}}"

xcodebuild \
  -project mac_pbrt.xcodeproj \
  -scheme "$scheme" \
  -configuration "$configuration" \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  build
