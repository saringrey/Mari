#!/usr/bin/env bash
# Uninstall Mari Native.
#   scripts/uninstall.sh           Remove the app only (data, Keychain, backups preserved).
#   scripts/uninstall.sh --purge   Also remove app data, Keychain secrets, and backups.
#   scripts/uninstall.sh --purge --yes   Skip the interactive confirmation.
# Destructive purge always requires explicit confirmation unless --yes is passed.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

PURGE=0
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --purge) PURGE=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

DATA_DIR="$HOME/Library/Application Support/MariNative"

if [ "$PURGE" -eq 1 ] && [ "$ASSUME_YES" -ne 1 ]; then
  echo "This will permanently remove:"
  echo "  - $INSTALL_DEST (and any .backup-* copies)"
  echo "  - $DATA_DIR (sessions, settings, database)"
  echo "  - Keychain items for service 'com.mari.native' (API key, MCP configs)"
  read -r -p "Type 'yes' to continue: " reply
  [ "$reply" = "yes" ] || { echo "Aborted."; exit 1; }
fi

# Quit a running instance so files are not in use.
if pgrep -x MariNative >/dev/null 2>&1; then
  echo "==> Quitting running MariNative"
  osascript -e 'tell application "MariNative" to quit' 2>/dev/null || true
  sleep 1
fi

if [ -e "$INSTALL_DEST" ]; then
  echo "==> Removing $INSTALL_DEST"
  rm -rf "$INSTALL_DEST"
else
  echo "==> No installation at $INSTALL_DEST"
fi

if [ "$PURGE" -eq 1 ]; then
  for backup in "$INSTALL_DEST".backup-*; do
    [ -e "$backup" ] || continue
    echo "==> Removing backup $backup"
    rm -rf "$backup"
  done
  if [ -d "$DATA_DIR" ]; then
    echo "==> Removing data $DATA_DIR"
    rm -rf "$DATA_DIR"
  fi
  echo "==> Removing Keychain items for com.mari.native"
  while security delete-generic-password -s com.mari.native >/dev/null 2>&1; do :; done
  echo "==> Purge complete."
else
  echo "==> App removed. User data and Keychain secrets preserved."
  echo "    Run with --purge to remove them too."
fi