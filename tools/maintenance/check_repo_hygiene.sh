#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

forbidden=()

known_artifacts=(
  ".DS_Store"
  "DerivedData"
  "Kernels.air"
  "default.metallib"
  "default.profraw"
  "build"
  "build.log"
  "build_derived"
  "check.log"
  "mac_pbrt.app"
  "release_build"
  "ThirdParty/draco-build"
)

for path in "${known_artifacts[@]}"; do
  if [[ -e "$path" ]]; then
    forbidden+=("./$path")
  fi
done

while IFS= read -r path; do
  forbidden+=("$path")
done < <(
  find . \
    \( \
      -path ./.git -o \
      -path ./.build -o \
      -path ./pbrt-v4 -o \
      -path ./test_scenes -o \
      -path ./tmp -o \
      -path ./DerivedData -o \
      -path ./build -o \
      -path ./build_derived -o \
      -path ./release_build -o \
      -path ./ThirdParty/draco-build -o \
      -path ./mac_pbrt.app \
    \) -prune -o \
    \( -type d -name '__pycache__' -print -prune \) -o \
    \( \
      -type f \( \
        -name '*.air' -o \
        -name '*.metallib' -o \
        -name '*.log' -o \
        -name '*.pyc' -o \
        -name '*.profraw' -o \
        -name '.DS_Store' \
      \) \
    \) -print | sort
)

unique_forbidden=()
if (( ${#forbidden[@]} > 0 )); then
  while IFS= read -r path; do
    unique_forbidden+=("$path")
  done < <(printf '%s\n' "${forbidden[@]}" | sort -u)
fi
if (( ${#unique_forbidden[@]} > 0 )); then
  forbidden=("${unique_forbidden[@]}")
else
  forbidden=()
fi

if (( ${#forbidden[@]} > 0 )); then
  printf 'Repository hygiene check failed. Remove generated artifacts before release:\n' >&2
  printf '  %s\n' "${forbidden[@]}" >&2
  exit 1
fi

printf 'Repository hygiene check passed.\n'
