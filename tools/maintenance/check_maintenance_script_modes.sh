#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

non_executable=()
while IFS= read -r path; do
  non_executable+=("$path")
done < <(find tools/maintenance -maxdepth 1 -name '*.sh' -type f ! -perm -111 | sort)

if (( ${#non_executable[@]} > 0 )); then
  printf 'Maintenance script mode check failed. These shell scripts are not executable:\n' >&2
  printf '  %s\n' "${non_executable[@]}" >&2
  exit 1
fi

printf 'Maintenance script mode check passed.\n'
