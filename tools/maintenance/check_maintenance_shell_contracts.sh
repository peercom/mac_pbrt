#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

failures=()
while IFS= read -r script; do
  first_line="$(sed -n '1p' "$script")"
  second_line="$(sed -n '2p' "$script")"
  if [[ "$first_line" != '#!/usr/bin/env bash' ]]; then
    failures+=("$script: missing #!/usr/bin/env bash shebang")
  fi
  if [[ "$second_line" != 'set -euo pipefail' ]]; then
    failures+=("$script: missing set -euo pipefail on line 2")
  fi
done < <(find tools/maintenance -maxdepth 1 -name '*.sh' -type f | sort)

if (( ${#failures[@]} > 0 )); then
  printf 'Maintenance shell contract check failed:\n' >&2
  printf '  %s\n' "${failures[@]}" >&2
  exit 1
fi

printf 'Maintenance shell contract check passed.\n'
