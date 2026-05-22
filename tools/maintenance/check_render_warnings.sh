#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/rayloom-render-warnings.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
warning_manifest="Tests/Fixtures/render/warning_fixtures.tsv"
warning_fixture_dir="Tests/Fixtures/render"
binary_path=""

trim_whitespace() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

build_release_cli() {
  swift build -c release --product mac_pbrt
  binary_path="$(swift build -c release --show-bin-path)/mac_pbrt"
  if [[ ! -x "$binary_path" ]]; then
    printf 'Missing built mac_pbrt executable: %s\n' "$binary_path" >&2
    exit 1
  fi
}

render_warning_fixture() {
  local fixture="$1"
  local expected_text="$2"
  local fixture_name
  local output_path
  local log_path
  fixture_name="$(basename "$fixture" .pbrt)"
  output_path="$tmp_dir/$fixture_name.png"
  log_path="$tmp_dir/$fixture_name.log"

  if [[ ! -f "$fixture" ]]; then
    printf 'Missing render warning fixture: %s\n' "$fixture" >&2
    exit 1
  fi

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
    printf 'Expected render warning was not printed for %s.\n' "$fixture" >&2
    cat "$log_path" >&2
    exit 1
  fi

  if ! grep -Fq "$expected_text" "$log_path"; then
    printf 'Render warning fixture %s did not include expected text: %s\n' "$fixture" "$expected_text" >&2
    cat "$log_path" >&2
    exit 1
  fi

  if ! grep -Fq 'Finished Render. Output saved to' "$log_path"; then
    printf 'Render warning fixture did not complete: %s\n' "$fixture" >&2
    cat "$log_path" >&2
    exit 1
  fi
}

validate_warning_manifest() {
  if [[ ! -f "$warning_manifest" ]]; then
    printf 'Missing render warning fixture manifest: %s\n' "$warning_manifest" >&2
    exit 1
  fi

  local seen_fixtures=""
  local fixture expected_text trimmed_fixture trimmed_expected_text fixture_path line_number duplicate_count
  line_number=0
  while IFS=$'\t' read -r fixture expected_text extra_column || [[ -n "${fixture:-}" ]]; do
    line_number=$((line_number + 1))
    trimmed_fixture="$(trim_whitespace "${fixture:-}")"
    [[ -z "$trimmed_fixture" || "$trimmed_fixture" == \#* ]] && continue

    if [[ -n "${extra_column:-}" ]]; then
      printf 'Warning fixture manifest row %d has too many columns: %s\n' "$line_number" "$trimmed_fixture" >&2
      exit 1
    fi

    trimmed_expected_text="$(trim_whitespace "${expected_text:-}")"
    if [[ -z "$trimmed_expected_text" ]]; then
      printf 'Warning fixture manifest row %d is missing expected text: %s\n' "$line_number" "$trimmed_fixture" >&2
      exit 1
    fi
    if [[ "$trimmed_fixture" == */* || "$trimmed_fixture" != *.pbrt ]]; then
      printf 'Warning fixture manifest row %d must name a .pbrt file in %s: %s\n' "$line_number" "$warning_fixture_dir" "$trimmed_fixture" >&2
      exit 1
    fi

    duplicate_count="$(printf '%s\n' "$seen_fixtures" | { grep -Fx "$trimmed_fixture" || true; } | wc -l | tr -d '[:space:]')"
    if [[ "$duplicate_count" != "0" ]]; then
      printf 'Warning fixture manifest row %d duplicates fixture: %s\n' "$line_number" "$trimmed_fixture" >&2
      exit 1
    fi
    seen_fixtures="${seen_fixtures}
${trimmed_fixture}"

    fixture_path="$warning_fixture_dir/$trimmed_fixture"
    if [[ ! -f "$fixture_path" ]]; then
      printf 'Warning fixture manifest row %d points at missing scene: %s\n' "$line_number" "$fixture_path" >&2
      exit 1
    fi
    if [[ -f "${fixture_path%.pbrt}.metrics" ]]; then
      printf 'Warning fixture should not also have render metrics: %s\n' "$fixture_path" >&2
      exit 1
    fi
  done < "$warning_manifest"

  if [[ -z "$(trim_whitespace "$seen_fixtures")" ]]; then
    printf 'Warning fixture manifest has no fixtures: %s\n' "$warning_manifest" >&2
    exit 1
  fi

  local warning_scene warning_name listed_count
  shopt -s nullglob
  for warning_scene in "$warning_fixture_dir"/*_warning.pbrt; do
    warning_name="$(basename "$warning_scene")"
    listed_count="$(printf '%s\n' "$seen_fixtures" | { grep -Fx "$warning_name" || true; } | wc -l | tr -d '[:space:]')"
    if [[ "$listed_count" == "0" ]]; then
      printf 'Warning fixture scene is not listed in %s: %s\n' "$warning_manifest" "$warning_scene" >&2
      exit 1
    fi
  done
}

if [[ -n "${RENDER_WARNING_FIXTURE:-}" ]]; then
  if [[ ! -f "$RENDER_WARNING_FIXTURE" ]]; then
    printf 'Missing render warning fixture: %s\n' "$RENDER_WARNING_FIXTURE" >&2
    exit 1
  fi
  build_release_cli
  render_warning_fixture "$RENDER_WARNING_FIXTURE" "${RENDER_WARNING_EXPECTED_TEXT:-Render warning:}"
else
  validate_warning_manifest
  build_release_cli
  while IFS=$'\t' read -r fixture expected_text; do
    fixture="$(trim_whitespace "${fixture:-}")"
    [[ -z "$fixture" || "$fixture" == \#* ]] && continue
    expected_text="$(trim_whitespace "${expected_text:-}")"
    render_warning_fixture "$warning_fixture_dir/$fixture" "$expected_text"
  done < "$warning_manifest"
fi

printf 'Render warning check passed.\n'
