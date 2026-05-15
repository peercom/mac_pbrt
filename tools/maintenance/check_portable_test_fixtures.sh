#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

matches=()
while IFS= read -r match; do
  matches+=("$match")
done < <(
  rg -n \
    -e '/Users/' \
    -e '/Desktop/' \
    -e '/Downloads/' \
    -e 'XCTSkip\("External .*fixture' \
    Sources Tests Package.swift project.yml .github 2>/dev/null || true
)

if (( ${#matches[@]} > 0 )); then
  printf 'Portable test fixture check failed. Move personal/external paths into checked-in fixtures or explicit opt-in tooling:\n' >&2
  printf '  %s\n' "${matches[@]}" >&2
  exit 1
fi

printf 'Portable test fixture check passed.\n'
