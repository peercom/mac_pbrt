#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
SCHEME="mac_pbrt"
APP_PROCESS="mac_pbrt"
PROJECT_FILE="mac_pbrt.xcodeproj"
CONFIGURATION="Release"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="${XCODE_DERIVED_DATA_PATH:-${TMPDIR:-/tmp}/rayloom-xcode-derived-$SCHEME}"
PRODUCTS_DIR="$BUILD_ROOT/Build/Products/$CONFIGURATION"
APP_BUNDLE="$PRODUCTS_DIR/$APP_PROCESS.app"
BUNDLE_ID="com.mac-pbrt.mac-pbrt"

cd "$ROOT_DIR"

pkill -x "$APP_PROCESS" >/dev/null 2>&1 || true
pkill -x "RayLoom_Architect" >/dev/null 2>&1 || true

xcodebuild \
  -project "$PROJECT_FILE" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "platform=macOS" \
  -derivedDataPath "$BUILD_ROOT" \
  CODE_SIGNING_ALLOWED=NO \
  SWIFT_EMIT_CONST_VALUE_PROTOCOLS= \
  build

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BUNDLE/Contents/MacOS/$APP_PROCESS"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_PROCESS\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 2
    pgrep -x "$APP_PROCESS" >/dev/null
    printf 'Launched %s\n' "$APP_BUNDLE"
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac
