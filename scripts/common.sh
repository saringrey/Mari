#!/usr/bin/env bash
# Shared helpers for Mari Native lifecycle scripts.
set -euo pipefail

# Repo root = parent of this script's directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PROJECT="$REPO_ROOT/MariNative.xcodeproj"
SCHEME="MariNative"
CONFIG="Debug"
DERIVED="$REPO_ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/$CONFIG/Mari.app"
INSTALL_DEST="/Applications/Mari.app"

# Ad-hoc local development build. No Developer ID / notarization is performed;
# see docs/SECURITY.md for the signing and Gatekeeper tradeoffs.
build_app() {
  command -v xcodegen >/dev/null 2>&1 || { echo "error: xcodegen not found (brew install xcodegen)" >&2; exit 1; }
  command -v xcodebuild >/dev/null 2>&1 || { echo "error: xcodebuild not found (install Xcode)" >&2; exit 1; }
  echo "==> Generating Xcode project"
  (cd "$REPO_ROOT" && xcodegen generate)
  echo "==> Building $SCHEME ($CONFIG, ad-hoc signed)"
  (cd "$REPO_ROOT" && xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED" \
    -skipPackagePluginValidation \
    build)
  [ -d "$APP" ] || { echo "error: build product missing at $APP" >&2; exit 1; }
  echo "==> Built: $APP"
}