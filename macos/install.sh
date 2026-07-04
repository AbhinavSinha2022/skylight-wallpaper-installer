#!/usr/bin/env bash
# Installs Skylight (https://github.com/cpaczek/skylight) as a live macOS
# desktop wallpaper: one Docker Compose stack (server, optional Cloudflare
# Tunnel) plus a small native WebView wallpaper app, both kept running via
# launchd.
#
# Usage:
#   ./install.sh [--lat LAT --lon LON --location-name NAME] \
#                [--radius MILES] [--poll-ms MS] [--port PORT] \
#                [--tunnel] [--install-dir DIR] [--repo URL]
#
# Safe to re-run: re-renders config/launchd files and restarts the stack.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

# --- defaults ---------------------------------------------------------------
INSTALL_DIR="$HOME/skylight-wallpaper"
REPO_URL="https://github.com/cpaczek/skylight.git"
HOST_PORT=3000
RADIUS_MILES=20
POLL_MS=15000
ENABLE_TUNNEL=0
CENTER_LAT=""
CENTER_LON=""
LOCATION_NAME=""

# --- args --------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --lat) CENTER_LAT="$2"; shift 2 ;;
    --lon) CENTER_LON="$2"; shift 2 ;;
    --location-name) LOCATION_NAME="$2"; shift 2 ;;
    --radius) RADIUS_MILES="$2"; shift 2 ;;
    --poll-ms) POLL_MS="$2"; shift 2 ;;
    --port) HOST_PORT="$2"; shift 2 ;;
    --tunnel) ENABLE_TUNNEL=1; shift ;;
    --install-dir) INSTALL_DIR="$2"; shift 2 ;;
    --repo) REPO_URL="$2"; shift 2 ;;
    -h|--help) grep '^#' "$0" | sed 's/^# //; s/^#//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done

echo "==> Validating settings"
validate_radius_miles "$RADIUS_MILES"
validate_poll_ms "$POLL_MS"
if [[ -n "$CENTER_LAT" && -z "$CENTER_LON" ]] || [[ -z "$CENTER_LAT" && -n "$CENTER_LON" ]]; then
  echo "--lat and --lon must be given together" >&2
  exit 1
fi

# --- prerequisites -----------------------------------------------------------
echo "==> Checking prerequisites"
for bin in git curl swiftc; do
  command -v "$bin" >/dev/null || { echo "missing required tool: $bin (install Xcode Command Line Tools: xcode-select --install)" >&2; exit 1; }
done

DOCKER_BIN=""
DOCKER_CONTEXT_ARGS=()
EXTRA_PATH=""
if [[ -x "$HOME/.rd/bin/docker" ]]; then
  DOCKER_BIN="$HOME/.rd/bin/docker"
  DOCKER_CONTEXT_ARGS=(--context rancher-desktop)
  EXTRA_PATH="$HOME/.rd/bin"
elif command -v docker >/dev/null; then
  DOCKER_BIN="$(command -v docker)"
  EXTRA_PATH="$(dirname "$DOCKER_BIN")"
else
  cat >&2 <<'EOF'
No Docker install found. Install one of these free options, then re-run:
  - Rancher Desktop: https://rancherdesktop.io/
  - Docker Desktop:  https://www.docker.com/products/docker-desktop/
EOF
  exit 1
fi
echo "    docker: $DOCKER_BIN ${DOCKER_CONTEXT_ARGS[*]:-}"

# Only check for a foreign port conflict on a fresh install. On a re-run,
# the port is expected to already be held by our own previous container —
# `docker compose up -d` below just recreates it in place.
if [[ ! -f "$INSTALL_DIR/run/compose.yaml" ]] && ! is_port_free "$HOST_PORT"; then
  cat >&2 <<EOF
