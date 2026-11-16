#!/usr/bin/env bash
# One-command build + install to /Applications.
# Backs up any existing installation before overwriting (never clobbers silently).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

build_app

# Retire the previous "MariNative.app" name if it is still installed.
if [ -e "/Applications/MariNative.app" ]; then
  LEGACY_BACKUP="/Applications/MariNative.app.backup-$(date +%Y%m%d-%H%M%S)"
  echo "==> Retiring legacy /Applications/MariNative.app (backup: $LEGACY_BACKUP)"
  mv "/Applications/MariNative.app" "$LEGACY_BACKUP"
fi

if [ -e "$INSTALL_DEST" ]; then
  BACKUP="${INSTALL_DEST}.backup-$(date +%Y%m%d-%H%M%S)"
  echo "==> Existing installation found; backing up to $BACKUP"
  mv "$INSTALL_DEST" "$BACKUP"
fi

echo "==> Installing to $INSTALL_DEST"
if ! cp -R "$APP" "$INSTALL_DEST" 2>/dev/null; then
  echo "error: cannot write to /Applications (permission denied)." >&2
  echo "       Re-run with sufficient privileges, e.g. sudo scripts/install.sh" >&2
  echo "       Your previous installation was preserved at the backup path above." >&2
  exit 1
fi

echo "==> Installed: $INSTALL_DEST"
echo "Note: ad-hoc signed local build. On first launch macOS Gatekeeper may warn;"
echo "      right-click the app and choose Open, or see docs/SECURITY.md."