#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

readme="tools/maintenance/README.md"
if [[ ! -f "$readme" ]]; then
  printf 'Missing maintenance README: %s\n' "$readme" >&2
  exit 1
fi

missing=()
while IFS= read -r script; do
  script_name="$(basename "$script")"
  if ! grep -Fq "\`$script_name\`" "$readme"; then
    missing+=("$script_name")
  fi
done < <(find tools/maintenance -maxdepth 1 -name 'check_*.sh' -type f | sort)

if (( ${#missing[@]} > 0 )); then
  printf 'Maintenance docs check failed. Document these release/check scripts in %s:\n' "$readme" >&2
  printf '  %s\n' "${missing[@]}" >&2
  exit 1
fi

printf 'Maintenance docs check passed.\n'
