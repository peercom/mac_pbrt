#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

matches=()
while IFS= read -r match; do
  matches+=("$match")
done < <(
  rg -n '\bprint\(' Sources/mac_pbrt \
    --glob '*.swift' \
    --glob '!mac_pbrtApp.swift' \
    --glob '!**/Core/Diagnostics.swift' \
    2>/dev/null || true
)

if (( ${#matches[@]} > 0 )); then
  printf 'Core print check failed. Route internal diagnostics through DiagnosticsLogger; keep user-facing CLI output in mac_pbrtApp.swift:\n' >&2
  printf '  %s\n' "${matches[@]}" >&2
  exit 1
fi

printf 'Core print check passed.\n'
