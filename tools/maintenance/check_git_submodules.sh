#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

gitlinks=()
while IFS= read -r path; do
  gitlinks+=("$path")
done < <(git ls-files -s | awk '$1 == "160000" {print $4}')

module_paths=()
if [[ -f .gitmodules ]]; then
  while IFS= read -r path; do
    module_paths+=("$path")
  done < <(git config --file .gitmodules --get-regexp '^submodule\..*\.path$' | awk '{print $2}')
fi

missing_modules=()
for gitlink in "${gitlinks[@]}"; do
  found=0
  for module_path in "${module_paths[@]}"; do
    if [[ "$module_path" == "$gitlink" ]]; then
      found=1
      break
    fi
  done
  if (( found == 0 )); then
    missing_modules+=("$gitlink")
  fi
done

stale_modules=()
for module_path in "${module_paths[@]}"; do
  found=0
  for gitlink in "${gitlinks[@]}"; do
    if [[ "$gitlink" == "$module_path" ]]; then
      found=1
      break
    fi
  done
  if (( found == 0 )); then
    stale_modules+=("$module_path")
  fi
done

unmapped_repos=()
while IFS= read -r git_dir; do
  repo_path="${git_dir%/.git}"
  repo_path="${repo_path#./}"
  covered=0
  for gitlink in "${gitlinks[@]}"; do
    if [[ "$repo_path" == "$gitlink" || "$repo_path" == "$gitlink/"* ]]; then
      covered=1
      break
    fi
  done
  if (( covered == 0 )); then
    unmapped_repos+=("$repo_path")
  fi
done < <(find . -path ./.git -prune -o -name .git -print | sort)

if (( ${#missing_modules[@]} > 0 || ${#stale_modules[@]} > 0 || ${#unmapped_repos[@]} > 0 )); then
  printf 'Git submodule configuration check failed.\n' >&2
  if (( ${#missing_modules[@]} > 0 )); then
    printf 'Gitlinks missing .gitmodules entries:\n' >&2
    printf '  %s\n' "${missing_modules[@]}" >&2
  fi
  if (( ${#stale_modules[@]} > 0 )); then
    printf '.gitmodules entries without matching gitlinks:\n' >&2
    printf '  %s\n' "${stale_modules[@]}" >&2
  fi
  if (( ${#unmapped_repos[@]} > 0 )); then
    printf 'Nested Git repositories not covered by a parent gitlink:\n' >&2
    printf '  %s\n' "${unmapped_repos[@]}" >&2
  fi
  exit 1
fi

git submodule status --recursive >/dev/null
printf 'Git submodule configuration check passed.\n'
