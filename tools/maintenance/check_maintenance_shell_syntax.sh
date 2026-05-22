#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

failures=()
while IFS= read -r script; do
  if ! bash -n "$script"; then
    failures+=("$script")
  fi
done < <(find tools/maintenance -maxdepth 1 -name '*.sh' -type f | sort)

if (( ${#failures[@]} > 0 )); then
  printf 'Maintenance shell syntax check failed:\n' >&2
  printf '  %s\n' "${failures[@]}" >&2
  exit 1
fi

printf 'Maintenance shell syntax check passed.\n'
