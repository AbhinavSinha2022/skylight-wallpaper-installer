#!/usr/bin/env bash
# Reverses install.sh: stops and removes the launchd agents, tears down the
# Docker Compose stack, and (optionally) deletes the install directory.
#
# Usage: ./uninstall.sh [--install-dir DIR] [--purge]
#   --purge  also delete the cloned source, built app, and logs (default:
#            keep them, only remove the running services)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

INSTALL_DIR="$HOME/skylight-wallpaper"
PURGE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install-dir) INSTALL_DIR="$2"; shift 2 ;;
    --purge) PURGE=1; shift ;;
    -h|--help) grep '^#' "$0" | sed 's/^# //; s/^#//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done

# Same derivation as install.sh — must match so we unload/remove exactly the
# agents this install created, never anything from an unrelated setup.
INSTALL_ID="$(compute_install_id "$INSTALL_DIR")"
LA_DIR="$HOME/Library/LaunchAgents"
AUTOSTART_PLIST="$LA_DIR/com.skylight-wallpaper-installer.autostart.$INSTALL_ID.plist"
WALLPAPER_PLIST="$LA_DIR/com.skylight-wallpaper-installer.wallpaper.$INSTALL_ID.plist"

echo "==> Stopping launchd agents"
launchctl unload "$WALLPAPER_PLIST" 2>/dev/null || true
launchctl unload "$AUTOSTART_PLIST" 2>/dev/null || true
rm -f "$WALLPAPER_PLIST" "$AUTOSTART_PLIST"

echo "==> Killing any leftover wallpaper process from this install"
# Scoped to this install's exact app path — never a bare "skylight-wallpaper"
# substring match, which would also kill an unrelated install's process.
pkill -f "$INSTALL_DIR/run/Skylight Wallpaper.app/Contents/MacOS/skylight-wallpaper" 2>/dev/null || true

RUN_DIR="$INSTALL_DIR/run"
if [[ -f "$RUN_DIR/compose.yaml" ]]; then
  echo "==> Tearing down Docker Compose stack"
  if [[ -x "$HOME/.rd/bin/docker" ]]; then
    "$HOME/.rd/bin/docker" --context rancher-desktop compose -f "$RUN_DIR/compose.yaml" down -v || true
  elif command -v docker >/dev/null; then
    docker compose -f "$RUN_DIR/compose.yaml" down -v || true
  fi
fi

if [[ "$PURGE" == "1" ]]; then
  echo "==> Removing $INSTALL_DIR"
  rm -rf "$INSTALL_DIR"
else
  echo "    (kept $INSTALL_DIR — pass --purge to delete the cloned source, app, and logs too)"
fi

echo "Done. Your desktop wallpaper picture, Dock, and any other services were never touched."
