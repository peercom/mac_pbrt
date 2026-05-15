#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

fixture="${RENDER_WARNING_FIXTURE:-Tests/Fixtures/render/missing_texture_warning.pbrt}"
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/rayloom-render-warnings.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

if [[ ! -f "$fixture" ]]; then
  printf 'Missing render warning fixture: %s\n' "$fixture" >&2
  exit 1
fi

swift build -c release --product mac_pbrt
binary_path="$(swift build -c release --show-bin-path)/mac_pbrt"
if [[ ! -x "$binary_path" ]]; then
  printf 'Missing built mac_pbrt executable: %s\n' "$binary_path" >&2
  exit 1
fi

output_path="$tmp_dir/missing_texture_warning.png"
log_path="$tmp_dir/missing_texture_warning.log"

printf 'Rendering warning fixture: %s\n' "$fixture"
"$binary_path" --file "$fixture" --out "$output_path" --samples 1 >"$log_path" 2>&1

if [[ ! -s "$output_path" ]]; then
  printf 'Render warning fixture did not produce an output image: %s\n' "$output_path" >&2
  cat "$log_path" >&2
  exit 1
fi

png_signature="$(xxd -p -l 8 "$output_path")"
if [[ "$png_signature" != "89504e470d0a1a0a" ]]; then
  printf 'Render warning fixture output is not a PNG: %s\n' "$output_path" >&2
  cat "$log_path" >&2
  exit 1
fi

if ! grep -Fq 'Render warning:' "$log_path"; then
  printf 'Expected render warning was not printed.\n' >&2
  cat "$log_path" >&2
  exit 1
fi

if ! grep -Fq 'missing_albedo.png' "$log_path"; then
  printf 'Texture warning did not name the missing image.\n' >&2
  cat "$log_path" >&2
  exit 1
fi

if ! grep -Fq 'Finished Render. Output saved to' "$log_path"; then
  printf 'Render warning fixture did not complete.\n' >&2
  cat "$log_path" >&2
  exit 1
fi

printf 'Render warning check passed.\n'
