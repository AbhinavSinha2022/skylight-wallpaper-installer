#!/usr/bin/env bash
# Shared helpers for macos/install.sh and macos/uninstall.sh.
# Kept dependency-free (no jq) so it works on a stock macOS install.

# is_port_free PORT
# Returns 0 if nothing is listening on PORT, 1 otherwise.
is_port_free() {
  local port="$1"
  ! lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1
}

# validate_radius_miles MILES
# Encodes the 2026-07-03 incident: a radius small enough to sit entirely
# inside an airport's ground footprint shows nothing once hideOnGround
# filters out taxiing/parked aircraft. Also enforces airplanes.live's
# 250nm point-query cap (converted to miles) as an upper bound.
validate_radius_miles() {
  local miles="$1"
  if ! [[ "$miles" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "radius must be a number, got: $miles" >&2
    return 1
  fi
  if (($(echo "$miles < 5" | bc -l))); then
    echo "radius ${miles}mi is too small — it will mostly catch ground traffic and hideOnGround will filter it out; use at least 5 miles" >&2
    return 1
  fi
  if (($(echo "$miles > 287" | bc -l))); then
    echo "radius ${miles}mi exceeds airplanes.live's 250nm point-query cap (~287mi)" >&2
    return 1
  fi
  return 0
}

# validate_poll_ms MS
# Encodes the 2026-07-03 rate-limit-ban incident: polling airplanes.live
# every 1s (the app's own default) from an always-on background service
# is enough to get the source IP banned. Require a politer cadence.
validate_poll_ms() {
  local ms="$1"
  if ! [[ "$ms" =~ ^[0-9]+$ ]]; then
    echo "poll interval must be an integer number of milliseconds, got: $ms" >&2
    return 1
  fi
  if ((ms < 5000)); then
    echo "poll interval ${ms}ms is fast enough to trip airplanes.live's rate limit when run 24/7 — use at least 5000ms" >&2
    return 1
  fi
  return 0
}

# compute_install_id INSTALL_DIR
# Short, stable, filename/label-safe ID derived from an install dir's path.
# Used to namespace launchd labels and pkill patterns per install so two
# different installs (or an install alongside an unrelated pre-existing
# setup) never collide — see the 2026-07-04 incident in common.bats.
compute_install_id() {
  local dir="$1"
  printf '%s' "$dir" | shasum -a 256 | cut -c1-8
}

# render_template SRC DEST KEY=VALUE...
# Copies SRC to DEST, replacing every {{KEY}} with the matching VALUE.
# Fails loudly if any {{...}} placeholder survives the substitution.
render_template() {
  local src="$1" dest="$2"
  shift 2
  local content
  content="$(cat "$src")"
  local pair key value
  for pair in "$@"; do
    key="${pair%%=*}"
    value="${pair#*=}"
    content="${content//\{\{$key\}\}/$value}"
  done
  if [[ "$content" == *"{{"*"}}"* ]]; then
    local leftover
    leftover="$(grep -o '{{[A-Z_]*}}' <<<"$content" | sort -u | tr '\n' ' ')"
    echo "unresolved placeholder(s) in $(basename "$src"): $leftover" >&2
    return 1
  fi
  printf '%s' "$content" > "$dest"
}
