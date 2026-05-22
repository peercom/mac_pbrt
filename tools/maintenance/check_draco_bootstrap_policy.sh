#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

failures=()

require_file_text() {
  local file="$1"
  local text="$2"
  local description="$3"
  if [[ ! -f "$file" ]]; then
    failures+=("missing $file for $description")
    return
  fi
  if ! grep -Fq -- "$text" "$file"; then
    failures+=("$file does not document/enforce $description")
  fi
}

require_executable() {
  local path="$1"
  if [[ ! -x "$path" ]]; then
    failures+=("$path must exist and be executable")
  fi
}

require_file_text ".gitmodules" "path = ThirdParty/draco-src" "Draco source submodule path"
require_file_text ".gitmodules" "url = https://github.com/google/draco.git" "Draco source submodule URL"
require_file_text "Package.swift" "-IThirdParty/draco-install/include" "Draco include path consumed by SwiftPM"
require_file_text "Package.swift" "-LThirdParty/draco-install/lib" "Draco library path consumed by SwiftPM"
require_file_text "Package.swift" "-ldraco" "Draco linker flag consumed by SwiftPM"
require_file_text "tools/maintenance/bootstrap_draco.sh" "source_dir=\"ThirdParty/draco-src\"" "Draco bootstrap source directory"
require_file_text "tools/maintenance/bootstrap_draco.sh" "install_dir=\"\${DRACO_INSTALL_DIR:-ThirdParty/draco-install}\"" "Draco bootstrap install directory"
require_file_text "tools/maintenance/bootstrap_draco.sh" "tools/maintenance/check_draco_dependency.sh" "post-bootstrap dependency validation"
require_file_text "tools/maintenance/check_draco_dependency.sh" "ThirdParty/draco-install" "Draco dependency validation install directory"
require_file_text "docs/DEPENDENCIES.md" "tools/maintenance/bootstrap_draco.sh --clean" "fresh-checkout Draco bootstrap instructions"
require_file_text "docs/DEPENDENCIES.md" "ThirdParty/draco-install" "current local Draco install policy"
require_file_text ".github/workflows/preflight.yml" "run: tools/maintenance/bootstrap_draco.sh --clean" "CI Draco bootstrap step"
require_file_text ".github/workflows/preflight.yml" "run: tools/maintenance/preflight.sh --strict-hygiene" "CI strict preflight gate"
require_file_text ".github/workflows/preflight.yml" "run: tools/maintenance/check_xcode_release.sh" "CI Xcode release build gate"

require_executable "tools/maintenance/bootstrap_draco.sh"
require_executable "tools/maintenance/check_draco_dependency.sh"

if (( ${#failures[@]} > 0 )); then
  printf 'Draco bootstrap policy check failed:\n' >&2
  printf '  %s\n' "${failures[@]}" >&2
  exit 1
fi

printf 'Draco bootstrap policy check passed.\n'
