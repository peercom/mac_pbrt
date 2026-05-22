#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

if [[ ! -d tmp ]]; then
  printf 'Legacy tmp payload check passed; no tmp directory is present.\n'
  exit 0
fi

tracked_tmp_files="$(mktemp "${TMPDIR:-/tmp}/rayloom-tracked-tmp.XXXXXX")"
actual_tmp_files="$(mktemp "${TMPDIR:-/tmp}/rayloom-actual-tmp.XXXXXX")"
untracked_tmp_files="$(mktemp "${TMPDIR:-/tmp}/rayloom-untracked-tmp.XXXXXX")"
trap 'rm -f "$tracked_tmp_files" "$actual_tmp_files" "$untracked_tmp_files"' EXIT

git ls-files tmp | sort > "$tracked_tmp_files"
find tmp -type f | sed 's#^\./##' | sort > "$actual_tmp_files"
comm -13 "$tracked_tmp_files" "$actual_tmp_files" > "$untracked_tmp_files"

if [[ -s "$untracked_tmp_files" ]]; then
  printf 'Legacy tmp payload check failed. tmp/ is ignored but currently contains untracked files:\n' >&2
  sed 's/^/  /' "$untracked_tmp_files" >&2
  printf 'Move durable fixtures under Tests/Fixtures, or delete local investigation output before release.\n' >&2
  exit 1
fi

tracked_count="$(wc -l < "$tracked_tmp_files" | tr -d '[:space:]')"
tmp_size="$(du -sh tmp | awk '{print $1}')"
printf 'Legacy tmp payload check passed: %s tracked files, %s total.\n' "$tracked_count" "$tmp_size"
