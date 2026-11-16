#!/usr/bin/env bash
# Build (if needed) and launch Mari Native by explicit path.
# Launching by path avoids LaunchServices resolving a stale copy elsewhere.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if [ ! -d "$APP" ]; then
  build_app
fi
echo "==> Launching $APP"
open "$APP"