#!/bin/bash
# Prevents local macOS Flutter build outputs (Debug/Profile/Release MultiPad.app)
# from appearing as duplicate MultiPad entries in Spotlight or LaunchServices.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$REPO_ROOT/build"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

mkdir -p "$BUILD_DIR"
touch "$BUILD_DIR/.metadata_never_index"

if [ -x "$LSREGISTER" ]; then
  for cfg in Debug Profile Release; do
    for app_name in MultiPad.app multipad.app; do
      candidate="$BUILD_DIR/macos/Build/Products/$cfg/$app_name"
      if [ -e "$candidate" ]; then
        "$LSREGISTER" -u "$candidate" >/dev/null 2>&1 || true
      fi
    done
  done
fi

if [ "${1:-}" = "--remove-release-app" ]; then
  rm -rf "$BUILD_DIR/macos/Build/Products/Release/MultiPad.app" "$BUILD_DIR/macos/Build/Products/Release/multipad.app"
fi

echo "Cleaned LaunchServices registrations and ensured $BUILD_DIR/.metadata_never_index"
