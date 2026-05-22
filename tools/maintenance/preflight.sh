#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

strict_hygiene=0
if [[ "${1:-}" == "--strict-hygiene" ]]; then
  strict_hygiene=1
elif [[ $# -gt 0 ]]; then
  printf 'Usage: %s [--strict-hygiene]\n' "$0" >&2
  exit 2
fi

tools/maintenance/check_git_submodules.sh
tools/maintenance/check_draco_bootstrap_policy.sh
tools/maintenance/check_draco_dependency.sh
tools/maintenance/check_maintenance_script_modes.sh
tools/maintenance/check_maintenance_shell_syntax.sh
tools/maintenance/check_maintenance_shell_contracts.sh
tools/maintenance/check_maintenance_docs.sh
tools/maintenance/check_legacy_tmp_policy.sh
tools/maintenance/check_docs_personal_paths.sh
tools/maintenance/check_portable_test_fixtures.sh
tools/maintenance/check_no_core_prints.sh
git diff --check
swift build
swift test

if (( strict_hygiene )); then
  tools/maintenance/check_repo_hygiene.sh
else
  printf 'Skipping strict repository hygiene check. Run %s --strict-hygiene before release.\n' "$0"
fi
