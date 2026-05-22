#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

matches=()
while IFS= read -r match; do
  matches+=("$match")
done < <(
  rg -n \
    --glob '!tools/maintenance/check_docs_personal_paths.sh' \
    -e '/Users/holgervonameln' \
    docs tools/maintenance README.md Package.swift project.yml .github 2>/dev/null || true
)

if (( ${#matches[@]} > 0 )); then
  printf 'Docs/policy personal path check failed. Replace machine-local absolute paths with repo-relative paths or explicit user-provided environment variables:\n' >&2
  printf '  %s\n' "${matches[@]}" >&2
  exit 1
fi

printf 'Docs personal path check passed.\n'