Port $HOST_PORT is already in use by another process on this Mac.
Pick a free port with --port, e.g.: ./install.sh --port 3001
(This installer never touches ports it didn't open itself.)
EOF
  exit 1
fi
echo "    port $HOST_PORT: ok"

# --- fetch skylight source ---------------------------------------------------
echo "==> Fetching Skylight source"
SRC_DIR="$INSTALL_DIR/src"
mkdir -p "$INSTALL_DIR"
if [[ -d "$SRC_DIR/.git" ]]; then
  git -C "$SRC_DIR" pull --ff-only || echo "    (local changes present, keeping as-is)"
else
  git clone --depth 1 "$REPO_URL" "$SRC_DIR"
fi

# --- render + start the Docker stack -----------------------------------------
echo "==> Configuring Docker Compose stack"
RUN_DIR="$INSTALL_DIR/run"
LOG_DIR="$INSTALL_DIR/logs"
mkdir -p "$RUN_DIR" "$LOG_DIR"

# Namespaces launchd labels/plist filenames by install dir, so this can never
# collide with an unrelated "com.skylight.*" agent already on the machine, or
# with a second install at a different --install-dir.
INSTALL_ID="$(compute_install_id "$INSTALL_DIR")"
AUTOSTART_LABEL="com.skylight-wallpaper-installer.autostart.$INSTALL_ID"
WALLPAPER_LABEL="com.skylight-wallpaper-installer.wallpaper.$INSTALL_ID"

render_template "$SCRIPT_DIR/../shared/compose.yaml.template" "$RUN_DIR/compose.yaml" \
  SKYLIGHT_SRC_DIR="$SRC_DIR" HOST_PORT="$HOST_PORT" POLL_MS="$POLL_MS"

COMPOSE_PROFILE_ARGS=()
[[ "$ENABLE_TUNNEL" == "1" ]] && COMPOSE_PROFILE_ARGS=(--profile tunnel)

echo "==> Starting containers (first run builds the image, can take a few minutes)"
# "${ARR[@]+"${ARR[@]}"}" (not plain "${ARR[@]}"): stock macOS ships bash 3.2,
# which treats expanding an empty array under `set -u` as an unbound-variable
# error. This idiom is the standard bash 3.2-safe workaround.
PATH="$EXTRA_PATH:$PATH" "$DOCKER_BIN" "${DOCKER_CONTEXT_ARGS[@]+"${DOCKER_CONTEXT_ARGS[@]}"}" compose -f "$RUN_DIR/compose.yaml" "${COMPOSE_PROFILE_ARGS[@]+"${COMPOSE_PROFILE_ARGS[@]}"}" up -d --build

echo "==> Waiting for the server to become healthy"
HEALTH_URL="http://127.0.0.1:$HOST_PORT/api/health"
for _ in $(seq 1 60); do
  if curl -sf --max-time 2 "$HEALTH_URL" >/dev/null 2>&1; then
    echo "    healthy: $HEALTH_URL"
    break
  fi
  sleep 3
done
if ! curl -sf --max-time 2 "$HEALTH_URL" >/dev/null 2>&1; then
  echo "server did not become healthy in time — check: docker compose -f $RUN_DIR/compose.yaml logs" >&2
  exit 1
fi

# --- apply location/radius config -------------------------------------------
echo "==> Applying display configuration"
CONFIG_JSON="{\"radiusMiles\": $RADIUS_MILES"
if [[ -n "$CENTER_LAT" ]]; then
  CONFIG_JSON+=", \"centerLat\": $CENTER_LAT, \"centerLon\": $CENTER_LON"
  [[ -n "$LOCATION_NAME" ]] && CONFIG_JSON+=", \"locationName\": \"$LOCATION_NAME\""
else
  echo "    (no --lat/--lon given — leaving location at the repo default; re-run with --lat/--lon any time)"
fi
CONFIG_JSON+="}"
curl -sf -X POST "http://127.0.0.1:$HOST_PORT/api/config" \
  -H "Content-Type: application/json" -d "$CONFIG_JSON" >/dev/null

if [[ "$ENABLE_TUNNEL" == "1" ]]; then
  echo "==> Waiting for the Cloudflare Tunnel URL"
  for _ in $(seq 1 20); do
    url="$(PATH="$EXTRA_PATH:$PATH" "$DOCKER_BIN" "${DOCKER_CONTEXT_ARGS[@]+"${DOCKER_CONTEXT_ARGS[@]}"}" compose -f "$RUN_DIR/compose.yaml" logs tunnel 2>/dev/null | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | tail -1 || true)"
    [[ -n "$url" ]] && { echo "    public URL: $url"; break; }
    sleep 3
  done
fi

# --- build the wallpaper app --------------------------------------------------
echo "==> Building the wallpaper app"
APP_DIR="$RUN_DIR/Skylight Wallpaper.app"
mkdir -p "$APP_DIR/Contents/MacOS"
swiftc "$SCRIPT_DIR/wallpaper/skylight-wallpaper.swift" -o "$APP_DIR/Contents/MacOS/skylight-wallpaper" \
  -framework Cocoa -framework WebKit
render_template "$SCRIPT_DIR/wallpaper/Info.plist.template" "$APP_DIR/Contents/Info.plist"

# --- install launchd agents ---------------------------------------------------
echo "==> Installing launchd agents (auto-start at login, auto-restart on crash)"
LA_DIR="$HOME/Library/LaunchAgents"
mkdir -p "$LA_DIR"

AUTOSTART_PLIST="$LA_DIR/$AUTOSTART_LABEL.plist"
render_template "$SCRIPT_DIR/launchd/com.skylight.autostart.plist.template" "$AUTOSTART_PLIST" \
  LABEL="$AUTOSTART_LABEL" \
  DOCKER_BIN="$DOCKER_BIN" DOCKER_CONTEXT_ARGS="${DOCKER_CONTEXT_ARGS[*]:-}" \
  COMPOSE_FILE="$RUN_DIR/compose.yaml" COMPOSE_PROFILE_ARGS="${COMPOSE_PROFILE_ARGS[*]:-}" \
  EXTRA_PATH="$EXTRA_PATH" LOG_PATH="$LOG_DIR/autostart.log"

WALLPAPER_PLIST="$LA_DIR/$WALLPAPER_LABEL.plist"
render_template "$SCRIPT_DIR/launchd/com.skylight.wallpaper.plist.template" "$WALLPAPER_PLIST" \
  LABEL="$WALLPAPER_LABEL" \
  APP_PATH="$APP_DIR" SKYLIGHT_URL="http://127.0.0.1:$HOST_PORT/" LOG_PATH="$LOG_DIR/wallpaper.log"

launchctl unload "$AUTOSTART_PLIST" 2>/dev/null || true
launchctl unload "$WALLPAPER_PLIST" 2>/dev/null || true
launchctl load "$AUTOSTART_PLIST"
launchctl load "$WALLPAPER_PLIST"

sleep 3
echo "==> Verifying"
launchctl list | grep -F "$INSTALL_ID" || { echo "launchd agents did not register" >&2; exit 1; }

cat <<EOF

Done.
  Local display : http://127.0.0.1:$HOST_PORT/
  Control panel : http://127.0.0.1:$HOST_PORT/control
  Install dir   : $INSTALL_DIR
  Logs          : $LOG_DIR
  Change radius/location any time:
    curl -X POST http://127.0.0.1:$HOST_PORT/api/config -H 'Content-Type: application/json' -d '{"radiusMiles": 30}'
  Uninstall:
    ./uninstall.sh --install-dir "$INSTALL_DIR"
EOF
